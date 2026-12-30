/// Apple Music / MeiloX 风格滚动歌词（参数按 MeiloX `LyricScreen` / `PlayerLyricsView` 对齐）
///
/// 版式：
/// - 主歌词 28sp / w700 / 行高 1.2em；翻译 18sp / w700 / 行高 1.2em，原文下方 2dp；
/// - 每行水平内缩共 28dp（左对齐），上下各 8dp，行间再留 1dp；
/// - 当前行纯白清晰；其余行随与当前行的距离线性模糊
///   （每远一行 sigma ≈ 1.1dp，最多 4 行封顶 4.4dp），亮度为白色 30%；
/// - 非当前行缩放 0.98，锚点在左下角；
/// - 当前行行顶固定在可视区域顶部 48dp（`offset = 48dp`），带自动平滑滚动；
/// - 手动滑动进入「浏览」态：模糊清零、亮度升至 55%，5 秒后回到当前行并恢复；
/// - 点击任意歌词行：震动反馈 + 跳转 + 通过 [onRowTap] 通知父级恢复控制栏。
library;

import 'dart:async';
import 'dart:math' show max;
import 'dart:ui' show ImageFilter;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../perf_mode.dart';
import '../player/lyric.dart';

/// 歌词版式度量：窄屏（逻辑宽度 < 360dp 的老播放器 / 小屏手机）自动缩小
/// 字号与内边距，保证每行约 11 个汉字，避免 28sp 在 320dp 宽屏上每行只排
/// 9 个字、歌词频繁折行挤占可视行数。
class _LyricMetrics {
  const _LyricMetrics({
    required this.hInset,
    required this.vPad,
    required this.focusOffset,
    required this.mainSize,
    required this.transSize,
  });

  /// 每行水平内缩：常规外层 12dp + 行内 16dp = 28dp；窄屏 16dp。
  final double hInset;

  /// 每行上下内边距。
  final double vPad;

  /// 当前行行顶距歌词视口顶部的距离（MeiloX `lyricOffset = 48dp`）。
  final double focusOffset;

  /// 主歌词 / 翻译字号。
  final double mainSize;
  final double transSize;

  factory _LyricMetrics.of(double width) {
    final narrow = width < 360;
    final hInset = narrow ? 16.0 : 28.0;
    final usable = max(80.0, width - hInset * 2);
    final mainSize = (usable / 11.2).clamp(19.0, 28.0).toDouble();
    final transSize = (mainSize * 0.64).clamp(14.0, 18.0).toDouble();
    return _LyricMetrics(
      hInset: hInset,
      vPad: narrow ? 6 : 8,
      focusOffset: narrow ? 32 : 48,
      mainSize: mainSize,
      transSize: transSize,
    );
  }
}

class AppleLyricsView extends StatefulWidget {
  const AppleLyricsView({
    super.key,
    required this.lines,
    required this.activeIndex,
    required this.onSeek,
    this.onRowTap,
    this.onScrollDirection,
    this.toggleZoneTop,
    this.onToggleZoneTap,
  });

  final List<LyricLine> lines;

  /// 当前播放到的歌词行，-1 表示还没到第一句
  final int activeIndex;

  /// 点击某一行歌词时跳转到该行的时间点
  final ValueChanged<Duration> onSeek;

  /// 点击歌词行后回调（播放页用来重新显示控制栏）
  final VoidCallback? onRowTap;

  /// 用户手动拖动歌词时的方向：true = 向下翻（内容前进，隐藏控制栏），false = 向上翻
  final ValueChanged<bool>? onScrollDirection;

  /// 底部切换控件区域的上边界（全局 y）：点击该区域切换控制栏显隐，而不是跳转歌词
  final double? toggleZoneTop;
  final VoidCallback? onToggleZoneTap;

  @override
  State<AppleLyricsView> createState() => _AppleLyricsViewState();
}

class _AppleLyricsViewState extends State<AppleLyricsView> {
  static const double _rowSeparation = 1;

  /// 每远一行增加的模糊 sigma（逻辑像素，约等于 MeiloX 的 3px @ ~2.75x）
  static const double _blurPerLine = 1.1;
  static const int _maxBlurDistance = 4;

  /// 预先创建并复用各距离的模糊滤镜实例：
  /// 避免每次歌词行重建都新建 ImageFilter，也便于引擎复用同一个 saveLayer 配置。
  static final List<ImageFilter> _blurFilters = List<ImageFilter>.generate(
    _maxBlurDistance + 1,
    (d) => ImageFilter.blur(
      sigmaX: d * _blurPerLine,
      sigmaY: d * _blurPerLine,
      tileMode: TileMode.decal,
    ),
  );

  final ScrollController _controller = ScrollController();

  List<double>? _offsets;
  double _cachedWidth = -1;
  TextScaler? _cachedScaler;
  TextStyle? _cachedInherited;
  List<LyricLine>? _cachedLines;

  bool _browsing = false;
  Timer? _browseTimer;
  bool _jumpScheduled = false;
  double _scrollAccum = 0;

  int get _active {
    final len = widget.lines.length;
    if (len == 0) return 0;
    final a = widget.activeIndex < 0 ? 0 : widget.activeIndex;
    return a.clamp(0, len - 1);
  }

  @override
  void initState() {
    super.initState();
    _scheduleJumpToActive();
  }

  @override
  void didUpdateWidget(covariant AppleLyricsView old) {
    super.didUpdateWidget(old);
    if (!identical(old.lines, widget.lines)) {
      _offsets = null;
      _scheduleJumpToActive();
      return;
    }
    if (old.activeIndex != widget.activeIndex && !_browsing) {
      _animateToIndex(_active);
    }
  }

  @override
  void dispose() {
    _browseTimer?.cancel();
    _controller.dispose();
    super.dispose();
  }

  void _scheduleJumpToActive() {
    if (_jumpScheduled) return;
    _jumpScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _jumpScheduled = false;
      if (!mounted || !_controller.hasClients) return;
      _controller.jumpTo(_targetFor(_active));
    });
  }

  double _targetFor(int index) {
    final offsets = _offsets;
    if (offsets == null || index < 0 || index >= offsets.length) return 0;
    final raw = offsets[index];
    if (!_controller.hasClients) return raw;
    final maxExtent = _controller.position.maxScrollExtent;
    return raw.clamp(0.0, maxExtent < 0 ? 0.0 : maxExtent).toDouble();
  }

  void _animateToIndex(int index, {bool force = false}) {
    if (!mounted || !_controller.hasClients) return;
    if (!force && _browsing) return;
    _controller.animateTo(
      _targetFor(index),
      duration: const Duration(milliseconds: 620),
      curve: Curves.easeInOutCubic,
    );
  }

  /// 手指开始滑动歌词：进入浏览态（清晰、变亮、暂停跟随），5 秒后恢复
  void _beginBrowse() {
    _browseTimer?.cancel();
    if (!_browsing) setState(() => _browsing = true);
    _browseTimer = Timer(const Duration(seconds: 5), () {
      if (!mounted) return;
      setState(() => _browsing = false);
      _animateToIndex(_active);
    });
  }

  TextStyle _mainStyle(
    TextStyle inherited,
    Color color,
    _LyricMetrics m,
  ) {
    return inherited.merge(
      TextStyle(
        fontSize: m.mainSize,
        height: 1.2,
        fontWeight: FontWeight.w700,
        letterSpacing: 0,
        color: color,
      ),
    );
  }

  TextStyle _transStyle(
    TextStyle inherited,
    Color color,
    _LyricMetrics m,
  ) {
    return inherited.merge(
      TextStyle(
        fontSize: m.transSize,
        height: 1.2,
        fontWeight: FontWeight.w700,
        letterSpacing: 0,
        color: color,
      ),
    );
  }

  void _measure(
    double width,
    _LyricMetrics m,
    TextScaler scaler,
    TextStyle inherited,
  ) {
    if (_offsets != null &&
        _cachedWidth == width &&
        _cachedScaler == scaler &&
        _cachedInherited == inherited &&
        identical(_cachedLines, widget.lines)) {
      return;
    }
    final contentWidth = (width - m.hInset * 2).clamp(60.0, 2400.0);
    final mainStyle = _mainStyle(inherited, Colors.white, m);
    final transStyle = _transStyle(inherited, Colors.white, m);

    final offsets = <double>[];
    double acc = 0;
    for (final line in widget.lines) {
      offsets.add(acc);
      final mainTp = TextPainter(
        text: TextSpan(text: line.text, style: mainStyle),
        textDirection: TextDirection.ltr,
        textScaler: scaler,
      )..layout(maxWidth: contentWidth);
      double h = mainTp.height;
      if (line.translation.isNotEmpty) {
        final trTp = TextPainter(
          text: TextSpan(text: line.translation, style: transStyle),
          textDirection: TextDirection.ltr,
          textScaler: scaler,
        )..layout(maxWidth: contentWidth);
        h += 2 + trTp.height;
      }
      final rowH = m.vPad * 2 + h + _rowSeparation + 0.5;
      acc += rowH;
    }
    _offsets = offsets;
    _cachedWidth = width;
    _cachedScaler = scaler;
    _cachedInherited = inherited;
    _cachedLines = widget.lines;
  }

  void _onRowTap(int index, Duration time) {
    HapticFeedback.selectionClick();
    _browseTimer?.cancel();
    if (_browsing) setState(() => _browsing = false);
    widget.onRowTap?.call();
    widget.onSeek(time);
    _animateToIndex(index, force: true);
  }

  @override
  Widget build(BuildContext context) {
    watchPerfMode(context);
    return LayoutBuilder(
      builder: (context, constraints) {
        final width = constraints.maxWidth;
        final height = constraints.maxHeight;
        final m = _LyricMetrics.of(width);
        // 歌词页空间有限：限制系统字体放大上限（1.2×），避免老人机 / 大字体
        // 模式下歌词字号过大、频繁折行并与控制栏重叠。
        final scaler = MediaQuery.textScalerOf(
          context,
        ).clamp(maxScaleFactor: 1.2);
        final inherited = DefaultTextStyle.of(context).style;
        _measure(width, m, scaler, inherited);

        final active = _active;
        final inactiveAlpha = _browsing ? 0.55 : 0.30;

        final list = NotificationListener<ScrollNotification>(
          onNotification: (n) {
            if (n is ScrollStartNotification && n.dragDetails != null) {
              _scrollAccum = 0;
              _beginBrowse();
            } else if (n is ScrollUpdateNotification && n.dragDetails != null) {
              _beginBrowse();
              final delta = n.scrollDelta ?? 0;
              _scrollAccum += delta;
              if (_scrollAccum > 10) {
                _scrollAccum = 0;
                widget.onScrollDirection?.call(true);
              } else if (_scrollAccum < -10) {
                _scrollAccum = 0;
                widget.onScrollDirection?.call(false);
              }
            }
            return false;
          },
          child: ListView.builder(
            controller: _controller,
            physics: const BouncingScrollPhysics(
              parent: AlwaysScrollableScrollPhysics(),
            ),
            padding: EdgeInsets.only(top: m.focusOffset, bottom: height),
            itemCount: widget.lines.length,
            itemBuilder: (context, i) {
              final line = widget.lines[i];
              final isActive = i == active;
              final distance = (i - active).abs().clamp(0, _maxBlurDistance);
              final alpha = isActive ? 1.0 : inactiveAlpha;
              final transAlpha = isActive ? 0.4 : alpha * 0.4;
              // 流畅模式（老设备）关闭逐行高斯模糊，避免多行 ImageFiltered 的
              // saveLayer 开销；仅保留透明度与缩放区分当前行。
              final blurred = !perfMode.lite && !_browsing && distance > 0;
              final offsets = _offsets;
              final rowHeight = offsets != null && i + 1 < offsets.length
                  ? offsets[i + 1] - offsets[i]
                  : null;

              Widget content = Padding(
                padding: EdgeInsets.fromLTRB(
                  m.hInset,
                  m.vPad,
                  m.hInset,
                  m.vPad + _rowSeparation,
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      line.text,
                      textAlign: TextAlign.left,
                      style: _mainStyle(
                        inherited,
                        Colors.white.withValues(alpha: alpha),
                        m,
                      ),
                    ),
                    if (line.translation.isNotEmpty) ...[
                      const SizedBox(height: 2),
                      Text(
                        line.translation,
                        textAlign: TextAlign.left,
                        style: _transStyle(
                          inherited,
                          Colors.white.withValues(alpha: transAlpha),
                          m,
                        ),
                      ),
                    ],
                  ],
                ),
              );

              if (blurred) {
                content = ImageFiltered(
                  imageFilter: _blurFilters[distance],
                  child: content,
                );
              }

              if (!isActive) {
                content = Transform.scale(
                  scale: 0.98,
                  alignment: Alignment.bottomLeft,
                  child: content,
                );
              }

              return RepaintBoundary(
                child: GestureDetector(
                  behavior: HitTestBehavior.opaque,
                  onTapUp: (d) {
                    final zoneTop = widget.toggleZoneTop;
                    if (zoneTop != null &&
                        widget.onToggleZoneTap != null &&
                        d.globalPosition.dy >= zoneTop) {
                      widget.onToggleZoneTap!.call();
                    } else {
                      _onRowTap(i, line.time);
                    }
                  },
                  child: SizedBox(height: rowHeight, child: content),
                ),
              );
            },
          ),
        );

        return MediaQuery.withClampedTextScaling(
          maxScaleFactor: 1.2,
          child: list,
        );
      },
    );
  }
}
