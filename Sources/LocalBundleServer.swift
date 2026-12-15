import Darwin
import Foundation
import WebKit

/// Serves the bundled `Resources/hud/` tactical UI on `http://127.0.0.1:18420` (100% offline, secure context for mic/PTT)
/// and proxies `/tiles/{sat|topo}/{z}/{x}/{y}` through a permanent disk cache in `Application Support/TileCache/`.
final class LocalBundleServer {
    static let shared = LocalBundleServer()

    private(set) var port: UInt16 = 18420
    private var serverFd: Int32 = -1
    private var isRunning = false
    private let lock = NSLock()
    private let tileSession: URLSession
    private let cacheRootDir: URL
    private weak var webView: WKWebView?
    private var cachingInFlight = false

    var rootURL: URL {
        URL(string: "http://127.0.0.1:\(port)/index.html")!
    }

    private init() {
        let cfg = URLSessionConfiguration.default
        cfg.timeoutIntervalForRequest = 12
        cfg.timeoutIntervalForResource = 20
        cfg.httpAdditionalHeaders = ["User-Agent": "LoganTechAirsoft-iOS/1.9"]
        self.tileSession = URLSession(configuration: cfg)

        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        let dir = appSupport.appendingPathComponent("TileCache", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        self.cacheRootDir = dir
    }

    func attach(webView: WKWebView) {
        self.webView = webView
    }

    func ensureRunning() {
        lock.lock()
        defer { lock.unlock() }
        if isRunning && serverFd >= 0 { return }
        startLocked()
    }

    private func startLocked() {
        for candidate in UInt16(18420)...UInt16(18435) {
            let fd = Darwin.socket(AF_INET, SOCK_STREAM, 0)
            guard fd >= 0 else { continue }

            var yes: Int32 = 1
            setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &yes, socklen_t(MemoryLayout<Int32>.size))
            setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &yes, socklen_t(MemoryLayout<Int32>.size))

            var addr = sockaddr_in()
            addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
            addr.sin_family = sa_family_t(AF_INET)
            addr.sin_port = candidate.bigEndian
            addr.sin_addr = in_addr(s_addr: inet_addr("127.0.0.1"))

            let bindRes = withUnsafePointer(to: &addr) { ptr -> Int32 in
                ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sa in
                    Darwin.bind(fd, sa, socklen_t(MemoryLayout<sockaddr_in>.size))
                }
            }

            if bindRes == 0 && Darwin.listen(fd, 64) == 0 {
                self.serverFd = fd
                self.port = candidate
                self.isRunning = true
                DispatchQueue.global(qos: .userInitiated).async { [weak self] in
                    self?.acceptLoop(listenFd: fd)
                }
                return
            }
            Darwin.close(fd)
        }
    }

    private func acceptLoop(listenFd: Int32) {
        while true {
            var clientAddr = sockaddr_in()
            var len = socklen_t(MemoryLayout<sockaddr_in>.size)
            let clientFd = withUnsafeMutablePointer(to: &clientAddr) { ptr -> Int32 in
                ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sa in
                    Darwin.accept(listenFd, sa, &len)
                }
            }
            if clientFd < 0 {
                if errno == EINTR { continue }
                lock.lock()
                if self.serverFd == listenFd {
                    self.serverFd = -1
                    self.isRunning = false
                }
                lock.unlock()
                Darwin.close(listenFd)
                return
            }
            var yes: Int32 = 1
            setsockopt(clientFd, SOL_SOCKET, SO_NOSIGPIPE, &yes, socklen_t(MemoryLayout<Int32>.size))
            DispatchQueue.global(qos: .userInitiated).async { [weak self] in
                self?.handleClient(fd: clientFd)
            }
        }
    }

    private func handleClient(fd: Int32) {
        var buf = [UInt8](repeating: 0, count: 4096)
        let n = Darwin.read(fd, &buf, buf.count - 1)
        guard n > 0 else {
            Darwin.close(fd)
            return
        }
        let reqText = String(decoding: buf.prefix(n), as: UTF8.self)
        guard let firstLine = reqText.split(separator: "\r\n", maxSplits: 1).first else {
            Darwin.close(fd)
            return
        }
        let parts = firstLine.split(separator: " ")
        guard parts.count >= 2 else {
            Darwin.close(fd)
            return
        }
        let rawTarget = String(parts[1])
        let cleanPath = rawTarget.split(separator: "?", maxSplits: 1).first.map(String.init) ?? "/"

        if cleanPath.hasPrefix("/tiles/") {
            serveTile(path: cleanPath, fd: fd)
            return
        }

        let relPath = (cleanPath == "/" || cleanPath.isEmpty) ? "index.html" : String(cleanPath.dropFirst())
        if relPath.contains("..") {
            sendResponse(fd: fd, status: "403 Forbidden", contentType: "text/plain", body: Data())
            Darwin.close(fd)
            return
        }

        if let hudRoot = Bundle.main.resourceURL?.appendingPathComponent("hud", isDirectory: true) {
            let fileURL = hudRoot.appendingPathComponent(relPath)
            if let data = try? Data(contentsOf: fileURL) {
                sendResponse(fd: fd, status: "200 OK", contentType: mimeType(for: relPath), body: data)
                Darwin.close(fd)
                return
            }
        }

        sendResponse(fd: fd, status: "404 Not Found", contentType: "text/plain", body: Data("Not Found".utf8))
        Darwin.close(fd)
    }

    private func serveTile(path: String, fd: Int32) {
        // /tiles/{sat|topo}/{z}/{x}/{y}
        let segs = path.split(separator: "/").map(String.init)
        guard segs.count == 5,
              let z = Int(segs[2]),
              let x = Int(segs[3]),
              let y = Int(segs[4].replacingOccurrences(of: ".png", with: "").replacingOccurrences(of: ".jpg", with: "")) else {
            sendResponse(fd: fd, status: "400 Bad Request", contentType: "text/plain", body: Data())
            Darwin.close(fd)
            return
        }
        let layer = segs[1]
        let contentType = (layer == "sat") ? "image/jpeg" : "image/png"
        let cachedFile = tileCacheFileURL(layer: layer, z: z, x: x, y: y)

        if let cachedData = try? Data(contentsOf: cachedFile), !cachedData.isEmpty {
            sendResponse(fd: fd, status: "200 OK", contentType: contentType, body: cachedData)
            Darwin.close(fd)
            return
        }

        guard let remoteURL = remoteTileURL(layer: layer, z: z, x: x, y: y) else {
            sendResponse(fd: fd, status: "404 Not Found", contentType: "text/plain", body: Data())
            Darwin.close(fd)
            return
        }

        tileSession.dataTask(with: remoteURL) { [weak self] data, response, _ in
            defer { Darwin.close(fd) }
            guard let self,
                  let http = response as? HTTPURLResponse,
                  http.statusCode == 200,
                  let data, !data.isEmpty else {
                self?.sendResponse(fd: fd, status: "502 Bad Gateway", contentType: "text/plain", body: Data())
                return
            }
            try? FileManager.default.createDirectory(at: cachedFile.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? data.write(to: cachedFile, options: .atomic)
            self.sendResponse(fd: fd, status: "200 OK", contentType: contentType, body: data)
        }.resume()
    }

    private func tileCacheFileURL(layer: String, z: Int, x: Int, y: Int) -> URL {
        cacheRootDir
            .appendingPathComponent(layer, isDirectory: true)
            .appendingPathComponent("\(z)_\(x)_\(y).tile")
    }

    private func remoteTileURL(layer: String, z: Int, x: Int, y: Int) -> URL? {
        switch layer {
        case "sat":
            // Note: ArcGIS World_Imagery uses /tile/{z}/{y}/{x} order!
            return URL(string: "https://server.arcgisonline.com/ArcGIS/rest/services/World_Imagery/MapServer/tile/\(z)/\(y)/\(x)")
        case "topo":
            let sub = ["a", "b", "c"][abs(x + y) % 3]
            return URL(string: "https://\(sub).tile.opentopomap.org/\(z)/\(x)/\(y).png")
        default:
            return nil
        }
    }

    /// Pre-downloads Satellite (z15..18) + Terrain/Topo (z15..17) tiles around the field center to iPhone flash storage.
    func cacheOfflineRegion(centerLat: Double, centerLng: Double) {
        guard !cachingInFlight else { return }
        cachingInFlight = true

        DispatchQueue.global(qos: .utility).async { [weak self] in
            guard let self else { return }
            defer { self.cachingInFlight = false }

            var jobs: [(String, Int, Int, Int)] = []
            for z in 15...18 {
                let (cx, cy) = Self.latLngToTile(lat: centerLat, lng: centerLng, zoom: z)
                let radius = (z <= 16) ? 2 : 3
                let maxCoord = (1 << z) - 1
                for dx in -radius...radius {
                    for dy in -radius...radius {
                        let tx = min(max(0, cx + dx), maxCoord)
                        let ty = min(max(0, cy + dy), maxCoord)
                        jobs.append(("sat", z, tx, ty))
                        if z <= 17 && abs(dx) <= 2 && abs(dy) <= 2 {
                            jobs.append(("topo", z, tx, ty))
                        }
                    }
                }
            }

            let total = jobs.count
            var completed = 0
            let sem = DispatchSemaphore(value: 6)
            let group = DispatchGroup()
            let countLock = NSLock()

            for (layer, z, x, y) in jobs {
                let dest = self.tileCacheFileURL(layer: layer, z: z, x: x, y: y)
                if FileManager.default.fileExists(atPath: dest.path) {
                    countLock.lock()
                    completed += 1
                    let cur = completed
                    countLock.unlock()
                    if cur % 25 == 0 { self.notifyCacheProgress(done: cur, total: total, finished: false) }
                    continue
                }
                guard let url = self.remoteTileURL(layer: layer, z: z, x: x, y: y) else { continue }

                sem.wait()
                group.enter()
                self.tileSession.dataTask(with: url) { data, resp, _ in
                    defer {
                        sem.signal()
                        group.leave()
                    }
                    if let http = resp as? HTTPURLResponse, http.statusCode == 200, let data, !data.isEmpty {
                        try? FileManager.default.createDirectory(at: dest.deletingLastPathComponent(), withIntermediateDirectories: true)
                        try? data.write(to: dest, options: .atomic)
                    }
                    countLock.lock()
                    completed += 1
                    let cur = completed
                    countLock.unlock()
                    if cur % 20 == 0 {
                        self.notifyCacheProgress(done: cur, total: total, finished: false)
                    }
                }.resume()
            }

            group.wait()
            self.notifyCacheProgress(done: completed, total: total, finished: true)
        }
    }

    private func notifyCacheProgress(done: Int, total: Int, finished: Bool) {
        let js = "window.__ltCacheProgress && window.__ltCacheProgress(\(done), \(total), \(finished ? "true" : "false"));"
        DispatchQueue.main.async { [weak self] in
            self?.webView?.evaluateJavaScript(js, completionHandler: nil)
        }
    }

    private static func latLngToTile(lat: Double, lng: Double, zoom: Int) -> (Int, Int) {
        let clampedLat = min(max(lat, -85.0511), 85.0511)
        let n = pow(2.0, Double(zoom))
        let x = Int(floor((lng + 180.0) / 360.0 * n))
        let latRad = clampedLat * .pi / 180.0
        let y = Int(floor((1.0 - log(tan(latRad) + 1.0 / cos(latRad)) / .pi) / 2.0 * n))
        return (x, y)
    }

    private func sendResponse(fd: Int32, status: String, contentType: String, body: Data) {
        let header = "HTTP/1.1 \(status)\r\nContent-Type: \(contentType)\r\nContent-Length: \(body.count)\r\nCache-Control: no-cache\r\nAccess-Control-Allow-Origin: *\r\nConnection: close\r\n\r\n"
        var packet = Data(header.utf8)
        packet.append(body)
        packet.withUnsafeBytes { rawBuf in
            guard let base = rawBuf.baseAddress else { return }
            var sent = 0
            while sent < packet.count {
                let w = Darwin.write(fd, base.advanced(by: sent), packet.count - sent)
                if w <= 0 { break }
                sent += w
            }
        }
    }

    private func mimeType(for path: String) -> String {
        let lower = path.lowercased()
        if lower.hasSuffix(".html") { return "text/html; charset=utf-8" }
        if lower.hasSuffix(".js") { return "application/javascript; charset=utf-8" }
        if lower.hasSuffix(".css") { return "text/css; charset=utf-8" }
        if lower.hasSuffix(".png") { return "image/png" }
        if lower.hasSuffix(".jpg") || lower.hasSuffix(".jpeg") { return "image/jpeg" }
        if lower.hasSuffix(".json") { return "application/json; charset=utf-8" }
        return "application/octet-stream"
    }
}
