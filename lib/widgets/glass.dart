import 'package:flutter/material.dart';
import 'package:g1455/g1455.dart';

import '../perf_mode.dart';
import '../theme.dart';
import 'page_transitions.dart';

/// 液态玻璃材质预设。
///
/// 底层使用开源库 [g1455](https://github.com/PlugFox/g1455)（Flutter 3.47+，
/// 全部由纯 Dart + 片元着色器实现，无平台通道）：每个 `GlassSurface` 从
/// [GlassHost] 共享的一次背景捕获里取样，着色器完成 **边缘折射（透镜位移）+
/// 模糊 + 半透明染色 + 边缘高光（rim）**，视觉与 Apple iOS 26 / Apple Music 的
/// Liquid Glass 一致，而不是仅仅叠一层背景模糊。
///
/// 三种预设都基于 `GlassFinish.frosted`（模糊）并压低白色染色：
/// - [clear]：底部导航胶囊 / 搜索圆钮，最清透，滚动到下方的封面颜色能明显透出；
/// - [mini]：迷你播放器，染色略亮保证歌名可读；
/// - [bar]：顶部标题栏 / 二级页固定栏，滚动内容从玻璃下方经过并透出模糊色彩。
class GlassStyles {
  GlassStyles._();

  static final GlassFinish _clearLight = GlassFinish.frosted.copyWith(
    tint: const Color.fromRGBO(255, 255, 255, 0.16),
    blurSigmaLogical: 7,
  );

  static final GlassFinish _clearDark = GlassFinish.frosted.copyWith(
    tint: const Color.fromRGBO(28, 28, 30, 0.42),
    blurSigmaLogical: 7,
  );

  static final GlassFinish _miniLight = GlassFinish.frosted.copyWith(
    tint: const Color.fromRGBO(255, 255, 255, 0.30),
    blurSigmaLogical: 7,
  );

  static final GlassFinish _miniDark = GlassFinish.frosted.copyWith(
    tint: const Color.fromRGBO(28, 28, 30, 0.62),
    blurSigmaLogical: 7,
  );

  static final GlassFinish _barLight = GlassFinish.frosted.copyWith(
    tint: const Color.fromRGBO(255, 255, 255, 0.30),
    blurSigmaLogical: 11,
  );

  static final GlassFinish _barDark = GlassFinish.frosted.copyWith(
    tint: const Color.fromRGBO(24, 24, 26, 0.66),
    blurSigmaLogical: 11,
  );

  /// 底部导航 / 搜索圆钮：最清透，滚动到下方的封面颜色能明显透出。
  static GlassFinish get clear => appTheme.isDark ? _clearDark : _clearLight;

  /// 迷你播放器：染色略亮保证歌名可读。
  static GlassFinish get mini => appTheme.isDark ? _miniDark : _miniLight;

  /// 顶部标题栏 / 二级页固定栏。
  static GlassFinish get bar => appTheme.isDark ? _barDark : _barLight;
}

/// 液态玻璃组件：对 [GlassSurface] 的轻量封装，保留项目内统一的圆角、内边距、
/// 尺寸与柔和投影参数。
///
/// 注意：必须位于 [GlassHost] 之下（见 `main.dart` 的 `MaterialApp.builder`），
/// 由 host 统一捕获其下方的页面内容再交给着色器折射/模糊。
/// 监听当前 Navigator 的「返回手势进行中」状态，以及全局路由转场状态。
///
/// Android 预测返回 / 全面屏侧滑返回在手势期间会每帧对整页做位移；普通的
/// push / pop 转场期间页面同样逐帧变化。只要处于其中任意一种状态，玻璃
/// 表面仍参与 g1455 的背景捕获与片元着色器，就会和转场抢 GPU 导致掉帧。
/// 玻璃组件用它在转场期间降级为近似外观的静态半透明底色，转场结束立即
/// 恢复真正的液态玻璃。
class GlassGestureWatcher extends StatelessWidget {
  const GlassGestureWatcher({super.key, required this.builder});

  final Widget Function(BuildContext context, bool gestureActive) builder;

  @override
  Widget build(BuildContext context) {
    watchAppTheme(context);
    final navigator = Navigator.maybeOf(context);
    if (navigator == null) {
      return ValueListenableBuilder<int>(
        valueListenable: kActiveRouteTransitions,
        builder: (context, count, _) => builder(context, count > 0),
      );
    }
    return ValueListenableBuilder<bool>(
      valueListenable: navigator.userGestureInProgressNotifier,
      builder: (context, gesture, _) {
        if (gesture) return builder(context, true);
        return ValueListenableBuilder<int>(
          valueListenable: kActiveRouteTransitions,
          builder: (context, count, _) => builder(context, count > 0),
        );
      },
    );
  }
}

/// 返回手势期间替代 [GlassSurface] 的静态底色：根据材质预设的白色染色强度
/// 生成近似玻璃的半透明填充 + 细白描边。不采样背景、不跑着色器，尺寸行为与
/// [GlassSurface] 一致（跟随 child）。
class GlassFallback extends StatelessWidget {
  const GlassFallback({
    super.key,
    required this.child,
    this.borderRadius = BorderRadius.zero,
    this.finish,
    this.presence = 1,
  });

  final Widget child;
  final BorderRadius borderRadius;
  final GlassFinish? finish;
  final double presence;

  @override
  Widget build(BuildContext context) {
    watchAppTheme(context);
    final p = presence.clamp(0.0, 1.0);
    final tintAlpha = (finish ?? GlassStyles.clear).tint.a;
    final alpha = ((0.52 + tintAlpha) * p).clamp(0.0, 1.0);
    final base = appTheme.isDark ? const Color(0xFF1C1C1E) : Colors.white;
    return DecoratedBox(
      decoration: BoxDecoration(
        color: base.withValues(alpha: alpha),
        borderRadius: borderRadius,
        border: Border.all(
          color: mGlassEdge.withValues(alpha: mGlassEdge.a * p),
          width: 0.6,
        ),
      ),
      child: child,
    );
  }
}

class LiquidGlass extends StatelessWidget {
  const LiquidGlass({
    super.key,
    required this.child,
    this.borderRadius = const BorderRadius.all(Radius.circular(999)),
    this.finish,
    this.presence = 1,
    this.shadow = true,
    this.padding,
    this.width,
    this.height,
  });

  final Widget child;
  final BorderRadius borderRadius;

  /// 材质预设，默认 [GlassStyles.clear]。
  final GlassFinish? finish;

  /// 玻璃「存在」的程度 0~1：用于顶部栏随滚动渐入，0 时不采样也不绘制。
  final double presence;

  /// 是否在玻璃下方画一层柔和投影，让玻璃看起来悬浮在内容之上。
  final bool shadow;

  final EdgeInsetsGeometry? padding;
  final double? width;
  final double? height;

  @override
  Widget build(BuildContext context) {
    watchAppTheme(context);
    watchPerfMode(context);
    // 流畅模式（老设备优化）：不做背景捕获与片元着色器，直接用静态半透明底色。
    if (perfMode.lite) return _buildLite(context);
    return GlassGestureWatcher(
      builder: (context, gesture) => _buildSurface(context, gesture),
    );
  }

  /// 流畅模式的轻量表面：与转场降级一致的静态半透明填充 + 细描边，
  /// 投影只保留一层小半径柔光，避免旧 GPU 上的大半径阴影开销。
  Widget _buildLite(BuildContext context) {
    final material = finish ?? GlassStyles.clear;
    Widget surface = GlassFallback(
      borderRadius: borderRadius,
      finish: material,
      presence: presence.clamp(0.0, 1.0),
      child: Padding(padding: padding ?? EdgeInsets.zero, child: child),
    );
    if (width != null || height != null) {
      surface = SizedBox(width: width, height: height, child: surface);
    }
    if (!shadow) return surface;
    return DecoratedBox(
      decoration: BoxDecoration(
        borderRadius: borderRadius,
        boxShadow: [
          BoxShadow(
            color: const Color(
              0xFF000000,
            ).withValues(alpha: mGlassShadowAlpha * 0.55),
            blurRadius: 8,
            offset: const Offset(0, 2),
          ),
        ],
      ),
      child: surface,
    );
  }

  Widget _buildSurface(BuildContext context, bool gesture) {
    // 被隐藏的页面（IndexedStack 非当前页）或被不透明路由完全盖住时，
    // TickerMode 会被关闭。此时把 presence 置 0：g1455 会把这个表面从
    // 背景捕获的图集里移除，既不做捕获也不绘制，避免「看不见的玻璃」拖慢
    // 当前页面的滚动与切换。
    // 返回手势（预测返回 / 侧滑）期间同样不参与捕获，改用静态半透明底色。
    final active = TickerMode.of(context);
    final effectivePresence = active ? presence : 0.0;
    final material = finish ?? GlassStyles.clear;
    final inner = Padding(
      padding: padding ?? EdgeInsets.zero,
      child: child,
    );
    Widget surface = (active && !gesture)
        ? GlassSurface(
            borderRadius: borderRadius,
            finish: material,
            labelled: false,
            presence: effectivePresence,
            child: inner,
          )
        : GlassFallback(
            borderRadius: borderRadius,
            finish: material,
            presence: effectivePresence,
            child: inner,
          );
    if (width != null || height != null) {
      surface = SizedBox(width: width, height: height, child: surface);
    }
    if (!shadow) return surface;

    // 投影画在玻璃下方（只保留很淡的一层，避免半透明玻璃内部被阴影压暗）。
    return DecoratedBox(
      decoration: BoxDecoration(
        borderRadius: borderRadius,
        boxShadow: [
          BoxShadow(
            color: const Color(0xFF000000).withValues(
              alpha: mGlassShadowAlpha,
            ),
            blurRadius: 22,
            offset: const Offset(0, 8),
            spreadRadius: -4,
          ),
        ],
      ),
      child: surface,
    );
  }
}
