import 'dart:ui' as ui;

import 'package:flutter/material.dart';

/// 仿 iOS 26 / Apple Music / MeiloX 的液态玻璃材质。
///
/// 组成：背景模糊 + 提饱和 → 半透明染色渐变 → 顶部高光与底部内阴影 →
/// 细描边与悬浮投影。全部用系统合成层完成，避免逐帧 CPU 绘制。
///
/// 性能相关：
/// - 模糊/饱和滤镜按参数缓存复用，重复 build 不会新建 `ImageFilter`；
/// - [grouped] 为 true 且处于 [BackdropGroup] 内时使用 `BackdropFilter.grouped`，
///   多块互不重叠的玻璃共享同一次背景采样与模糊；
/// - [blur] 为 false 时不做背景模糊（用于叠加在已有玻璃上的选中指示器）。
class LiquidGlass extends StatelessWidget {
  const LiquidGlass({
    super.key,
    required this.child,
    this.borderRadius = const BorderRadius.all(Radius.circular(999)),
    this.blurSigma = 22,
    this.saturation = 1.6,
    this.tint = Colors.white,
    this.tintOpacity = 0.34,
    this.shadow = true,
    this.borderStrength = 1.0,
    this.blur = true,
    this.grouped = false,
    this.padding,
    this.width,
    this.height,
  });

  final Widget child;
  final BorderRadius borderRadius;
  final double blurSigma;
  final double saturation;
  final Color tint;
  final double tintOpacity;
  final bool shadow;
  final double borderStrength;
  final bool blur;
  final bool grouped;
  final EdgeInsetsGeometry? padding;
  final double? width;
  final double? height;

  static final Map<int, ui.ImageFilter> _filters = <int, ui.ImageFilter>{};

  static List<double> _saturationMatrix(double s) {
    final inv = 1 - s;
    const r = 0.2126;
    const g = 0.7152;
    const b = 0.0722;
    return <double>[
      r * inv + s, g * inv, b * inv, 0, 0,
      r * inv, g * inv + s, b * inv, 0, 0,
      r * inv, g * inv, b * inv + s, 0, 0,
      0, 0, 0, 1, 0,
    ];
  }

  /// 获取（并缓存）「模糊 + 提饱和」组合滤镜，供各处玻璃复用。
  static ui.ImageFilter filterOf(double sigma, double saturation) {
    final key = (sigma * 100).round() * 10000 + (saturation * 100).round();
    return _filters.putIfAbsent(
      key,
      () => ui.ImageFilter.compose(
        outer: ui.ColorFilter.matrix(_saturationMatrix(saturation)),
        inner: ui.ImageFilter.blur(
          sigmaX: sigma,
          sigmaY: sigma,
          tileMode: TileMode.mirror,
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final radius = borderRadius;
    final content = Padding(
      padding: padding ?? EdgeInsets.zero,
      child: child,
    );

    final stack = Stack(
      children: [
        Positioned.fill(
          child: DecoratedBox(
            decoration: BoxDecoration(
              gradient: LinearGradient(
                begin: Alignment.topLeft,
                end: Alignment.bottomRight,
                colors: [
                  tint.withValues(alpha: (tintOpacity + 0.08).clamp(0.0, 1.0)),
                  tint.withValues(alpha: (tintOpacity - 0.08).clamp(0.0, 1.0)),
                ],
              ),
            ),
          ),
        ),
        Positioned.fill(
          child: CustomPaint(
            painter: _GlassSheenPainter(
              radius: radius,
              strength: borderStrength,
              light: tint.computeLuminance() > 0.5,
            ),
          ),
        ),
        content,
      ],
    );

    Widget inner = stack;
    if (blur) {
      final filter = filterOf(blurSigma, saturation);
      final canGroup = grouped && BackdropGroup.of(context) != null;
      inner = canGroup
          ? BackdropFilter.grouped(filter: filter, child: stack)
          : BackdropFilter(filter: filter, child: stack);
    }

    final surface = ClipRRect(borderRadius: radius, child: inner);

    return Container(
      width: width,
      height: height,
      decoration: BoxDecoration(
        borderRadius: radius,
        boxShadow: shadow
            ? [
                BoxShadow(
                  color: const Color(0xFF000000).withValues(alpha: 0.10),
                  blurRadius: 22,
                  offset: const Offset(0, 8),
                  spreadRadius: -4,
                ),
                BoxShadow(
                  color: const Color(0xFF000000).withValues(alpha: 0.05),
                  blurRadius: 4,
                  offset: const Offset(0, 1),
                ),
              ]
            : null,
      ),
      child: surface,
    );
  }
}

class _GlassSheenPainter extends CustomPainter {
  const _GlassSheenPainter({
    required this.radius,
    required this.strength,
    required this.light,
  });

  final BorderRadius radius;
  final double strength;
  final bool light;

  @override
  void paint(Canvas canvas, Size size) {
    final rect = Offset.zero & size;
    final rrect = radius.toRRect(rect);
    canvas.save();
    canvas.clipRRect(rrect);

    // 顶部高光：模拟玻璃弯曲表面接受的天光。
    final topLight = Paint()
      ..shader = LinearGradient(
        begin: Alignment.topCenter,
        end: Alignment.bottomCenter,
        colors: [
          Colors.white.withValues(alpha: 0.32 * strength),
          Colors.white.withValues(alpha: 0.08 * strength),
          Colors.white.withValues(alpha: 0.0),
        ],
        stops: const [0.0, 0.28, 0.62],
      ).createShader(rect);
    canvas.drawRect(rect, topLight);

    // 底部内阴影：增加厚度与液体感。
    final bottomShade = Paint()
      ..shader = LinearGradient(
        begin: Alignment.topCenter,
        end: Alignment.bottomCenter,
        colors: [
          Colors.black.withValues(alpha: 0.0),
          Colors.black.withValues(alpha: 0.02 * strength),
          Colors.black.withValues(alpha: (light ? 0.05 : 0.10) * strength),
        ],
        stops: const [0.62, 0.86, 1.0],
      ).createShader(rect);
    canvas.drawRect(rect, bottomShade);

    // 左/右上角的镜面反光弧。
    final corner = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.4 * strength
      ..strokeCap = StrokeCap.round
      ..shader = LinearGradient(
        begin: Alignment.topLeft,
        end: Alignment.bottomRight,
        colors: [
          Colors.white.withValues(alpha: light ? 0.72 : 0.5),
          Colors.white.withValues(alpha: 0.0),
        ],
        stops: const [0.0, 0.5],
      ).createShader(rect);
    canvas.drawRRect(rrect.deflate(1.0), corner);
    canvas.restore();

    // 外缘细描边：白色高光 + 极淡的暗线，让玻璃在纯白背景上仍有边界。
    final outer = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.0
      ..shader = LinearGradient(
        begin: Alignment.topLeft,
        end: Alignment.bottomRight,
        colors: [
          Colors.black.withValues(alpha: 0.08 * strength),
          Colors.black.withValues(alpha: 0.05 * strength),
          Colors.black.withValues(alpha: 0.10 * strength),
        ],
      ).createShader(rect);
    canvas.drawRRect(rrect.deflate(0.5), outer);

    final innerWhite = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.0 * strength
      ..shader = LinearGradient(
        begin: Alignment.topCenter,
        end: Alignment.bottomCenter,
        colors: [
          Colors.white.withValues(alpha: 0.78),
          Colors.white.withValues(alpha: 0.22),
          Colors.white.withValues(alpha: 0.45),
        ],
        stops: const [0.0, 0.55, 1.0],
      ).createShader(rect);
    canvas.drawRRect(rrect.deflate(1.0), innerWhite);
  }

  @override
  bool shouldRepaint(_GlassSheenPainter old) =>
      old.radius != radius || old.strength != strength || old.light != light;
}
