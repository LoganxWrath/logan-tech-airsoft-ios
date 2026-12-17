import CoreBluetooth
import Foundation
import WebKit

/// Native CoreBluetooth bridge providing BOTH:
/// 1) LoRa BLE Radio link (`AIRSOFT-W` DIY ESP32-S3 868 MHz Nordic UART + Meshtastic BLE Protobuf — exact port of `AirsoftBleBridge.kt`)
/// 2) Tactical BLE Proximity Radar (`📶 BT` — exact port of `BleProximityScanner.kt`)
final class CoreBluetoothBridge: NSObject, CBCentralManagerDelegate, CBPeripheralDelegate {
    static let shared = CoreBluetoothBridge()

    // AIRSOFT-W DIY ESP32-S3 Nordic UART UUIDs
    private static let nusServiceUUID = CBUUID(string: "6E400001-B5A3-F393-E0A9-E50E24DCCA9E")
    private static let nusRxUUID      = CBUUID(string: "6E400002-B5A3-F393-E0A9-E50E24DCCA9E")
    private static let nusTxUUID      = CBUUID(string: "6E400003-B5A3-F393-E0A9-E50E24DCCA9E")

    // Official Meshtastic BLE UUIDs (Heltec V3, LilyGO T-Beam, T1000-E, RAK)
    private static let meshServiceUUID   = CBUUID(string: "6BA1B218-15A8-461F-9FA8-5DCAE273EAFD")
    private static let meshToRadioUUID   = CBUUID(string: "F75C76D2-129E-4DAD-A1DD-7866124401E7")
    private static let meshFromRadioUUID = CBUUID(string: "2C55E69E-4993-11ED-B878-0242AC120002")
    private static let meshFromNumUUID   = CBUUID(string: "ED9DA18C-A800-4F66-A670-AA7547E34453")

    private enum LoraState: String {
        case disconnected = "DISCONNECTED"
        case scanning = "SCANNING"
        case connecting = "CONNECTING"
        case connected = "CONNECTED"
    }

    private struct SeenSignal {
        let id: String
        let name: String
        let rssi: Int
        let meters: Double
        let lastSeen: TimeInterval
    }

    private let btQueue = DispatchQueue(label: "com.atisoft.airsofttac.ble", qos: .userInitiated)
    private var central: CBCentralManager?
    private weak var webView: WKWebView?

    // LoRa state
    private var loraState: LoraState = .disconnected
    private var loraPeripheral: CBPeripheral?
    private var loraDeviceName: String = ""
    private var nusRxChar: CBCharacteristic?
    private var meshToRadioChar: CBCharacteristic?
    private var meshFromRadioChar: CBCharacteristic?
    private var meshNodeNames: [UInt32: String] = [:]
    private var meshNodeBats: [UInt32: Int] = [:]
    private var meshPacketSeq: UInt32 = 1
    private var lastGpsSentAt: TimeInterval = 0
    private var lastPeersSentAt: TimeInterval = 0
    private var lastPingsSentAt: TimeInterval = 0
    private var lastTelemetrySentAt: TimeInterval = 0
    private var lastSosPayload: String = ""

    // BT Radar state
    private var radarScanning = false
    private var rawSeen: [String: SeenSignal] = [:]
    private var ignoredIds = Set<String>()
    private var ignoredNames = Set<String>()
    private var radarPruneTimer: DispatchSourceTimer?
    private var radarGeneration = 0
    private var pendingActionAfterPowerOn: (() -> Void)?

    private override init() {
        super.init()
    }

    func attach(webView: WKWebView) {
        self.webView = webView
    }

    private func ensureCentral(then action: @escaping () -> Void) {
        btQueue.async {
            if let c = self.central {
                if c.state == .poweredOn {
                    action()
                } else {
                    self.pendingActionAfterPowerOn = action
                }
                return
            }
            self.pendingActionAfterPowerOn = action
            self.central = CBCentralManager(delegate: self, queue: self.btQueue)
        }
    }

    private func refreshCentralScanLocked() {
        guard let c = central, c.state == .poweredOn else { return }
        if radarScanning || loraState == .scanning {
            c.scanForPeripherals(
                withServices: nil,
                options: [CBCentralManagerScanOptionAllowDuplicatesKey: true]
            )
        } else {
            c.stopScan()
        }
    }

    // MARK: - Public Controls called from JS Bridge

    func toggleLora() {
        ensureCentral { [weak self] in
            guard let self else { return }
            if self.loraState == .disconnected {
                self.loraState = .scanning
                self.pushLoraStateToWeb()
                self.refreshCentralScanLocked()
            } else {
                self.disconnectLoraLocked()
                self.refreshCentralScanLocked()
            }
        }
    }

    func toggleBtRadar() {
        ensureCentral { [weak self] in
            guard let self else { return }
            self.radarScanning.toggle()
            self.radarGeneration += 1
            if self.radarScanning {
                self.startPruneTimerLocked()
                let generation = self.radarGeneration
                // Squad devices are ignored by themselves, 8 s after the radar starts.
                self.btQueue.asyncAfter(deadline: .now() + 8) { [weak self] in
                    guard let self, self.radarScanning, generation == self.radarGeneration else { return }
                    self.ignoreSquadWithin10m(auto: true)
                }
                // Battery: the radar switches itself off after 5 minutes.
                self.btQueue.asyncAfter(deadline: .now() + 300) { [weak self] in
                    guard let self, self.radarScanning, generation == self.radarGeneration else { return }
                    self.toggleBtRadar()
                }
            } else {
                self.stopPruneTimerLocked()
                self.rawSeen.removeAll()
            }
            self.refreshCentralScanLocked()
            self.publishRadarToWebLocked(toastKey: nil, toastVal: nil)
        }
    }

    func ignoreSquadWithin10m(auto: Bool = false) {
        btQueue.async {
            let now = Date().timeIntervalSince1970
            var added = 0
            for sig in self.rawSeen.values {
                if (now - sig.lastSeen) <= 12.0 && sig.meters <= 10.0 {
                    if self.ignoredIds.insert(sig.id).inserted { added += 1 }
                    if sig.name != "BT Device" {
                        self.ignoredNames.insert(sig.name.lowercased())
                    }
                }
            }
            if auto && added == 0 {
                self.publishRadarToWebLocked(toastKey: nil, toastVal: nil)
            } else {
                self.publishRadarToWebLocked(toastKey: "Squad calibrated: %s BT devices ignored", toastVal: "\(added)")
            }
        }
    }

    func clearIgnoredSquad() {
        btQueue.async {
            self.ignoredIds.removeAll()
            self.ignoredNames.removeAll()
            self.publishRadarToWebLocked(toastKey: "BT ignore list cleared", toastVal: nil)
        }
    }

    func syncToLora(dict: [String: Any]) {
        btQueue.async {
            guard self.loraState == .connected, let p = self.loraPeripheral else { return }
            let now = Date().timeIntervalSince1970
            let lat = (dict["lat"] as? NSNumber)?.doubleValue ?? 0.0
            let lng = (dict["lng"] as? NSNumber)?.doubleValue ?? 0.0
            let hdg = (dict["headingDeg"] as? NSNumber)?.doubleValue ?? 0.0
            let statusStr = (dict["status"] as? String) ?? "ALIVE"

            // 1. Meshtastic Protobuf GPS broadcast (respects EU868 15s duty cycle)
            if let meshTx = self.meshToRadioChar {
                if (lat != 0.0 || lng != 0.0) && (now - self.lastGpsSentAt >= 15.0) {
                    self.lastGpsSentAt = now
                    let pkt = MeshtasticCodec.encodePositionPacket(lat: lat, lng: lng, headingDeg: hdg, packetId: self.meshPacketSeq)
                    self.meshPacketSeq &+= 1
                    self.writeRaw(peripheral: p, char: meshTx, data: pkt)
                }
                return
            }

            // 2. AIRSOFT-W DIY ESP32-S3 LoRa CSV Protocol
            guard let rx = self.nusRxChar else { return }

            if (lat != 0.0 || lng != 0.0) && (now - self.lastGpsSentAt >= 1.8) {
                self.lastGpsSentAt = now
                let utcSec = Int(now) % 86400
                let line = String(format: "G,%.6f,%.6f,%.1f,%d", lat, lng, hdg, utcSec)
                self.writeRaw(peripheral: p, char: rx, data: Data(line.utf8))
            }

            let stChar: String = (statusStr == "HIT") ? "H" : (statusStr == "MEDIC" ? "M" : "A")
            self.writeRaw(peripheral: p, char: rx, data: Data("S,\(stChar)".utf8))

            if let mates = dict["teammates"] as? [[String: Any]], now - self.lastPeersSentAt >= 3.5 {
                self.lastPeersSentAt = now
                for (idx, m) in mates.prefix(6).enumerated() {
                    let csRaw = ((m["callsign"] as? String) ?? "OPR").uppercased().filter { $0.isLetter || $0.isNumber }
                    let cs = String(csRaw.prefix(3)).padding(toLength: 3, withPad: "X", startingAt: 0)
                    let mLat = (m["lat"] as? NSNumber)?.doubleValue ?? 0.0
                    let mLng = (m["lng"] as? NSNumber)?.doubleValue ?? 0.0
                    let mHdg = (m["headingDeg"] as? NSNumber)?.doubleValue ?? 0.0
                    let mst = (m["status"] as? String) ?? "ALIVE"
                    let mc = (mst == "HIT") ? "H" : (mst == "MEDIC" ? "M" : "A")
                    let line = String(format: "T,%d,%@,%.6f,%.6f,%.1f,%@", 11 + idx, cs, mLat, mLng, mHdg, mc)
                    self.writeRaw(peripheral: p, char: rx, data: Data(line.utf8))
                }
            }

            if let pings = dict["pings"] as? [[String: Any]], now - self.lastPingsSentAt >= 4.5 {
                self.lastPingsSentAt = now
                let nowMs = Int64(now * 1000.0)
                for pg in pings.prefix(6) {
                    let pid = (pg["id"] as? String) ?? "p"
                    let hash = UInt32(bitPattern: Int32(truncatingIfNeeded: pid.hashValue))
                    let authRaw = ((pg["authorCallsign"] as? String) ?? "OPR").uppercased().filter { $0.isLetter || $0.isNumber }
                    let auth = String(authRaw.prefix(3)).padding(toLength: 3, withPad: "X", startingAt: 0)
                    let pType = (pg["type"] as? String) ?? "ENEMY"
                    let tc: String
                    switch pType {
                    case "OBJECTIVE": tc = "O"
                    case "REGROUP": tc = "R"
                    case "MEDIC": tc = "M"
                    case "ALERT": tc = "A"
                    default: tc = "E"
                    }
                    let pLat = (pg["lat"] as? NSNumber)?.doubleValue ?? 0.0
                    let pLng = (pg["lng"] as? NSNumber)?.doubleValue ?? 0.0
                    let facing = (pg["facingDeg"] as? NSNumber)?.intValue ?? -1
                    let expMs = (pg["expiresAtMs"] as? NSNumber)?.int64Value ?? (nowMs + 120_000)
                    let ttlSec = min(max(Int((expMs - nowMs) / 1000), 1), 600)
                    let line = String(format: "E,%u,%@,%@,%.6f,%.6f,%d,%d", hash, auth, tc, pLat, pLng, facing, ttlSec)
                    self.writeRaw(peripheral: p, char: rx, data: Data(line.utf8))
                }
            }

            if now - self.lastTelemetrySentAt >= 3.0 {
                self.lastTelemetrySentAt = now
                let kills = (dict["kills"] as? NSNumber)?.intValue ?? 0
                let deaths = (dict["deaths"] as? NSNumber)?.intValue ?? 0
                let endsMs = (dict["matchEndsAtMs"] as? NSNumber)?.int64Value ?? 0
                let nowMs = Int64(now * 1000.0)
                let remSec = endsMs > nowMs ? Int((endsMs - nowMs) / 1000) : 0
                self.writeRaw(peripheral: p, char: rx, data: Data("K,\(kills),\(deaths),\(remSec),0,0".utf8))
            }

            let sosActive = (dict["sosActive"] as? Bool) ?? false
            let sosPayload: String
            if sosActive {
                let authRaw = ((dict["sosAuthor"] as? String) ?? "SOS").uppercased().filter { $0.isLetter || $0.isNumber }
                let auth = authRaw.isEmpty ? "SOS" : String(authRaw.prefix(6))
                let sLat = (dict["sosLat"] as? NSNumber)?.doubleValue ?? 0.0
                let sLng = (dict["sosLng"] as? NSNumber)?.doubleValue ?? 0.0
                sosPayload = String(format: "X,1,%@,%.6f,%.6f", auth, sLat, sLng)
            } else {
                sosPayload = "X,0"
            }
            if sosPayload != self.lastSosPayload {
                self.lastSosPayload = sosPayload
                self.writeRaw(peripheral: p, char: rx, data: Data(sosPayload.utf8))
            }
        }
    }

    private func writeRaw(peripheral: CBPeripheral, char: CBCharacteristic, data: Data) {
        let writeType: CBCharacteristicWriteType = char.properties.contains(.writeWithoutResponse) ? .withoutResponse : .withResponse
        peripheral.writeValue(data, for: char, type: writeType)
    }

    private func disconnectLoraLocked() {
        if let p = loraPeripheral {
            central?.cancelPeripheralConnection(p)
        }
        loraPeripheral = nil
        nusRxChar = nil
        meshToRadioChar = nil
        meshFromRadioChar = nil
        lastSosPayload = ""
        loraState = .disconnected
        loraDeviceName = ""
        pushLoraStateToWeb()
    }

    // MARK: - Radar Pruning & Distance

    private func startPruneTimerLocked() {
        stopPruneTimerLocked()
        let t = DispatchSource.makeTimerSource(queue: btQueue)
        t.schedule(deadline: .now() + 1.5, repeating: 1.5)
        t.setEventHandler { [weak self] in
            self?.publishRadarToWebLocked(toastKey: nil, toastVal: nil)
        }
        radarPruneTimer = t
        t.resume()
    }

    private func stopPruneTimerLocked() {
        radarPruneTimer?.cancel()
        radarPruneTimer = nil
    }

    private static func estimateMeters(rssi: Int) -> Double {
        let ratio = (-59.0 - Double(rssi)) / 22.0
        return min(max(pow(10.0, ratio), 0.5), 45.0)
    }

    private func publishRadarToWebLocked(toastKey: String?, toastVal: String?) {
        let now = Date().timeIntervalSince1970
        rawSeen = rawSeen.filter { (now - $0.value.lastSeen) <= 4.5 }
        let active = rawSeen.values
            .filter { sig in
                !ignoredIds.contains(sig.id) &&
                !(sig.name != "BT Device" && ignoredNames.contains(sig.name.lowercased()))
            }
            .sorted { $0.meters < $1.meters }

        let arr: [[String: Any]] = active.prefix(20).map {
            ["name": $0.name, "rssi": $0.rssi, "meters": ($0.meters * 10.0).rounded() / 10.0]
        }
        guard let jsonData = try? JSONSerialization.data(withJSONObject: arr),
              let jsonStr = String(data: jsonData, encoding: .utf8) else { return }

        let tk = toastKey.map { "'\($0)'" } ?? "null"
        let tv = toastVal.map { "'\($0)'" } ?? "undefined"
        let js = "window.__ltBtRadarUpdate && window.__ltBtRadarUpdate(\(radarScanning ? "true" : "false"), \(jsonStr), \(ignoredIds.count), \(tk), \(tv));"
        DispatchQueue.main.async { [weak self] in
            self?.webView?.evaluateJavaScript(js, completionHandler: nil)
        }
    }

    private func pushLoraStateToWeb() {
        let safeName = loraDeviceName.replacingOccurrences(of: "'", with: "")
        let js = "window.__ltLoraState && window.__ltLoraState('\(loraState.rawValue)', '\(safeName)');"
        DispatchQueue.main.async { [weak self] in
            self?.webView?.evaluateJavaScript(js, completionHandler: nil)
        }
    }

    // MARK: - CBCentralManagerDelegate

    func centralManagerDidUpdateState(_ central: CBCentralManager) {
        if central.state == .poweredOn {
            let act = pendingActionAfterPowerOn
            pendingActionAfterPowerOn = nil
            act?()
            refreshCentralScanLocked()
        } else {
            if radarScanning {
                radarScanning = false
                stopPruneTimerLocked()
                rawSeen.removeAll()
                publishRadarToWebLocked(toastKey: nil, toastVal: nil)
            }
            if loraState != .disconnected {
                disconnectLoraLocked()
            }
        }
    }

    func centralManager(
        _ central: CBCentralManager,
        didDiscover peripheral: CBPeripheral,
        advertisementData: [String: Any],
        rssi RSSI: NSNumber
    ) {
        let rssiVal = RSSI.intValue
        let advName = (advertisementData[CBAdvertisementDataLocalNameKey] as? String) ?? peripheral.name ?? ""
        let cleanName = advName.trimmingCharacters(in: .whitespacesAndNewlines)

        // 1. Feed BLE Proximity Radar
        if radarScanning && rssiVal < 0 && rssiVal > -105 {
            let id = peripheral.identifier.uuidString
            rawSeen[id] = SeenSignal(
                id: id,
                name: cleanName.isEmpty ? "BT Device" : cleanName,
                rssi: rssiVal,
                meters: Self.estimateMeters(rssi: rssiVal),
                lastSeen: Date().timeIntervalSince1970
            )
        }

        // 2. Check for AIRSOFT-W DIY LoRa or Meshtastic BLE Radio
        if loraState == .scanning {
            let uuids = (advertisementData[CBAdvertisementDataServiceUUIDsKey] as? [CBUUID]) ?? []
            let hasNus = uuids.contains(Self.nusServiceUUID)
            let hasMesh = uuids.contains(Self.meshServiceUUID)
            let lower = cleanName.lowercased()
            let matchName = lower.hasPrefix("airsoft-w") ||
                lower.contains("meshtastic") ||
                lower.contains("lora") ||
                lower.contains("t-beam") ||
                lower.contains("heltec")

            if hasNus || hasMesh || matchName {
                loraPeripheral = peripheral
                peripheral.delegate = self
                loraDeviceName = cleanName.isEmpty ? (hasMesh ? "MESHTASTIC-LORA" : "AIRSOFT-LORA") : cleanName
                loraState = .connecting
                pushLoraStateToWeb()
                refreshCentralScanLocked()
                central.connect(peripheral, options: nil)
            }
        }
    }

    func centralManager(_ central: CBCentralManager, didConnect peripheral: CBPeripheral) {
        peripheral.discoverServices([Self.nusServiceUUID, Self.meshServiceUUID])
    }

    func centralManager(_ central: CBCentralManager, didFailToConnect peripheral: CBPeripheral, error: Error?) {
        if peripheral.identifier == loraPeripheral?.identifier {
            disconnectLoraLocked()
            refreshCentralScanLocked()
        }
    }

    func centralManager(_ central: CBCentralManager, didDisconnectPeripheral peripheral: CBPeripheral, error: Error?) {
        if peripheral.identifier == loraPeripheral?.identifier {
            disconnectLoraLocked()
            refreshCentralScanLocked()
        }
    }

    // MARK: - CBPeripheralDelegate

    func peripheral(_ peripheral: CBPeripheral, didDiscoverServices error: Error?) {
        guard error == nil, let services = peripheral.services, !services.isEmpty else {
            disconnectLoraLocked()
            return
        }
        for svc in services {
            if svc.uuid == Self.nusServiceUUID {
                peripheral.discoverCharacteristics([Self.nusRxUUID, Self.nusTxUUID], for: svc)
            } else if svc.uuid == Self.meshServiceUUID {
                peripheral.discoverCharacteristics([Self.meshToRadioUUID, Self.meshFromRadioUUID, Self.meshFromNumUUID], for: svc)
            }
        }
    }

    func peripheral(_ peripheral: CBPeripheral, didDiscoverCharacteristicsFor service: CBService, error: Error?) {
        guard error == nil, let chars = service.characteristics else { return }
        for ch in chars {
            switch ch.uuid {
            case Self.nusRxUUID:
                nusRxChar = ch
            case Self.nusTxUUID:
                peripheral.setNotifyValue(true, for: ch)
            case Self.meshToRadioUUID:
                meshToRadioChar = ch
            case Self.meshFromRadioUUID:
                meshFromRadioChar = ch
            case Self.meshFromNumUUID:
                peripheral.setNotifyValue(true, for: ch)
            default:
                break
            }
        }

        if nusRxChar != nil || meshToRadioChar != nil {
            if loraState != .connected {
                loraState = .connected
                pushLoraStateToWeb()
            }
            if let meshTx = meshToRadioChar {
                writeRaw(peripheral: peripheral, char: meshTx, data: MeshtasticCodec.encodeWantConfig(nonce: 1))
                if let meshFrom = meshFromRadioChar {
                    peripheral.readValue(for: meshFrom)
                }
            }
        }
    }

    func peripheral(_ peripheral: CBPeripheral, didUpdateValueFor characteristic: CBCharacteristic, error: Error?) {
        guard error == nil else { return }
        if characteristic.uuid == Self.nusTxUUID {
            guard let data = characteristic.value,
                  let text = String(data: data, encoding: .utf8) else { return }
            for line in text.split(whereSeparator: \.isNewline) {
                parseIncomingNusLine(String(line).trimmingCharacters(in: .whitespacesAndNewlines))
            }
        } else if characteristic.uuid == Self.meshFromNumUUID {
            if let meshFrom = meshFromRadioChar {
                peripheral.readValue(for: meshFrom)
            }
        } else if characteristic.uuid == Self.meshFromRadioUUID {
            guard let data = characteristic.value, !data.isEmpty else { return }
            handleMeshtasticFrame(peripheral: peripheral, characteristic: characteristic, data: data)
        }
    }

    private func handleMeshtasticFrame(peripheral: CBPeripheral, characteristic: CBCharacteristic, data: Data) {
        if let upd = MeshtasticCodec.decodeFromRadio(data) {
            if let cs = upd.callsign { meshNodeNames[upd.nodeNum] = cs }
            if let bat = upd.batteryPct { meshNodeBats[upd.nodeNum] = bat }
            if let lat = upd.lat, let lng = upd.lng {
                let cs = meshNodeNames[upd.nodeNum] ?? String(format: "M%02X", upd.nodeNum & 0xFF)
                let bat = meshNodeBats[upd.nodeNum] ?? -1
                let payload: [String: Any] = [
                    "id": "lora_\(upd.nodeNum & 0xFFFF)",
                    "callsign": String(cs.prefix(6)),
                    "lat": lat,
                    "lng": lng,
                    "headingDeg": upd.headingDeg ?? 0.0,
                    "batteryPct": bat,
                    "status": "ALIVE"
                ]
                sendJSONToWeb(fn: "__ltLoraPlayer", obj: payload)
            }
        }
        // Drain next queued FromRadio packet until radio returns empty bytes
        peripheral.readValue(for: characteristic)
    }

    private func parseIncomingNusLine(_ line: String) {
        guard line.count >= 3 else { return }
        let parts = line.split(separator: ",", omittingEmptySubsequences: false).map(String.init)
        guard let head = parts.first else { return }

        switch head {
        case "P":
            guard parts.count >= 8,
                  let id = Int(parts[1]),
                  let lat = Double(parts[3]),
                  let lng = Double(parts[4]) else { return }
            let cs = parts[2].trimmingCharacters(in: .whitespaces).isEmpty ? "W\(id)" : parts[2].trimmingCharacters(in: .whitespaces)
            let hdg = Double(parts[5]) ?? 0.0
            let bat = Int(parts[6]) ?? 100
            let stRaw = parts[7].trimmingCharacters(in: .whitespaces).uppercased()
            let st = (stRaw == "H" || stRaw == "1") ? "HIT" : ((stRaw == "M" || stRaw == "2") ? "MEDIC" : "ALIVE")
            sendJSONToWeb(fn: "__ltLoraPlayer", obj: [
                "id": "lora_\(id)",
                "callsign": cs,
                "lat": lat,
                "lng": lng,
                "headingDeg": hdg,
                "batteryPct": bat,
                "status": st
            ])

        case "A":
            guard parts.count >= 2 else { return }
            let action = parts[1].trimmingCharacters(in: .whitespaces).uppercased().replacingOccurrences(of: "'", with: "")
            let arg = parts.count >= 3 ? "'\(parts[2].trimmingCharacters(in: .whitespaces).replacingOccurrences(of: "'", with: ""))'" : "null"
            let js = "window.__ltLoraAction && window.__ltLoraAction('\(action)', \(arg));"
            DispatchQueue.main.async { [weak self] in
                self?.webView?.evaluateJavaScript(js, completionHandler: nil)
            }

        case "E":
            guard parts.count >= 7,
                  let lat = Double(parts[4]),
                  let lng = Double(parts[5]) else { return }
            let author = parts[2].trimmingCharacters(in: .whitespaces).isEmpty ? "LORA" : parts[2].trimmingCharacters(in: .whitespaces)
            let typeChar = parts[3].trimmingCharacters(in: .whitespaces).uppercased()
            let typeStr: String
            switch typeChar {
            case "O": typeStr = "OBJECTIVE"
            case "R": typeStr = "REGROUP"
            case "M": typeStr = "MEDIC"
            case "A": typeStr = "ALERT"
            default: typeStr = "ENEMY"
            }
            var obj: [String: Any] = ["author": author, "type": typeStr, "lat": lat, "lng": lng]
            if let f = Int(parts[6]), f >= 0 { obj["facingDeg"] = f }
            sendJSONToWeb(fn: "__ltLoraPing", obj: obj)

        default:
            break
        }
    }

    private func sendJSONToWeb(fn: String, obj: [String: Any]) {
        guard let data = try? JSONSerialization.data(withJSONObject: obj),
              let json = String(data: data, encoding: .utf8) else { return }
        let js = "window.\(fn) && window.\(fn)(\(json));"
        DispatchQueue.main.async { [weak self] in
            self?.webView?.evaluateJavaScript(js, completionHandler: nil)
        }
    }
}
