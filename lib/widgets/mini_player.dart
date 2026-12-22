import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../app_scope.dart';
import '../models.dart';
import '../pages/now_playing_page.dart';
import '../theme.dart';
import 'adaptive.dart';
import 'common.dart';
import 'glass.dart';
import 'meilox_ui.dart';

/// MeiloX 风格的悬浮迷你播放器胶囊（展开高 50dp；内联形态高 60dp），白玻璃、大圆角。
///
/// 性能要点：
/// - 玻璃背景 [LiquidGlass] 静态放置，只有内容区监听播放器状态；播放/暂停、
///   加载指示器等高频变化不会重建或重新绘制玻璃着色器；
/// - 内容区包在独立的 [RepaintBoundary] 中，重绘不会波及外层；
/// - 显示/隐藏与封面标题只监听 [PlayerController.currentListenable]（仅切歌时
///   变化），不跟随进度、歌词行、缓冲状态等通知重建。
class MiniPlayerCapsule extends StatelessWidget {
  const MiniPlayerCapsule({
    super.key,
    this.height = MeiloX.miniPlayerHeight,
    this.inline = 0,
  });

  /// 胶囊高度：展开 50dp；主页滚动收起后的内联形态 60dp（与导航圆钮、搜索圆钮等高）。
  final double height;

  /// 内联紧凑进度 0（展开）→ 1（与导航圆钮、搜索圆钮并排的内联形态）。
  ///
  /// 内联时隐藏下一首按钮与底部进度条，只保留封面、歌名歌手与播放 / 暂停，
  /// 对应 MeiloX 紧凑底栏里的迷你播放器形态。
  final double inline;

  @override
  Widget build(BuildContext context) {
    watchAppTheme(context);
    final player = AppScope.of(context).player;
    final p = inline.clamp(0.0, 1.0).toDouble();
    return ValueListenableBuilder<Song?>(
      valueListenable: player.currentListenable,
      builder: (context, song, _) {
        if (song == null) return const SizedBox.shrink();
        return GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: () => openNowPlaying(context),
          child: SizedBox(
            height: height,
            child: Stack(
              fit: StackFit.expand,
              clipBehavior: Clip.none,
              children: [
                LiquidGlass(
                  borderRadius: BorderRadius.circular(height / 2),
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
                                  style: TextStyle(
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
                          MeiloPlayPauseButton(
                            playing: player.playing,
                            loading: player.loadingTrack,
                            onTap: player.loadingTrack
                                ? null
                                : () => player.toggle(),
                            size: 24,
                          ),
                          // 下一首：收起过程中宽度收窄并淡出（MeiloX 内联播放器只留播放键）。
                          ClipRect(
                            child: Align(
                              alignment: Alignment.centerRight,
                              widthFactor: (1 - p).clamp(0.0, 1.0).toDouble(),
                              child: Opacity(
                                opacity: (1 - p).clamp(0.0, 1.0).toDouble(),
                                child: MeiloSkipButton(
                                  onTap: () => player.next(),
                                  size: 26,
                                ),
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
                if (p < 0.999)
                  Positioned(
                    left: 18,
                    right: 18,
                    bottom: 6,
                    height: 2.5,
                    child: Opacity(
                      opacity: (1 - p).clamp(0.0, 1.0).toDouble(),
                      child: ClipRRect(
                        borderRadius: BorderRadius.circular(2),
                        child: ColoredBox(
                          color: mText.withValues(alpha: 0.12),
                          child: ValueListenableBuilder<Duration>(
                            valueListenable: player.positionListenable,
                            builder: (context, pos, _) {
                              final durMs = player.duration.inMilliseconds;
                              final f = durMs > 0
                                  ? (pos.inMilliseconds / durMs).clamp(0.0, 1.0)
                                  : 0.0;
                              return Align(
                                alignment: Alignment.centerLeft,
                                child: FractionallySizedBox(
                                  widthFactor: f,
                                  heightFactor: 1,
                                  child: ColoredBox(
                                    color: mText.withValues(alpha: 0.72),
                                  ),
                                ),
                              );
                            },
                          ),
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
    watchAppTheme(context);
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
                                    style: TextStyle(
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
                                  MeiloSkipButton(
                                    forward: false,
                                    onTap: player.previous,
                                    size: 24,
                                  ),
                                  MeiloPlayPauseButton(
                                    playing: player.playing,
                                    loading: player.loadingTrack,
                                    onTap: player.loadingTrack
                                        ? null
                                        : () => player.toggle(),
                                    size: 24,
                                  ),
                                  MeiloSkipButton(
                                    onTap: () => player.next(),
                                    size: 24,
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

/// iOS / MeiloX 风格的实心圆角多边形路径。
Path _roundedPolygon(List<Offset> pts, double radius) {
  final path = Path();
  final n = pts.length;
  for (var i = 0; i < n; i++) {
    final cur = pts[i];
    final prev = pts[(i - 1 + n) % n];
    final next = pts[(i + 1) % n];
    var v1 = prev - cur;
    var v2 = next - cur;
    final l1 = v1.distance;
    final l2 = v2.distance;
    if (l1 == 0 || l2 == 0) continue;
    v1 = v1 / l1;
    v2 = v2 / l2;
    final dot = (v1.dx * v2.dx + v1.dy * v2.dy).clamp(-1.0, 1.0).toDouble();
    final angle = math.acos(dot);
    final tanHalf = math.tan(angle / 2);
    var d = tanHalf == 0 ? 0.0 : radius / tanHalf;
    final maxD = math.min(l1, l2) / 2;
    if (d > maxD) d = maxD;
    final p1 = cur + v1 * d;
    final p2 = cur + v2 * d;
    if (i == 0) {
      path.moveTo(p1.dx, p1.dy);
    } else {
      path.lineTo(p1.dx, p1.dy);
    }
    path.quadraticBezierTo(cur.dx, cur.dy, p2.dx, p2.dy);
  }
  path.close();
  return path;
}

/// 绘制 MeiloX（SF Symbols `play.fill` 风格）的实心圆角向右三角。
void _drawPlayGlyph(
  Canvas canvas,
  Offset center,
  double height,
  Paint paint, {
  double? width,
}) {
  final w = width ?? height * 0.82;
  final pts = [
    Offset(center.dx - w / 2, center.dy - height / 2),
    Offset(center.dx + w / 2, center.dy),
    Offset(center.dx - w / 2, center.dy + height / 2),
  ];
  canvas.drawPath(_roundedPolygon(pts, height * 0.15), paint);
}

/// 绘制 MeiloX（SF Symbols `pause.fill` 风格）的两条圆角竖条。
void _drawPauseGlyph(Canvas canvas, Offset center, double size, Paint paint) {
  final h = size * 0.68;
  final barW = size * 0.215;
  final gap = size * 0.15;
  final total = barW * 2 + gap;
  final r = Radius.circular(barW * 0.42);
  final left = center.dx - total / 2;
  canvas.drawRRect(
    RRect.fromRectAndRadius(Rect.fromLTWH(left, center.dy - h / 2, barW, h), r),
    paint,
  );
  canvas.drawRRect(
    RRect.fromRectAndRadius(
      Rect.fromLTWH(left + barW + gap, center.dy - h / 2, barW, h),
      r,
    ),
    paint,
  );
}

/// MeiloX 迷你播放器的播放 / 暂停按钮。
///
/// 图标为自绘的实心圆角三角（播放）与双圆角竖条（暂停）；切换时与 MeiloX 相同：
/// 先在 60ms 内整体缩到 0.3，再于 220ms 内回弹到 1，并交叉淡化新旧图标。
class MeiloPlayPauseButton extends StatefulWidget {
  const MeiloPlayPauseButton({
    super.key,
    required this.playing,
    required this.onTap,
    this.loading = false,
    this.size = 24,
    this.color,
  });

  final bool playing;
  final VoidCallback? onTap;
  final bool loading;
  final double size;

  /// 图标颜色；为空时跟随当前主题文字色。
  final Color? color;

  @override
  State<MeiloPlayPauseButton> createState() => _MeiloPlayPauseButtonState();
}

class _MeiloPlayPauseButtonState extends State<MeiloPlayPauseButton>
    with SingleTickerProviderStateMixin {
  late final AnimationController _ctl = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 280),
    value: 1,
  );
  late bool _from = widget.playing;
  late bool _to = widget.playing;

  @override
  void didUpdateWidget(covariant MeiloPlayPauseButton oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.playing != widget.playing) {
      _from = oldWidget.playing;
      _to = widget.playing;
      _ctl.forward(from: 0);
    }
  }

  @override
  void dispose() {
    _ctl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    watchAppTheme(context);
    watchAppTheme(context);
    final color = widget.color ?? mText;
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: widget.onTap,
      child: SizedBox(
        width: 44,
        height: 44,
        child: Center(
          child: widget.loading
              ? SizedBox(
                  width: 22,
                  height: 22,
                  child: CircularProgressIndicator(
                    strokeWidth: 2.2,
                    color: color,
                  ),
                )
              : AnimatedBuilder(
                  animation: _ctl,
                  builder: (context, _) {
                    final t = _ctl.value;
                    // 0~0.21（约 60ms）缩到 0.3，随后 0.21~1（220ms）回弹到 1。
                    double scale;
                    if (t < 0.21) {
                      scale = 1 - 0.7 * (t / 0.21);
                    } else {
                      final k = (t - 0.21) / 0.79;
                      scale = 0.3 + 0.7 * Curves.easeOutQuad.transform(k);
                    }
                    final fade = (t / 0.3).clamp(0.0, 1.0).toDouble();
                    final same = _from == _to;
                    final box = widget.size + 8;
                    return Transform.scale(
                      scale: scale,
                      child: SizedBox(
                        width: box,
                        height: box,
                        child: Stack(
                          alignment: Alignment.center,
                          children: [
                            if (!same && fade < 1)
                              Opacity(
                                opacity: 1 - fade,
                                child: CustomPaint(
                                  size: Size(box, box),
                                  painter: _MeiloPlayPausePainter(
                                    playing: _from,
                                    color: color,
                                    glyphSize: widget.size,
                                  ),
                                ),
                              ),
                            Opacity(
                              opacity: same ? 1 : fade,
                              child: CustomPaint(
                                size: Size(box, box),
                                painter: _MeiloPlayPausePainter(
                                  playing: _to,
                                  color: color,
                                  glyphSize: widget.size,
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
                    );
                  },
                ),
        ),
      ),
    );
  }
}

class _MeiloPlayPausePainter extends CustomPainter {
  const _MeiloPlayPausePainter({
    required this.playing,
    required this.color,
    required this.glyphSize,
  });

  final bool playing;
  final Color color;
  final double glyphSize;

  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint()
      ..color = color
      ..style = PaintingStyle.fill
      ..isAntiAlias = true;
    final c = Offset(size.width / 2, size.height / 2);
    if (playing) {
      _drawPauseGlyph(canvas, c, glyphSize, paint);
    } else {
      // 三角的光学中心比几何中心略偏左，整体右移 0.75dp。
      _drawPlayGlyph(
        canvas,
        c + const Offset(0.75, 0),
        glyphSize * 0.75,
        paint,
      );
    }
  }

  @override
  bool shouldRepaint(covariant _MeiloPlayPausePainter oldDelegate) =>
      oldDelegate.playing != playing ||
      oldDelegate.color != color ||
      oldDelegate.glyphSize != glyphSize;
}

/// MeiloX 迷你播放器的下一首 / 上一首按钮（两个实心圆角三角）。
///
/// 静止时显示两个三角；点击时按 MeiloX `AppleMusicSkipIcon` 的节奏播放 520ms
/// 滚动动画：右三角滑出淡出、左三角移到右侧、新三角从左侧进入。
/// [forward] 为 false 时水平镜像，用作上一首。
class MeiloSkipButton extends StatefulWidget {
  const MeiloSkipButton({
    super.key,
    required this.onTap,
    this.forward = true,
    this.size = 26,
    this.color,
  });

  final VoidCallback? onTap;
  final bool forward;
  final double size;

  /// 图标颜色；为空时跟随当前主题文字色。
  final Color? color;

  @override
  State<MeiloSkipButton> createState() => _MeiloSkipButtonState();
}

class _MeiloSkipButtonState extends State<MeiloSkipButton>
    with SingleTickerProviderStateMixin {
  late final AnimationController _ctl = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 520),
  );

  @override
  void dispose() {
    _ctl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    watchAppTheme(context);
    watchAppTheme(context);
    final color = widget.color ?? mText;
    final onTap = widget.onTap;
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: onTap == null
          ? null
          : () {
              _ctl.forward(from: 0);
              onTap();
            },
      child: SizedBox(
        width: 44,
        height: 44,
        child: Center(
          child: AnimatedBuilder(
            animation: _ctl,
            builder: (context, _) => Transform.scale(
              scaleX: widget.forward ? 1 : -1,
              child: CustomPaint(
                size: Size(widget.size, widget.size),
                painter: _MeiloSkipPainter(
                  progress: _ctl.value,
                  color: color,
                  size: widget.size,
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _MeiloSkipPainter extends CustomPainter {
  const _MeiloSkipPainter({
    required this.progress,
    required this.color,
    required this.size,
  });

  final double progress;
  final Color color;
  final double size;

  @override
  void paint(Canvas canvas, Size box) {
    final t = progress.clamp(0.0, 1.0).toDouble();
    final center = Offset(box.width / 2, box.height / 2);
    // 静止时两枚三角的中心间距（对应 MeiloX 19.32/44 的比例）。
    final spacing = size * (19.32 / 44);
    final triH = size * 0.56;
    final triW = triH * 0.76;

    void drawTri(double pos, double scale, double alpha) {
      if (alpha <= 0.01 || scale <= 0.02) return;
      final paint = Paint()
        ..color = color.withValues(alpha: color.a * alpha)
        ..style = PaintingStyle.fill
        ..isAntiAlias = true;
      final cx = center.dx + (pos - 0.5) * spacing;
      canvas.save();
      canvas.translate(cx, center.dy);
      canvas.scale(scale);
      _drawPlayGlyph(canvas, Offset.zero, triH, paint, width: triW);
      canvas.restore();
    }

    // 进入：从左侧 -0.5 进入并放大淡入（前 75%）。
    final inT = ((t - 0.04) / 0.72).clamp(0.0, 1.0).toDouble();
    final inPos = -0.5 + 0.5 * Curves.easeOutCubic.transform(inT);
    final inScale = 0.25 + 0.75 * Curves.easeOut.transform(inT);
    final inAlpha = (inT / 0.42).clamp(0.0, 1.0).toDouble();
    // 中间：从 0 快速滑到 1（先快后慢，带轻微回弹）。
    final mvPos = Curves.easeOutQuart.transform(t);
    // 退出：前 19% 从 1 滑到 1.36 并缩小淡出。
    final exT = (t / 0.19).clamp(0.0, 1.0).toDouble();
    final exPos = 1 + 0.36 * Curves.easeOut.transform(exT);
    final exScale = 1 - 0.75 * exT;
    final exAlpha = 1 - exT;

    drawTri(inPos, inScale, inAlpha);
    drawTri(mvPos, 1.0, 1.0);
    drawTri(exPos, exScale, exAlpha);
  }

  @override
  bool shouldRepaint(covariant _MeiloSkipPainter oldDelegate) =>
      oldDelegate.progress != progress ||
      oldDelegate.color != color ||
      oldDelegate.size != size;
}

/// 独立页面底部使用的悬浮迷你播放器（左右 20dp 边距）。
class MiniPlayer extends StatelessWidget {
  const MiniPlayer({super.key, this.safeBottom = false});

  /// 单独作为页面底栏使用时，为系统手势条留出底部安全距离。
  final bool safeBottom;

  @override
  Widget build(BuildContext context) {
    watchAppTheme(context);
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
