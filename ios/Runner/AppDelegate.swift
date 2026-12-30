import AVFoundation
import Flutter
import UIKit

@main
@objc class AppDelegate: FlutterAppDelegate, FlutterImplicitEngineDelegate {
  private var usbAudio: UsbAudioIos?

  override func application(
    _ application: UIApplication,
    didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?
  ) -> Bool {
    return super.application(application, didFinishLaunchingWithOptions: launchOptions)
  }

  func didInitializeImplicitFlutterEngine(_ engineBridge: FlutterImplicitEngineBridge) {
    GeneratedPluginRegistrant.register(with: engineBridge.pluginRegistry)
    guard let registrar = engineBridge.pluginRegistry.registrar(forPlugin: "UsbAudioIos") else {
      return
    }
    usbAudio = UsbAudioIos(messenger: registrar.messenger())
  }
}

/// iOS「USB 外接输出优化」原生模块。
///
/// iOS 不允许第三方 App 直接打开 USB 音频接口（USB Audio Class 设备由系统音频服务
/// 独占管理），因此这里不做裸 USB 独占，而是提供力所能及的系统级优化：
///  - 监听 AVAudioSession 路由变化，识别当前连接的 USB DAC / 小尾巴（portType == .usbAudio）；
///  - 播放前按曲目源采样率设置 preferredSampleRate，并缩短 IO 缓冲、关闭混音选项，
///    让系统尽量以曲目原始采样率把 PCM 送给 USB 设备，减少重采样环节。
final class UsbAudioIos: NSObject, FlutterStreamHandler {
  private let control: FlutterMethodChannel
  private let events: FlutterEventChannel
  private var eventSink: FlutterEventSink?

  init(messenger: FlutterBinaryMessenger) {
    control = FlutterMethodChannel(
      name: "com.applemusic.apple_music_netease/ios_usb_control",
      binaryMessenger: messenger)
    events = FlutterEventChannel(
      name: "com.applemusic.apple_music_netease/ios_usb_events",
      binaryMessenger: messenger)
    super.init()
    control.setMethodCallHandler { [weak self] call, result in
      self?.handle(call, result)
    }
    events.setStreamHandler(self)
    NotificationCenter.default.addObserver(
      self,
      selector: #selector(routeChanged(_:)),
      name: AVAudioSession.routeChangeNotification,
      object: nil)
  }

  deinit {
    NotificationCenter.default.removeObserver(self)
  }

  // MARK: - FlutterStreamHandler

  func onListen(withArguments arguments: Any?, eventSink events: @escaping FlutterEventSink) -> FlutterError? {
    eventSink = events
    sendDevices()
    return nil
  }

  func onCancel(withArguments arguments: Any?) -> FlutterError? {
    eventSink = nil
    return nil
  }

  @objc private func routeChanged(_ notification: Notification) {
    sendDevices()
  }

  private func sendDevices() {
    let payload: [String: Any] = ["type": "devices", "devices": currentUsbDevices()]
    let emit: () -> Void = { [weak self] in
      self?.eventSink?(payload)
    }
    if Thread.isMainThread {
      emit()
    } else {
      DispatchQueue.main.async(execute: emit)
    }
  }

  // MARK: - Method channel

  private func handle(_ call: FlutterMethodCall, _ result: @escaping FlutterResult) {
    switch call.method {
    case "isSupported":
      result(true)
    case "listDevices":
      let payload: [String: Any] = ["devices": currentUsbDevices()]
      if let data = try? JSONSerialization.data(withJSONObject: payload),
         let str = String(data: data, encoding: .utf8) {
        result(str)
      } else {
        result("{\"devices\":[]}")
      }
    case "configure":
      let args = call.arguments as? [String: Any] ?? [:]
      let rate = args["sampleRate"] as? Int ?? 0
      let bits = args["bitDepth"] as? Int ?? 0
      result(configureSession(sampleRate: rate, bitDepth: bits))
    case "restore":
      restoreSession()
      result(nil)
    default:
      result(FlutterMethodNotImplemented)
    }
  }

  private func currentUsbDevices() -> [[String: Any]] {
    let session = AVAudioSession.sharedInstance()
    var list: [[String: Any]] = []
    var seen = Set<String>()
    for out in session.currentRoute.outputs where out.portType == .usbAudio {
      let id = "ios-usb:" + out.uid
      if seen.contains(id) { continue }
      seen.insert(id)
      list.append([
        "id": id,
        "name": out.portName.isEmpty ? "USB 音频设备" : out.portName,
        "vendorId": 0,
        "productId": 0,
        "hasPermission": true,
        "isUsb": true,
        "isDefault": false,
      ])
    }
    return list
  }

  private func configureSession(sampleRate: Int, bitDepth: Int) -> [String: Any] {
    let session = AVAudioSession.sharedInstance()
    var ok = true
    do {
      // 非混音的播放类别：独占系统音频焦点（不与其他应用混音）。
      try session.setCategory(.playback, mode: .default, options: [])
      // 较短的 IO 缓冲（10ms），降低延迟。
      try? session.setPreferredIOBufferDuration(0.01)
      // 首选采样率跟随曲目源采样率；设备不支持时系统会回退到最接近的受支持采样率。
      if sampleRate > 0 {
        try? session.setPreferredSampleRate(Double(sampleRate))
      }
      try session.setActive(true)
    } catch {
      ok = false
    }
    var usb = false
    var deviceName = ""
    for out in session.currentRoute.outputs where out.portType == .usbAudio {
      usb = true
      deviceName = out.portName
      break
    }
    return [
      "ok": ok,
      "sessionRate": Int(session.sampleRate.rounded()),
      "bitDepth": bitDepth,
      "usb": usb,
      "deviceName": deviceName,
      "ioBufferDuration": session.ioBufferDuration,
    ]
  }

  private func restoreSession() {
    let session = AVAudioSession.sharedInstance()
    // 恢复默认首选项，不打断当前正在播放的音频。
    try? session.setPreferredSampleRate(0)
    try? session.setPreferredIOBufferDuration(0)
  }
}
