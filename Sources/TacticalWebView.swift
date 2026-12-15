import Network
import SwiftUI
import UIKit
import WebKit

struct TacticalWebContainerView: View {
    @StateObject private var controller = TacticalWebController()

    var body: some View {
        ZStack {
            TacticalWebViewRepresentable(controller: controller)
                .ignoresSafeArea()

            if let errorMessage = controller.offlineBootError {
                VStack(spacing: 16) {
                    Text("LOGAN TECH AIRSOFT")
                        .font(.system(size: 20, weight: .bold, design: .monospaced))
                        .tracking(3)
                        .foregroundColor(Color(red: 0.78, green: 0.52, blue: 0.29))

                    Text(errorMessage)
                        .font(.system(size: 14, weight: .medium, design: .monospaced))
                        .foregroundColor(Color(red: 0.89, green: 0.84, blue: 0.71))
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 28)

                    Button(action: { controller.reload() }) {
                        Text("↻ RETRY CONNECTION")
                            .font(.system(size: 14, weight: .bold, design: .monospaced))
                            .padding(.horizontal, 20)
                            .padding(.vertical, 12)
                            .background(Color(red: 0.16, green: 0.20, blue: 0.13))
                            .foregroundColor(Color(red: 0.52, green: 0.80, blue: 0.09))
                            .overlay(
                                RoundedRectangle(cornerRadius: 8)
                                    .stroke(Color(red: 0.29, green: 0.36, blue: 0.23), lineWidth: 1)
                            )
                            .cornerRadius(8)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Color(red: 10.0 / 255.0, green: 13.0 / 255.0, blue: 9.0 / 255.0))
            }
        }
    }
}

final class TacticalWebController: NSObject, ObservableObject {
    @Published var offlineBootError: String?
    weak var webView: WKWebView?
    private let pathMonitor = NWPathMonitor()
    private var hasNetworkPath = true

    override init() {
        super.init()
        pathMonitor.pathUpdateHandler = { [weak self] path in
            self?.hasNetworkPath = (path.status == .satisfied)
        }
        pathMonitor.start(queue: DispatchQueue.global(qos: .utility))
    }

    deinit {
        pathMonitor.cancel()
    }

    func loadInitial(in webView: WKWebView) {
        self.webView = webView
        LocationAndSensorBridge.shared.attach(webView: webView)

        let policy: URLRequest.CachePolicy = hasNetworkPath
            ? .useProtocolCachePolicy
            : .returnCacheDataElseLoad
        let request = URLRequest(url: RuntimeConfig.webAppURL, cachePolicy: policy, timeoutInterval: 20)
        webView.load(request)
    }

    func reload() {
        offlineBootError = nil
        guard let webView else { return }
        loadInitial(in: webView)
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
        private let controller: TacticalWebController

        init(controller: TacticalWebController) {
            self.controller = controller
        }

        // MARK: - WKScriptMessageHandler (JS -> Swift native bridges)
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

            case "syncSession":
                BackgroundFirebaseSync.shared.updateSession(from: body)
                if let saverStr = body["lt_saver"] as? String {
                    LocationAndSensorBridge.shared.setPowerSaver(saverStr == "1")
                }

            case "batteryQuery":
                LocationAndSensorBridge.shared.pushBatteryToWeb()

            default:
                break
            }
        }

        // MARK: - WKUIDelegate (Silent auto-grant for Microphone + Compass/Motion inside native app)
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

        // MARK: - WKNavigationDelegate (tel:112, external links, offline fallback)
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
            if scheme == "tel" || scheme == "mailto" || scheme == "sms" {
                UIApplication.shared.open(url)
                decisionHandler(.cancel)
                return
            }

            if (scheme == "http" || scheme == "https"),
               navigationAction.navigationType == .linkActivated,
               url.host != RuntimeConfig.webAppURL.host {
                UIApplication.shared.open(url)
                decisionHandler(.cancel)
                return
            }

            decisionHandler(.allow)
        }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            DispatchQueue.main.async {
                self.controller.offlineBootError = nil
            }
            LocationAndSensorBridge.shared.pushCurrentLocationToWeb()
            LocationAndSensorBridge.shared.pushBatteryToWeb()
        }

        func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
            let nsErr = error as NSError
            if nsErr.code == NSURLErrorCancelled { return }
            // Attempt cached disk load once before showing tactical offline screen
            let cachedReq = URLRequest(url: RuntimeConfig.webAppURL, cachePolicy: .returnCacheDataDontLoad, timeoutInterval: 10)
            if URLCache.shared.cachedResponse(for: cachedReq) != nil {
                webView.load(cachedReq)
                return
            }
            DispatchQueue.main.async {
                self.controller.offlineBootError = "NO NETWORK SIGNAL — OPEN ONCE WITH INTERNET TO CACHE THE TACTICAL HUD."
            }
        }
    }
}
