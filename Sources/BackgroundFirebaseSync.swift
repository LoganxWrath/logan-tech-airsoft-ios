import CoreLocation
import Foundation
import UserNotifications

final class BackgroundFirebaseSync {
    static let shared = BackgroundFirebaseSync()

    private let queue = DispatchQueue(label: "com.atisoft.airsofttac.bgsync", qos: .utility)
    private let urlSession: URLSession

    private var roomCode: String = "ALFA-42"
    private var playerId: String = ""
    private var callsign: String = "GHOST"
    private var team: String = "ALPHA"
    private var refreshToken: String = ""
    private var fbUrl: String = RuntimeConfig.defaultFirebaseURL
    private var lang: String = "en"

    private var cachedIdToken: String = ""
    private var tokenExpiresAt: TimeInterval = 0
    private var notifiedEventIds = Set<String>()
    private var pollTimer: DispatchSourceTimer?

    private init() {
        let cfg = URLSessionConfiguration.ephemeral
        cfg.timeoutIntervalForRequest = 12
        cfg.timeoutIntervalForResource = 15
        self.urlSession = URLSession(configuration: cfg)
    }

    /// Never touch any server during CI tests or when pointed at a dummy CI URL.
    private var isSyncAllowed: Bool {
        if RuntimeConfig.isCIMode { return false }
        if fbUrl.isEmpty || fbUrl.contains("ci.invalid") { return false }
        return !playerId.isEmpty && !roomCode.isEmpty
    }

    func updateSession(from dict: [String: Any]) {
        queue.async {
            if let r = dict["lt_room"] as? String, !r.isEmpty {
                self.roomCode = r
            }
            if let pid = dict["lt_pid"] as? String {
                self.playerId = pid
            }
            if let cs = dict["lt_callsign"] as? String, !cs.isEmpty {
                self.callsign = cs
            }
            if let t = dict["lt_team"] as? String, !t.isEmpty {
                self.team = t
            }
            if let ref = dict["lt_refresh"] as? String, !ref.isEmpty {
                if ref != self.refreshToken {
                    self.refreshToken = ref
                    self.cachedIdToken = ""
                    self.tokenExpiresAt = 0
                }
            }
            if let fb = dict["lt_fb"] as? String, !fb.isEmpty {
                self.fbUrl = fb.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            } else {
                self.fbUrl = RuntimeConfig.defaultFirebaseURL
            }
            if let l = dict["lt_lang"] as? String, !l.isEmpty {
                self.lang = l
            }
        }
    }

    func startBackgroundPolling() {
        queue.async {
            self.stopTimerLocked()
            guard self.isSyncAllowed else { return }
            let timer = DispatchSource.makeTimerSource(queue: self.queue)
            timer.schedule(deadline: .now() + 10.0, repeating: 12.0)
            timer.setEventHandler { [weak self] in
                self?.pollCriticalAlertsInBackground()
            }
            self.pollTimer = timer
            timer.resume()
        }
    }

    func stopBackgroundPolling() {
        queue.async {
            self.stopTimerLocked()
        }
    }

    private func stopTimerLocked() {
        pollTimer?.cancel()
        pollTimer = nil
    }

    /// Sends a lightweight PATCH to `rooms/{room}/players/{pid}.json` while the iPhone screen is off.
    func pushPlayerLocation(location: CLLocation, headingDeg: Double, batteryPct: Int) {
        queue.async {
            guard self.isSyncAllowed else { return }
            let room = self.roomCode
            let pid = self.playerId
            let base = self.fbUrl

            self.resolveAuthToken { [weak self] token in
                guard let self, self.isSyncAllowed else { return }
                guard let encodedRoom = room.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed),
                      let encodedPid = pid.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) else { return }

                var urlStr = "\(base)/rooms/\(encodedRoom)/players/\(encodedPid).json"
                if let token, !token.isEmpty {
                    urlStr += "?auth=\(token)"
                }
                guard let url = URL(string: urlStr) else { return }

                let nowMs = Int64(Date().timeIntervalSince1970 * 1000.0)
                let resolvedHeading = headingDeg >= 0 ? Int(headingDeg.rounded()) : (location.course >= 0 ? Int(location.course.rounded()) : 0)

                var payload: [String: Any] = [
                    "lat": location.coordinate.latitude,
                    "lng": location.coordinate.longitude,
                    "accuracyMeters": max(location.horizontalAccuracy, 1.0),
                    "headingDeg": resolvedHeading,
                    "lastUpdatedMs": nowMs
                ]
                if batteryPct >= 0 {
                    payload["batteryPct"] = batteryPct
                }

                guard let body = try? JSONSerialization.data(withJSONObject: payload) else { return }
                var req = URLRequest(url: url)
                req.httpMethod = "PATCH"
                req.setValue("application/json", forHTTPHeaderField: "Content-Type")
                req.httpBody = body

                self.urlSession.dataTask(with: req) { _, response, _ in
                    if let http = response as? HTTPURLResponse, http.statusCode == 401 {
                        self.queue.async {
                            self.cachedIdToken = ""
                            self.tokenExpiresAt = 0
                        }
                    }
                }.resume()
            }
        }
    }

    /// Checks `pings` (SOS / ALERT) and `orders` while the iPhone is in the operator's pouch and fires local notifications + vibration.
    private func pollCriticalAlertsInBackground() {
        guard isSyncAllowed else { return }
        let room = roomCode
        let myPid = playerId
        let myTeam = team
        let base = fbUrl

        resolveAuthToken { [weak self] token in
            guard let self, self.isSyncAllowed else { return }
            guard let encodedRoom = room.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) else { return }

            self.fetchJSON(base: base, path: "rooms/\(encodedRoom)/pings.json", token: token) { dict in
                guard let dict else { return }
                let nowMs = Int64(Date().timeIntervalSince1970 * 1000.0)
                for (id, raw) in dict {
                    guard let p = raw as? [String: Any],
                          let type = p["type"] as? String,
                          let exp = (p["expiresAtMs"] as? NSNumber)?.int64Value,
                          exp > nowMs else { continue }
                    let authorId = (p["authorId"] as? String) ?? ""
                    if authorId == myPid { continue }
                    let author = (p["authorCallsign"] as? String) ?? "OPERATOR"
                    let pingTeam = (p["team"] as? String) ?? ""

                    if type == "SOS" && !self.notifiedEventIds.contains(id) {
                        self.notifiedEventIds.insert(id)
                        self.fireLocalNotification(
                            id: id,
                            title: "🆘 SOS — \(author)",
                            body: self.localizedSosBody(author: author),
                            vibratePattern: [700, 200, 700, 200, 700]
                        )
                    } else if type == "ALERT" && pingTeam == myTeam && !self.notifiedEventIds.contains(id) {
                        self.notifiedEventIds.insert(id)
                        self.fireLocalNotification(
                            id: id,
                            title: "⚡ \(author)",
                            body: self.localizedAlertBody(author: author),
                            vibratePattern: [150, 80, 150, 80, 250]
                        )
                    }
                }
            }

            self.fetchJSON(base: base, path: "rooms/\(encodedRoom)/orders.json", token: token) { dict in
                guard let dict else { return }
                let nowMs = Int64(Date().timeIntervalSince1970 * 1000.0)
                for (id, raw) in dict {
                    guard let o = raw as? [String: Any],
                          let type = o["type"] as? String,
                          let orderTeam = o["team"] as? String,
                          orderTeam == myTeam else { continue }
                    let exp = (o["expiresAtMs"] as? NSNumber)?.int64Value ?? 0
                    if exp > 0 && exp <= nowMs { continue }
                    let authorId = (o["authorId"] as? String) ?? ""
                    if authorId == myPid { continue }
                    if let acks = o["acks"] as? [String: Any], acks[myPid] != nil { continue }

                    if !self.notifiedEventIds.contains(id) {
                        self.notifiedEventIds.insert(id)
                        let author = (o["authorCallsign"] as? String) ?? "HQ"
                        self.fireLocalNotification(
                            id: id,
                            title: "📣 \(author): \(type)",
                            body: self.localizedOrderBody(type: type),
                            vibratePattern: self.rhythmForOrder(type)
                        )
                    }
                }
            }
        }
    }

    private func fetchJSON(base: String, path: String, token: String?, completion: @escaping ([String: Any]?) -> Void) {
        var urlStr = "\(base)/\(path)"
        if let token, !token.isEmpty {
            urlStr += "?auth=\(token)"
        }
        guard let url = URL(string: urlStr) else {
            completion(nil)
            return
        }
        urlSession.dataTask(with: url) { [weak self] data, _, _ in
            guard let self, let data else { return }
            self.queue.async {
                let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
                completion(obj)
            }
        }.resume()
    }

    /// Exchanges `lt_refresh` for a Firebase ID token ONLY for the official database (mirrors `fbFetch` in `web-pwa/index.html`).
    private func resolveAuthToken(completion: @escaping (String?) -> Void) {
        guard fbUrl == RuntimeConfig.defaultFirebaseURL else {
            completion(nil)
            return
        }
        let now = Date().timeIntervalSince1970
        if !cachedIdToken.isEmpty && now < tokenExpiresAt {
            completion(cachedIdToken)
            return
        }
        guard !refreshToken.isEmpty,
              let url = URL(string: "https://securetoken.googleapis.com/v1/token?key=\(RuntimeConfig.firebaseWebApiKey)") else {
            completion(nil)
            return
        }

        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        let encoded = refreshToken.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? refreshToken
        req.httpBody = "grant_type=refresh_token&refresh_token=\(encoded)".data(using: .utf8)

        urlSession.dataTask(with: req) { [weak self] data, response, _ in
            guard let self else { return }
            self.queue.async {
                guard let http = response as? HTTPURLResponse, http.statusCode == 200,
                      let data,
                      let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
                      let idTok = json["id_token"] as? String else {
                    completion(nil)
                    return
                }
                let expiresSec = Double((json["expires_in"] as? String) ?? "3600") ?? 3600.0
                self.cachedIdToken = idTok
                self.tokenExpiresAt = Date().timeIntervalSince1970 + max(60.0, expiresSec - 300.0)
                if let newRef = json["refresh_token"] as? String, !newRef.isEmpty {
                    self.refreshToken = newRef
                }
                completion(idTok)
            }
        }.resume()
    }

    private func fireLocalNotification(id: String, title: String, body: String, vibratePattern: [Int]) {
        guard !RuntimeConfig.isCIMode else { return }
        HapticsBridge.shared.vibrate(patternMs: vibratePattern)

        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        content.sound = .default
        if #available(iOS 15.0, *) {
            content.interruptionLevel = .timeSensitive
        }
        let req = UNNotificationRequest(identifier: "lt_\(id)", content: content, trigger: nil)
        UNUserNotificationCenter.current().add(req, withCompletionHandler: nil)
    }

    private func rhythmForOrder(_ type: String) -> [Int] {
        switch type {
        case "ADVANCE": return [420, 160, 420]
        case "HOLD": return [1000]
        case "ATTACK": return [90, 70, 90, 70, 90, 70, 90]
        case "DEFEND": return [420, 140, 130, 140, 420]
        case "REGROUP": return [130, 130, 130, 130, 520]
        case "RETREAT": return [420, 160, 420, 160, 420]
        default: return [300, 150, 300]
        }
    }

    private func localizedSosBody(author: String) -> String {
        switch lang {
        case "pt": return "\(author) ativou o SOS! Abre o mapa para localizar."
        case "nl": return "\(author) heeft SOS geactiveerd! Open de kaart."
        case "fr": return "\(author) a activé le SOS ! Ouvre la carte."
        default: return "\(author) triggered SOS! Open tactical map to track."
        }
    }

    private func localizedAlertBody(author: String) -> String {
        switch lang {
        case "pt": return "Alerta de equipa enviado por \(author)!"
        case "nl": return "Teamalarm verzonden door \(author)!"
        case "fr": return "Alerte d'équipe envoyée par \(author) !"
        default: return "Squad alert triggered by \(author)!"
        }
    }

    private func localizedOrderBody(type: String) -> String {
        switch lang {
        case "pt": return "Nova ordem tática (\(type)) — abre para confirmar OK."
        case "nl": return "Nieuw tactisch bevel (\(type)) — open om OK te bevestigen."
        case "fr": return "Nouvel ordre tactique (\(type)) — ouvre pour confirmer OK."
        default: return "New squad order (\(type)) — open to acknowledge OK."
        }
    }
}
