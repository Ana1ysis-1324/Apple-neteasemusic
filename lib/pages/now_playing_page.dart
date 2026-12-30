import 'dart:async';
import 'dart:math';

import 'package:flutter/gestures.dart' show DragStartBehavior;
import 'package:flutter/material.dart' hide RepeatMode;

import '../app_scope.dart';
import '../models.dart';
import '../perf_mode.dart';
import '../player/player_controller.dart';
import '../theme.dart';
import '../widgets/adaptive.dart';
import '../widgets/common.dart';
import '../widgets/cover_palette.dart';
import '../widgets/lyrics_view.dart';
import '../widgets/now_playing_actions.dart';
import '../widgets/player_icons.dart';

void openNowPlaying(BuildContext context) {
  applyPlayerSystemUi();
  Navigator.of(context)
      .push(
        PageRouteBuilder(
          opaque: true,
          transitionDuration: const Duration(milliseconds: 340),
          reverseTransitionDuration: const Duration(milliseconds: 280),
          pageBuilder: (_, __, ___) {
            return Theme(data: buildAppTheme(), child: const NowPlayingPage());
          },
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
      )
      .whenComplete(applySystemUi);
}

/// 播放页的三种页面：封面 / 歌词 / 播放队列（对应底部工具栏三个图标）
enum _PlayerPage { cover, lyrics, queue }

/// 平板横屏右侧面板显示的内容：歌词 / 播放队列。
enum _TabletPane { lyrics, queue }

/// 尺寸常量，对齐 MeiloX `AppleMusicDimensions` / 各组件实测值（单位 dp）
class _Dims {
  static const double artworkInset = 26;
  static const double albumInfoInset = 28;
  static const double headerInset = 28.5;
  static const double headerSize = 68;
  static const double headerCorner = 10;
  static const double headerTopInset = 42;
  static const double handleTopInset = 18;
  static const double handleWidth = 58;
  static const double handleHeight = 4;
  static const double controlsGap = 34;
  static const double toolbarHorizontal = 24;
  static const double lyricViewportGap = 2;
  static const double lyricTopFade = 60;

  /// 底部控制区固定高度（不含底部安全区）：42 + 34 + 64 + 34 + (16 + 48) + 16
  static const double footerBase = 254;
}

/// 播放页尺寸度量：大屏常规布局与紧凑布局（矮屏 / 窄屏老播放器，如 320×480、
/// 320×533）各一套参数。
///
/// 触发条件：逻辑宽度 < 360dp 或逻辑高度 < 640dp。紧凑布局压缩顶栏高度、
/// 顶栏与底部控制区的间距和图标尺寸，把空间让给歌词；歌词字号在
/// [AppleLyricsView] 内另按可用宽度自适应。
class _PlayMetrics {
  const _PlayMetrics({
    required this.compact,
    required this.handleTop,
    required this.headerTop,
    required this.headerSize,
    required this.headerInset,
    required this.controlsGap,
    required this.transportH,
    required this.transportGlyph,
    required this.toolbarSize,
    required this.toolbarGlyph,
    required this.afterTransportGap,
    required this.beforeToolbarGap,
    required this.footerBottomGap,
    required this.footerHeight,
  });

  final bool compact;

  /// 拖拽条距安全区顶部的内缩。
  final double handleTop;

  /// 顶栏距安全区顶部、顶栏高度与左右内缩。
  final double headerTop;
  final double headerSize;
  final double headerInset;

  /// 进度条 → 播放控制行的间距。
  final double controlsGap;

  /// 播放控制行高度 / 圆形触区直径 / 图标尺寸。
  final double transportH;
  final double transportGlyph;

  /// 底部工具栏按钮触区与图标尺寸。
  final double toolbarSize;
  final double toolbarGlyph;

  /// 播放控制行 → 工具栏的间距、工具栏前的额外留白、底部安全区上方间距。
  final double afterTransportGap;
  final double beforeToolbarGap;
  final double footerBottomGap;

  /// 底部控制区固定高度（不含 safeBottom），必须与 [_Footer] 内各段之和一致。
  final double footerHeight;

  static const _PlayMetrics regular = _PlayMetrics(
    compact: false,
    handleTop: _Dims.handleTopInset,
    headerTop: _Dims.headerTopInset,
    headerSize: _Dims.headerSize,
    headerInset: _Dims.headerInset,
    controlsGap: _Dims.controlsGap,
    transportH: 64,
    transportGlyph: 44,
    toolbarSize: 48,
    toolbarGlyph: 24,
    afterTransportGap: _Dims.controlsGap,
    beforeToolbarGap: 16,
    footerBottomGap: 16,
    // 42 + 34 + 64 + 34 + 16 + 48 + 16
    footerHeight: _Dims.footerBase,
  );

  static const _PlayMetrics compactMetrics = _PlayMetrics(
    compact: true,
    handleTop: 12,
    headerTop: 30,
    headerSize: 52,
    headerInset: 16,
    controlsGap: 14,
    transportH: 52,
    transportGlyph: 36,
    toolbarSize: 40,
    toolbarGlyph: 21,
    afterTransportGap: 12,
    beforeToolbarGap: 4,
    footerBottomGap: 8,
    // 42 + 14 + 52 + 12 + 4 + 40 + 8
    footerHeight: 172,
  );

  factory _PlayMetrics.of(BuildContext context) {
    final s = MediaQuery.sizeOf(context);
    return (s.width < 360 || s.height < 640)
        ? compactMetrics
        : regular;
  }
}

class NowPlayingPage extends StatefulWidget {
  const NowPlayingPage({super.key});

  @override
  State<NowPlayingPage> createState() => _NowPlayingPageState();
}

class _NowPlayingPageState extends State<NowPlayingPage> {
  _PlayerPage _page = _PlayerPage.cover;
  _TabletPane _tabletPane = _TabletPane.lyrics;

  /// 歌词页的控件显隐：沉浸式歌词时隐藏底部进度/控制/工具栏
  bool _controlsVisible = true;
  Timer? _hideTimer;

  PlayerController? _player;
  bool _wasPlaying = false;

  /// 拖动进度条时的预览位置（毫秒）；null 表示未在拖动。
  ///
  /// 用 ValueNotifier 而不是 setState：拖动过程中只有进度条自身重建，
  /// 不会让整页（封面 / 背景模糊 / 歌词）跟着每一帧重建。
  final ValueNotifier<double?> _dragMs = ValueNotifier<double?>(null);

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final p = AppScope.of(context).player;
    if (!identical(p, _player)) {
      _player?.removeListener(_onPlayerChanged);
      _player = p;
      _wasPlaying = p.playing;
      p.addListener(_onPlayerChanged);
      _restartAutoHide();
    }
  }

  @override
  void dispose() {
    _hideTimer?.cancel();
    _player?.removeListener(_onPlayerChanged);
    _dragMs.dispose();
    super.dispose();
  }

  void _onPlayerChanged() {
    final p = _player;
    if (p == null || !mounted) return;
    if (p.playing == _wasPlaying) return;
    _wasPlaying = p.playing;
    if (_page != _PlayerPage.lyrics) return;
    if (p.playing) {
      if (_controlsVisible) _restartAutoHide();
    } else {
      _hideTimer?.cancel();
      // 暂停时把控制栏带回来，方便继续播放
      if (!_controlsVisible) setState(() => _controlsVisible = true);
    }
  }

  /// 歌词页播放中 5 秒无操作后自动收起控件（对齐 MeiloX `PlayerLyricsControlsAutoHide`）
  void _restartAutoHide() {
    _hideTimer?.cancel();
    final p = _player;
    if (p == null) return;
    if (_page != _PlayerPage.lyrics || !_controlsVisible || !p.playing) return;
    _hideTimer = Timer(const Duration(seconds: 5), () {
      if (!mounted) return;
      if (_page == _PlayerPage.lyrics &&
          _controlsVisible &&
          (_player?.playing ?? false)) {
        setState(() => _controlsVisible = false);
      }
    });
  }

  void _showControls() {
    if (!_controlsVisible) setState(() => _controlsVisible = true);
    _restartAutoHide();
  }

  void _hideControls() {
    _hideTimer?.cancel();
    if (_controlsVisible) setState(() => _controlsVisible = false);
  }

  void _goPage(_PlayerPage page) {
    if (_page == page) return;
    setState(() {
      _page = page;
      if (page == _PlayerPage.lyrics) _controlsVisible = true;
    });
    _restartAutoHide();
  }

  void _togglePage(_PlayerPage page) {
    if (_page == page) {
      _goPage(_PlayerPage.cover);
    } else {
      _goPage(page);
    }
  }

  /// 「…」按钮：打开 MeiloX 风格的「更多操作」弹层（添加到歌单 / 队列 / 下载 / 分享 / 信息 / 删除）。
  Future<void> _openMoreActions(PlayerController player, Song song) async {
    await showNowPlayingActions(
      context,
      song: song,
      onOpenQueue: () {
        if (!mounted) return;
        if (usesTabletWide(context)) {
          if (_tabletPane != _TabletPane.queue) {
            setState(() => _tabletPane = _TabletPane.queue);
          }
        } else if (_page != _PlayerPage.queue) {
          _goPage(_PlayerPage.queue);
        }
      },
    );
  }

  void _previewSeek(double fraction) {
    final durMs = _player?.duration.inMilliseconds ?? 0;
    if (durMs <= 0) return;
    _dragMs.value = fraction.clamp(0.0, 1.0) * durMs;
  }

  void _commitSeek(PlayerController player) {
    final ms = _dragMs.value;
    if (ms == null) return;
    if (player.duration.inMilliseconds > 0) {
      player.seek(Duration(milliseconds: ms.round()));
    }
    _dragMs.value = null;
  }

  void _cancelSeek() {
    _dragMs.value = null;
  }

  @override
  Widget build(BuildContext context) {
    watchPerfMode(context);
    final player = AppScope.of(context).player;
    final mq = MediaQuery.of(context);
    final safeTop = mq.padding.top;
    final safeBottom = mq.padding.bottom;
    final m = _PlayMetrics.of(context);
    final footerH = m.footerHeight + safeBottom;
    final headerTop = safeTop + m.headerTop;
    final lyricTop =
        headerTop + m.headerSize - _Dims.lyricViewportGap;

    return ListenableBuilder(
      // 外层只监听低频状态（切歌 / 播放暂停 / 歌词行切换）。
      // 高频的播放进度由底部进度条内部单独监听 positionListenable，
      // 避免每 200ms 把整页（封面、背景模糊、歌词）重建一遍。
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

        final footerVisible = _page != _PlayerPage.lyrics || _controlsVisible;

        if (usesTabletWide(context)) {
          return _tabletShell(context, player, song);
        }

        return Scaffold(
          backgroundColor: kBg,
          body: Stack(
            fit: StackFit.expand,
            children: [
              Positioned.fill(child: _AmbientBackground(cover: song.cover)),

              // ---------- 页面主体 ----------
              if (_page == _PlayerPage.cover)
                _coverBody(player, song, safeTop: safeTop, footerH: footerH)
              else if (_page == _PlayerPage.lyrics)
                _lyricsPage(player, song, lyricTop: lyricTop, footerH: footerH)
              else
                _queuePage(player, lyricTop: lyricTop, footerH: footerH),

              // ---------- 歌词 / 队列页顶部信息栏 ----------
              if (_page != _PlayerPage.cover)
                Positioned(
                  top: headerTop,
                  left: m.headerInset,
                  right: m.headerInset,
                  height: m.headerSize,
                  child: _Header(
                    player: player,
                    song: song,
                    onCoverTap: () => _goPage(_PlayerPage.cover),
                    onMoreTap: () => _openMoreActions(player, song),
                  ),
                ),

              // ---------- 顶部拖拽条 ----------
              Positioned(
                top: safeTop + m.handleTop - 12,
                left: 0,
                right: 0,
                child: _Handle(onClose: () => Navigator.of(context).maybePop()),
              ),

              // ---------- 底部控制区（歌词页沉浸时可收起） ----------
              Positioned(
                left: 0,
                right: 0,
                bottom: 0,
                child: IgnorePointer(
                  ignoring: !footerVisible,
                  child: AnimatedSlide(
                    offset: footerVisible ? Offset.zero : const Offset(0, 1),
                    duration: Duration(milliseconds: footerVisible ? 320 : 260),
                    curve: footerVisible
                        ? Curves.easeOutCubic
                        : Curves.easeInCubic,
                    child: AnimatedOpacity(
                      opacity: footerVisible ? 1 : 0,
                      duration: Duration(
                        milliseconds: footerVisible ? 240 : 180,
                      ),
                      child: RepaintBoundary(
                        child: _Footer(
                          player: player,
                          dragMs: _dragMs,
                          safeBottom: safeBottom,
                          lyricsActive: _page == _PlayerPage.lyrics,
                          queueActive: _page == _PlayerPage.queue,
                          onPreview: _previewSeek,
                          onCommit: () => _commitSeek(player),
                          onCancel: _cancelSeek,
                          onToggleLyrics: () => _togglePage(_PlayerPage.lyrics),
                          onToggleQueue: () => _togglePage(_PlayerPage.queue),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ],
          ),
        );
      },
    );
  }

  /* ---------------------------- 平板横屏 / 桌面布局 ---------------------------- */

  /// 参考 MeiloX `AppleMusicTabletLayout`：左右分栏——左侧封面 + 歌曲信息 +
  /// 进度条 + 播放控制与模式按钮；右侧为歌词 / 播放队列面板，右下角切换。
  Widget _tabletShell(
    BuildContext context,
    PlayerController player,
    Song song,
  ) {
    final mq = MediaQuery.of(context);
    final safeTop = mq.padding.top;
    final safeBottom = mq.padding.bottom;
    return Scaffold(
      backgroundColor: kBg,
      body: Stack(
        fit: StackFit.expand,
        children: [
          Positioned.fill(child: _AmbientBackground(cover: song.cover)),
          LayoutBuilder(
            builder: (context, cons) {
              final w = cons.maxWidth;
              final margin = (w / 16).clamp(32.0, 64.0).toDouble();
              final usableW = w - margin * 2;
              final leftW = (usableW * 0.43).clamp(320.0, 470.0).toDouble();
              final top = safeTop + 32;
              final bottom = safeBottom + 20;
              return Row(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  SizedBox(width: margin),
                  SizedBox(
                    width: leftW,
                    child: Padding(
                      padding: EdgeInsets.only(top: top, bottom: bottom),
                      child: _tabletLeftPane(player, song, leftW),
                    ),
                  ),
                  SizedBox(width: (margin * 0.9).clamp(28.0, 54.0).toDouble()),
                  Expanded(
                    child: Padding(
                      padding: EdgeInsets.only(
                        top: top + 6,
                        bottom: bottom,
                        right: margin,
                      ),
                      child: _tabletRightPane(player, song),
                    ),
                  ),
                ],
              );
            },
          ),
          Positioned(
            top: safeTop + _Dims.handleTopInset - 12,
            left: 0,
            right: 0,
            child: _Handle(onClose: () => Navigator.of(context).maybePop()),
          ),
        ],
      ),
    );
  }

  Widget _tabletLeftPane(PlayerController player, Song song, double leftW) {
    final liked = player.isLiked(song.id);
    return LayoutBuilder(
      builder: (context, cons) {
        // 封面、信息行、进度条、控制行（Windows 另有音量行）总高约 206dp；
        // 按可用高度收缩封面。
        final volumeExtra = player.appVolumeSupported ? 50.0 : 0.0;
        final side = min(
          leftW,
          (cons.maxHeight - 214 - volumeExtra).clamp(160.0, 520.0),
        ).toDouble();
        return Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Container(
              width: side,
              height: side,
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(14),
                boxShadow: [
                  BoxShadow(
                    color: Colors.black.withValues(alpha: 0.38),
                    blurRadius: 36,
                    offset: const Offset(0, 16),
                  ),
                ],
              ),
              child: NetImage(
                url: song.cover,
                radius: 14,
                requestSize: 700,
                placeholderIconSize: 52,
              ),
            ),
            const SizedBox(height: 18),
            SizedBox(
              height: 46,
              child: Row(
                children: [
                  Expanded(
                    child: Column(
                      mainAxisAlignment: MainAxisAlignment.center,
                      crossAxisAlignment: CrossAxisAlignment.start,
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text(
                          song.name,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                            fontSize: 19,
                            height: 23 / 19,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                        const SizedBox(height: 1),
                        Text(
                          song.artistsText,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 15,
                            height: 19 / 15,
                            fontWeight: FontWeight.w400,
                            color: Colors.white.withValues(alpha: 0.45),
                          ),
                        ),
                      ],
                    ),
                  ),
                  _HeaderAction(
                    tooltip: '喜欢',
                    onTap: player.toggleLike,
                    child: _StarGlyph(liked: liked, size: 25),
                  ),
                  const SizedBox(width: 8),
                  _HeaderAction(
                    tooltip: '更多操作',
                    onTap: () => _openMoreActions(player, song),
                    child: Icon(
                      Icons.more_horiz_rounded,
                      size: 23,
                      color: Colors.white.withValues(alpha: 0.8),
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 12),
            _tabletProgress(player),
            const SizedBox(height: 10),
            SizedBox(
              height: 64,
              child: Row(
                children: [
                  _PlayModeButton(
                    mode: player.playbackMode,
                    onTap: player.cyclePlaybackMode,
                  ),
                  const Spacer(),
                  _TransportButton(
                    tooltip: '上一首',
                    onTap: player.previous,
                    child: const AppleGlyph(
                      kind: AppleGlyphKind.skipBack,
                      size: 40,
                    ),
                  ),
                  _TransportButton(
                    tooltip: player.playing ? '暂停' : '播放',
                    onTap: player.toggle,
                    child: SizedBox(
                      width: 40,
                      height: 40,
                      child: Center(
                        child: player.loadingTrack
                            ? const SizedBox(
                                width: 24,
                                height: 24,
                                child: CircularProgressIndicator(
                                  strokeWidth: 2.4,
                                  color: Colors.white,
                                ),
                              )
                            : AppleGlyph(
                                kind: player.playing
                                    ? AppleGlyphKind.pause
                                    : AppleGlyphKind.play,
                                size: 40,
                              ),
                      ),
                    ),
                  ),
                  _TransportButton(
                    tooltip: '下一首',
                    onTap: player.next,
                    child: const AppleGlyph(
                      kind: AppleGlyphKind.skipForward,
                      size: 40,
                    ),
                  ),
                  const Spacer(),
                  const SizedBox(width: 48),
                ],
              ),
            ),
            if (player.appVolumeSupported) ...[
              const SizedBox(height: 14),
              _AppVolumeRow(player: player),
            ],
          ],
        );
      },
    );
  }

  Widget _tabletProgress(PlayerController player) {
    return RepaintBoundary(
      child: ValueListenableBuilder<Duration>(
        valueListenable: player.positionListenable,
        builder: (context, position, _) {
          return ValueListenableBuilder<double?>(
            valueListenable: _dragMs,
            builder: (context, dragValue, _) {
              final durMs = player.duration.inMilliseconds;
              final dragging = dragValue != null && durMs > 0;
              final liveProgress = durMs > 0
                  ? (position.inMilliseconds / durMs).clamp(0.0, 1.0)
                  : 0.0;
              final fraction = dragging
                  ? (dragValue / durMs).clamp(0.0, 1.0).toDouble()
                  : liveProgress;
              final pos = dragging
                  ? Duration(milliseconds: dragValue.round())
                  : position;
              final remainMs = max(
                0,
                (durMs > 0 ? durMs : 0) -
                    (dragging ? dragValue.round() : position.inMilliseconds),
              );
              return _ProgressRail(
                fraction: fraction,
                dragging: dragging,
                pos: pos,
                durMs: durMs,
                remainMs: remainMs,
                qualityLabel: player.qualityLabel,
                onPreview: _previewSeek,
                onCommit: () => _commitSeek(player),
                onCancel: _cancelSeek,
              );
            },
          );
        },
      ),
    );
  }

  Widget _tabletRightPane(PlayerController player, Song song) {
    final isLyrics = _tabletPane == _TabletPane.lyrics;
    return Stack(
      children: [
        Positioned.fill(
          child: DecoratedBox(
            decoration: BoxDecoration(
              color: Colors.white.withValues(alpha: 0.065),
              borderRadius: BorderRadius.circular(26),
              border: Border.all(
                color: Colors.white.withValues(alpha: 0.09),
                width: 0.8,
              ),
            ),
            child: ClipRRect(
              borderRadius: BorderRadius.circular(26),
              child: AnimatedSwitcher(
                duration: const Duration(milliseconds: 220),
                switchInCurve: Curves.easeOutCubic,
                switchOutCurve: Curves.easeInCubic,
                child: KeyedSubtree(
                  key: ValueKey<_TabletPane>(_tabletPane),
                  child: isLyrics
                      ? _tabletLyricsBoard(player, song)
                      : _tabletQueueBoard(player),
                ),
              ),
            ),
          ),
        ),
        Positioned(
          right: 16,
          bottom: 14,
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              _TabletDockButton(
                tooltip: '歌词',
                active: isLyrics,
                onTap: () => setState(() => _tabletPane = _TabletPane.lyrics),
                child: isLyrics
                    ? const AppleGlyphBadge(
                        kind: AppleGlyphKind.quoteFilled,
                        glyphSize: 22,
                      )
                    : AppleGlyph(
                        kind: AppleGlyphKind.quote,
                        size: 22,
                        color: Colors.white.withValues(alpha: 0.55),
                      ),
              ),
              const SizedBox(width: 4),
              _TabletDockButton(
                tooltip: '播放队列',
                active: !isLyrics,
                onTap: () => setState(() => _tabletPane = _TabletPane.queue),
                child: !isLyrics
                    ? const AppleGlyphBadge(
                        kind: AppleGlyphKind.queue,
                        glyphSize: 20,
                      )
                    : AppleGlyph(
                        kind: AppleGlyphKind.queue,
                        size: 20,
                        color: Colors.white.withValues(alpha: 0.55),
                      ),
              ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _tabletLyricsBoard(PlayerController player, Song song) {
    if (player.lyricLoading && player.lyrics.isEmpty) {
      return Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const SizedBox(
              width: 24,
              height: 24,
              child: CircularProgressIndicator(
                strokeWidth: 2.4,
                color: Colors.white60,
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
    Widget lyrics = RepaintBoundary(
      child: AppleLyricsView(
        key: ValueKey('tablet-lyrics-${song.id}'),
        lines: player.lyrics,
        activeIndex: player.lyricIndex,
        onSeek: player.seek,
      ),
    );
    if (!perfMode.lite) {
      // ShaderMask 需要额外的离屏图层；流畅模式（老设备）省略上下渐隐遮罩。
      lyrics = ShaderMask(
        blendMode: BlendMode.dstIn,
        shaderCallback: (rect) => const LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [
            Color(0x00FFFFFF),
            Color(0xFFFFFFFF),
            Color(0xFFFFFFFF),
            Color(0x00FFFFFF),
          ],
          stops: [0.0, 0.10, 0.86, 1.0],
        ).createShader(rect),
        child: lyrics,
      );
    }
    return Padding(
      padding: const EdgeInsets.only(top: 18, bottom: 64, right: 4),
      child: lyrics,
    );
  }

  Widget _tabletQueueBoard(PlayerController player) {
    return Padding(
      padding: const EdgeInsets.only(top: 8, bottom: 58),
      child: _queueContent(player),
    );
  }

  /* ---------------------------- 封面页 ---------------------------- */

  Widget _coverBody(
    PlayerController player,
    Song song, {
    required double safeTop,
    required double footerH,
  }) {
    final liked = player.isLiked(song.id);
    final m = _PlayMetrics.of(context);
    return RepaintBoundary(
      child: Padding(
        padding: EdgeInsets.only(
          top: safeTop + (m.compact ? 26 : 38), // 拖拽条 18 + 4 + 间距 16
          bottom: footerH,
        ),
        child: Column(
          children: [
            Expanded(
              child: LayoutBuilder(
                builder: (context, cons) {
                  final side = min(
                    cons.maxWidth - _Dims.artworkInset * 2,
                    cons.maxHeight,
                  ).clamp(0.0, 2000.0).toDouble();
                  return Align(
                    alignment: Alignment.bottomCenter,
                    child: GestureDetector(
                      onTap: () => _goPage(_PlayerPage.lyrics),
                      child: Container(
                        width: side,
                        height: side,
                        decoration: BoxDecoration(
                          borderRadius: BorderRadius.circular(12),
                          boxShadow: [
                            BoxShadow(
                              color: Colors.black.withValues(alpha: 0.35),
                              blurRadius: 30,
                              offset: const Offset(0, 12),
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
            SizedBox(height: m.compact ? 10 : 16),
            Padding(
              padding: const EdgeInsets.symmetric(
                horizontal: _Dims.albumInfoInset,
              ),
              child: SizedBox(
                height: 42,
                child: Row(
                  children: [
                    Expanded(
                      child: Column(
                        mainAxisAlignment: MainAxisAlignment.center,
                        crossAxisAlignment: CrossAxisAlignment.start,
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Text(
                            song.name,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(
                              fontSize: 18,
                              height: 21 / 18,
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                          Text(
                            song.artistsText,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontSize: 17,
                              height: 21 / 17,
                              fontWeight: FontWeight.w400,
                              color: Colors.white.withValues(alpha: 0.4),
                            ),
                          ),
                        ],
                      ),
                    ),
                    _HeaderAction(
                      tooltip: '喜欢',
                      onTap: player.toggleLike,
                      child: _StarGlyph(liked: liked, size: 24),
                    ),
                    const SizedBox(width: 12),
                    _HeaderAction(
                      tooltip: '更多操作',
                      onTap: () => _openMoreActions(player, song),
                      child: Icon(
                        Icons.more_horiz_rounded,
                        size: 22,
                        color: Colors.white.withValues(alpha: 0.8),
                      ),
                    ),
                  ],
                ),
              ),
            ),
            SizedBox(height: m.compact ? 12 : 24),
          ],
        ),
      ),
    );
  }

  /* ---------------------------- 歌词页 ---------------------------- */

  Widget _lyricsPage(
    PlayerController player,
    Song song, {
    required double lyricTop,
    required double footerH,
  }) {
    return Positioned(
      top: lyricTop,
      left: 0,
      right: 0,
      bottom: 0,
      child: LayoutBuilder(
        builder: (context, cons) {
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

          final boxH = cons.maxHeight;
          final topStop = (_Dims.lyricTopFade / boxH).clamp(0.0, 1.0);

          // 底部渐隐：控制栏可见时在控制栏上方 15% 视口高度开始淡出；
          // 沉浸模式（控件收起）时整体下移出屏幕，歌词一直延伸到底部。
          final stops = <double>[0.0, topStop];
          final colors = <Color>[
            const Color(0x00FFFFFF),
            const Color(0xFFFFFFFF),
          ];
          if (_controlsVisible) {
            final end = ((boxH - footerH) / boxH)
                .clamp(topStop, 1.0)
                .toDouble();
            final fadeSpan = min(0.15, max(0.0, end - topStop));
            final start = (end - fadeSpan).clamp(topStop, end).toDouble();
            if (end > start + 0.0005) {
              stops.add(start);
              colors.add(const Color(0xFFFFFFFF));
            }
            stops.add(max(end, stops.last + 0.0005).clamp(0.0, 1.0));
            colors.add(const Color(0x00FFFFFF));
            if (stops.last < 0.999) {
              stops.add(1.0);
              colors.add(const Color(0x00FFFFFF));
            }
          } else {
            if (topStop < 0.999) {
              stops.add(1.0);
              colors.add(const Color(0xFFFFFFFF));
            }
          }

          // 点击下方空白区域切换控件显隐：
          // 底部控制区高度 + 60dp 的区域内生效（对齐 MeiloX 的 tapAreaTop）
          final screenH = MediaQuery.of(context).size.height;
          final toggleTop = screenH - footerH - 60;
          void onToggleZoneTap() {
            if (_controlsVisible) {
              _hideControls();
            } else {
              _showControls();
            }
          }

          Widget lyricsBody = AppleLyricsView(
            key: ValueKey('lyrics-${song.id}'),
            lines: player.lyrics,
            activeIndex: player.lyricIndex,
            onSeek: player.seek,
            onRowTap: _showControls,
            onScrollDirection: (down) {
              if (down) {
                _hideControls();
              } else {
                _showControls();
              }
            },
            toggleZoneTop: toggleTop,
            onToggleZoneTap: onToggleZoneTap,
          );
          if (perfMode.lite) {
            // 流畅模式（老设备）不使用 ShaderMask（离屏图层 + 着色器开销），
            // 改为纯渐变的底部遮罩覆盖控制栏区域：歌词不会再透到进度条 / 按钮上，
            // 绘制成本仅一次渐变矩形。
            //
            // 注意：子树结构必须保持恒定——遮罩层常驻，显隐按钮只改它的透明度。
            // 如果按 _controlsVisible 决定是否包 Stack，AppleLyricsView 的父级
            // 结构会在 Stack 与 GestureDetector 间切换，导致其 State 被销毁重建、
            // 滚动位置归零再跳回当前行，表现为点击空白处时歌词「闪一下」。
            final endY = (boxH - footerH)
                .clamp(topStop * boxH, boxH)
                .toDouble();
            final fadeSpan = min(0.15 * boxH, max(0.0, endY - topStop * boxH));
            final startY = max(0.0, endY - fadeSpan);
            final coverH = max(0.0, boxH - startY);
            final solid = coverH <= 0
                ? 0.0
                : ((endY - startY) / coverH).clamp(0.0, 1.0).toDouble();
            final Widget cover = (fadeSpan <= 0.5 || solid <= 0.001)
                ? const ColoredBox(color: Color(0xFF09090B))
                : DecoratedBox(
                    decoration: BoxDecoration(
                      gradient: LinearGradient(
                        begin: Alignment.topCenter,
                        end: Alignment.bottomCenter,
                        colors: const [
                          Color(0x0009090B),
                          Color(0xFF09090B),
                          Color(0xFF09090B),
                        ],
                        stops: [0.0, solid, 1.0],
                      ),
                    ),
                  );
            lyricsBody = Stack(
              fit: StackFit.expand,
              children: [
                lyricsBody,
                Positioned(
                  left: 0,
                  right: 0,
                  bottom: 0,
                  height: coverH,
                  child: IgnorePointer(
                    // 与底部控制栏 _Footer 的淡入/淡出时长保持一致。
                    child: AnimatedOpacity(
                      opacity: _controlsVisible ? 1 : 0,
                      duration: Duration(
                        milliseconds: _controlsVisible ? 240 : 180,
                      ),
                      curve: _controlsVisible
                          ? Curves.easeOut
                          : Curves.easeIn,
                      child: cover,
                    ),
                  ),
                ),
              ],
            );
          } else {
            lyricsBody = ShaderMask(
              blendMode: BlendMode.dstIn,
              shaderCallback: (rect) => LinearGradient(
                begin: Alignment.topCenter,
                end: Alignment.bottomCenter,
                colors: colors,
                stops: stops,
              ).createShader(rect),
              child: lyricsBody,
            );
          }

          return RepaintBoundary(
            child: GestureDetector(
              behavior: HitTestBehavior.translucent,
              onTapUp: (d) {
                if (d.globalPosition.dy >= toggleTop) onToggleZoneTap();
              },
              child: lyricsBody,
            ),
          );
        },
      ),
    );
  }

  /* ---------------------------- 播放队列页 ---------------------------- */

  Widget _queuePage(
    PlayerController player, {
    required double lyricTop,
    required double footerH,
  }) {
    return Positioned(
      top: lyricTop,
      left: 0,
      right: 0,
      bottom: footerH,
      child: RepaintBoundary(child: _queueContent(player)),
    );
  }

  Widget _queueContent(PlayerController player) {
    final queue = player.queue;
    final start = player.index < 0
        ? 0
        : player.index.clamp(0, queue.length - 1);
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
            padding: const EdgeInsets.only(top: 8, bottom: 12),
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
                  padding: const EdgeInsets.symmetric(
                    horizontal: 26,
                    vertical: 7,
                  ),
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
                                fontWeight: current
                                    ? FontWeight.w700
                                    : FontWeight.w500,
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
}

/* ============================ 顶部：拖拽条 / 信息栏 ============================ */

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
        height: 28,
        width: double.infinity,
        child: Align(
          alignment: Alignment.topCenter,
          child: Container(
            width: _Dims.handleWidth,
            height: _Dims.handleHeight,
            decoration: BoxDecoration(
              color: Colors.white.withValues(alpha: 0.3),
              borderRadius: BorderRadius.circular(_Dims.handleHeight / 2),
            ),
          ),
        ),
      ),
    );
  }
}

class _Header extends StatelessWidget {
  const _Header({
    required this.player,
    required this.song,
    required this.onCoverTap,
    required this.onMoreTap,
  });

  final PlayerController player;
  final Song song;
  final VoidCallback onCoverTap;
  final VoidCallback onMoreTap;

  @override
  Widget build(BuildContext context) {
    final liked = player.isLiked(song.id);
    final m = _PlayMetrics.of(context);
    final titleSize = m.compact ? 15.0 : 16.0;
    final artistSize = m.compact ? 13.5 : 15.0;
    return Row(
      children: [
        GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: onCoverTap,
          child: NetImage(
            url: song.cover,
            width: m.headerSize,
            height: m.headerSize,
            radius: _Dims.headerCorner,
            requestSize: 240,
            placeholderIconSize: 20,
          ),
        ),
        SizedBox(width: m.compact ? 10 : 12),
        Expanded(
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                song.name,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: titleSize,
                  height: 1.25,
                  fontWeight: FontWeight.w700,
                ),
              ),
              Text(
                song.artistsText,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: artistSize,
                  height: 1.25,
                  fontWeight: FontWeight.w400,
                  color: Colors.white.withValues(alpha: 0.4),
                ),
              ),
            ],
          ),
        ),
        _HeaderAction(
          tooltip: '喜欢',
          onTap: player.toggleLike,
          child: _StarGlyph(liked: liked, size: m.compact ? 22 : 24),
        ),
        SizedBox(width: m.compact ? 8 : 12),
        _HeaderAction(
          tooltip: '更多操作',
          onTap: onMoreTap,
          child: Icon(
            Icons.more_horiz_rounded,
            size: m.compact ? 20 : 22,
            color: Colors.white.withValues(alpha: 0.8),
          ),
        ),
      ],
    );
  }
}

class _StarGlyph extends StatelessWidget {
  const _StarGlyph({required this.liked, required this.size});

  final bool liked;
  final double size;

  @override
  Widget build(BuildContext context) {
    if (!liked) {
      return Icon(
        Icons.star_border_rounded,
        size: size,
        color: Colors.white.withValues(alpha: 0.8),
      );
    }
    return Stack(
      alignment: Alignment.center,
      children: [
        Icon(
          Icons.star_rounded,
          size: size,
          color: Colors.white.withValues(alpha: 0.28),
        ),
        Icon(
          Icons.star_rounded,
          size: size,
          color: Colors.white.withValues(alpha: 0.8),
        ),
      ],
    );
  }
}

/// 34×34 的图标点击区域（对齐 MeiloX `Title.kt`：星标 24dp / 更多 22dp，间距 12dp）
class _HeaderAction extends StatelessWidget {
  const _HeaderAction({required this.child, required this.onTap, this.tooltip});

  final Widget child;
  final VoidCallback onTap;
  final String? tooltip;

  @override
  Widget build(BuildContext context) {
    final side = _PlayMetrics.of(context).compact ? 30.0 : 34.0;
    Widget btn = GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: onTap,
      child: SizedBox(width: side, height: side, child: Center(child: child)),
    );
    if (tooltip != null) {
      btn = Tooltip(message: tooltip!, child: btn);
    }
    return btn;
  }
}

/* ============================ 底部控制区 ============================ */

class _Footer extends StatelessWidget {
  const _Footer({
    required this.player,
    required this.dragMs,
    required this.safeBottom,
    required this.lyricsActive,
    required this.queueActive,
    required this.onPreview,
    required this.onCommit,
    required this.onCancel,
    required this.onToggleLyrics,
    required this.onToggleQueue,
  });

  final PlayerController player;
  final ValueNotifier<double?> dragMs;
  final double safeBottom;
  final bool lyricsActive;
  final bool queueActive;
  final ValueChanged<double> onPreview;
  final VoidCallback onCommit;
  final VoidCallback onCancel;
  final VoidCallback onToggleLyrics;
  final VoidCallback onToggleQueue;

  @override
  Widget build(BuildContext context) {
    final m = _PlayMetrics.of(context);
    final glyph = m.transportGlyph;
    final toolGlyph = m.toolbarGlyph;
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: _Dims.artworkInset),
          // 进度条 / 时间：只跟随高频位置与拖动预览，不牵动整页重建。
          child: ValueListenableBuilder<Duration>(
            valueListenable: player.positionListenable,
            builder: (context, position, _) {
              return ValueListenableBuilder<double?>(
                valueListenable: dragMs,
                builder: (context, dragValue, _) {
                  final durMs = player.duration.inMilliseconds;
                  final dragging = dragValue != null && durMs > 0;
                  final liveProgress = durMs > 0
                      ? (position.inMilliseconds / durMs).clamp(0.0, 1.0)
                      : 0.0;
                  final fraction = dragging
                      ? (dragValue / durMs).clamp(0.0, 1.0).toDouble()
                      : liveProgress;
                  final pos = dragging
                      ? Duration(milliseconds: dragValue.round())
                      : position;
                  final remainMs = max(
                    0,
                    (durMs > 0 ? durMs : 0) -
                        (dragging
                            ? dragValue.round()
                            : position.inMilliseconds),
                  );
                  // 独立的 RepaintBoundary：200ms 一次的位置更新只重绘进度条这一小块，
                  // 不会把整条底部控制区（乃至整页）标记为需要重绘。
                  return RepaintBoundary(
                    child: _ProgressRail(
                      fraction: fraction,
                      dragging: dragging,
                      pos: pos,
                      durMs: durMs,
                      remainMs: remainMs,
                      qualityLabel: player.qualityLabel,
                      onPreview: onPreview,
                      onCommit: onCommit,
                      onCancel: onCancel,
                    ),
                  );
                },
              );
            },
          ),
        ),
        SizedBox(height: m.controlsGap),
        SizedBox(
          height: m.transportH,
          child: Row(
            children: [
              const Spacer(flex: 4),
              Expanded(
                flex: 10,
                child: Center(
                  child: _TransportButton(
                    tooltip: '上一首',
                    onTap: player.previous,
                    child: AppleGlyph(
                      kind: AppleGlyphKind.skipBack,
                      size: glyph,
                    ),
                  ),
                ),
              ),
              Expanded(
                flex: 10,
                child: Center(
                  child: _TransportButton(
                    tooltip: player.playing ? '暂停' : '播放',
                    onTap: player.toggle,
                    child: SizedBox(
                      width: m.transportH,
                      height: m.transportH,
                      child: Center(
                        child: AnimatedSwitcher(
                          duration: const Duration(milliseconds: 180),
                          switchInCurve: Curves.easeOutCubic,
                          switchOutCurve: Curves.easeInCubic,
                          transitionBuilder: (child, anim) => FadeTransition(
                            opacity: anim,
                            child: ScaleTransition(
                              scale: Tween<double>(
                                begin: 0.6,
                                end: 1,
                              ).animate(anim),
                              child: child,
                            ),
                          ),
                          child: player.loadingTrack
                              ? SizedBox(
                                  key: const ValueKey('loading'),
                                  width: m.compact ? 22 : 26,
                                  height: m.compact ? 22 : 26,
                                  child: const CircularProgressIndicator(
                                    strokeWidth: 2.4,
                                    color: Colors.white,
                                  ),
                                )
                              : AppleGlyph(
                                  key: ValueKey(
                                    player.playing ? 'pause' : 'play',
                                  ),
                                  kind: player.playing
                                      ? AppleGlyphKind.pause
                                      : AppleGlyphKind.play,
                                  size: glyph,
                                ),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
              Expanded(
                flex: 10,
                child: Center(
                  child: _TransportButton(
                    tooltip: '下一首',
                    onTap: player.next,
                    child: AppleGlyph(
                      kind: AppleGlyphKind.skipForward,
                      size: glyph,
                    ),
                  ),
                ),
              ),
              const Spacer(flex: 4),
            ],
          ),
        ),
        SizedBox(height: m.afterTransportGap),
        SizedBox(height: m.beforeToolbarGap),
        Padding(
          padding: const EdgeInsets.symmetric(
            horizontal: _Dims.toolbarHorizontal,
          ),
          child: Row(
            mainAxisAlignment: MainAxisAlignment.spaceEvenly,
            children: [
              _ToolbarButton(
                tooltip: '歌词',
                onTap: onToggleLyrics,
                child: lyricsActive
                    ? AppleGlyphBadge(
                        kind: AppleGlyphKind.quoteFilled,
                        glyphSize: toolGlyph,
                      )
                    : AppleGlyph(
                        kind: AppleGlyphKind.quote,
                        size: toolGlyph,
                        color: Colors.white.withValues(alpha: 0.55),
                      ),
              ),
              _PlayModeButton(
                mode: player.playbackMode,
                onTap: player.cyclePlaybackMode,
              ),
              _ToolbarButton(
                tooltip: '播放队列',
                onTap: onToggleQueue,
                child: queueActive
                    ? AppleGlyphBadge(
                        kind: AppleGlyphKind.queue,
                        glyphSize: toolGlyph - 2,
                      )
                    : AppleGlyph(
                        kind: AppleGlyphKind.queue,
                        size: toolGlyph - 2,
                        color: Colors.white.withValues(alpha: 0.55),
                      ),
              ),
            ],
          ),
        ),
        SizedBox(height: safeBottom + m.footerBottomGap),
      ],
    );
  }
}

/// Windows 应用音量条：调节本应用在系统「音量合成器」里的单独音量，
/// 与 Windows 设置 → 声音 → 音量合成器中的应用音量实时双向同步。
class _AppVolumeRow extends StatelessWidget {
  const _AppVolumeRow({required this.player});

  final PlayerController player;

  @override
  Widget build(BuildContext context) {
    return RepaintBoundary(
      child: ValueListenableBuilder<double>(
        valueListenable: player.volumeListenable,
        builder: (context, volume, _) {
          final v = volume.clamp(0.0, 1.0).toDouble();
          final icon = v <= 0.001
              ? Icons.volume_off_rounded
              : (v < 0.5
                    ? Icons.volume_down_rounded
                    : Icons.volume_up_rounded);
          return SizedBox(
            height: 32,
            child: Row(
              children: [
                Icon(icon, size: 19, color: Colors.white.withValues(alpha: 0.7)),
                const SizedBox(width: 4),
                Expanded(
                  child: SliderTheme(
                    data: SliderTheme.of(context).copyWith(
                      trackHeight: 3.5,
                      activeTrackColor: Colors.white.withValues(alpha: 0.92),
                      inactiveTrackColor: Colors.white.withValues(alpha: 0.22),
                      disabledActiveTrackColor: Colors.white24,
                      thumbColor: Colors.white,
                      overlayColor: Colors.white.withValues(alpha: 0.12),
                      trackShape: const RoundedRectSliderTrackShape(),
                      thumbShape: const RoundSliderThumbShape(
                        enabledThumbRadius: 5.5,
                        elevation: 1,
                      ),
                      overlayShape: const RoundSliderOverlayShape(
                        overlayRadius: 14,
                      ),
                    ),
                    child: Slider(
                      value: v,
                      padding: EdgeInsets.zero,
                      onChanged: player.setAppVolume,
                    ),
                  ),
                ),
                const SizedBox(width: 6),
                SizedBox(
                  width: 38,
                  child: Text(
                    '${(v * 100).round()}%',
                    textAlign: TextAlign.right,
                    style: TextStyle(
                      fontSize: 11.5,
                      fontWeight: FontWeight.w600,
                      color: Colors.white.withValues(alpha: 0.6),
                      fontFeatures: const [FontFeature.tabularFigures()],
                    ),
                  ),
                ),
              ],
            ),
          );
        },
      ),
    );
  }
}

/// 进度条 + 时间 / 音质胶囊（对齐 `AppleMusicProgressSlider`）
class _ProgressRail extends StatefulWidget {
  const _ProgressRail({
    required this.fraction,
    required this.dragging,
    required this.pos,
    required this.durMs,
    required this.remainMs,
    required this.qualityLabel,
    required this.onPreview,
    required this.onCommit,
    required this.onCancel,
  });

  final double fraction;
  final bool dragging;
  final Duration pos;
  final int durMs;
  final int remainMs;
  final String qualityLabel;
  final ValueChanged<double> onPreview;
  final VoidCallback onCommit;
  final VoidCallback onCancel;

  @override
  State<_ProgressRail> createState() => _ProgressRailState();
}

class _ProgressRailState extends State<_ProgressRail> {
  bool _pressed = false;

  void _down() {
    if (_pressed) return;
    setState(() => _pressed = true);
  }

  void _up() {
    if (!_pressed) return;
    setState(() => _pressed = false);
  }

  @override
  Widget build(BuildContext context) {
    final rightTime = widget.durMs > 0
        ? '-${fmtTime(Duration(milliseconds: widget.remainMs))}'
        : '-${fmtTime(Duration.zero)}';
    const timeStyle = TextStyle(
      fontSize: 11,
      height: 1.2,
      fontWeight: FontWeight.w700,
      letterSpacing: 0,
      color: Colors.white,
      fontFeatures: [FontFeature.tabularFigures()],
    );
    return LayoutBuilder(
      builder: (context, cons) {
        final w = cons.maxWidth;
        double posOf(Offset p) => (p.dx / w).clamp(0.0, 1.0).toDouble();
        return Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            SizedBox(
              height: 20,
              child: GestureDetector(
                behavior: HitTestBehavior.opaque,
                dragStartBehavior: DragStartBehavior.down,
                onTapDown: (d) {
                  _down();
                  widget.onPreview(posOf(d.localPosition));
                },
                onTapUp: (_) {
                  _up();
                  widget.onCommit();
                },
                onTapCancel: () {
                  _up();
                  widget.onCancel();
                },
                onHorizontalDragStart: (d) {
                  _down();
                  widget.onPreview(posOf(d.localPosition));
                },
                onHorizontalDragUpdate: (d) {
                  widget.onPreview(posOf(d.localPosition));
                },
                onHorizontalDragEnd: (_) {
                  _up();
                  widget.onCommit();
                },
                onHorizontalDragCancel: () {
                  _up();
                  widget.onCancel();
                },
                child: Center(
                  child: AnimatedOpacity(
                    duration: const Duration(milliseconds: 220),
                    curve: Curves.easeOut,
                    opacity: _pressed ? 0.8 : 0.6,
                    child: AnimatedScale(
                      duration: const Duration(milliseconds: 220),
                      curve: Curves.easeOut,
                      scale: _pressed ? 1.05 : 1.0,
                      child: CustomPaint(
                        size: Size(w, 14),
                        painter: _SeekPainter(
                          fraction: widget.fraction,
                          thickness: _pressed ? 12 : 7,
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
            const SizedBox(height: 0),
            SizedBox(
              height: 22,
              child: Stack(
                alignment: Alignment.center,
                children: [
                  AnimatedOpacity(
                    duration: const Duration(milliseconds: 220),
                    curve: Curves.easeOut,
                    opacity: _pressed ? 0.62 : 0.45,
                    child: AnimatedScale(
                      duration: const Duration(milliseconds: 220),
                      curve: Curves.easeOut,
                      scale: _pressed ? 1.05 : 1.0,
                      child: Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 1),
                        child: Row(
                          mainAxisAlignment: MainAxisAlignment.spaceBetween,
                          children: [
                            Text(fmtTime(widget.pos), style: timeStyle),
                            Text(rightTime, style: timeStyle),
                          ],
                        ),
                      ),
                    ),
                  ),
                  _QualityChip(label: widget.qualityLabel),
                ],
              ),
            ),
          ],
        );
      },
    );
  }
}

class _QualityChip extends StatelessWidget {
  const _QualityChip({required this.label});

  final String label;

  @override
  Widget build(BuildContext context) {
    final color = Colors.white.withValues(alpha: 0.45);
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
      decoration: BoxDecoration(
        color: const Color(0x14FFFFFF),
        borderRadius: BorderRadius.circular(5),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(Icons.graphic_eq_rounded, size: 10, color: color),
          const SizedBox(width: 4),
          Text(
            label,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              fontSize: 11,
              height: 16 / 11,
              fontWeight: FontWeight.w500,
              color: color,
            ),
          ),
        ],
      ),
    );
  }
}

/// 无滑块的原生风格进度条：常态 7dp，按压/拖动时加粗到 12dp
class _SeekPainter extends CustomPainter {
  const _SeekPainter({required this.fraction, required this.thickness});

  final double fraction;
  final double thickness;

  @override
  void paint(Canvas canvas, Size size) {
    final h = thickness.clamp(0.0, size.height);
    final top = (size.height - h) / 2;
    final rr = RRect.fromRectAndRadius(
      Rect.fromLTWH(0, top, size.width, h),
      Radius.circular(h / 2),
    );
    canvas.save();
    canvas.clipRRect(rr);
    // 未播放段白色 50%，已播放段纯白
    canvas.drawRect(
      Rect.fromLTWH(0, top, size.width, h),
      Paint()..color = Colors.white.withValues(alpha: 0.5),
    );
    final activeW = size.width * fraction.clamp(0.0, 1.0);
    if (activeW > 0) {
      canvas.drawRect(
        Rect.fromLTWH(0, top, activeW, h),
        Paint()..color = Colors.white,
      );
    }
    canvas.restore();
  }

  @override
  bool shouldRepaint(covariant _SeekPainter oldDelegate) =>
      oldDelegate.fraction != fraction || oldDelegate.thickness != thickness;
}

/// 播放控制按钮：64dp 圆形触区，按压时白色 10% 洗色（对齐 `PlayerTransportButton`）
class _TransportButton extends StatefulWidget {
  const _TransportButton({
    required this.child,
    required this.onTap,
    this.tooltip,
  });

  final Widget child;
  final VoidCallback onTap;
  final String? tooltip;

  @override
  State<_TransportButton> createState() => _TransportButtonState();
}

class _TransportButtonState extends State<_TransportButton> {
  bool _pressed = false;
  bool _flash = false;
  Timer? _flashTimer;

  @override
  void dispose() {
    _flashTimer?.cancel();
    super.dispose();
  }

  void _onDown() {
    if (_pressed) return;
    setState(() => _pressed = true);
  }

  void _onRelease() {
    if (!_pressed) return;
    setState(() => _pressed = false);
  }

  void _onTap() {
    _flashTimer?.cancel();
    _flash = true;
    if (mounted) setState(() {});
    _flashTimer = Timer(const Duration(milliseconds: 40), () {
      if (!mounted) return;
      setState(() => _flash = false);
    });
    widget.onTap();
  }

  @override
  Widget build(BuildContext context) {
    final active = _pressed || _flash;
    final side = _PlayMetrics.of(context).transportH;
    Widget btn = GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTapDown: (_) => _onDown(),
      onTapUp: (_) => _onRelease(),
      onTapCancel: _onRelease,
      onTap: _onTap,
      child: AnimatedContainer(
        duration: Duration(milliseconds: active ? 40 : 300),
        curve: Curves.easeOut,
        width: side,
        height: side,
        alignment: Alignment.center,
        decoration: BoxDecoration(
          shape: BoxShape.circle,
          color: Colors.white.withValues(alpha: active ? 0.1 : 0.0),
        ),
        child: widget.child,
      ),
    );
    if (widget.tooltip != null) {
      btn = Tooltip(message: widget.tooltip!, child: btn);
    }
    return btn;
  }
}

/// 播放模式按钮（列表循环 / 单曲循环 / 随机播放 / 顺序播放）：
/// 点击循环切换，图标随模式变化并带按压缩放 + 180ms 切换动画。
class _PlayModeButton extends StatefulWidget {
  const _PlayModeButton({required this.mode, required this.onTap});

  final PlaybackMode mode;
  final VoidCallback onTap;

  @override
  State<_PlayModeButton> createState() => _PlayModeButtonState();
}

class _PlayModeButtonState extends State<_PlayModeButton> {
  bool _pressed = false;

  IconData get _icon {
    switch (widget.mode) {
      case PlaybackMode.loop:
        return Icons.repeat_rounded;
      case PlaybackMode.one:
        return Icons.repeat_one_rounded;
      case PlaybackMode.shuffle:
        return Icons.shuffle_rounded;
      case PlaybackMode.order:
        return Icons.playlist_play_rounded;
    }
  }

  String get _label {
    switch (widget.mode) {
      case PlaybackMode.loop:
        return '列表循环';
      case PlaybackMode.one:
        return '单曲循环';
      case PlaybackMode.shuffle:
        return '随机播放';
      case PlaybackMode.order:
        return '顺序播放';
    }
  }

  @override
  Widget build(BuildContext context) {
    // 顺序播放为「无循环 / 无随机」的常规态，图标稍暗；其余模式高亮。
    final active = widget.mode != PlaybackMode.order;
    final color = Colors.white.withValues(alpha: active ? 0.95 : 0.55);
    final m = _PlayMetrics.of(context);
    return Tooltip(
      message: '播放模式：$_label',
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTapDown: (_) => setState(() => _pressed = true),
        onTapUp: (_) => setState(() => _pressed = false),
        onTapCancel: () => setState(() => _pressed = false),
        onTap: widget.onTap,
        child: SizedBox(
          width: m.toolbarSize,
          height: m.toolbarSize,
          child: Center(
            child: AnimatedScale(
              duration: const Duration(milliseconds: 110),
              curve: Curves.easeOut,
              scale: _pressed ? 0.82 : 1.0,
              child: AnimatedSwitcher(
                duration: const Duration(milliseconds: 180),
                switchInCurve: Curves.easeOutCubic,
                switchOutCurve: Curves.easeInCubic,
                transitionBuilder: (child, anim) => FadeTransition(
                  opacity: anim,
                  child: ScaleTransition(
                    scale: Tween<double>(begin: 0.6, end: 1).animate(anim),
                    child: child,
                  ),
                ),
                child: Icon(
                  _icon,
                  key: ValueKey<PlaybackMode>(widget.mode),
                  size: m.toolbarGlyph,
                  color: color,
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// 平板横屏右侧面板右下角的切换按钮（歌词 / 播放队列）。
class _TabletDockButton extends StatelessWidget {
  const _TabletDockButton({
    required this.child,
    required this.onTap,
    required this.active,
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
      child: SizedBox(width: 46, height: 46, child: Center(child: child)),
    );
    if (tooltip != null) btn = Tooltip(message: tooltip!, child: btn);
    return btn;
  }
}

/// 底部工具栏按钮：48dp 触区，选中态由传入的 [AppleGlyphBadge] 负责白圆抠空
class _ToolbarButton extends StatelessWidget {
  const _ToolbarButton({
    required this.child,
    required this.onTap,
    this.tooltip,
  });

  final Widget child;
  final VoidCallback onTap;
  final String? tooltip;

  @override
  Widget build(BuildContext context) {
    final side = _PlayMetrics.of(context).toolbarSize;
    Widget btn = GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: onTap,
      child: SizedBox(width: side, height: side, child: Center(child: child)),
    );
    if (tooltip != null) {
      btn = Tooltip(message: tooltip!, child: btn);
    }
    return btn;
  }
}

/* ============================ 封面主色渐变背景 ============================ */

/// 播放页背景：从封面提取一个主色调，生成干净锐利的深色渐变（顶部带色调 →
/// 底部接近纯黑），不再把封面铺满全屏。
///
/// 之前用全屏封面（多次模糊小图上采样）做背景，画面糊、细节差；
/// 现在背景只是两层颜色渐变，没有任何图像缩放或模糊 pass。
class _AmbientBackground extends StatefulWidget {
  const _AmbientBackground({required this.cover});

  final String cover;

  @override
  State<_AmbientBackground> createState() => _AmbientBackgroundState();
}

class _AmbientBackgroundState extends State<_AmbientBackground> {
  Color? _tone;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void didUpdateWidget(covariant _AmbientBackground oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.cover != widget.cover) _load();
  }

  void _load() {
    final url = widget.cover;
    final hit = CoverPalette.cached(url);
    if (hit != null) {
      _tone = hit;
      return;
    }
    _tone = null;
    if (url.isEmpty) return;
    CoverPalette.colorOf(url).then((color) {
      if (!mounted || widget.cover != url || color == null) return;
      setState(() => _tone = color);
    });
  }

  /// 把封面主色压成适合深色背景的色调（降低明度、限制饱和度范围）。
  static LinearGradient _gradient(Color? tone) {
    if (tone == null) {
      return const LinearGradient(
        begin: Alignment.topCenter,
        end: Alignment.bottomCenter,
        colors: [Color(0xFF2A2A2E), Color(0xFF1A1A1D), Color(0xFF09090B)],
        stops: [0.0, 0.42, 1.0],
      );
    }
    final hsl = HSLColor.fromColor(tone);
    final hue = hsl.hue;
    final sat = hsl.saturation.clamp(0.26, 0.62);
    final top = HSLColor.fromAHSL(1, hue, sat, 0.24).toColor();
    final mid = HSLColor.fromAHSL(1, hue, sat * 0.8, 0.125).toColor();
    final bottom = HSLColor.fromAHSL(1, hue, sat * 0.55, 0.045).toColor();
    return LinearGradient(
      begin: Alignment.topCenter,
      end: Alignment.bottomCenter,
      colors: [top, mid, bottom],
      stops: const [0.0, 0.42, 1.0],
    );
  }

  @override
  Widget build(BuildContext context) {
    return RepaintBoundary(
      child: AnimatedContainer(
        duration: perfMode.lite
            ? Duration.zero
            : const Duration(milliseconds: 480),
        curve: Curves.easeOut,
        decoration: BoxDecoration(gradient: _gradient(_tone)),
      ),
    );
  }
}
