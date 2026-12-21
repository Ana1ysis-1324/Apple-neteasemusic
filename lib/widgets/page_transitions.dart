import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

/// 全局「路由转场进行中」计数：任何路由的进入 / 退出 / 预测返回手势只要
/// 动画还没落定，计数就大于 0。玻璃材质在计数大于 0 时降级为静态底色，
/// 避免转场期间每帧执行 g1455 的背景捕获与片元着色器。
final ValueNotifier<int> kActiveRouteTransitions = ValueNotifier<int>(0);

/// 跟踪 Navigator 中所有路由的转场动画，维护 [kActiveRouteTransitions]。
///
/// 普通 push / pop、按钮返回、预测返回侧滑中的每一帧都会让路由的
/// [AnimationController] 处于 `forward` / `reverse` 状态；返回手势把
/// 控制器值直接改到 (0, 1) 区间时状态同样会切换为 `forward` / `reverse`，
/// 因此只监听状态变化就能覆盖全部转场。
class RouteActivityObserver extends NavigatorObserver {
  final Map<TransitionRoute<dynamic>, AnimationStatusListener> _watchers =
      <TransitionRoute<dynamic>, AnimationStatusListener>{};
  final Set<TransitionRoute<dynamic>> _active = <TransitionRoute<dynamic>>{};

  @override
  void didPush(Route<dynamic> route, Route<dynamic>? previousRoute) {
    _attach(route);
  }

  @override
  void didPop(Route<dynamic> route, Route<dynamic>? previousRoute) {
    // 路由在 reverse 动画结束（dismissed）时由状态监听自动移出，这里不重复处理。
  }

  @override
  void didRemove(Route<dynamic> route, Route<dynamic>? previousRoute) {
    _detach(route);
  }

  @override
  void didReplace({Route<dynamic>? newRoute, Route<dynamic>? oldRoute}) {
    _detach(oldRoute);
    _attach(newRoute);
  }

  void _attach(Route<dynamic>? route) {
    if (route is! TransitionRoute<dynamic>) return;
    final Animation<double>? animation = route.animation;
    if (animation == null || _watchers.containsKey(route)) return;

    void listener(AnimationStatus status) {
      final bool busy =
          status == AnimationStatus.forward || status == AnimationStatus.reverse;
      final bool changed = busy ? _active.add(route) : _active.remove(route);
      if (changed) kActiveRouteTransitions.value = _active.length;
    }

    _watchers[route] = listener;
    animation.addStatusListener(listener);
    if (animation.status == AnimationStatus.forward ||
        animation.status == AnimationStatus.reverse) {
      _active.add(route);
      kActiveRouteTransitions.value = _active.length;
    }
  }

  void _detach(Route<dynamic>? route) {
    if (route is! TransitionRoute<dynamic>) return;
    final AnimationStatusListener? listener = _watchers.remove(route);
    if (listener != null) route.animation?.removeStatusListener(listener);
    if (_active.remove(route)) {
      kActiveRouteTransitions.value = _active.length;
    }
  }
}

/// 轻量页面转场：只做水平位移（`Transform.translate`），不做整页缩放、
/// 圆角裁剪或透明度淡入淡出。
///
/// Flutter 默认的 `PredictiveBackPageTransitionsBuilder` 会把整页包进
/// `Transform.scale` + `Opacity` + `ClipRRect(圆角)`：全屏 `Opacity` 与圆角
/// 裁剪在 Impeller 下每帧都要走离屏图层 / clip pass，首页、歌单页这种
/// 图片 + 文字密集的页面在侧滑返回时会明显掉帧。这里改成与 iOS 类似的
/// 整页右滑：只改变图层的平移矩阵，交给合成器处理，是 GPU 成本最低的
/// 转场方式；同时仍完整接管 Android 14+ 的预测返回手势（跟手拖动、松手
/// 取消 / 提交），交互手感不变。
class SmoothPageTransitionsBuilder extends PageTransitionsBuilder {
  const SmoothPageTransitionsBuilder();

  @override
  Duration get transitionDuration => const Duration(milliseconds: 280);

  @override
  Widget buildTransitions<T>(
    PageRoute<T> route,
    BuildContext context,
    Animation<double> animation,
    Animation<double> secondaryAnimation,
    Widget child,
  ) {
    return _SmoothPageTransition(
      route: route,
      animation: animation,
      child: child,
    );
  }
}

class _SmoothPageTransition extends StatefulWidget {
  const _SmoothPageTransition({
    required this.route,
    required this.animation,
    required this.child,
  });

  final PageRoute<dynamic> route;
  final Animation<double> animation;
  final Widget child;

  @override
  State<_SmoothPageTransition> createState() => _SmoothPageTransitionState();
}

class _SmoothPageTransitionState extends State<_SmoothPageTransition>
    with WidgetsBindingObserver {
  /// 是否正在跟手拖动返回手势（由系统预测返回事件驱动）。
  bool _dragging = false;

  /// 是否处于「松手提交」后的收尾动画：需要从松手时的位置连续滑出，
  /// 而不是跳回起点重新开始。
  bool _committing = false;

  /// 松手提交瞬间页面已经滑出的比例（0~1）。
  double _commitFrom = 0;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  bool handleStartBackGesture(PredictiveBackEvent backEvent) {
    final PageRoute<dynamic> route = widget.route;
    if (backEvent.isButtonEvent || !route.isCurrent || !route.popGestureEnabled) {
      return false;
    }
    _dragging = true;
    _committing = false;
    _commitFrom = 0;
    route.handleStartBackGesture(progress: 1 - backEvent.progress);
    return true;
  }

  @override
  void handleUpdateBackGestureProgress(PredictiveBackEvent backEvent) {
    if (!_dragging) return;
    widget.route.handleUpdateBackGestureProgress(progress: 1 - backEvent.progress);
  }

  @override
  void handleCancelBackGesture() {
    if (!_dragging) return;
    _dragging = false;
    widget.route.handleCancelBackGesture();
  }

  @override
  void handleCommitBackGesture() {
    if (!_dragging) return;
    _dragging = false;
    _commitFrom = (1 - widget.animation.value).clamp(0.0, 1.0);
    _committing = true;
    widget.route.handleCommitBackGesture();
  }

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: widget.animation,
      child: widget.child,
      builder: (BuildContext context, Widget? child) {
        final double v = widget.animation.value;
        final double t;
        if (_committing) {
          // 松手提交：路由动画从 1 反向到 0，把剩余位移从 _commitFrom 平滑补到 1。
          final double u = (1 - v).clamp(0.0, 1.0);
          t = _commitFrom + (1 - _commitFrom) * Curves.easeOutCubic.transform(u);
        } else {
          // 跟手拖动 / 取消回弹 / 普通 push、pop：位移比例 = 1 - 路由动画值。
          t = (1 - v).clamp(0.0, 1.0);
        }
        if (t <= 0.0) return child!;
        return Transform.translate(
          offset: Offset(t * MediaQuery.sizeOf(context).width, 0),
          child: child,
        );
      },
    );
  }
}
