import Flutter
import UIKit

@main
@objc class AppDelegate: FlutterAppDelegate, FlutterImplicitEngineDelegate {
  override func application(
    _ application: UIApplication,
    didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?
  ) -> Bool {
    return super.application(application, didFinishLaunchingWithOptions: launchOptions)
  }

  func didInitializeImplicitFlutterEngine(_ engineBridge: FlutterImplicitEngineBridge) {
    GeneratedPluginRegistrant.register(with: engineBridge.pluginRegistry)

    let timeChannel = FlutterMethodChannel(
      name: "timegate/device_time",
      binaryMessenger: engineBridge.applicationRegistrar.messenger()
    )

    timeChannel.setMethodCallHandler { (call: FlutterMethodCall, result: @escaping FlutterResult) in
      switch call.method {
      case "getTimeSecurityState":
        let uptimeMs = Int64(ProcessInfo.processInfo.systemUptime * 1000.0)
        result([
          "platform": "ios",
          "autoTimeEnabled": true,
          "autoTimeZoneEnabled": true,
          "uptimeMs": uptimeMs
        ])

      case "openDateSettings":
        if let url = URL(string: UIApplication.openSettingsURLString),
           UIApplication.shared.canOpenURL(url) {
          UIApplication.shared.open(url, options: [:], completionHandler: nil)
        }
        result(true)

      default:
        result(FlutterMethodNotImplemented)
      }
    }
  }
}