import ActivityKit
import Foundation
import SwiftUI
import WidgetKit

/// 与 App 内主题一致的主色（kAccent = 0xFFFA2D48）。
private let kAccent = Color(red: 250 / 255, green: 45 / 255, blue: 72 / 255)
/// 锁屏卡片底色：固定深色，保证白字在浅色模式下也清晰可读。
private let kCardBg = Color(red: 16 / 255, green: 16 / 255, blue: 20 / 255)

/// 灵动岛 + 锁屏实时活动（Live Activity）：显示正在播放的歌曲与当前歌词行。
@available(iOS 16.2, *)
struct LyricLiveActivity: Widget {
  var body: some WidgetConfiguration {
    ActivityConfiguration(for: LyricActivityAttributes.self) { context in
      LyricLockScreenView(state: context.state)
        .activityBackgroundTint(kCardBg.opacity(0.94))
        .activitySystemActionForegroundColor(.white)
    } dynamicIsland: { context in
      let state = context.state
      return DynamicIsland {
        DynamicIslandExpandedRegion(.leading) {
          LyricArtwork(size: 44)
            .padding(.leading, 4)
        }
        DynamicIslandExpandedRegion(.trailing) {
          Image(systemName: state.isPlaying ? "waveform" : "pause.fill")
            .font(.system(size: 18, weight: .semibold))
            .foregroundStyle(kAccent)
            .frame(width: 38, height: 38)
            .padding(.trailing, 4)
        }
        DynamicIslandExpandedRegion(.center) {
          VStack(alignment: .leading, spacing: 1) {
            Text(state.title)
              .font(.system(size: 15, weight: .semibold))
              .foregroundStyle(.white)
              .lineLimit(1)
            Text(state.artist)
              .font(.system(size: 12))
              .foregroundStyle(.white.opacity(0.62))
              .lineLimit(1)
          }
          .frame(maxWidth: .infinity, alignment: .leading)
        }
        DynamicIslandExpandedRegion(.bottom) {
          VStack(alignment: .leading, spacing: 6) {
            if state.lyric.isEmpty {
              Text(state.isPlaying ? "正在播放" : "已暂停")
                .font(.system(size: 15, weight: .medium))
                .foregroundStyle(.white.opacity(0.6))
                .lineLimit(1)
              if !state.debug.isEmpty {
                Text(state.debug)
                  .font(.system(size: 10, weight: .medium, design: .monospaced))
                  .foregroundStyle(.white.opacity(0.45))
                  .lineLimit(1)
              }
            } else {
              Text(state.lyric)
                .font(.system(size: 17, weight: .semibold))
                .foregroundStyle(.white)
                .lineLimit(1)
                .minimumScaleFactor(0.7)
                .frame(maxWidth: .infinity, alignment: .leading)
              if !state.translation.isEmpty {
                Text(state.translation)
                  .font(.system(size: 12))
                  .foregroundStyle(.white.opacity(0.6))
                  .lineLimit(1)
                  .minimumScaleFactor(0.8)
                  .frame(maxWidth: .infinity, alignment: .leading)
              }
            }
            LyricProgressBar(position: state.position, duration: state.duration)
          }
          .padding(.horizontal, 2)
        }
      } compactLeading: {
        Image(systemName: "music.note")
          .font(.system(size: 14, weight: .bold))
          .foregroundStyle(kAccent)
      } compactTrailing: {
        LyricProgressRing(progress: state.progress)
          .frame(width: 17, height: 17)
      } minimal: {
        Image(systemName: "music.note")
          .font(.system(size: 14, weight: .bold))
          .foregroundStyle(kAccent)
      }
      .keylineTint(kAccent)
    }
  }
}

/// 锁屏 / 通知中心横幅样式。
@available(iOS 16.2, *)
private struct LyricLockScreenView: View {
  let state: LyricActivityAttributes.ContentState

  var body: some View {
    VStack(alignment: .leading, spacing: 10) {
      HStack(spacing: 12) {
        LyricArtwork(size: 50)
        VStack(alignment: .leading, spacing: 2) {
          Text(state.title)
            .font(.system(size: 16, weight: .semibold))
            .foregroundStyle(.white)
            .lineLimit(1)
          Text(state.artist)
            .font(.system(size: 13))
            .foregroundStyle(.white.opacity(0.65))
            .lineLimit(1)
        }
        Spacer(minLength: 8)
        Image(systemName: state.isPlaying ? "waveform" : "pause.fill")
          .font(.system(size: 18, weight: .semibold))
          .foregroundStyle(kAccent)
      }
      if state.lyric.isEmpty {
        Text(state.isPlaying ? "正在播放" : "已暂停")
          .font(.system(size: 15, weight: .medium))
          .foregroundStyle(.white.opacity(0.6))
          .lineLimit(1)
        if !state.debug.isEmpty {
          Text(state.debug)
            .font(.system(size: 10, weight: .medium, design: .monospaced))
            .foregroundStyle(.white.opacity(0.45))
            .lineLimit(1)
        }
      } else {
        Text(state.lyric)
          .font(.system(size: 18, weight: .semibold))
          .foregroundStyle(.white)
          .lineLimit(1)
          .minimumScaleFactor(0.65)
        if !state.translation.isEmpty {
          Text(state.translation)
            .font(.system(size: 13))
            .foregroundStyle(.white.opacity(0.6))
            .lineLimit(1)
            .minimumScaleFactor(0.8)
        }
      }
      LyricProgressBar(position: state.position, duration: state.duration)
    }
    .padding(.horizontal, 16)
    .padding(.vertical, 14)
  }
}

/// 封面占位（暂无共享容器读取封面图，使用主题色渐变 + 音符图标）。
private struct LyricArtwork: View {
  let size: CGFloat

  var body: some View {
    ZStack {
      RoundedRectangle(cornerRadius: size * 0.24, style: .continuous)
        .fill(
          LinearGradient(
            colors: [
              Color(red: 0.26, green: 0.26, blue: 0.30),
              Color(red: 0.12, green: 0.12, blue: 0.15),
            ],
            startPoint: .topLeading,
            endPoint: .bottomTrailing
          )
        )
      Image(systemName: "music.note")
        .font(.system(size: size * 0.46, weight: .semibold))
        .foregroundStyle(.white)
    }
    .frame(width: size, height: size)
  }
}

/// 进度条 + 已播 / 总时长。
private struct LyricProgressBar: View {
  let position: Double
  let duration: Double

  private var progress: Double {
    guard duration > 0 else { return 0 }
    return min(max(position / duration, 0), 1)
  }

  var body: some View {
    VStack(spacing: 4) {
      GeometryReader { geo in
        ZStack(alignment: .leading) {
          Capsule().fill(Color.white.opacity(0.22))
          Capsule()
            .fill(kAccent)
            .frame(width: max(3, geo.size.width * CGFloat(progress)))
        }
      }
      .frame(height: 3)
      HStack {
        Text(Self.format(position))
        Spacer()
        Text(Self.format(duration))
      }
      .font(.system(size: 10, weight: .medium))
      .foregroundStyle(.white.opacity(0.55))
    }
  }

  private static func format(_ seconds: Double) -> String {
    let total = Int(max(seconds, 0).rounded())
    return String(format: "%d:%02d", total / 60, total % 60)
  }
}

/// 灵动岛右侧紧凑态的小圆环进度。
private struct LyricProgressRing: View {
  let progress: Double

  var body: some View {
    ZStack {
      Circle()
        .stroke(Color.white.opacity(0.25), lineWidth: 2)
      Circle()
        .trim(from: 0, to: max(0.03, min(max(progress, 0), 1)))
        .stroke(kAccent, style: StrokeStyle(lineWidth: 2, lineCap: .round))
        .rotationEffect(.degrees(-90))
    }
  }
}
