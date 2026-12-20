/// Apple Music / MeiloX 风格滚动歌词
///
/// 视觉规则（对齐 MeiloX 的歌词页）：
/// - 左对齐、粗体大字号、行距紧凑；
/// - 当前行纯白清晰，其余行随距离变暗并逐渐模糊（离当前行越远越模糊）；
/// - 用户手动滑动时进入「浏览」状态：所有行变清晰、变亮且暂时不自动跟随，
///   松手 5 秒后恢复自动滚动并重新模糊；
/// - 点击任意一行跳转到对应时间；翻译行紧随原文。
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
  });

  final List<LyricLine> lines;

  /// 当前播放到的歌词行，-1 表示还没到第一句
  final int activeIndex;

  /// 点击某一行歌词时跳转到该行的时间点
  final ValueChanged<Duration> onSeek;

  @override
  State<AppleLyricsView> createState() => _AppleLyricsViewState();
}

class _AppleLyricsViewState extends State<AppleLyricsView> {
  static const double _hPad = 28;
  static const double _vPad = 12;
  static const double _align = 0.20; // 当前行位于歌词区域约 20% 高度处（对齐 MeiloX）
  static const int _maxBlurDistance = 4;

  /// 每远一行增加的模糊 sigma（逻辑像素）：0 / 1.15 / 2.3 / 3.45 / 4.6
  static const double _blurPerLine = 1.15;

  final ScrollController _controller = ScrollController();

  List<double>? _offsets;
  List<double>? _heights;
  double _cachedWidth = -1;
  double _cachedBase = -1;
  TextScaler? _cachedScaler;
  List<LyricLine>? _cachedLines;
  TextStyle? _cachedInherited;

  /// 用户手动滑动浏览歌词中：暂时不做模糊、不自动跟随
  bool _browsing = false;
  Timer? _browseTimer;
  bool _jumpScheduled = false;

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
      _heights = null;
      _scheduleJumpToActive();
      return;
    }
    if (old.activeIndex != widget.activeIndex && widget.activeIndex >= 0 && !_browsing) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted || _browsing) return;
        _animateToIndex(widget.activeIndex);
      });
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
      if (!mounted) return;
      final target = _targetFor(widget.activeIndex);
      if (_controller.hasClients) _controller.jumpTo(target);
    });
  }

  double _targetFor(int index) {
    final offsets = _offsets;
    if (offsets == null || index < 0 || index >= widget.lines.length) return 0;
    final raw = offsets[index];
    if (!_controller.hasClients) return raw;
    final max = _controller.position.maxScrollExtent;
    return raw.clamp(0.0, max < 0 ? 0.0 : max).toDouble();
  }

  void _animateToIndex(int index, {bool force = false}) {
    if (!mounted || !_controller.hasClients) return;
    if (index < 0 || index >= widget.lines.length) return;
    if (!force && _browsing) return;
    _controller.animateTo(
      _targetFor(index),
      duration: const Duration(milliseconds: 620),
      curve: Curves.easeInOutCubic,
    );
  }

  /// 用户开始手动滑动：切到浏览状态并重置 5 秒计时
  void _beginBrowse() {
    _browseTimer?.cancel();
    if (!_browsing) setState(() => _browsing = true);
    _browseTimer = Timer(const Duration(seconds: 5), () {
      if (!mounted) return;
      setState(() => _browsing = false);
      _animateToIndex(widget.activeIndex);
    });
  }

  void _measure(
    double width,
    double base,
    TextScaler scaler,
    TextStyle inherited,
  ) {
    final contentWidth = (width - _hPad * 2).clamp(80.0, 2000.0);
    if (_offsets != null &&
        _cachedWidth == width &&
        _cachedBase == base &&
        _cachedScaler == scaler &&
        _cachedInherited == inherited &&
        identical(_cachedLines, widget.lines)) {
      return;
    }
    final mainStyle = _mainStyle(inherited, base, Colors.white);
    final transStyle = _transStyle(inherited, base, Colors.white);

    final offsets = <double>[];
    final heights = <double>[];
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
        h += 3 + trTp.height;
      }
      final itemHeight = h + _vPad * 2 + 1.0; // 1px 余量避免亚像素溢出
      heights.add(itemHeight);
      acc += itemHeight;
    }
    _offsets = offsets;
    _heights = heights;
    _cachedWidth = width;
    _cachedBase = base;
    _cachedScaler = scaler;
    _cachedInherited = inherited;
    _cachedLines = widget.lines;
  }

  TextStyle _mainStyle(TextStyle inherited, double base, Color color) {
    return inherited.merge(
      TextStyle(
        fontSize: base,
        height: 1.22,
        fontWeight: FontWeight.w700,
        letterSpacing: 0.1,
        color: color,
      ),
    );
  }

  TextStyle _transStyle(TextStyle inherited, double base, Color color) {
    return inherited.merge(
      TextStyle(
        fontSize: base * 0.64,
        height: 1.25,
        fontWeight: FontWeight.w500,
        color: color,
      ),
    );
  }

  double _blurFor(int distance) {
    if (_browsing || distance <= 0) return 0;
    final d = distance.clamp(0, _maxBlurDistance);
    return d * _blurPerLine;
  }

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, constraints) {
        final width = constraints.maxWidth;
        final height = constraints.maxHeight;
        final base = (width * 0.068).clamp(22.0, 31.0).toDouble();
        final scaler = MediaQuery.textScalerOf(context);
        final inherited = DefaultTextStyle.of(context).style;
        _measure(width, base, scaler, inherited);

        final activeIndex = (widget.activeIndex < 0 ? 0 : widget.activeIndex)
            .clamp(0, widget.lines.isEmpty ? 0 : widget.lines.length - 1);

        final list = NotificationListener<ScrollNotification>(
          onNotification: (n) {
            // 手指拖动时进入浏览状态；动量滚动不重置
            if (n is ScrollStartNotification && n.dragDetails != null) {
              _beginBrowse();
            } else if (n is ScrollUpdateNotification && n.dragDetails != null) {
              _beginBrowse();
            }
            return false;
          },
          child: ListView.builder(
            controller: _controller,
            physics: const BouncingScrollPhysics(
              parent: AlwaysScrollableScrollPhysics(),
            ),
            padding: EdgeInsets.only(
              top: height * _align,
              bottom: height * 0.60,
            ),
            itemCount: widget.lines.length,
            itemBuilder: (context, i) {
              final line = widget.lines[i];
              final active = i == activeIndex;
              final distance = (i - activeIndex).abs();
              final alpha = active
                  ? 1.0
                  : (_browsing ? 0.82 : (distance == 1 ? 0.58 : (distance == 2 ? 0.49 : 0.39)));
              final transAlpha = active
                  ? 0.72
                  : (_browsing ? 0.60 : alpha * 0.84);
              final blur = _blurFor(distance);
              final itemHeight = _heights != null && i < _heights!.length
                  ? _heights![i]
                  : null;

              Widget content = Padding(
                padding: const EdgeInsets.fromLTRB(_hPad, _vPad, _hPad, _vPad),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      line.text,
                      textAlign: TextAlign.left,
                      style: _mainStyle(
                        inherited,
                        base,
                        Colors.white.withValues(alpha: alpha),
                      ),
                    ),
                    if (line.translation.isNotEmpty)
                      Padding(
                        padding: const EdgeInsets.only(top: 3),
                        child: Text(
                          line.translation,
                          textAlign: TextAlign.left,
                          style: _transStyle(
                            inherited,
                            base,
                            Colors.white.withValues(alpha: transAlpha),
                          ),
                        ),
                      ),
                  ],
                ),
              );

              if (blur > 0.15) {
                content = ImageFiltered(
                  imageFilter: ImageFilter.blur(
                    sigmaX: blur,
                    sigmaY: blur,
                    tileMode: TileMode.decal,
                  ),
                  child: content,
                );
              }

              if (!active) {
                content = Transform.scale(
                  scale: 0.985,
                  alignment: Alignment.centerLeft,
                  child: content,
                );
              }

              return RepaintBoundary(
                child: GestureDetector(
                  behavior: HitTestBehavior.opaque,
                  onTap: () {
                    HapticFeedback.selectionClick();
                    _browseTimer?.cancel();
                    if (_browsing) setState(() => _browsing = false);
                    widget.onSeek(line.time);
                    _animateToIndex(i, force: true);
                  },
                  child: SizedBox(height: itemHeight, child: content),
                ),
              );
            },
          ),
        );

        return ShaderMask(
          shaderCallback: (rect) => const LinearGradient(
            begin: Alignment.topCenter,
            end: Alignment.bottomCenter,
            colors: [
              Colors.transparent,
              Colors.white,
              Colors.white,
              Colors.transparent,
            ],
            stops: [0.0, 0.11, 0.88, 1.0],
          ).createShader(rect),
          blendMode: BlendMode.dstIn,
          child: list,
        );
      },
    );
  }
}
