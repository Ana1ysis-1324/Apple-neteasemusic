/// Apple Music 风格滚动歌词
///
/// 特点：左对齐、粗体大字号、当前行高亮（其余行随距离渐暗）、
/// 行距紧凑、自动平滑滚动、上下渐隐、点击任意一行跳转到对应时间。
library;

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
  static const double _hPad = 30;
  static const double _vPad = 12;
  static const double _align = 0.32; // 当前行位于歌词区域约 32% 高度处

  final ScrollController _controller = ScrollController();

  List<double>? _offsets;
  List<double>? _heights;
  double _cachedWidth = -1;
  double _cachedBase = -1;
  TextScaler? _cachedScaler;
  List<LyricLine>? _cachedLines;
  TextStyle? _cachedInherited;

  DateTime _holdUntil = DateTime.fromMillisecondsSinceEpoch(0);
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
    if (old.activeIndex != widget.activeIndex && widget.activeIndex >= 0) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        if (DateTime.now().isBefore(_holdUntil)) return;
        _animateToIndex(widget.activeIndex);
      });
    }
  }

  @override
  void dispose() {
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
    if (!force && DateTime.now().isBefore(_holdUntil)) return;
    _controller.animateTo(
      _targetFor(index),
      duration: const Duration(milliseconds: 620),
      curve: Curves.easeInOutCubic,
    );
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
    final mainStyle = inherited.merge(
      TextStyle(
        fontSize: base,
        height: 1.45,
        fontWeight: FontWeight.w800,
        letterSpacing: 0.2,
      ),
    );
    final transSize = base * 0.6;
    final transStyle = inherited.merge(
      TextStyle(fontSize: transSize, height: 1.4, fontWeight: FontWeight.w500),
    );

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
        h += 2 + trTp.height;
      }
      final itemHeight = h + _vPad * 2 + 1.0; // 1px 余量，避免字体测量与实际渲染的亚像素差造成溢出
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

  double _alphaFor(int distance, bool active) {
    if (active) return 1.0;
    if (distance == 1) return 0.50;
    if (distance == 2) return 0.38;
    return 0.30;
  }

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, constraints) {
        final width = constraints.maxWidth;
        final height = constraints.maxHeight;
        final base = (width * 0.070).clamp(23.0, 34.0).toDouble();
        final scaler = MediaQuery.textScalerOf(context);
        final inherited = DefaultTextStyle.of(context).style;
        _measure(width, base, scaler, inherited);

        final activeIndex = widget.activeIndex < 0 ? 0 : widget.activeIndex;
        final list = NotificationListener<ScrollNotification>(
          onNotification: (n) {
            // 用户手动滑动时，暂时不要自动跳回当前歌词
            if (n is ScrollStartNotification && n.dragDetails != null) {
              _holdUntil = DateTime.now().add(const Duration(seconds: 5));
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
              bottom: height * 0.62,
            ),
            itemCount: widget.lines.length,
            itemBuilder: (context, i) {
              final line = widget.lines[i];
              final active = i == activeIndex;
              final distance = (i - activeIndex).abs();
              final alpha = _alphaFor(distance, active);
              final itemHeight = _heights != null && i < _heights!.length
                  ? _heights![i]
                  : null;
              return RepaintBoundary(
                child: GestureDetector(
                  behavior: HitTestBehavior.opaque,
                  onTap: () {
                    HapticFeedback.selectionClick();
                    _holdUntil = DateTime.now().add(const Duration(seconds: 2));
                    widget.onSeek(line.time);
                    _animateToIndex(i, force: true);
                  },
                  child: SizedBox(
                    height: itemHeight,
                    child: Padding(
                      padding: const EdgeInsets.symmetric(
                        horizontal: _hPad,
                        vertical: _vPad,
                      ),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          AnimatedDefaultTextStyle(
                            duration: const Duration(milliseconds: 280),
                            curve: Curves.easeOut,
                            style: inherited.merge(
                              TextStyle(
                                fontSize: base,
                                height: 1.45,
                                fontWeight: active
                                    ? FontWeight.w800
                                    : FontWeight.w700,
                                letterSpacing: 0.2,
                                color: Colors.white.withValues(alpha: alpha),
                                shadows: active
                                    ? const [
                                        Shadow(
                                          color: Color(0x66000000),
                                          blurRadius: 16,
                                          offset: Offset(0, 2),
                                        ),
                                      ]
                                    : null,
                              ),
                            ),
                            child: Text(line.text, textAlign: TextAlign.left),
                          ),
                          if (line.translation.isNotEmpty)
                            Padding(
                              padding: const EdgeInsets.only(top: 4),
                              child: AnimatedDefaultTextStyle(
                                duration: const Duration(milliseconds: 280),
                                curve: Curves.easeOut,
                                style: inherited.merge(
                                  TextStyle(
                                    fontSize: base * 0.58,
                                    height: 1.4,
                                    fontWeight: active
                                        ? FontWeight.w600
                                        : FontWeight.w500,
                                    color: Colors.white.withValues(
                                      alpha: active
                                          ? 0.82
                                          : (alpha * 0.85)
                                                .clamp(0.0, 0.70)
                                                .toDouble(),
                                    ),
                                  ),
                                ),
                                child: Text(
                                  line.translation,
                                  textAlign: TextAlign.left,
                                ),
                              ),
                            ),
                        ],
                      ),
                    ),
                  ),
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
            stops: [0.0, 0.08, 0.86, 1.0],
          ).createShader(rect),
          blendMode: BlendMode.dstIn,
          child: list,
        );
      },
    );
  }
}
