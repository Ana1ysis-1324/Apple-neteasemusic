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
import 'dart:ui' show ImageFilter;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../player/lyric.dart';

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
  /// 当前行行顶距歌词视口顶部的距离（等于 MeiloX 的 `lyricOffset = 48.dp`）
  static const double _focusOffset = 48;

  /// 每行水平内缩：外层 12dp + 行内 16dp = 28dp
  static const double _hInset = 28;
  static const double _vPad = 8;
  static const double _rowSeparation = 1;

  static const double _mainFontSize = 28;
  static const double _transFontSize = 18;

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

  TextStyle _mainStyle(TextStyle inherited, Color color) {
    return inherited.merge(
      TextStyle(
        fontSize: _mainFontSize,
        height: 1.2,
        fontWeight: FontWeight.w700,
        letterSpacing: 0,
        color: color,
      ),
    );
  }

  TextStyle _transStyle(TextStyle inherited, Color color) {
    return inherited.merge(
      TextStyle(
        fontSize: _transFontSize,
        height: 1.2,
        fontWeight: FontWeight.w700,
        letterSpacing: 0,
        color: color,
      ),
    );
  }

  void _measure(double width, TextScaler scaler, TextStyle inherited) {
    if (_offsets != null &&
        _cachedWidth == width &&
        _cachedScaler == scaler &&
        _cachedInherited == inherited &&
        identical(_cachedLines, widget.lines)) {
      return;
    }
    final contentWidth = (width - _hInset * 2).clamp(60.0, 2400.0);
    final mainStyle = _mainStyle(inherited, Colors.white);
    final transStyle = _transStyle(inherited, Colors.white);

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
      final rowH = _vPad * 2 + h + _rowSeparation + 0.5;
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
    return LayoutBuilder(
      builder: (context, constraints) {
        final width = constraints.maxWidth;
        final height = constraints.maxHeight;
        final scaler = MediaQuery.textScalerOf(context);
        final inherited = DefaultTextStyle.of(context).style;
        _measure(width, scaler, inherited);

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
            padding: EdgeInsets.only(top: _focusOffset, bottom: height),
            itemCount: widget.lines.length,
            itemBuilder: (context, i) {
              final line = widget.lines[i];
              final isActive = i == active;
              final distance = (i - active).abs().clamp(0, _maxBlurDistance);
              final alpha = isActive ? 1.0 : inactiveAlpha;
              final transAlpha = isActive ? 0.4 : alpha * 0.4;
              final blurred = !_browsing && distance > 0;
              final offsets = _offsets;
              final rowHeight = offsets != null && i + 1 < offsets.length
                  ? offsets[i + 1] - offsets[i]
                  : null;

              Widget content = Padding(
                padding: const EdgeInsets.fromLTRB(
                  _hInset,
                  _vPad,
                  _hInset,
                  _vPad + _rowSeparation,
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

        return list;
      },
    );
  }
}
