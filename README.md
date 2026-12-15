# Logan Tech Airsoft — Native iOS App (`v1.9.1`)

Official native iOS application for **Logan Tech Airsoft**, built with **SwiftUI**, **CoreLocation**, **CoreBluetooth**, **MultipeerConnectivity**, **CoreHaptics**, **AVFoundation**, and **XcodeGen** — compiled and uploaded automatically to **Apple TestFlight** via GitHub Actions (`Xcode 26.6`).

### 👉 Official Downloads, Full Tactical Button Manual & iPhone TestFlight Registration:
**https://github.com/LoganxWrath/logan-tech-airsoft-releases**

### 👉 Direct Link to Join iPhone TestFlight (Enter Your Apple ID Email):
**https://github.com/LoganxWrath/logan-tech-airsoft-releases/issues/new?template=iphone-testflight.yml**

---

## Native iOS Capabilities (`Sources/`)
- **[`LoganTechApp.swift`](Sources/LoganTechApp.swift)** — Lifecycle management, keep-screen-awake (`isIdleTimerDisabled`), silent-switch-override audio session (`.playAndRecord` with `.defaultToSpeaker` & Bluetooth headset routing), and background/foreground transitions.
- **[`LocalBundleServer.swift`](Sources/LocalBundleServer.swift)** — 100% standalone offline tactical HUD server (`127.0.0.1:18420`) with direct disk fallback (`loadFileURL`) and persistent native flash tile caching (`Application Support/TileCache/`) for **Satellite** and **Topographic** maps (`CONNECT → CACHE`).
- **[`LocationAndSensorBridge.swift`](Sources/LocationAndSensorBridge.swift)** — High-precision `CLLocationManager` GPS + `CLHeading` magnetic/true compass + live battery level monitoring, continuing in background (`UIBackgroundModes: location`) when the iPhone screen is locked inside a chest-rig pouch.
- **[`BackgroundFirebaseSync.swift`](Sources/BackgroundFirebaseSync.swift)** — Direct native background Firebase `PATCH` GPS updates (~8 s interval) + local lock-screen notifications (`UNUserNotificationCenter`) for squad **SOS**, **Squad Orders**, and **Alerts**.
- **[`CoreBluetoothBridge.swift`](Sources/CoreBluetoothBridge.swift) & [`MeshtasticCodec.swift`](Sources/MeshtasticCodec.swift)** — Native Bluetooth Low Energy GATT client for **`AIRSOFT-W` (DIY ESP32-S3 868 MHz LoRa)** and **Meshtastic** (`Heltec`, `T-Beam`, `T1000-E`, `RAK`) cross-platform offline LoRa sync with Android operators, plus the **BLE Proximity Radar (`📶 BT`)** with `<10m` squad calibration.
- **[`MultipeerVoiceBridge.swift`](Sources/MultipeerVoiceBridge.swift)** — Always-on offline peer-to-peer Push-To-Talk voice mesh (`MultipeerConnectivity` Wi-Fi P2P + Bluetooth, up to 6 repeater hops, `SHA-256(ROOM|CODE)` room tag, deduplicated with cloud voice).
- **[`HapticsBridge.swift`](Sources/HapticsBridge.swift)** — Core Haptics engine reproducing exact tactile morse-like vibration rhythms for all 6 Squad Orders and SOS alarms.
- **[`InjectedBridgeJS.swift`](Sources/InjectedBridgeJS.swift) & [`TacticalWebView.swift`](Sources/TacticalWebView.swift)** — Zero-popup microphone/compass/motion bridge + permanent `UserDefaults` persistence for all `lt_*` operator settings, saved fields, and career records.

---
**Closed source. © 2026 LoganxWrath, all rights reserved.**
