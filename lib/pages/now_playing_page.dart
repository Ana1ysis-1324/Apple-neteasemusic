import 'dart:math';
import 'dart:ui' show ImageFilter;

import 'package:flutter/gestures.dart' show DragStartBehavior;
import 'package:flutter/material.dart' hide RepeatMode;

import '../app_scope.dart';
import '../models.dart';
import '../player/player_controller.dart';
import '../theme.dart';
import '../widgets/common.dart';
import '../widgets/lyrics_view.dart';
import '../widgets/player_icons.dart';

void openNowPlaying(BuildContext context) {
  Navigator.of(context).push(
    PageRouteBuilder(
      opaque: true,
      transitionDuration: const Duration(milliseconds: 340),
      reverseTransitionDuration: const Duration(milliseconds: 280),
      pageBuilder: (_, __, ___) => const NowPlayingPage(),
      transitionsBuilder: (_, anim, __, child) => SlideTransition(
        position: Tween<Offset>(begin: const Offset(0, 1), end: Offset.zero)
            .animate(
              CurvedAnimation(
                parent: anim,
                curve: Curves.easeOutCubic,
                reverseCurve: Curves.easeInCubic,
              ),
            ),
        child: child,
      ),
    ),
  );
}

/// 播放页的三种页面：封面 / 歌词 / 播放队列（对应底部工具栏三个图标）
enum _PlayerPage { cover, lyrics, queue }

class NowPlayingPage extends StatefulWidget {
  const NowPlayingPage({super.key});

  @override
  State<NowPlayingPage> createState() => _NowPlayingPageState();
}

class _NowPlayingPageState extends State<NowPlayingPage> {
  _PlayerPage _page = _PlayerPage.cover;

  /// 拖动进度条时的预览位置（毫秒）；null 表示未在拖动
  double? _dragMs;
  int _durMs = 0;

  void _togglePage(_PlayerPage page) {
    setState(() {
      _page = _page == page ? _PlayerPage.cover : page;
    });
  }

  void _previewSeek(double fraction) {
    if (_durMs <= 0) return;
    setState(() => _dragMs = fraction.clamp(0.0, 1.0) * _durMs);
  }

  void _commitSeek(PlayerController player) {
    final ms = _dragMs;
    if (ms == null) return;
    if (_durMs > 0) {
      player.seek(Duration(milliseconds: ms.round()));
    }
    setState(() => _dragMs = null);
  }

  void _cancelSeek() {
    if (_dragMs != null) setState(() => _dragMs = null);
  }

  @override
  Widget build(BuildContext context) {
    final player = AppScope.of(context).player;
    return ListenableBuilder(
      listenable: player,
      builder: (context, _) {
        final song = player.current;
        if (song == null) {
          return Scaffold(
            backgroundColor: kBg,
            body: Center(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  const Icon(Icons.music_note_rounded, size: 54, color: kSub2),
                  const SizedBox(height: 14),
                  const Text(
                    '还没有播放中的歌曲',
                    style: TextStyle(fontSize: 17, fontWeight: FontWeight.w600),
                  ),
                  const SizedBox(height: 18),
                  AppButton(
                    label: '返回',
                    onTap: () => Navigator.of(context).maybePop(),
                  ),
                ],
              ),
            ),
          );
        }

        final durMs = player.duration.inMilliseconds;
        _durMs = durMs;
        final liveProgress = durMs > 0
            ? (player.position.inMilliseconds / durMs).clamp(0.0, 1.0)
            : 0.0;
        final dragging = _dragMs != null && durMs > 0;
        final fraction = dragging
            ? (_dragMs! / durMs).clamp(0.0, 1.0).toDouble()
            : liveProgress;
        final pos = dragging
            ? Duration(milliseconds: _dragMs!.round())
            : player.position;
        final remainMs = max(
          0,
          (durMs > 0 ? durMs : 0) -
              (dragging ? _dragMs!.round() : player.position.inMilliseconds),
        );

        return Scaffold(
          backgroundColor: kBg,
          body: Stack(
            fit: StackFit.expand,
            children: [
              Positioned.fill(child: _AmbientBackground(cover: song.cover)),
              SafeArea(
                child: Column(
                  children: [
                    _Handle(
                      onClose: () => Navigator.of(context).maybePop(),
                    ),
                    AnimatedSize(
                      duration: const Duration(milliseconds: 240),
                      curve: Curves.easeOutCubic,
                      alignment: Alignment.topCenter,
                      child: _page == _PlayerPage.cover
                          ? const SizedBox(width: double.infinity, height: 0)
                          : _header(player, song),
                    ),
                    Expanded(
                      child: AnimatedSwitcher(
                        duration: const Duration(milliseconds: 240),
                        switchInCurve: Curves.easeOut,
                        switchOutCurve: Curves.easeIn,
                        child: SizedBox.expand(
                          key: ValueKey(_page),
                          child: _bodyFor(player, song),
                        ),
                      ),
                    ),
                    _bottomSection(
                      player,
                      fraction: fraction,
                      dragging: dragging,
                      pos: pos,
                      durMs: durMs,
                      remainMs: remainMs,
                    ),
                  ],
                ),
              ),
            ],
          ),
        );
      },
    );
  }

  Widget _bodyFor(PlayerController player, Song song) {
    switch (_page) {
      case _PlayerPage.cover:
        return _coverBody(player, song);
      case _PlayerPage.lyrics:
        return _lyricsBody(player, song);
      case _PlayerPage.queue:
        return _queueBody(player);
    }
  }

  /* ---------------------------- 顶部：拖拽条与信息栏 ---------------------------- */

  Widget _header(PlayerController player, Song song) {
    final liked = player.isLiked(song.id);
    return Padding(
      padding: const EdgeInsets.fromLTRB(26, 10, 14, 8),
      child: Row(
        children: [
          GestureDetector(
            onTap: () => setState(() => _page = _PlayerPage.cover),
            child: NetImage(
              url: song.cover,
              width: 66,
              height: 66,
              radius: 10,
              requestSize: 200,
              placeholderIconSize: 20,
            ),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  song.name,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    fontSize: 16,
                    height: 1.25,
                    fontWeight: FontWeight.w700,
                    letterSpacing: -0.1,
                  ),
                ),
                const SizedBox(height: 1),
                Text(
                  song.artistsText,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 15,
                    height: 1.25,
                    fontWeight: FontWeight.w400,
                    color: Colors.white.withValues(alpha: 0.72),
                  ),
                ),
              ],
            ),
          ),
          _HeaderAction(
            icon: liked ? Icons.star_rounded : Icons.star_border_rounded,
            tooltip: '喜欢',
            onTap: player.toggleLike,
          ),
          const SizedBox(width: 2),
          _HeaderAction(
            icon: Icons.more_horiz_rounded,
            tooltip: '播放队列',
            onTap: () => _togglePage(_PlayerPage.queue),
          ),
        ],
      ),
    );
  }

  /* ---------------------------- 封面页 ---------------------------- */

  Widget _coverBody(PlayerController player, Song song) {
    final liked = player.isLiked(song.id);
    return Column(
      children: [
        Expanded(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(26, 10, 26, 18),
            child: LayoutBuilder(
              builder: (context, c) {
                final s = min(c.maxWidth, c.maxHeight).clamp(140.0, 440.0);
                return Center(
                  child: GestureDetector(
                    onTap: () => setState(() => _page = _PlayerPage.lyrics),
                    child: Container(
                      width: s,
                      height: s,
                      decoration: BoxDecoration(
                        borderRadius: BorderRadius.circular(12),
                        boxShadow: [
                          BoxShadow(
                            color: Colors.black.withValues(alpha: 0.45),
                            blurRadius: 34,
                            offset: const Offset(0, 16),
                          ),
                        ],
                      ),
                      child: NetImage(
                        url: song.cover,
                        radius: 12,
                        requestSize: 600,
                        placeholderIconSize: 46,
                      ),
                    ),
                  ),
                );
              },
            ),
          ),
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(28, 0, 14, 14),
          child: Row(
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      song.name,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        fontSize: 18,
                        height: 1.25,
                        fontWeight: FontWeight.w700,
                        letterSpacing: -0.1,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      song.artistsText,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 17,
                        height: 1.25,
                        fontWeight: FontWeight.w400,
                        color: Colors.white.withValues(alpha: 0.76),
                      ),
                    ),
                  ],
                ),
              ),
              _HeaderAction(
                icon: liked ? Icons.star_rounded : Icons.star_border_rounded,
                tooltip: '喜欢',
                onTap: player.toggleLike,
              ),
              const SizedBox(width: 2),
              _HeaderAction(
                icon: Icons.more_horiz_rounded,
                tooltip: '播放队列',
                onTap: () => _togglePage(_PlayerPage.queue),
              ),
            ],
          ),
        ),
      ],
    );
  }

  /* ---------------------------- 歌词页 ---------------------------- */

  Widget _lyricsBody(PlayerController player, Song song) {
    if (player.lyricLoading && player.lyrics.isEmpty) {
      return Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            SizedBox(
              width: 24,
              height: 24,
              child: CircularProgressIndicator(
                strokeWidth: 2.4,
                color: Colors.white.withValues(alpha: 0.6),
              ),
            ),
            const SizedBox(height: 14),
            Text(
              '正在加载歌词…',
              style: TextStyle(
                fontSize: 14,
                color: Colors.white.withValues(alpha: 0.6),
              ),
            ),
          ],
        ),
      );
    }
    if (player.lyrics.isEmpty) {
      return Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              Icons.lyrics_rounded,
              size: 42,
              color: Colors.white.withValues(alpha: 0.3),
            ),
            const SizedBox(height: 14),
            const Text(
              '暂无歌词',
              style: TextStyle(fontSize: 20, fontWeight: FontWeight.w700),
            ),
            const SizedBox(height: 6),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 32),
              child: Text(
                '${song.name} · ${song.artistsText}',
                textAlign: TextAlign.center,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: 13,
                  color: Colors.white.withValues(alpha: 0.55),
                ),
              ),
            ),
          ],
        ),
      );
    }
    return AppleLyricsView(
      key: ValueKey('lyrics-${song.id}'),
      lines: player.lyrics,
      activeIndex: player.lyricIndex,
      onSeek: player.seek,
    );
  }

  /* ---------------------------- 播放队列页 ---------------------------- */

  Widget _queueBody(PlayerController player) {
    final queue = player.queue;
    final start = player.index < 0 ? 0 : player.index.clamp(0, queue.length - 1);
    final count = queue.length - start;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(28, 14, 28, 2),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Text(
                '继续播放',
                style: TextStyle(
                  fontSize: 17,
                  fontWeight: FontWeight.w700,
                  letterSpacing: -0.1,
                ),
              ),
              const SizedBox(height: 2),
              Text(
                '来自 播放队列 · 剩余 $count 首',
                style: TextStyle(
                  fontSize: 12.5,
                  fontWeight: FontWeight.w400,
                  color: Colors.white.withValues(alpha: 0.52),
                ),
              ),
            ],
          ),
        ),
        Expanded(
          child: ListView.builder(
            padding: const EdgeInsets.only(top: 8, bottom: 6),
            itemCount: count,
            itemBuilder: (context, j) {
              final i = start + j;
              final s = queue[i];
              final current = i == player.index;
              return InkWell(
                onTap: current
                    ? null
                    : () => player.playQueue(player.queue, start: i),
                splashFactory: NoSplash.splashFactory,
                highlightColor: Colors.white.withValues(alpha: 0.06),
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 26, vertical: 7),
                  child: Row(
                    children: [
                      NetImage(
                        url: s.cover,
                        width: 44,
                        height: 44,
                        radius: 6,
                        requestSize: 160,
                        placeholderIconSize: 16,
                      ),
                      const SizedBox(width: 12),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Text(
                              s.name,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                fontSize: 15,
                                height: 1.3,
                                fontWeight: current ? FontWeight.w700 : FontWeight.w500,
                                color: Colors.white.withValues(
                                  alpha: current ? 0.96 : 0.88,
                                ),
                              ),
                            ),
                            const SizedBox(height: 1),
                            Text(
                              s.artistsText,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                fontSize: 12.5,
                                height: 1.3,
                                color: Colors.white.withValues(alpha: 0.52),
                              ),
                            ),
                          ],
                        ),
                      ),
                      const SizedBox(width: 10),
                      Icon(
                        Icons.menu_rounded,
                        size: 22,
                        color: Colors.white.withValues(alpha: 0.38),
                      ),
                    ],
                  ),
                ),
              );
            },
          ),
        ),
      ],
    );
  }

  /* ---------------------------- 底部：进度条、音质、控制、工具栏 ---------------------------- */

  Widget _bottomSection(
    PlayerController player, {
    required double fraction,
    required bool dragging,
    required Duration pos,
    required int durMs,
    required int remainMs,
  }) {
    const timeStyle = TextStyle(
      fontSize: 15,
      fontWeight: FontWeight.w600,
      color: Color(0xEBFFFFFF),
      height: 1.2,
      letterSpacing: 0.1,
      fontFeatures: [FontFeature.tabularFigures()],
    );
    final rightTime = durMs > 0
        ? '-${fmtTime(Duration(milliseconds: remainMs))}'
        : '-${fmtTime(player.duration)}';
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(28, 8, 28, 0),
          child: _SeekBar(
            fraction: fraction,
            dragging: dragging,
            onPreview: _previewSeek,
            onCommit: () => _commitSeek(player),
            onCancel: _cancelSeek,
          ),
        ),
        const SizedBox(height: 4),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 28),
          child: SizedBox(
            height: 24,
            child: Stack(
              alignment: Alignment.center,
              children: [
                Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    Text(fmtTime(pos), style: timeStyle),
                    Text(rightTime, style: timeStyle),
                  ],
                ),
                _QualityChip(label: player.qualityLabel),
              ],
            ),
          ),
        ),
        const SizedBox(height: 22),
        _controls(player),
        const SizedBox(height: 66),
        _toolbar(player),
        const SizedBox(height: 12),
      ],
    );
  }

  Widget _controls(PlayerController player) {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 62),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: [
          _PressButton(
            tooltip: '上一首',
            onTap: player.previous,
            child: const AppleGlyph(kind: AppleGlyphKind.skipBack, size: 54),
          ),
          _PressButton(
            tooltip: player.playing ? '暂停' : '播放',
            onTap: player.toggle,
            child: SizedBox(
              width: 76,
              height: 76,
              child: Center(
                child: AnimatedSwitcher(
                  duration: const Duration(milliseconds: 180),
                  switchInCurve: Curves.easeOutCubic,
                  switchOutCurve: Curves.easeInCubic,
                  transitionBuilder: (child, anim) => FadeTransition(
                    opacity: anim,
                    child: ScaleTransition(
                      scale: Tween<double>(begin: 0.55, end: 1).animate(anim),
                      child: child,
                    ),
                  ),
                  child: player.loadingTrack
                      ? const SizedBox(
                          key: ValueKey('loading'),
                          width: 28,
                          height: 28,
                          child: CircularProgressIndicator(
                            strokeWidth: 2.6,
                            color: Colors.white,
                          ),
                        )
                      : AppleGlyph(
                          key: ValueKey(player.playing ? 'pause' : 'play'),
                          kind: player.playing
                              ? AppleGlyphKind.pause
                              : AppleGlyphKind.play,
                          size: 46,
                        ),
                ),
              ),
            ),
          ),
          _PressButton(
            tooltip: '下一首',
            onTap: player.next,
            child: const AppleGlyph(kind: AppleGlyphKind.skipForward, size: 54),
          ),
        ],
      ),
    );
  }

  Widget _toolbar(PlayerController player) {
    final lyricsActive = _page == _PlayerPage.lyrics;
    final queueActive = _page == _PlayerPage.queue;
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 40),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: [
          _ToolbarButton(
            active: lyricsActive,
            tooltip: '歌词',
            onTap: () => _togglePage(_PlayerPage.lyrics),
            child: AppleGlyph(
              kind: lyricsActive ? AppleGlyphKind.quoteFilled : AppleGlyphKind.quote,
              size: 24,
            ),
          ),
          _ToolbarButton(
            active: false,
            tooltip: '随机播放',
            onTap: player.toggleShuffle,
            child: Icon(
              Icons.shuffle_rounded,
              size: 24,
              color: player.shuffle ? kAccent : Colors.white.withValues(alpha: 0.92),
            ),
          ),
          _ToolbarButton(
            active: queueActive,
            tooltip: '播放队列',
            onTap: () => _togglePage(_PlayerPage.queue),
            child: const AppleGlyph(kind: AppleGlyphKind.queue, size: 24),
          ),
        ],
      ),
    );
  }
}

/* ============================ 小组件 ============================ */

class _Handle extends StatelessWidget {
  const _Handle({required this.onClose});

  final VoidCallback onClose;

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: onClose,
      onVerticalDragEnd: (d) {
        if ((d.primaryVelocity ?? 0) > 260) onClose();
      },
      child: SizedBox(
        height: 32,
        width: double.infinity,
        child: Center(
          child: Container(
            width: 48,
            height: 4,
            decoration: BoxDecoration(
              color: Colors.white.withValues(alpha: 0.32),
              borderRadius: BorderRadius.circular(2),
            ),
          ),
        ),
      ),
    );
  }
}

class _HeaderAction extends StatelessWidget {
  const _HeaderAction({
    required this.icon,
    required this.onTap,
    this.tooltip,
  });

  final IconData icon;
  final VoidCallback onTap;
  final String? tooltip;

  @override
  Widget build(BuildContext context) {
    final btn = GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: onTap,
      child: SizedBox(
        width: 42,
        height: 42,
        child: Icon(icon, size: 26, color: Colors.white),
      ),
    );
    if (tooltip == null) return btn;
    return Tooltip(message: tooltip!, child: btn);
  }
}

/// 按下时轻微缩小的点击区域（控制按钮与工具栏用）
class _PressButton extends StatefulWidget {
  const _PressButton({
    required this.child,
    required this.onTap,
    this.tooltip,
  });

  final Widget child;
  final VoidCallback? onTap;
  final String? tooltip;

  @override
  State<_PressButton> createState() => _PressButtonState();
}

class _PressButtonState extends State<_PressButton> {
  bool _down = false;

  @override
  Widget build(BuildContext context) {
    Widget child = GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTapDown: (_) => setState(() => _down = true),
      onTapUp: (_) => setState(() => _down = false),
      onTapCancel: () => setState(() => _down = false),
      onTap: widget.onTap,
      child: AnimatedScale(
        scale: _down ? 0.88 : 1.0,
        duration: const Duration(milliseconds: 110),
        curve: Curves.easeOut,
        child: SizedBox(
          width: 76,
          height: 76,
          child: Center(child: widget.child),
        ),
      ),
    );
    if (widget.tooltip != null) {
      child = Tooltip(message: widget.tooltip!, child: child);
    }
    return child;
  }
}

class _ToolbarButton extends StatelessWidget {
  const _ToolbarButton({
    required this.child,
    required this.onTap,
    this.active = false,
    this.tooltip,
  });

  final Widget child;
  final VoidCallback onTap;
  final bool active;
  final String? tooltip;

  @override
  Widget build(BuildContext context) {
    Widget btn = GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: onTap,
      child: SizedBox(
        width: 48,
        height: 48,
        child: Center(
          child: AnimatedContainer(
            duration: const Duration(milliseconds: 180),
            curve: Curves.easeOut,
            width: 36,
            height: 36,
            decoration: BoxDecoration(
              color: active
                  ? Colors.white.withValues(alpha: 0.16)
                  : Colors.transparent,
              shape: BoxShape.circle,
            ),
            alignment: Alignment.center,
            child: child,
          ),
        ),
      ),
    );
    if (tooltip != null) btn = Tooltip(message: tooltip!, child: btn);
    return btn;
  }
}

class _QualityChip extends StatelessWidget {
  const _QualityChip({required this.label});

  final String label;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
      decoration: BoxDecoration(
        color: Colors.white.withValues(alpha: 0.09),
        borderRadius: BorderRadius.circular(7),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(
            Icons.graphic_eq_rounded,
            size: 14,
            color: Colors.white.withValues(alpha: 0.68),
          ),
          const SizedBox(width: 4),
          Text(
            label,
            style: TextStyle(
              fontSize: 14,
              height: 1.15,
              fontWeight: FontWeight.w500,
              letterSpacing: 0.1,
              color: Colors.white.withValues(alpha: 0.74),
            ),
          ),
        ],
      ),
    );
  }
}

/// 无滑块的原生风格进度条：拖动时轨道加粗，松手才真正 seek
class _SeekBar extends StatelessWidget {
  const _SeekBar({
    required this.fraction,
    required this.dragging,
    required this.onPreview,
    required this.onCommit,
    required this.onCancel,
  });

  final double fraction;
  final bool dragging;
  final ValueChanged<double> onPreview;
  final VoidCallback onCommit;
  final VoidCallback onCancel;

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, c) {
        final w = c.maxWidth;
        double pos(Offset p) => (p.dx / w).clamp(0.0, 1.0).toDouble();
        return GestureDetector(
          behavior: HitTestBehavior.opaque,
          dragStartBehavior: DragStartBehavior.down,
          onTapDown: (d) => onPreview(pos(d.localPosition)),
          onTapUp: (_) => onCommit(),
          onTapCancel: onCancel,
          onHorizontalDragStart: (d) => onPreview(pos(d.localPosition)),
          onHorizontalDragUpdate: (d) => onPreview(pos(d.localPosition)),
          onHorizontalDragEnd: (_) => onCommit(),
          onHorizontalDragCancel: onCancel,
          child: SizedBox(
            height: 26,
            child: Center(
              child: CustomPaint(
                size: Size(w, dragging ? 10 : 6.5),
                painter: _SeekPainter(fraction),
              ),
            ),
          ),
        );
      },
    );
  }
}

class _SeekPainter extends CustomPainter {
  const _SeekPainter(this.fraction);

  final double fraction;

  @override
  void paint(Canvas canvas, Size size) {
    final h = size.height;
    final r = Radius.circular(h / 2);
    final rect = Offset.zero & size;
    final rr = RRect.fromRectAndRadius(rect, r);
    canvas.save();
    canvas.clipRRect(rr);
    canvas.drawRect(
      rect,
      Paint()..color = Colors.white.withValues(alpha: 0.42),
    );
    final activeW = size.width * fraction.clamp(0.0, 1.0);
    if (activeW > 0) {
      canvas.drawRect(
        Rect.fromLTWH(0, 0, activeW, h),
        Paint()..color = Colors.white,
      );
    }
    canvas.restore();
  }

  @override
  bool shouldRepaint(covariant _SeekPainter oldDelegate) =>
      oldDelegate.fraction != fraction;
}

/* ============================ 动态模糊背景 ============================ */

class _AmbientBackground extends StatelessWidget {
  const _AmbientBackground({required this.cover});

  final String cover;

  // 略微提高封面饱和度，让模糊背景更接近 Apple Music 的专辑色调
  static const ColorFilter _saturation = ColorFilter.matrix(<double>[
    1.08,
    -0.08,
    -0.01,
    0,
    0,
    -0.02,
    1.04,
    -0.02,
    0,
    0,
    -0.02,
    -0.08,
    1.10,
    0,
    0,
    0,
    0,
    0,
    1,
    0,
  ]);

  @override
  Widget build(BuildContext context) {
    return RepaintBoundary(
      child: Stack(
        fit: StackFit.expand,
        children: [
          if (cover.isNotEmpty)
            ColorFiltered(
              colorFilter: _saturation,
              child: ImageFiltered(
                imageFilter: ImageFilter.blur(sigmaX: 72, sigmaY: 72),
                child: Transform.scale(
                  scale: 1.45,
                  child: NetImage(
                    url: cover,
                    requestSize: 200,
                    placeholderIconSize: 0,
                  ),
                ),
              ),
            ),
          const DecoratedBox(
            decoration: BoxDecoration(
              gradient: LinearGradient(
                begin: Alignment.topCenter,
                end: Alignment.bottomCenter,
                colors: [
                  Color(0x66000000),
                  Color(0x4D000000),
                  Color(0x47000000),
                  Color(0x8F000000),
                  Color(0xE6000000),
                ],
                stops: [0.0, 0.22, 0.55, 0.82, 1.0],
              ),
            ),
          ),
        ],
      ),
    );
  }
}
