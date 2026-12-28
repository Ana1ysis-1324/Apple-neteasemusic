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
    // 灵动岛 / 锁屏实时活动歌词（仅 iOS 16.2+ 可用）
    if #available(iOS 16.2, *) {
      if let registrar = engineBridge.pluginRegistry.registrar(forPlugin: "LiveActivityBridge") {
        LiveActivityBridge.shared.register(with: registrar.messenger())
      }
    }
  }
}
