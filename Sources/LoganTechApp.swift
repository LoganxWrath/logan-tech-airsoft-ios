import AVFoundation
import SwiftUI
import UIKit
import UserNotifications

enum RuntimeConfig {
    static let defaultFirebaseURL = "https://logan-tech-airsoft-default-rtdb.europe-west1.firebasedatabase.app"
    static let firebaseWebApiKey = "AIzaSyBdmfbBG1laNTrpYCCYB7rqWjM9tBVF1Rw"

    static var isCIMode: Bool {
        ProcessInfo.processInfo.arguments.contains("--ci-test")
    }

    static var isCIAdvancedMode: Bool {
        ProcessInfo.processInfo.arguments.contains("--ci-adv")
    }

    static var ciLanguage: String? {
        let args = ProcessInfo.processInfo.arguments
        if let idx = args.firstIndex(of: "--ci-lang"), idx + 1 < args.count {
            return args[idx + 1]
        }
        return nil
    }
}

final class AppDelegate: NSObject, UIApplicationDelegate, UNUserNotificationCenterDelegate {
    func application(
        _ application: UIApplication,
        didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil
    ) -> Bool {
        application.isIdleTimerDisabled = true
        UIDevice.current.isBatteryMonitoringEnabled = true
        // Screen off in the pocket; the app keeps running.
        UIDevice.current.isProximityMonitoringEnabled = true

        LocalBundleServer.shared.ensureRunning()
        configureAudioSession()
        configureNotifications()
        requestMicrophoneEarly()

        LocationAndSensorBridge.shared.start()
        DispatchQueue.main.asyncAfter(deadline: .now() + 3.0) {
            MultipeerVoiceBridge.shared.start()
        }
        return true
    }

    private func configureAudioSession() {
        let session = AVAudioSession.sharedInstance()
        do {
            try session.setCategory(
                .playAndRecord,
                mode: .default,
                options: [.defaultToSpeaker, .allowBluetooth, .allowBluetoothA2DP, .mixWithOthers]
            )
            try session.setActive(true)
        } catch {
            try? session.setCategory(.playback, options: [.mixWithOthers])
            try? session.setActive(true)
        }
    }

    /// Asks for the microphone at start, so the first HOLD TO TALK is not lost to the iOS question.
    private func requestMicrophoneEarly() {
        guard !RuntimeConfig.isCIMode else { return }
        if #available(iOS 17.0, *) {
            AVAudioApplication.requestRecordPermission { _ in }
        } else {
            AVAudioSession.sharedInstance().requestRecordPermission { _ in }
        }
    }

    private func configureNotifications() {
        let center = UNUserNotificationCenter.current()
        center.delegate = self
        guard !RuntimeConfig.isCIMode else { return }
        center.requestAuthorization(options: [.alert, .sound, .badge]) { _, _ in }
    }

    func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification,
        withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void
    ) {
        completionHandler([.banner, .sound])
    }
}

@main
struct LoganTechApp: App {
    @UIApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @Environment(\.scenePhase) private var scenePhase

    var body: some Scene {
        WindowGroup {
            ZStack {
                Color(red: 10.0 / 255.0, green: 13.0 / 255.0, blue: 9.0 / 255.0)
                    .ignoresSafeArea()
                TacticalWebContainerView()
                    .ignoresSafeArea()
            }
            .preferredColorScheme(.dark)
            .statusBarHidden(false)
        }
        .onChange(of: scenePhase) { newPhase in
            switch newPhase {
            case .active:
                UIApplication.shared.isIdleTimerDisabled = true
                UIDevice.current.isProximityMonitoringEnabled = true
                LocalBundleServer.shared.ensureRunning()
                LocationAndSensorBridge.shared.setBackgroundState(false)
                BackgroundFirebaseSync.shared.stopBackgroundPolling()
            case .background:
                UIDevice.current.isProximityMonitoringEnabled = false
                LocationAndSensorBridge.shared.setBackgroundState(true)
                BackgroundFirebaseSync.shared.startBackgroundPolling()
            case .inactive:
                break
            @unknown default:
                break
            }
        }
    }
}
