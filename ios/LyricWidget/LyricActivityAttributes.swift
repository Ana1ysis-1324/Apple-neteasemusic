import ActivityKit
import Foundation

/// 灵动岛 / 锁屏实时活动的数据模型。
///
/// 该文件同时编入 `Runner` 主目标与 `LyricWidgetExtension` 扩展目标，
/// 两边必须使用完全一致的类型定义（ActivityKit 的编解码要求）。
@available(iOS 16.2, *)
struct LyricActivityAttributes: ActivityAttributes {
  /// 随播放进度更新的动态内容。
  struct ContentState: Codable, Hashable {
    var title: String
    var artist: String
    /// 当前歌词行；纯音乐或歌词未加载时为空字符串。
    var lyric: String
    /// 当前歌词行的翻译；没有翻译时为空字符串。
    var translation: String
    var isPlaying: Bool
    /// 当前播放位置（秒）。
    var position: Double
    /// 歌曲总时长（秒）。
    var duration: Double
    /// 临时诊断信息（歌词行数 / 索引 / 播放秒数），仅在拿不到歌词时显示。
    var debug: String = ""

    var progress: Double {
      guard duration > 0 else { return 0 }
      return min(max(position / duration, 0), 1)
    }
  }
}
