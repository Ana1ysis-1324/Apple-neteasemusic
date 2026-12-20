import 'package:flutter/material.dart';

import '../app_scope.dart';
import '../theme.dart';
import 'common.dart';
import 'glass.dart';

/// MeiloX 主界面底栏与迷你播放器的统一度量（单位 dp）。
class MeiloX {
  static const double navHeight = 60;
  static const double navBottomMargin = 8;
  static const double navSideMargin = 20;
  static const double navGap = 8;
  static const double searchSize = 60;
  static const double miniPlayerHeight = 50;
  static const double miniPlayerGap = 8;

  /// 底部三块玻璃（导航胶囊 / 搜索圆钮 / 迷你播放器）共用的模糊与饱和度：
  /// 参数完全一致时，引擎可以把它们合并成同一次背景采样与模糊。
  static const double glassBlur = 22;
  static const double glassSaturation = 1.65;
  static const double glassTint = 0.30;
  static const double miniGlassTint = 0.44;

  /// 页面底部安全留白：底栏 + 迷你播放器 + 系统手势区。
  static double bottomInset(BuildContext context) {
    final safe = MediaQuery.paddingOf(context).bottom;
    return safe + navBottomMargin + navHeight + 20 + miniPlayerHeight + miniPlayerGap;
  }

  static double bottomBarTop(BuildContext context) {
    final safe = MediaQuery.paddingOf(context).bottom;
    return safe + navBottomMargin + navHeight;
  }
}

/// Apple Music 风格的顶部液态玻璃：模糊 + 提饱和 → 可透出下方滚动的内容，
/// 白色染色随收起进度 [progress]（0 展开 → 1 收起）渐入，底部带发丝高光边。
///
/// 展开状态（progress ≈ 0）不创建 `BackdropFilter`，静止时零模糊开销。
class MeiloXTopGlass extends StatelessWidget {
  const MeiloXTopGlass({
    super.key,
    required this.progress,
    this.base = Colors.white,
  });

  final double progress;
  final Color base;

  @override
  Widget build(BuildContext context) {
    final t = progress.clamp(0.0, 1.0);
    return IgnorePointer(
      child: ClipRect(
        child: Stack(
          fit: StackFit.expand,
          children: [
            if (t > 0.015)
              BackdropFilter(
                filter: LiquidGlass.filterOf(22, 1.65),
                child: DecoratedBox(
                  decoration: BoxDecoration(
                    gradient: LinearGradient(
                      begin: Alignment.topCenter,
                      end: Alignment.bottomCenter,
                      colors: [
                        base.withValues(alpha: 0.26 + 0.40 * t),
                        base.withValues(alpha: 0.14 + 0.34 * t),
                      ],
                    ),
                  ),
                ),
              ),
            if (t > 0.015)
              Positioned(
                left: 0,
                right: 0,
                bottom: 0,
                height: 1,
                child: Opacity(
                  opacity: t,
                  child: const Column(
                    children: [
                      Expanded(child: ColoredBox(color: Color(0x8CFFFFFF))),
                      SizedBox(height: 0.5, child: ColoredBox(color: Color(0x14000000))),
                    ],
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }
}

/// MeiloX 风格的大标题顶部栏：滚动时大标题收起，顶部保留液态玻璃与右侧胶囊。
///
/// 折叠状态由内部监听 [controller] 维护（只重建头部本身，不触发整页 setState）；
/// 大标题淡出与玻璃渐入使用 `LayoutBuilder` 的连续收起进度，滚动过渡更顺滑。
class MeiloXSliverHeader extends StatefulWidget {
  const MeiloXSliverHeader({
    super.key,
    required this.title,
    this.controller,
    this.actions = const [],
    this.showBack = false,
    this.expandedHeight = 126,
    this.background = Colors.white,
    this.collapseOffset = 64,
  });

  final String title;
  final ScrollController? controller;
  final List<Widget> actions;
  final bool showBack;
  final double expandedHeight;
  final Color background;
  final double collapseOffset;

  @override
  State<MeiloXSliverHeader> createState() => _MeiloXSliverHeaderState();
}

class _MeiloXSliverHeaderState extends State<MeiloXSliverHeader> {
  bool _collapsed = false;

  @override
  void initState() {
    super.initState();
    widget.controller?.addListener(_onScroll);
  }

  @override
  void didUpdateWidget(covariant MeiloXSliverHeader oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.controller != widget.controller) {
      oldWidget.controller?.removeListener(_onScroll);
      widget.controller?.addListener(_onScroll);
      _onScroll();
    }
  }

  @override
  void dispose() {
    widget.controller?.removeListener(_onScroll);
    super.dispose();
  }

  void _onScroll() {
    final c = widget.controller;
    if (c == null || !c.hasClients) return;
    final collapsed = c.offset > widget.collapseOffset;
    if (collapsed != _collapsed) {
      setState(() => _collapsed = collapsed);
    }
  }

  @override
  Widget build(BuildContext context) {
    return SliverAppBar(
      pinned: true,
      stretch: false,
      expandedHeight: widget.expandedHeight,
      toolbarHeight: 56,
      elevation: 0,
      scrolledUnderElevation: 0,
      surfaceTintColor: Colors.transparent,
      backgroundColor: Colors.transparent,
      automaticallyImplyLeading: false,
      centerTitle: true,
      leading: widget.showBack
          ? Center(
              child: IconButton(
                onPressed: () => Navigator.of(context).maybePop(),
                icon: const Icon(Icons.arrow_back_ios_new_rounded, size: 20, color: mText),
                padding: EdgeInsets.zero,
                constraints: const BoxConstraints(minWidth: 44, minHeight: 44),
              ),
            )
          : null,
      titleSpacing: widget.showBack ? 0 : 20,
      title: IgnorePointer(
        ignoring: !_collapsed,
        child: AnimatedOpacity(
          opacity: _collapsed ? 1 : 0,
          duration: const Duration(milliseconds: 180),
          child: Text(
            widget.title,
            style: const TextStyle(fontSize: 17, fontWeight: FontWeight.w700, color: mText),
          ),
        ),
      ),
      actions: [
        ...widget.actions,
        const SizedBox(width: 20),
      ],
      flexibleSpace: LayoutBuilder(
        builder: (context, constraints) {
          final top = MediaQuery.paddingOf(context).top;
          final maxH = widget.expandedHeight + top;
          final minH = kToolbarHeight + top;
          final h = constraints.maxHeight;
          final t = maxH > minH ? ((maxH - h) / (maxH - minH)).clamp(0.0, 1.0) : 0.0;
          return Stack(
            fit: StackFit.expand,
            children: [
              MeiloXTopGlass(progress: t, base: widget.background),
              IgnorePointer(
                child: Align(
                  alignment: Alignment.bottomLeft,
                  child: Padding(
                    padding: EdgeInsets.only(left: widget.showBack ? 56 : 22, right: 22, bottom: 12),
                    child: Opacity(
                      opacity: (1 - t / 0.72).clamp(0.0, 1.0),
                      child: Text(
                        widget.title,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          fontSize: 34,
                          fontWeight: FontWeight.w800,
                          letterSpacing: -0.8,
                          height: 1.2,
                          color: mText,
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ],
          );
        },
      ),
    );
  }
}

/// 二级页面（歌曲列表 / 歌单详情等）固定在顶部的液态玻璃栏背景。
/// 放在 `AppBar.flexibleSpace` 或 `SliverAppBar.flexibleSpace` 中，
/// 配合 `extendBodyBehindAppBar` 让滚动内容从下方透出并被模糊。
class GlassBarBackground extends StatelessWidget {
  const GlassBarBackground({super.key, this.opacity = 0.56});

  final double opacity;

  @override
  Widget build(BuildContext context) {
    return IgnorePointer(
      child: ClipRect(
        child: BackdropFilter(
          filter: LiquidGlass.filterOf(22, 1.65),
          child: Stack(
            fit: StackFit.expand,
            children: [
              DecoratedBox(
                decoration: BoxDecoration(
                  gradient: LinearGradient(
                    begin: Alignment.topCenter,
                    end: Alignment.bottomCenter,
                    colors: [
                      Colors.white.withValues(alpha: (opacity + 0.06).clamp(0.0, 1.0)),
                      Colors.white.withValues(alpha: opacity),
                    ],
                  ),
                ),
              ),
              Positioned(
                left: 0,
                right: 0,
                bottom: 0,
                child: Container(
                  height: 0.5,
                  color: const Color(0x14000000),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// 首页右上角的胶囊：音源图标 + 圆形头像，模仿 MeiloX 的合并操作按钮。
class MeiloXProfilePill extends StatelessWidget {
  const MeiloXProfilePill({
    super.key,
    this.onSourceTap,
    this.onProfileTap,
  });

  final VoidCallback? onSourceTap;
  final VoidCallback? onProfileTap;

  @override
  Widget build(BuildContext context) {
    final api = AppScope.of(context).api;
    return ListenableBuilder(
      listenable: api,
      builder: (context, _) {
        final avatar = api.profile?.avatarUrl ?? '';
        return Container(
          height: 42,
          decoration: BoxDecoration(
            color: const Color(0xFAFFFFFF),
            borderRadius: BorderRadius.circular(21),
            border: Border.all(color: const Color(0x12000000), width: 0.8),
            boxShadow: [
              BoxShadow(
                color: Colors.black.withValues(alpha: 0.06),
                blurRadius: 16,
                offset: const Offset(0, 4),
                spreadRadius: -4,
              ),
            ],
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              GestureDetector(
                behavior: HitTestBehavior.opaque,
                onTap: onSourceTap,
                child: const Padding(
                  padding: EdgeInsets.only(left: 13, right: 6, top: 8, bottom: 8),
                  child: Icon(Icons.queue_music_rounded, size: 25, color: mText),
                ),
              ),
              GestureDetector(
                behavior: HitTestBehavior.opaque,
                onTap: onProfileTap,
                child: Padding(
                  padding: const EdgeInsets.only(left: 2, right: 6, top: 5, bottom: 5),
                  child: ClipOval(
                    child: avatar.isNotEmpty
                        ? NetImage(
                            url: avatar,
                            width: 32,
                            height: 32,
                            requestSize: 160,
                            placeholderIconSize: 16,
                          )
                        : Container(
                            width: 32,
                            height: 32,
                            color: const Color(0xFFE5E5EA),
                            alignment: Alignment.center,
                            child: const Icon(Icons.person_rounded, size: 19, color: mText2),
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
}

/// 浅色页面的轻量加载态（红色旋转指示器）。
class MeiloXLoading extends StatelessWidget {
  const MeiloXLoading({super.key, this.label});

  final String? label;

  @override
  Widget build(BuildContext context) {
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(32),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const SizedBox(
              width: 24,
              height: 24,
              child: CircularProgressIndicator(strokeWidth: 2.4, color: mAccent),
            ),
            if (label != null) ...[
              const SizedBox(height: 12),
              Text(label!, style: const TextStyle(fontSize: 13.5, color: mText2)),
            ],
          ],
        ),
      ),
    );
  }
}

/// 浅色空态。
class MeiloXEmpty extends StatelessWidget {
  const MeiloXEmpty({
    super.key,
    required this.icon,
    required this.title,
    this.desc,
    this.action,
  });

  final IconData icon;
  final String title;
  final String? desc;
  final Widget? action;

  @override
  Widget build(BuildContext context) {
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(32),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon, size: 48, color: mText3),
            const SizedBox(height: 14),
            Text(title, style: const TextStyle(fontSize: 17, fontWeight: FontWeight.w600, color: mText)),
            if (desc != null) ...[
              const SizedBox(height: 6),
              Text(desc!, textAlign: TextAlign.center, style: const TextStyle(fontSize: 13.5, color: mText2, height: 1.45)),
            ],
            if (action != null) ...[const SizedBox(height: 18), action!],
          ],
        ),
      ),
    );
  }
}
