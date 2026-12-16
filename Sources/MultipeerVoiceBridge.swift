import CryptoKit
import Foundation
import MultipeerConnectivity
import UIKit
import WebKit

/// Always-on offline peer-to-peer voice mesh between iPhones (port of Android `MeshVoice.kt` + `MeshVoiceLink.kt`).
/// Uses Peer-to-Peer Wi-Fi + Bluetooth without internet. Every iPhone with the app open relays packets up to 6 hops;
/// only operators with the same `SHA-256(ROOM|CODE)` roomTag and team play the audio.
final class MultipeerVoiceBridge: NSObject, MCSessionDelegate, MCNearbyServiceAdvertiserDelegate, MCNearbyServiceBrowserDelegate {
    static let shared = MultipeerVoiceBridge()

    private static let serviceType = "lt-airsoft"
    private static let maxHops = 6

    private let peerID: MCPeerID
    private let session: MCSession
    private var advertiser: MCNearbyServiceAdvertiser?
    private var browser: MCNearbyServiceBrowser?
    private weak var webView: WKWebView?

    private let queue = DispatchQueue(label: "com.atisoft.airsofttac.meshvoice", qos: .utility)
    private var seenNoteIds: [String] = []
    private var seenSet = Set<String>()

    private var currentRoom: String = "ALFA-42"
    private var currentCode: String = ""
    private var currentTeam: String = "ALPHA"
    private var currentPlayerId: String = ""
    private var started = false

    private override init() {
        let raw = UUID().uuidString.replacingOccurrences(of: "-", with: "")
        let shortId = String(raw.prefix(8))
        self.peerID = MCPeerID(displayName: "LT-\(shortId)")
        self.session = MCSession(peer: peerID, securityIdentity: nil, encryptionPreference: .optional)
        super.init()
        self.session.delegate = self
    }

    func attach(webView: WKWebView) {
        self.webView = webView
        pushPeerCountToWeb()
    }

    func start() {
        guard !RuntimeConfig.isCIMode else { return }
        queue.async {
            guard !self.started else { return }
            self.started = true
            let adv = MCNearbyServiceAdvertiser(peer: self.peerID, discoveryInfo: nil, serviceType: Self.serviceType)
            adv.delegate = self
            adv.startAdvertisingPeer()
            self.advertiser = adv

            let brw = MCNearbyServiceBrowser(peer: self.peerID, serviceType: Self.serviceType)
            brw.delegate = self
            self.browser = brw
            self.searchTurnLocked()
        }
    }

    // Battery: always visible to others, but searching only in turns. 20 s on, then 20 s off
    // while alone, or 100 s off once linked to somebody.
    private func searchTurnLocked() {
        browser?.startBrowsingForPeers()
        queue.asyncAfter(deadline: .now() + 20) { [weak self] in
            guard let self else { return }
            self.browser?.stopBrowsingForPeers()
            let pause: Double = self.session.connectedPeers.isEmpty ? 20 : 100
            self.queue.asyncAfter(deadline: .now() + pause) { [weak self] in
                self?.searchTurnLocked()
            }
        }
    }

    func updateSessionContext(room: String, code: String, team: String, playerId: String) {
        queue.async {
            if !room.isEmpty { self.currentRoom = room }
            self.currentCode = code
            if !team.isEmpty { self.currentTeam = team }
            if !playerId.isEmpty { self.currentPlayerId = playerId }
        }
    }

    static func computeRoomTag(room: String, code: String) -> String {
        let raw = "\(room.trimmingCharacters(in: .whitespacesAndNewlines).uppercased())|\(code.trimmingCharacters(in: .whitespacesAndNewlines))"
        let digest = SHA256.hash(data: Data(raw.utf8))
        return digest.prefix(8).map { String(format: "%02x", $0) }.joined()
    }

    func broadcastVoice(from body: [String: Any]) {
        queue.async {
            guard let note = body["note"] as? [String: Any],
                  let noteId = note["id"] as? String,
                  let audioB64 = body["audioB64"] as? String,
                  !noteId.isEmpty, !audioB64.isEmpty else { return }

            let room = (body["room"] as? String) ?? self.currentRoom
            let code = (body["code"] as? String) ?? self.currentCode
            let tag = Self.computeRoomTag(room: room, code: code)
            self.rememberLocked(noteId)

            let packet: [String: Any] = [
                "magic": "AV1",
                "id": noteId,
                "roomTag": tag,
                "authorId": (note["authorId"] as? String) ?? self.currentPlayerId,
                "authorCallsign": (note["authorCallsign"] as? String) ?? "GHOST",
                "team": (note["team"] as? String) ?? self.currentTeam,
                "createdAtMs": (note["createdAtMs"] as? NSNumber)?.int64Value ?? Int64(Date().timeIntervalSince1970 * 1000),
                "durationMs": (note["durationMs"] as? NSNumber)?.int64Value ?? 2000,
                "mime": (body["mime"] as? String) ?? "audio/mp4",
                "hops": 0,
                "audioB64": audioB64
            ]
            self.sendToPeersLocked(packet: packet, excluding: nil)
        }
    }

    private func rememberLocked(_ id: String) -> Bool {
        if seenSet.contains(id) { return false }
        seenSet.insert(id)
        seenNoteIds.append(id)
        if seenNoteIds.count > 400 {
            let old = seenNoteIds.removeFirst()
            seenSet.remove(old)
        }
        return true
    }

    private func sendToPeersLocked(packet: [String: Any], excluding sender: MCPeerID?) {
        let targets = session.connectedPeers.filter { $0 != sender }
        guard !targets.isEmpty,
              let data = try? JSONSerialization.data(withJSONObject: packet) else { return }
        try? session.send(data, toPeers: targets, with: .reliable)
    }

    private func pushPeerCountToWeb() {
        let count = session.connectedPeers.count
        let js = "window.__ltMeshPeers && window.__ltMeshPeers(\(count));"
        DispatchQueue.main.async { [weak self] in
            self?.webView?.evaluateJavaScript(js, completionHandler: nil)
        }
    }

    // MARK: - MCSessionDelegate

    func session(_ session: MCSession, peer peerID: MCPeerID, didChange state: MCSessionState) {
        pushPeerCountToWeb()
    }

    func session(_ session: MCSession, didReceive data: Data, fromPeer peerID: MCPeerID) {
        queue.async {
            guard let pkt = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
                  (pkt["magic"] as? String) == "AV1",
                  let noteId = pkt["id"] as? String,
                  let roomTag = pkt["roomTag"] as? String,
                  let team = pkt["team"] as? String,
                  let audioB64 = pkt["audioB64"] as? String else { return }

            guard self.rememberLocked(noteId) else { return }

            // Relay up to 6 hops across any phones on the field
            let hops = (pkt["hops"] as? NSNumber)?.intValue ?? 0
            if hops < Self.maxHops {
                var forwarded = pkt
                forwarded["hops"] = hops + 1
                self.sendToPeersLocked(packet: forwarded, excluding: peerID)
            }

            // Deliver audio only if same room+code tag and same team
            let myTag = Self.computeRoomTag(room: self.currentRoom, code: self.currentCode)
            let authorId = (pkt["authorId"] as? String) ?? ""
            guard roomTag == myTag, team == self.currentTeam, authorId != self.currentPlayerId else { return }

            let noteObj: [String: Any] = [
                "id": noteId,
                "authorId": authorId,
                "authorCallsign": (pkt["authorCallsign"] as? String) ?? "SQUAD",
                "team": team,
                "createdAtMs": (pkt["createdAtMs"] as? NSNumber)?.int64Value ?? 0,
                "durationMs": (pkt["durationMs"] as? NSNumber)?.int64Value ?? 2000
            ]
            guard let noteJsonData = try? JSONSerialization.data(withJSONObject: noteObj),
                  let noteJson = String(data: noteJsonData, encoding: .utf8) else { return }
            let mime = ((pkt["mime"] as? String) ?? "audio/mp4").replacingOccurrences(of: "'", with: "")
            let safeB64 = audioB64.replacingOccurrences(of: "'", with: "").replacingOccurrences(of: "\n", with: "").replacingOccurrences(of: "\r", with: "")

            let js = "window.__ltMeshVoiceIn && window.__ltMeshVoiceIn(\(noteJson), '\(safeB64)', '\(mime)');"
            DispatchQueue.main.async { [weak self] in
                self?.webView?.evaluateJavaScript(js, completionHandler: nil)
            }
        }
    }

    func session(_ session: MCSession, didReceive stream: InputStream, withName streamName: String, fromPeer peerID: MCPeerID) {}
    func session(_ session: MCSession, didStartReceivingResourceWithName resourceName: String, fromPeer peerID: MCPeerID, with progress: Progress) {}
    func session(_ session: MCSession, didFinishReceivingResourceWithName resourceName: String, fromPeer peerID: MCPeerID, at localURL: URL?, withError error: Error?) {}

    // MARK: - Advertiser & Browser (Automatic zero-tap mesh formation)

    func advertiser(
        _ advertiser: MCNearbyServiceAdvertiser,
        didReceiveInvitationFromPeer peerID: MCPeerID,
        withContext context: Data?,
        invitationHandler: @escaping (Bool, MCSession?) -> Void
    ) {
        invitationHandler(true, session)
    }

    func advertiser(_ advertiser: MCNearbyServiceAdvertiser, didNotStartAdvertisingPeer error: Error) {}

    func browser(
        _ browser: MCNearbyServiceBrowser,
        foundPeer peerID: MCPeerID,
        withDiscoveryInfo info: [String: String]?
    ) {
        // Deterministic tie-breaker so two phones don't simultaneously invite each other and collide
        if self.peerID.displayName < peerID.displayName {
            browser.invitePeer(peerID, to: session, withContext: nil, timeout: 10)
        }
    }

    func browser(_ browser: MCNearbyServiceBrowser, lostPeer peerID: MCPeerID) {}
    func browser(_ browser: MCNearbyServiceBrowser, didNotStartBrowsingForPeers error: Error) {}
}
