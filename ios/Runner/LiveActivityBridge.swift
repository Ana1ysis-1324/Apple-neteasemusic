import ActivityKit
import Flutter
import Security
import UIKit

/// 把 Dart 侧的播放状态与当前歌词写入 iOS 实时活动（Live Activity），
/// 由 `LyricWidgetExtension` 渲染在灵动岛与锁屏上。
///
/// 仅支持 iOS 16.2+（ActivityKit 的 `ActivityContent` API）；更低版本
/// 或系统关闭了实时活动时，Dart 侧调用会得到 `false`，不影响正常播放。
@available(iOS 16.2, *)
final class LiveActivityBridge {
  static let shared = LiveActivityBridge()
  static let channelName = "com.applemusic.apple_music_netease/live_activity"

  private var channel: FlutterMethodChannel?
  private var activity: Activity<LyricActivityAttributes>?
  /// 最近一次请求 / 更新失败的原因，供设置页「灵动岛歌词诊断」显示。
  private var lastError: String = ""

  private init() {}

  func register(with messenger: FlutterBinaryMessenger) {
    let channel = FlutterMethodChannel(
      name: Self.channelName,
      binaryMessenger: messenger
    )
    channel.setMethodCallHandler { [weak self] call, result in
      guard let self = self else {
        result(false)
        return
      }
      switch call.method {
      case "isSupported":
        result(ActivityAuthorizationInfo().areActivitiesEnabled)
      case "update":
        guard let args = call.arguments as? [String: Any] else {
          result(false)
          return
        }
        let positionMs = (args["positionMs"] as? NSNumber)?.doubleValue ?? 0
        let durationMs = (args["durationMs"] as? NSNumber)?.doubleValue ?? 0
        let state = LyricActivityAttributes.ContentState(
          title: args["title"] as? String ?? "",
          artist: args["artist"] as? String ?? "",
          lyric: args["lyric"] as? String ?? "",
          translation: args["translation"] as? String ?? "",
          isPlaying: args["isPlaying"] as? Bool ?? false,
          position: positionMs / 1000.0,
          duration: durationMs / 1000.0,
          debug: args["debug"] as? String ?? ""
        )
        Task { @MainActor in
          let ok = await self.push(state)
          result(ok)
        }
      case "diagnose":
        Task { @MainActor in
          result(self.diagnostics())
        }
      case "test":
        Task { @MainActor in
          result(await self.requestTest())
        }
      case "end":
        Task { @MainActor in
          await self.endAll()
          result(true)
        }
      case "openSettings":
        DispatchQueue.main.async {
          if let url = URL(string: UIApplication.openSettingsURLString) {
            UIApplication.shared.open(url)
          }
        }
        result(true)
      default:
        result(FlutterMethodNotImplemented)
      }
    }
    self.channel = channel
    // 应用被系统回收后重新拉起时，复用仍然存活的实时活动。
    activity = Activity<LyricActivityAttributes>.activities.first
  }

  /// 有活动就更新，没有就新建；调用方需保证在主线程。
  @MainActor
  private func push(_ state: LyricActivityAttributes.ContentState) async -> Bool {
    let content = ActivityContent(state: state, staleDate: nil)
    if let current = activity, current.activityState == .active {
      await current.update(content)
      lastError = ""
      return true
    }
    guard ActivityAuthorizationInfo().areActivitiesEnabled else {
      lastError = "系统未允许本应用的实时活动"
      return false
    }
    // 清理已经结束 / 被用户关闭的旧活动，避免残留。
    for old in Activity<LyricActivityAttributes>.activities {
      await old.end(nil, dismissalPolicy: .immediate)
    }
    do {
      let created = try Activity.request(
        attributes: LyricActivityAttributes(),
        content: content,
        pushType: nil
      )
      activity = created
      lastError = ""
      return true
    } catch {
      lastError = describe(error)
      return false
    }
  }

  /// 用固定内容请求一张测试卡片，用来区分「同步逻辑没触发」与「系统/扩展侧没显示」。
  @MainActor
  private func requestTest() async -> [String: Any] {
    for old in Activity<LyricActivityAttributes>.activities {
      await old.end(nil, dismissalPolicy: .immediate)
    }
    activity = nil
    guard ActivityAuthorizationInfo().areActivitiesEnabled else {
      lastError = "系统未允许本应用的实时活动"
      return ["ok": false, "error": lastError]
    }
    let state = LyricActivityAttributes.ContentState(
      title: "测试歌曲",
      artist: "测试歌手",
      lyric: "这是一句测试歌词，应该显示在灵动岛和锁屏上",
      translation: "This is a test lyric",
      isPlaying: true,
      position: 12,
      duration: 180,
      debug: "test"
    )
    do {
      let created = try Activity.request(
        attributes: LyricActivityAttributes(),
        content: ActivityContent(state: state, staleDate: nil),
        pushType: nil
      )
      activity = created
      lastError = ""
      return ["ok": true, "error": ""]
    } catch {
      lastError = describe(error)
      return ["ok": false, "error": lastError]
    }
  }

  /// 把 ActivityKit 的错误展开成可读文本（case 名 + 失败原因 + 恢复建议 + 错误域/码）。
  private func describe(_ error: Error) -> String {
    let ns = error as NSError
    var parts: [String] = ["\(error)"]
    let desc = ns.localizedDescription
    if !desc.isEmpty && desc != "\(error)" { parts.append(desc) }
    if let reason = ns.localizedFailureReason, !reason.isEmpty {
      parts.append(reason)
    }
    if let suggestion = ns.localizedRecoverySuggestion, !suggestion.isEmpty {
      parts.append(suggestion)
    }
    parts.append("domain=\(ns.domain) code=\(ns.code)")
    return parts.joined(separator: " | ")
  }

  @MainActor
  private func diagnostics() -> [String: Any] {
    let info = ActivityAuthorizationInfo()
    var extensionFound = false
    var extensionVersion = ""
    var extensionURL: URL?
    if let pluginsURL = Bundle.main.builtInPlugInsURL,
       let items = try? FileManager.default.contentsOfDirectory(
         at: pluginsURL,
         includingPropertiesForKeys: nil
       ) {
      for item in items where item.pathExtension == "appex" {
        guard let bundle = Bundle(url: item) else { continue }
        if (bundle.bundleIdentifier ?? "").hasSuffix(".LyricWidget") {
          extensionFound = true
          extensionURL = item
          let short =
            bundle.infoDictionary?["CFBundleShortVersionString"] as? String ?? "?"
          let build =
            bundle.infoDictionary?["CFBundleVersion"] as? String ?? "?"
          extensionVersion = "\(short) (\(build))"
        }
      }
    }
    let states = Activity<LyricActivityAttributes>.activities.map { item -> String in
      switch item.activityState {
      case .active:
        return "active"
      case .ended:
        return "ended"
      case .dismissed:
        return "dismissed"
      case .stale:
        return "stale"
      @unknown default:
        return "unknown"
      }
    }
    let appInfo = Bundle.main.infoDictionary
    let appVersion =
      "\(appInfo?["CFBundleShortVersionString"] as? String ?? "?") (\(appInfo?["CFBundleVersion"] as? String ?? "?"))"
    let mainSupports = (appInfo?["NSSupportsLiveActivities"] as? Bool) ?? false
    let mainBundleId = Bundle.main.bundleIdentifier ?? "?"
    let extBundleId =
      extensionURL.flatMap { Bundle(url: $0)?.bundleIdentifier } ?? "?"
    let mainProfile = describeProfile(in: Bundle.main.bundleURL)
    let extProfile = extensionURL.map { describeProfile(in: $0) } ?? "-"
    let extSignature = extensionURL.map { signatureStatus(of: $0) } ?? "-"
    return [
      "enabled": info.areActivitiesEnabled,
      "frequent": info.frequentPushesEnabled,
      "count": states.count,
      "states": states.joined(separator: ","),
      "extensionFound": extensionFound,
      "extensionVersion": extensionVersion,
      "appVersion": appVersion,
      "systemVersion": UIDevice.current.systemVersion,
      "lastError": lastError,
      "mainSupports": mainSupports,
      "mainBundleId": mainBundleId,
      "extBundleId": extBundleId,
      "mainProfile": mainProfile,
      "extProfile": extProfile,
      "extSignature": extSignature,
      "currentAppId": currentApplicationIdentifier(),
    ]
  }

  /// 解析 bundle 内 `embedded.mobileprovision` 的摘要：application-identifier、到期时间、是否可调试。
  private func describeProfile(in bundleURL: URL) -> String {
    let url = bundleURL.appendingPathComponent("embedded.mobileprovision")
    guard let data = try? Data(contentsOf: url) else { return "无描述文件" }
    guard
      let start = data.range(of: Data("<?xml".utf8)),
      let end = data.range(of: Data("</plist>".utf8)),
      start.lowerBound < end.upperBound
    else { return "描述文件无法解析" }
    let xml = data.subdata(in: start.lowerBound..<end.upperBound)
    guard
      let plist = try? PropertyListSerialization.propertyList(
        from: xml,
        options: [],
        format: nil
      ) as? [String: Any]
    else { return "描述文件无法解析" }
    let entitlements = plist["Entitlements"] as? [String: Any] ?? [:]
    let appId = entitlements["application-identifier"] as? String ?? "?"
    let getTask = (entitlements["get-task-allow"] as? Bool) ?? false
    var expiry = "?"
    if let date = plist["ExpirationDate"] as? Date {
      let formatter = DateFormatter()
      formatter.dateFormat = "MM-dd HH:mm"
      expiry = formatter.string(from: date)
    }
    return "id=\(appId) 到期=\(expiry) 调试=\(getTask ? "是" : "否")"
  }

  /// 校验嵌套扩展的代码签名是否有效。
  private func signatureStatus(of bundleURL: URL) -> String {
    var staticCode: SecStaticCode?
    let created = SecStaticCodeCreateWithPath(
      bundleURL as CFURL,
      SecCSFlags(),
      &staticCode
    )
    guard created == errSecSuccess, let code = staticCode else {
      return "无法读取(\(created))"
    }
    let status = SecStaticCodeCheckValidity(code, SecCSFlags(), nil)
    if status == errSecSuccess { return "有效" }
    return "无效(\(status))"
  }

  /// 当前进程实际生效的 application-identifier（系统按描述文件授予）。
  private func currentApplicationIdentifier() -> String {
    guard let task = SecTaskCreateFromSelf(nil) else { return "?" }
    let value = SecTaskCopyValueForEntitlement(
      task,
      "application-identifier" as CFString,
      nil
    )
    if let text = value as? String { return text }
    return "?"
  }

  @MainActor
  private func endAll() async {
    for item in Activity<LyricActivityAttributes>.activities {
      await item.end(nil, dismissalPolicy: .immediate)
    }
    activity = nil
    lastError = ""
  }
}
