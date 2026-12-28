import ActivityKit
import Flutter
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
      case "end":
        Task { @MainActor in
          await self.endAll()
          result(true)
        }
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
      return true
    }
    guard ActivityAuthorizationInfo().areActivitiesEnabled else { return false }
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
      return true
    } catch {
      return false
    }
  }

  @MainActor
  private func endAll() async {
    for item in Activity<LyricActivityAttributes>.activities {
      await item.end(nil, dismissalPolicy: .immediate)
    }
    activity = nil
  }
}
