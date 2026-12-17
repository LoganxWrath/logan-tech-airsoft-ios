import SwiftUI
import UIKit
import WebKit

struct TacticalWebContainerView: View {
    @StateObject private var controller = TacticalWebController()

    var body: some View {
        TacticalWebViewRepresentable(controller: controller)
            .ignoresSafeArea()
    }
}

final class TacticalWebController: NSObject, ObservableObject {
    weak var webView: WKWebView?
    var didFinishFirstLoad = false
    var usedFileFallback = false

    func loadInitial(in webView: WKWebView) {
        self.webView = webView
        self.didFinishFirstLoad = false
        self.usedFileFallback = false

        LocalBundleServer.shared.ensureRunning()
        LocalBundleServer.shared.attach(webView: webView)
        LocationAndSensorBridge.shared.attach(webView: webView)
        CoreBluetoothBridge.shared.attach(webView: webView)
        MultipeerVoiceBridge.shared.attach(webView: webView)

        let request = URLRequest(url: LocalBundleServer.shared.rootURL, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 6)
        webView.load(request)

        // Safety watchdog: if loopback HTTP is blocked by any VPN/filter, load directly from bundle disk
        DispatchQueue.main.asyncAfter(deadline: .now() + 3.0) { [weak self] in
            guard let self, !self.didFinishFirstLoad else { return }
            self.loadDirectFromBundleFile()
        }
    }

    func loadDirectFromBundleFile() {
        guard !usedFileFallback,
              let webView,
              let hudDir = Bundle.main.resourceURL?.appendingPathComponent("hud", isDirectory: true) else { return }
        let indexFile = hudDir.appendingPathComponent("index.html")
        guard FileManager.default.fileExists(atPath: indexFile.path) else { return }
        usedFileFallback = true
        webView.loadFileURL(indexFile, allowingReadAccessTo: hudDir)
    }
}

struct TacticalWebViewRepresentable: UIViewRepresentable {
    let controller: TacticalWebController

    func makeCoordinator() -> Coordinator {
        Coordinator(controller: controller)
    }

    func makeUIView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .default()
        config.allowsInlineMediaPlayback = true
        config.mediaTypesRequiringUserActionForPlayback = []

        let userContent = WKUserContentController()
        let bridgeScript = WKUserScript(
            source: InjectedBridgeJS.buildScript(
                isCIMode: RuntimeConfig.isCIMode,
                isCIAdvanced: RuntimeConfig.isCIAdvancedMode,
                ciLanguage: RuntimeConfig.ciLanguage
            ),
            injectionTime: .atDocumentStart,
            forMainFrameOnly: true
        )
        userContent.addUserScript(bridgeScript)
        userContent.add(context.coordinator, name: "loganBridge")
        config.userContentController = userContent

        let webView = WKWebView(frame: .zero, configuration: config)
        let bg = UIColor(red: 10.0 / 255.0, green: 13.0 / 255.0, blue: 9.0 / 255.0, alpha: 1.0)
        webView.isOpaque = false
        webView.backgroundColor = bg
        webView.scrollView.backgroundColor = bg
        webView.scrollView.contentInsetAdjustmentBehavior = .never
        webView.scrollView.bounces = false
        webView.scrollView.isScrollEnabled = true
        webView.allowsBackForwardNavigationGestures = false
        webView.navigationDelegate = context.coordinator
        webView.uiDelegate = context.coordinator

        if #available(iOS 16.4, *) {
            #if DEBUG
            webView.isInspectable = true
            #endif
        }

        controller.loadInitial(in: webView)
        return webView
    }

    func updateUIView(_ uiView: WKWebView, context: Context) {}

    final class Coordinator: NSObject, WKNavigationDelegate, WKUIDelegate, WKScriptMessageHandler {
        private var brightnessBeforeDim: CGFloat?
        private let controller: TacticalWebController

        init(controller: TacticalWebController) {
            self.controller = controller
        }

        func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
            guard message.name == "loganBridge",
                  let body = message.body as? [String: Any],
                  let type = body["type"] as? String else { return }

            switch type {
            case "geoStart":
                let saver = (body["saver"] as? Bool) ?? false
                LocationAndSensorBridge.shared.setPowerSaver(saver)
                LocationAndSensorBridge.shared.pushCurrentLocationToWeb()

            case "geoOnce":
                LocationAndSensorBridge.shared.pushCurrentLocationToWeb()

            case "vibrate":
                if let pattern = body["pattern"] as? [Int] {
                    HapticsBridge.shared.vibrate(patternMs: pattern)
                } else if let single = body["pattern"] as? Int {
                    HapticsBridge.shared.vibrate(patternMs: [single])
                }

            case "persistStorage":
                if let key = body["key"] as? String {
                    let val = body["value"] as? String
                    InjectedBridgeJS.persistKey(key, value: val)
                }

            case "syncSession":
                BackgroundFirebaseSync.shared.updateSession(from: body)
                if let saverStr = body["lt_saver"] as? String {
                    LocationAndSensorBridge.shared.setPowerSaver(saverStr == "1")
                }
                MultipeerVoiceBridge.shared.updateSessionContext(
                    room: (body["lt_room"] as? String) ?? "ALFA-42",
                    code: (body["lt_code"] as? String) ?? "",
                    team: (body["lt_team"] as? String) ?? "ALPHA",
                    playerId: (body["lt_pid"] as? String) ?? ""
                )

            case "dim":
            let on = (body["on"] as? Bool) ?? false
            DispatchQueue.main.async {
                if on {
                    if self.brightnessBeforeDim == nil { self.brightnessBeforeDim = UIScreen.main.brightness }
                    UIScreen.main.brightness = 0.01
                } else if let previous = self.brightnessBeforeDim {
                    UIScreen.main.brightness = previous
                    self.brightnessBeforeDim = nil
                }
            }

        case "batteryQuery":
                LocationAndSensorBridge.shared.pushBatteryToWeb()

            case "loraToggle":
                CoreBluetoothBridge.shared.toggleLora()

            case "loraSync":
                CoreBluetoothBridge.shared.syncToLora(dict: body)

            case "btRadarToggle":
                CoreBluetoothBridge.shared.toggleBtRadar()

            case "btRadarIgnoreSquad":
                CoreBluetoothBridge.shared.ignoreSquadWithin10m(auto: (body["auto"] as? Bool) == true)

            case "btRadarClearIgnored":
                CoreBluetoothBridge.shared.clearIgnoredSquad()

            case "cacheMap":
                let lat = (body["lat"] as? NSNumber)?.doubleValue ?? 0.0
                let lng = (body["lng"] as? NSNumber)?.doubleValue ?? 0.0
                LocalBundleServer.shared.cacheOfflineRegion(centerLat: lat, centerLng: lng)

            case "meshSendVoice":
                MultipeerVoiceBridge.shared.broadcastVoice(from: body)

            default:
                break
            }
        }

        func webView(
            _ webView: WKWebView,
            requestMediaCapturePermissionFor origin: WKSecurityOrigin,
            initiatedByFrame frame: WKFrameInfo,
            type: WKMediaCaptureType,
            decisionHandler: @escaping (WKPermissionDecision) -> Void
        ) {
            decisionHandler(.grant)
        }

        func webView(
            _ webView: WKWebView,
            requestDeviceOrientationAndMotionPermissionFor origin: WKSecurityOrigin,
            initiatedByFrame frame: WKFrameInfo,
            decisionHandler: @escaping (WKPermissionDecision) -> Void
        ) {
            decisionHandler(.grant)
        }

        func webView(
            _ webView: WKWebView,
            runJavaScriptAlertPanelWithMessage message: String,
            initiatedByFrame frame: WKFrameInfo,
            completionHandler: @escaping () -> Void
        ) {
            guard let rootVC = UIApplication.shared.connectedScenes
                .compactMap({ $0 as? UIWindowScene })
                .flatMap({ $0.windows })
                .first(where: { $0.isKeyWindow })?.rootViewController else {
                completionHandler()
                return
            }
            let alert = UIAlertController(title: "Logan Airsoft", message: message, preferredStyle: .alert)
            alert.addAction(UIAlertAction(title: "OK", style: .default) { _ in completionHandler() })
            rootVC.present(alert, animated: true)
        }

        func webView(
            _ webView: WKWebView,
            runJavaScriptConfirmPanelWithMessage message: String,
            initiatedByFrame frame: WKFrameInfo,
            completionHandler: @escaping (Bool) -> Void
        ) {
            guard let rootVC = UIApplication.shared.connectedScenes
                .compactMap({ $0 as? UIWindowScene })
                .flatMap({ $0.windows })
                .first(where: { $0.isKeyWindow })?.rootViewController else {
                completionHandler(false)
                return
            }
            let alert = UIAlertController(title: "Logan Airsoft", message: message, preferredStyle: .alert)
            alert.addAction(UIAlertAction(title: "Cancel", style: .cancel) { _ in completionHandler(false) })
            alert.addAction(UIAlertAction(title: "OK", style: .default) { _ in completionHandler(true) })
            rootVC.present(alert, animated: true)
        }

        func webView(
            _ webView: WKWebView,
            decidePolicyFor navigationAction: WKNavigationAction,
            decisionHandler: @escaping (WKNavigationActionPolicy) -> Void
        ) {
            guard let url = navigationAction.request.url else {
                decisionHandler(.allow)
                return
            }

            let scheme = (url.scheme ?? "").lowercased()
            if scheme == "tel" || scheme == "mailto" || scheme == "sms" || scheme == "itms-beta" {
                UIApplication.shared.open(url)
                decisionHandler(.cancel)
                return
            }

            if (scheme == "http" || scheme == "https"),
               navigationAction.navigationType == .linkActivated,
               url.host != "127.0.0.1" && url.host != "localhost" {
                UIApplication.shared.open(url)
                decisionHandler(.cancel)
                return
            }

            decisionHandler(.allow)
        }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            controller.didFinishFirstLoad = true
            LocationAndSensorBridge.shared.pushCurrentLocationToWeb()
            LocationAndSensorBridge.shared.pushBatteryToWeb()
        }

        func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
            let nsErr = error as NSError
            if nsErr.code == NSURLErrorCancelled { return }
            controller.loadDirectFromBundleFile()
        }

        func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
            let nsErr = error as NSError
            if nsErr.code == NSURLErrorCancelled { return }
            if !controller.didFinishFirstLoad {
                controller.loadDirectFromBundleFile()
            }
        }
    }
}
