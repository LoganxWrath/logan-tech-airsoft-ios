import AVFoundation
import SwiftUI
import UIKit
import UserNotifications

enum RuntimeConfig {
    static let webAppURL = URL(string: "https://logan-tech-airsoft.web.app/")!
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

        configureAudioSession()
        configureNotifications()

        LocationAndSensorBridge.shared.start()
        return true
    }

    private func configureAudioSession() {
        let session = AVAudioSession.sharedInstance()
        do {
            // Plays SOS alarms and incoming squad PTT voice even when the physical silent switch is on,
            // while supporting hold-to-talk microphone capture and Bluetooth headsets/earpieces.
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

    private func configureNotifications() {
        let center = UNUserNotificationCenter.current()
        center.delegate = self
        guard !RuntimeConfig.isCIMode else { return }
        center.requestAuthorization(options: [.alert, .sound, .badge]) { _, _ in }
    }

    // Show critical tactical alerts (SOS / Squad Order) even if a banner arrives right on transition.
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
                LocationAndSensorBridge.shared.setBackgroundState(false)
                BackgroundFirebaseSync.shared.stopBackgroundPolling()
            case .background:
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
