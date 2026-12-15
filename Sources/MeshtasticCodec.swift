import Foundation

struct MeshtasticUpdate {
    let nodeNum: UInt32
    var callsign: String?
    var lat: Double?
    var lng: Double?
    var headingDeg: Double?
    var batteryPct: Int?
}

/// Zero-dependency Meshtastic Protobuf wire encoder/decoder (port of `shared/MeshtasticCodec.kt`).
enum MeshtasticCodec {
    private static let portPositionApp: UInt64 = 3
    private static let portNodeInfoApp: UInt64 = 4
    private static let portTelemetryApp: UInt64 = 67

    static func encodeWantConfig(nonce: UInt32 = 1) -> Data {
        var out = Data()
        writeVarint(&out, UInt64((3 << 3) | 0))
        writeVarint(&out, UInt64(nonce))
        return out
    }

    static func encodePositionPacket(lat: Double, lng: Double, headingDeg: Double, packetId: UInt32) -> Data {
        var pos = Data()
        writeVarint(&pos, UInt64((1 << 3) | 5))
        writeFixed32(&pos, UInt32(bitPattern: Int32((lat * 1e7).rounded())))
        writeVarint(&pos, UInt64((2 << 3) | 5))
        writeFixed32(&pos, UInt32(bitPattern: Int32((lng * 1e7).rounded())))
        let normHdg = ((headingDeg.truncatingRemainder(dividingBy: 360.0)) + 360.0).truncatingRemainder(dividingBy: 360.0)
        let track = UInt64((normHdg * 1e5).rounded())
        writeVarint(&pos, UInt64((16 << 3) | 0))
        writeVarint(&pos, track)

        var dataMsg = Data()
        writeVarint(&dataMsg, UInt64((1 << 3) | 0))
        writeVarint(&dataMsg, portPositionApp)
        writeBytesField(&dataMsg, fieldNum: 2, payload: pos)

        var packet = Data()
        writeVarint(&packet, UInt64((2 << 3) | 5))
        writeFixed32(&packet, 0xFFFF_FFFF)
        writeBytesField(&packet, fieldNum: 4, payload: dataMsg)
        writeVarint(&packet, UInt64((6 << 3) | 5))
        writeFixed32(&packet, packetId)
        writeVarint(&packet, UInt64((9 << 3) | 0))
        writeVarint(&packet, 3)

        var toRadio = Data()
        writeBytesField(&toRadio, fieldNum: 1, payload: packet)
        return toRadio
    }

    static func decodeFromRadio(_ bytes: Data) -> MeshtasticUpdate? {
        guard !bytes.isEmpty else { return nil }
        var r = ProtoReader(bytes)
        while r.hasNext {
            let tag = r.readVarint()
            let field = Int(tag >> 3)
            let wire = Int(tag & 7)
            if field == 2 && wire == 2 {
                return decodeMeshPacket(r.readBytes())
            } else if field == 4 && wire == 2 {
                return decodeNodeInfo(r.readBytes())
            } else {
                r.skip(wire)
            }
        }
        return nil
    }

    private static func decodeNodeInfo(_ bytes: Data) -> MeshtasticUpdate? {
        var r = ProtoReader(bytes)
        var nodeNum: UInt32 = 0
        var callsign: String?
        var lat: Double?
        var lng: Double?
        var hdg: Double?
        var bat: Int?

        while r.hasNext {
            let tag = r.readVarint()
            let field = Int(tag >> 3)
            let wire = Int(tag & 7)
            switch (field, wire) {
            case (1, 0):
                nodeNum = UInt32(truncatingIfNeeded: r.readVarint())
            case (2, 2):
                callsign = decodeUserCallsign(r.readBytes())
            case (3, 2):
                let p = decodePosition(r.readBytes())
                lat = p.0; lng = p.1; hdg = p.2
            case (7, 2):
                bat = decodeDeviceMetricsBattery(r.readBytes())
            default:
                r.skip(wire)
            }
        }
        guard nodeNum != 0 else { return nil }
        return MeshtasticUpdate(nodeNum: nodeNum, callsign: callsign, lat: lat, lng: lng, headingDeg: hdg, batteryPct: bat)
    }

    private static func decodeMeshPacket(_ bytes: Data) -> MeshtasticUpdate? {
        var r = ProtoReader(bytes)
        var fromNode: UInt32 = 0
        var dataBytes: Data?
        while r.hasNext {
            let tag = r.readVarint()
            let field = Int(tag >> 3)
            let wire = Int(tag & 7)
            switch (field, wire) {
            case (1, 5): fromNode = r.readFixed32()
            case (4, 2): dataBytes = r.readBytes()
            default: r.skip(wire)
            }
        }
        guard fromNode != 0, let data = dataBytes else { return nil }
        var dr = ProtoReader(data)
        var portNum: UInt64 = 0
        var payload: Data?
        while dr.hasNext {
            let tag = dr.readVarint()
            let field = Int(tag >> 3)
            let wire = Int(tag & 7)
            switch (field, wire) {
            case (1, 0): portNum = dr.readVarint()
            case (2, 2): payload = dr.readBytes()
            default: dr.skip(wire)
            }
        }
        guard let pl = payload else { return nil }
        switch portNum {
        case portPositionApp:
            let (lat, lng, hdg) = decodePosition(pl)
            guard let lat, let lng else { return nil }
            return MeshtasticUpdate(nodeNum: fromNode, callsign: nil, lat: lat, lng: lng, headingDeg: hdg, batteryPct: nil)
        case portNodeInfoApp:
            guard let cs = decodeUserCallsign(pl) else { return nil }
            return MeshtasticUpdate(nodeNum: fromNode, callsign: cs, lat: nil, lng: nil, headingDeg: nil, batteryPct: nil)
        case portTelemetryApp:
            guard let bat = decodeTelemetryBattery(pl) else { return nil }
            return MeshtasticUpdate(nodeNum: fromNode, callsign: nil, lat: nil, lng: nil, headingDeg: nil, batteryPct: bat)
        default:
            return nil
        }
    }

    private static func decodeUserCallsign(_ bytes: Data) -> String? {
        var r = ProtoReader(bytes)
        var longName: String?
        var shortName: String?
        while r.hasNext {
            let tag = r.readVarint()
            let field = Int(tag >> 3)
            let wire = Int(tag & 7)
            switch (field, wire) {
            case (2, 2): longName = String(data: r.readBytes(), encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines)
            case (3, 2): shortName = String(data: r.readBytes(), encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines)
            default: r.skip(wire)
            }
        }
        if let s = shortName, !s.isEmpty { return s }
        if let l = longName, !l.isEmpty { return l }
        return nil
    }

    private static func decodePosition(_ bytes: Data) -> (Double?, Double?, Double?) {
        var r = ProtoReader(bytes)
        var latI: Int32?
        var lngI: Int32?
        var trackDeg: Double?
        while r.hasNext {
            let tag = r.readVarint()
            let field = Int(tag >> 3)
            let wire = Int(tag & 7)
            switch (field, wire) {
            case (1, 5): latI = Int32(bitPattern: r.readFixed32())
            case (2, 5): lngI = Int32(bitPattern: r.readFixed32())
            case (16, 0): trackDeg = Double(r.readVarint()) / 1e5
            default: r.skip(wire)
            }
        }
        let lat = latI.map { Double($0) / 1e7 }.flatMap { $0 != 0.0 ? $0 : nil }
        let lng = lngI.map { Double($0) / 1e7 }.flatMap { $0 != 0.0 ? $0 : nil }
        return (lat, lng, trackDeg)
    }

    private static func decodeTelemetryBattery(_ bytes: Data) -> Int? {
        var r = ProtoReader(bytes)
        while r.hasNext {
            let tag = r.readVarint()
            let field = Int(tag >> 3)
            let wire = Int(tag & 7)
            if field == 2 && wire == 2 {
                return decodeDeviceMetricsBattery(r.readBytes())
            } else {
                r.skip(wire)
            }
        }
        return nil
    }

    private static func decodeDeviceMetricsBattery(_ bytes: Data) -> Int? {
        var r = ProtoReader(bytes)
        while r.hasNext {
            let tag = r.readVarint()
            let field = Int(tag >> 3)
            let wire = Int(tag & 7)
            if field == 1 && wire == 0 {
                return min(max(Int(r.readVarint()), 0), 100)
            } else {
                r.skip(wire)
            }
        }
        return nil
    }

    private static func writeVarint(_ out: inout Data, _ value: UInt64) {
        var v = value
        while true {
            if (v & ~UInt64(0x7F)) == 0 {
                out.append(UInt8(v & 0x7F))
                return
            }
            out.append(UInt8((v & 0x7F) | 0x80))
            v >>= 7
        }
    }

    private static func writeFixed32(_ out: inout Data, _ v: UInt32) {
        out.append(UInt8(v & 0xFF))
        out.append(UInt8((v >> 8) & 0xFF))
        out.append(UInt8((v >> 16) & 0xFF))
        out.append(UInt8((v >> 24) & 0xFF))
    }

    private static func writeBytesField(_ out: inout Data, fieldNum: Int, payload: Data) {
        writeVarint(&out, UInt64((fieldNum << 3) | 2))
        writeVarint(&out, UInt64(payload.count))
        out.append(payload)
    }

    private struct ProtoReader {
        private let bytes: [UInt8]
        private var pos = 0

        init(_ data: Data) {
            self.bytes = [UInt8](data)
        }

        var hasNext: Bool { pos < bytes.count }

        mutating func readVarint() -> UInt64 {
            var shift: UInt64 = 0
            var res: UInt64 = 0
            while pos < bytes.count && shift < 64 {
                let b = UInt64(bytes[pos])
                pos += 1
                res |= (b & 0x7F) << shift
                if (b & 0x80) == 0 { return res }
                shift += 7
            }
            return res
        }

        mutating func readFixed32() -> UInt32 {
            guard pos + 4 <= bytes.count else { pos = bytes.count; return 0 }
            let b0 = UInt32(bytes[pos])
            let b1 = UInt32(bytes[pos + 1]) << 8
            let b2 = UInt32(bytes[pos + 2]) << 16
            let b3 = UInt32(bytes[pos + 3]) << 24
            pos += 4
            return b0 | b1 | b2 | b3
        }

        mutating func readBytes() -> Data {
            let rawLen = Int(truncatingIfNeeded: readVarint())
            let len = min(max(0, rawLen), bytes.count - pos)
            let slice = Data(bytes[pos..<(pos + len)])
            pos += len
            return slice
        }

        mutating func skip(_ wire: Int) {
            switch wire {
            case 0: _ = readVarint()
            case 1: pos = min(pos + 8, bytes.count)
            case 2: _ = readBytes()
            case 5: pos = min(pos + 4, bytes.count)
            default: pos = bytes.count
            }
        }
    }
}
