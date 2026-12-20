import 'dart:ui' as ui;

import 'package:flutter/material.dart';

import '../app_scope.dart';
import '../theme.dart';
import 'common.dart';

/// MeiloX 主界面底栏与迷你播放器的统一度量（单位 dp）。
class MeiloX {
  static const double navHeight = 60;
  static const double navBottomMargin = 8;
  static const double navSideMargin = 20;
  static const double navGap = 8;
  static const double searchSize = 60;
  static const double miniPlayerHeight = 50;
  static const double miniPlayerGap = 8;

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

/// MeiloX 风格的大标题顶部栏：滚动时大标题收起，顶部保留毛玻璃与右侧胶囊。
class MeiloXSliverHeader extends StatelessWidget {
  const MeiloXSliverHeader({
    super.key,
    required this.title,
    required this.collapsed,
    this.actions = const [],
    this.showBack = false,
    this.expandedHeight = 126,
    this.background = Colors.white,
  });

  final String title;
  final bool collapsed;
  final List<Widget> actions;
  final bool showBack;
  final double expandedHeight;
  final Color background;

  @override
  Widget build(BuildContext context) {
    return SliverAppBar(
      pinned: true,
      stretch: false,
      expandedHeight: expandedHeight,
      toolbarHeight: 56,
      elevation: 0,
      scrolledUnderElevation: 0,
      surfaceTintColor: Colors.transparent,
      backgroundColor: Colors.transparent,
      automaticallyImplyLeading: false,
      centerTitle: true,
      leading: showBack
          ? Center(
              child: IconButton(
                onPressed: () => Navigator.of(context).maybePop(),
                icon: const Icon(Icons.arrow_back_ios_new_rounded, size: 20, color: mText),
                padding: EdgeInsets.zero,
                constraints: const BoxConstraints(minWidth: 44, minHeight: 44),
              ),
            )
          : null,
      titleSpacing: showBack ? 0 : 20,
      title: AnimatedOpacity(
        opacity: collapsed ? 1 : 0,
        duration: const Duration(milliseconds: 180),
        child: Text(
          title,
          style: const TextStyle(fontSize: 17, fontWeight: FontWeight.w700, color: mText),
        ),
      ),
      actions: [
        ...actions,
        const SizedBox(width: 20),
      ],
      flexibleSpace: Stack(
        fit: StackFit.expand,
        children: [
          IgnorePointer(
            child: AnimatedOpacity(
              opacity: collapsed ? 1 : 0,
              duration: const Duration(milliseconds: 180),
              child: ClipRect(
                child: BackdropFilter(
                  filter: ui.ImageFilter.blur(sigmaX: 20, sigmaY: 20),
                  child: ColoredBox(color: background.withValues(alpha: 0.72)),
                ),
              ),
            ),
          ),
          FlexibleSpaceBar(
            collapseMode: CollapseMode.pin,
            expandedTitleScale: 1.0,
            titlePadding: EdgeInsets.only(left: showBack ? 56 : 22, bottom: 12),
            title: AnimatedOpacity(
              opacity: collapsed ? 0 : 1,
              duration: const Duration(milliseconds: 140),
              child: Text(
                title,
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
        ],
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
