import 'package:flutter/material.dart';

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

/// 1.1.7 同款 Android 预测返回 / 淡入前进转场 + 转场期间快照加速。
///
/// 外观完全沿用 Flutter 默认的 [PredictiveBackPageTransitionsBuilder]：
/// 手势侧滑时页面按 Android 共享元素规范缩放、位移、加圆角并淡出，露出下层
/// 页面；普通打开 / 返回则使用 `FadeForwardsPageTransitionsBuilder`。这里不改
/// 任何动画参数，只在「页面正在被缩放 / 裁剪 / 淡出」的这段时间里，用
/// [SnapshotWidget] 把整页内容一次性截成位图再参与变换。
///
/// 为什么能变流畅：歌单页是整屏图片 + 文字的复杂页面，默认转场每帧都要按新的
/// 缩放矩阵和圆角裁剪重新栅格化整页内容；用快照后每帧只是对同一张位图做缩放、
/// 裁剪和透明度合成，页面内容不再重复栅格化（Flutter 自己的 Zoom 转场也是
/// 这样优化的）。打开页面（forward）时不启用快照，避免加载中的页面内容被冻结。
class SnapshotPredictiveBackTransitionsBuilder extends PageTransitionsBuilder {
  const SnapshotPredictiveBackTransitionsBuilder();

  @override
  Duration get transitionDuration =>
      const PredictiveBackPageTransitionsBuilder().transitionDuration;

  @override
  Widget buildTransitions<T>(
    PageRoute<T> route,
    BuildContext context,
    Animation<double> animation,
    Animation<double> secondaryAnimation,
    Widget child,
  ) {
    // 快照必须放在转场的 Transform / ClipRRect / Opacity 之下：它替换的是
    // 「被变换的页面内容」，变换本身仍由框架默认转场逐帧施加在快照图上。
    final Widget snapshotted = _TransitionSnapshot(
      route: route,
      animation: animation,
      child: child,
    );
    return const PredictiveBackPageTransitionsBuilder().buildTransitions(
      route,
      context,
      animation,
      secondaryAnimation,
      snapshotted,
    );
  }
}

class _TransitionSnapshot extends StatefulWidget {
  const _TransitionSnapshot({
    required this.route,
    required this.animation,
    required this.child,
  });

  final PageRoute<dynamic> route;
  final Animation<double> animation;
  final Widget child;

  @override
  State<_TransitionSnapshot> createState() => _TransitionSnapshotState();
}

class _TransitionSnapshotState extends State<_TransitionSnapshot> {
  final SnapshotController _controller = SnapshotController();
  NavigatorState? _navigator;
  bool _active = false;

  @override
  void initState() {
    super.initState();
    widget.animation.addStatusListener(_onStatusChanged);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final NavigatorState? navigator = Navigator.maybeOf(context);
    if (!identical(navigator, _navigator)) {
      _navigator?.userGestureInProgressNotifier.removeListener(_refresh);
      _navigator = navigator;
      _navigator?.userGestureInProgressNotifier.addListener(_refresh);
      _refresh();
    }
  }

  @override
  void didUpdateWidget(covariant _TransitionSnapshot oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.animation != widget.animation) {
      oldWidget.animation.removeStatusListener(_onStatusChanged);
      widget.animation.addStatusListener(_onStatusChanged);
      _refresh();
    }
  }

  @override
  void dispose() {
    widget.animation.removeStatusListener(_onStatusChanged);
    _navigator?.userGestureInProgressNotifier.removeListener(_refresh);
    _controller.dispose();
    super.dispose();
  }

  void _onStatusChanged(AnimationStatus _) => _refresh();

  void _refresh() {
    // 只在「返回」相关阶段启用快照：
    // - 预测返回手势进行中（拖动、取消回弹、松手提交都由 userGestureInProgress 覆盖）；
    // - 路由反向动画（按钮返回 / 系统返回的 pop 收尾）。
    // 正向 push 不启用，页面加载出来的新内容可以正常显示。
    final bool gesture = _navigator?.userGestureInProgress ?? false;
    final bool reverse = widget.animation.status == AnimationStatus.reverse;
    final bool active = gesture || reverse;
    if (active == _active) return;
    _active = active;
    _controller.allowSnapshotting = active;
    if (!active) _controller.clear();
  }

  @override
  Widget build(BuildContext context) {
    // permissive：如果页面里含平台视图（如网页登录页）会自动退回实时绘制，
    // 不会抛异常，只是不享受快照加速。
    return SnapshotWidget(
      controller: _controller,
      mode: SnapshotMode.permissive,
      autoresize: true,
      child: widget.child,
    );
  }
}
