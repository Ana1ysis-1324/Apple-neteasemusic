import 'package:flutter/material.dart';

import '../app_scope.dart';
import '../models.dart';
import '../pages/now_playing_page.dart';
import '../theme.dart';
import 'adaptive.dart';
import 'common.dart';
import 'glass.dart';
import 'meilox_ui.dart';

/// MeiloX 风格的悬浮迷你播放器胶囊（高 50dp、白玻璃、大圆角）。
///
/// 性能要点：
/// - 玻璃背景 [LiquidGlass] 静态放置，只有内容区监听播放器状态；播放/暂停、
///   加载指示器等高频变化不会重建或重新绘制玻璃着色器；
/// - 内容区包在独立的 [RepaintBoundary] 中，重绘不会波及外层；
/// - 显示/隐藏与封面标题只监听 [PlayerController.currentListenable]（仅切歌时
///   变化），不跟随进度、歌词行、缓冲状态等通知重建。
class MiniPlayerCapsule extends StatelessWidget {
  const MiniPlayerCapsule({super.key});

  @override
  Widget build(BuildContext context) {
    final player = AppScope.of(context).player;
    return ValueListenableBuilder<Song?>(
      valueListenable: player.currentListenable,
      builder: (context, song, _) {
        if (song == null) return const SizedBox.shrink();
        return GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: () => openNowPlaying(context),
          child: SizedBox(
            height: MeiloX.miniPlayerHeight,
            child: Stack(
              fit: StackFit.expand,
              clipBehavior: Clip.none,
              children: [
                LiquidGlass(
                  borderRadius: BorderRadius.circular(
                    MeiloX.miniPlayerHeight / 2,
                  ),
                  finish: GlassStyles.mini,
                  child: const SizedBox.expand(),
                ),
                RepaintBoundary(
                  child: Padding(
                    padding: const EdgeInsets.only(left: 8, right: 8),
                    child: ListenableBuilder(
                      listenable: player,
                      builder: (context, _) => Row(
                        children: [
                          NetImage(
                            url: song.cover,
                            width: 36,
                            height: 36,
                            radius: 5,
                            requestSize: 120,
                          ),
                          const SizedBox(width: 12),
                          Expanded(
                            child: Column(
                              mainAxisAlignment: MainAxisAlignment.center,
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  song.name,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: const TextStyle(
                                    fontSize: 15,
                                    fontWeight: FontWeight.w600,
                                    color: mText,
                                    height: 1.15,
                                  ),
                                ),
                                const SizedBox(height: 2),
                                Text(
                                  song.artistsText,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(
                                    fontSize: 12.5,
                                    fontWeight: FontWeight.w400,
                                    color: mText.withValues(alpha: 0.62),
                                    height: 1.15,
                                  ),
                                ),
                              ],
                            ),
                          ),
                          _MiniButton(
                            onTap: player.loadingTrack
                                ? null
                                : () => player.toggle(),
                            child: player.loadingTrack
                                ? const SizedBox(
                                    width: 22,
                                    height: 22,
                                    child: CircularProgressIndicator(
                                      strokeWidth: 2.2,
                                      color: mText,
                                    ),
                                  )
                                : Icon(
                                    player.playing
                                        ? Icons.pause_rounded
                                        : Icons.play_arrow_rounded,
                                    size: 34,
                                    color: mText,
                                  ),
                          ),
                          _MiniButton(
                            onTap: () => player.next(),
                            child: const _SkipNextGlyph(),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ),
        );
      },
    );
  }
}

/// 平板横屏 / 桌面宽屏的悬浮横屏迷你播放器（高 64dp、最大宽 760dp）。
///
/// 与手机胶囊同样使用白玻璃底，但横向排布封面、标题、进度条与
/// 上一首 / 播放暂停 / 下一首，底部一条细进度线；整体点击进入播放页。
class LandscapeMiniPlayerCapsule extends StatelessWidget {
  const LandscapeMiniPlayerCapsule({super.key});

  @override
  Widget build(BuildContext context) {
    final player = AppScope.of(context).player;
    return ValueListenableBuilder<Song?>(
      valueListenable: player.currentListenable,
      builder: (context, song, _) {
        if (song == null) return const SizedBox.shrink();
        return GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: () => openNowPlaying(context),
          child: SizedBox(
            height: MeiloX.wideMiniHeight,
            child: Stack(
              fit: StackFit.expand,
              clipBehavior: Clip.none,
              children: [
                LiquidGlass(
                  borderRadius: BorderRadius.circular(
                    MeiloX.wideMiniHeight / 2,
                  ),
                  finish: GlassStyles.mini,
                  child: const SizedBox.expand(),
                ),
                ClipRRect(
                  borderRadius: BorderRadius.circular(
                    MeiloX.wideMiniHeight / 2,
                  ),
                  child: RepaintBoundary(
                    child: ListenableBuilder(
                      listenable: player,
                      builder: (context, _) {
                        final durMs = player.duration.inMilliseconds;
                        return Stack(
                          fit: StackFit.expand,
                          children: [
                            Positioned(
                              left: 10,
                              top: 10,
                              child: NetImage(
                                url: song.cover,
                                width: 44,
                                height: 44,
                                radius: 8,
                                requestSize: 160,
                              ),
                            ),
                            Positioned(
                              left: 64,
                              right: 152,
                              top: 12,
                              bottom: 12,
                              child: Column(
                                mainAxisAlignment: MainAxisAlignment.center,
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text(
                                    song.name,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: const TextStyle(
                                      fontSize: 15,
                                      fontWeight: FontWeight.w600,
                                      color: mText,
                                      height: 1.2,
                                    ),
                                  ),
                                  const SizedBox(height: 2),
                                  Text(
                                    song.artistsText,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: TextStyle(
                                      fontSize: 12.5,
                                      fontWeight: FontWeight.w400,
                                      color: mText.withValues(alpha: 0.6),
                                      height: 1.2,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                            Positioned(
                              right: 6,
                              top: 0,
                              bottom: 0,
                              child: Row(
                                children: [
                                  _MiniButton(
                                    onTap: player.previous,
                                    child: const Icon(
                                      Icons.skip_previous_rounded,
                                      size: 28,
                                      color: mText,
                                    ),
                                  ),
                                  _MiniButton(
                                    onTap: player.loadingTrack
                                        ? null
                                        : () => player.toggle(),
                                    child: player.loadingTrack
                                        ? const SizedBox(
                                            width: 22,
                                            height: 22,
                                            child: CircularProgressIndicator(
                                              strokeWidth: 2.2,
                                              color: mText,
                                            ),
                                          )
                                        : Icon(
                                            player.playing
                                                ? Icons.pause_rounded
                                                : Icons.play_arrow_rounded,
                                            size: 34,
                                            color: mText,
                                          ),
                                  ),
                                  _MiniButton(
                                    onTap: () => player.next(),
                                    child: const Icon(
                                      Icons.skip_next_rounded,
                                      size: 28,
                                      color: mText,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                            Positioned(
                              left: 18,
                              right: 18,
                              bottom: 6,
                              height: 2.5,
                              child: ClipRRect(
                                borderRadius: BorderRadius.circular(2),
                                child: ColoredBox(
                                  color: mText.withValues(alpha: 0.12),
                                  child: ValueListenableBuilder<Duration>(
                                    valueListenable: player.positionListenable,
                                    builder: (context, pos, _) {
                                      final f = durMs > 0
                                          ? (pos.inMilliseconds / durMs).clamp(
                                              0.0,
                                              1.0,
                                            )
                                          : 0.0;
                                      return Align(
                                        alignment: Alignment.centerLeft,
                                        child: FractionallySizedBox(
                                          widthFactor: f,
                                          heightFactor: 1,
                                          child: ColoredBox(
                                            color: mText.withValues(
                                              alpha: 0.72,
                                            ),
                                          ),
                                        ),
                                      );
                                    },
                                  ),
                                ),
                              ),
                            ),
                          ],
                        );
                      },
                    ),
                  ),
                ),
              ],
            ),
          ),
        );
      },
    );
  }
}

/// 参考 iOS `forward.end.fill`：双三角 + 竖条。
class _SkipNextGlyph extends StatelessWidget {
  const _SkipNextGlyph();

  @override
  Widget build(BuildContext context) {
    return const SizedBox(
      width: 29,
      height: 22,
      child: CustomPaint(painter: _SkipNextPainter()),
    );
  }
}

class _SkipNextPainter extends CustomPainter {
  const _SkipNextPainter();

  @override
  void paint(Canvas canvas, Size size) {
    final p = Paint()
      ..color = mText
      ..style = PaintingStyle.fill
      ..isAntiAlias = true;
    final h = size.height;
    final w = size.width;
    final triW = 9.4;
    final gap = 2.2;
    final barW = 3.4;
    final r = Radius.circular(1.4);
    // 第一个三角
    final p1 = Path()
      ..moveTo(0.8, 1.2)
      ..lineTo(0.8 + triW, h / 2)
      ..lineTo(0.8, h - 1.2)
      ..close();
    canvas.drawPath(p1, p);
    // 圆角缓冲：用圆点柔化三角尖与三个角
    for (final o in [
      Offset(0.6, 0.9),
      Offset(0.6, h - 0.9),
      Offset(0.8 + triW, h / 2),
    ]) {
      canvas.drawCircle(o, 1.1, p);
    }
    // 第二个三角
    final x2 = 0.8 + triW + gap;
    final p2 = Path()
      ..moveTo(x2, 1.2)
      ..lineTo(x2 + triW, h / 2)
      ..lineTo(x2, h - 1.2)
      ..close();
    canvas.drawPath(p2, p);
    for (final o in [
      Offset(x2 - 0.2, 0.9),
      Offset(x2 - 0.2, h - 0.9),
      Offset(x2 + triW, h / 2),
    ]) {
      canvas.drawCircle(o, 1.1, p);
    }
    // 尾部竖条
    final bar = RRect.fromRectAndRadius(
      Rect.fromLTWH(w - barW - 0.6, 1.4, barW, h - 2.8),
      r,
    );
    canvas.drawRRect(bar, p);
  }

  @override
  bool shouldRepaint(covariant CustomPainter oldDelegate) => false;
}

class _MiniButton extends StatelessWidget {
  const _MiniButton({required this.onTap, required this.child});

  final VoidCallback? onTap;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: onTap,
      child: SizedBox(width: 44, height: 44, child: Center(child: child)),
    );
  }
}

/// 独立页面底部使用的悬浮迷你播放器（左右 20dp 边距）。
class MiniPlayer extends StatelessWidget {
  const MiniPlayer({super.key, this.safeBottom = false});

  /// 单独作为页面底栏使用时，为系统手势条留出底部安全距离。
  final bool safeBottom;

  @override
  Widget build(BuildContext context) {
    final player = AppScope.of(context).player;
    // 仅跟随「当前歌曲」变化：无歌时隐藏，避免播放状态/进度通知整页重建。
    return ValueListenableBuilder<Song?>(
      valueListenable: player.currentListenable,
      builder: (context, song, _) {
        if (song == null) return const SizedBox.shrink();
        final safe = safeBottom ? MediaQuery.paddingOf(context).bottom : 0.0;
        final wide = usesTabletWide(context);
        return Padding(
          padding: EdgeInsets.fromLTRB(
            MeiloX.navSideMargin,
            6,
            MeiloX.navSideMargin,
            10 + safe,
          ),
          // 用 heightFactor=1 的 Align：只做水平居中，不占满可用高度。
          // 若用 Center，作为 Scaffold.bottomNavigationBar（高度上限为整屏）时
          // 会被撑到全屏高度，导致播放条悬在屏幕正中间。
          child: Align(
            alignment: Alignment.center,
            heightFactor: 1,
            child: ConstrainedBox(
              constraints: BoxConstraints(
                maxWidth: wide ? 760 : double.infinity,
              ),
              child: const MiniPlayerCapsule(),
            ),
          ),
        );
      },
    );
  }
}
