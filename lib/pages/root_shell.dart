import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../app_scope.dart';
import '../theme.dart';
import '../widgets/adaptive.dart';
import '../widgets/common.dart';
import '../widgets/glass.dart';
import '../widgets/meilox_ui.dart';
import '../widgets/mini_player.dart';
import 'charts_page.dart';
import 'home_page.dart';
import 'library_page.dart';
import 'login_sheet.dart';
import 'search_page.dart';
import 'settings_page.dart';

/// 主外壳：MeiloX 风格浅色页面 + 底部液态玻璃导航栏 + 悬浮迷你播放器。
class RootShell extends StatefulWidget {
  const RootShell({super.key});

  @override
  State<RootShell> createState() => _RootShellState();
}

class _RootShellState extends State<RootShell> {
  int _tab = 0;
  final Set<int> _visited = {0};

  /// 每个 Tab 的页面 widget 只创建一次并缓存。
  ///
  /// 切换 Tab 时 `RootShell` 会 setState 重建，但已访问过的页面拿到的是同一个
  /// widget 实例，Flutter 会直接跳过它们的 rebuild（而不是把首页/媒体库/设置
  /// 整棵大树重新 build 一遍），切换因此更跟手。
  final List<Widget?> _pages = List<Widget?>.filled(4, null);

  Widget _createPage(int i) {
    switch (i) {
      case 0:
        return HomePage(onOpenTab: _select);
      case 1:
        return const ChartsPage();
      case 2:
        return const LibraryPage();
      default:
        return const SettingsPage(isTab: true);
    }
  }

  void _select(int i) {
    if (i == _tab) return;
    HapticFeedback.selectionClick();
    _pages[i] ??= _createPage(i);
    setState(() {
      _tab = i;
      _visited.add(i);
    });
  }

  void _openSearch() {
    HapticFeedback.lightImpact();
    Navigator.of(context)
        .push(MaterialPageRoute(builder: (_) => const SearchPage()));
  }

  Widget _page(int i) {
    if (!_visited.contains(i)) return const SizedBox.shrink();
    return _pages[i] ??= _createPage(i);
  }

  @override
  Widget build(BuildContext context) {
    if (usesTabletWide(context)) return _buildWide(context);
    final safeBottom = MediaQuery.paddingOf(context).bottom;
    final navBottom = safeBottom + MeiloX.navBottomMargin;
    final navTop = navBottom + MeiloX.navHeight;
    final rightEdgeForNav =
        MeiloX.navSideMargin + MeiloX.searchSize + MeiloX.navGap;

    return AnnotatedRegion<SystemUiOverlayStyle>(
      value: const SystemUiOverlayStyle(
        statusBarColor: Colors.transparent,
        statusBarIconBrightness: Brightness.dark,
        statusBarBrightness: Brightness.light,
        systemNavigationBarColor: Colors.transparent,
        systemNavigationBarIconBrightness: Brightness.dark,
        systemNavigationBarContrastEnforced: false,
      ),
      child: Scaffold(
        backgroundColor: mBg,
        body: Stack(
          children: [
            // 底色：极淡的环境渐变 + 几个柔和的彩色光斑，让顶部/底部液态玻璃
            // 透出层次与色彩，而不是透出一片纯白。
            const Positioned.fill(
              child: RepaintBoundary(child: _AppBackdrop()),
            ),
            Positioned.fill(
              child: IndexedStack(
                index: _tab,
                children: [
                  for (var i = 0; i < 4; i++)
                    TickerMode(
                      enabled: i == _tab,
                      child: RepaintBoundary(child: _page(i)),
                    ),
                ],
              ),
            ),

            // 悬浮迷你播放器：位于液态玻璃栏上方 8dp。
            Positioned(
              left: MeiloX.navSideMargin,
              right: MeiloX.navSideMargin,
              bottom: navTop + MeiloX.miniPlayerGap,
              child: const RepaintBoundary(child: MiniPlayerCapsule()),
            ),

            // 液态玻璃导航胶囊（左侧）+ 独立搜索圆钮（右侧）。
            Positioned(
              left: MeiloX.navSideMargin,
              right: rightEdgeForNav,
              bottom: navBottom,
              height: MeiloX.navHeight,
              child: Stack(
                clipBehavior: Clip.none,
                children: [
                  // 静态玻璃底层：选中指示器的滑动与按压缩放缓动只重绘上层，
                  // 不会再执行玻璃着色器或让玻璃表面重建。
                  Positioned.fill(
                    child: LiquidGlass(
                      borderRadius: BorderRadius.circular(MeiloX.navHeight / 2),
                      finish: GlassStyles.clear,
                      child: const SizedBox.expand(),
                    ),
                  ),
                  Positioned.fill(
                    child: RepaintBoundary(
                      child: LayoutBuilder(
                        builder: (context, cons) {
                          final slot = cons.maxWidth / 4;
                          return Stack(
                            children: [
                              AnimatedPositioned(
                                duration: const Duration(milliseconds: 300),
                                curve: Curves.easeOutCubic,
                                left: _tab * slot,
                                top: (MeiloX.navHeight - 52) / 2,
                                width: slot,
                                height: 52,
                                child: const _GlassIndicator(),
                              ),
                              Row(
                                children: [
                                  _TabButton(
                                    label: '首页',
                                    icon: Icons.home_rounded,
                                    active: _tab == 0,
                                    onTap: () => _select(0),
                                  ),
                                  _TabButton(
                                    label: '发现',
                                    icon: Icons.explore_rounded,
                                    active: _tab == 1,
                                    onTap: () => _select(1),
                                  ),
                                  _TabButton(
                                    label: '媒体库',
                                    icon: Icons.library_music_rounded,
                                    active: _tab == 2,
                                    onTap: () => _select(2),
                                  ),
                                  _TabButton(
                                    label: '设置',
                                    icon: Icons.settings_rounded,
                                    active: _tab == 3,
                                    onTap: () => _select(3),
                                  ),
                                ],
                              ),
                            ],
                          );
                        },
                      ),
                    ),
                  ),
                ],
              ),
            ),
            Positioned(
              right: MeiloX.navSideMargin,
              bottom: navBottom,
              width: MeiloX.searchSize,
              height: MeiloX.searchSize,
              child: GestureDetector(
                behavior: HitTestBehavior.opaque,
                onTap: _openSearch,
                child: LiquidGlass(
                  borderRadius: BorderRadius.circular(MeiloX.searchSize / 2),
                  finish: GlassStyles.clear,
                  width: MeiloX.searchSize,
                  height: MeiloX.searchSize,
                  child: const Center(
                    child: Icon(Icons.search_rounded, size: 32, color: mText),
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  /// 平板横屏 / 桌面宽屏：左侧导航栏 + 右侧圆角内容卡片，底部悬浮横屏迷你播放器。
  Widget _buildWide(BuildContext context) {
    return AnnotatedRegion<SystemUiOverlayStyle>(
      value: const SystemUiOverlayStyle(
        statusBarColor: Colors.transparent,
        statusBarIconBrightness: Brightness.dark,
        statusBarBrightness: Brightness.light,
        systemNavigationBarColor: Colors.transparent,
        systemNavigationBarIconBrightness: Brightness.dark,
        systemNavigationBarContrastEnforced: false,
      ),
      child: Scaffold(
        backgroundColor: mGrouped,
        body: Stack(
          fit: StackFit.expand,
          children: [
            const Positioned.fill(
              child: RepaintBoundary(child: _AppBackdrop()),
            ),
            SafeArea(
              child: Row(
                children: [
                  SizedBox(
                    width: MeiloX.wideNavWidth,
                    child: _Sidebar(
                      tab: _tab,
                      onSelect: _select,
                      onSearch: _openSearch,
                    ),
                  ),
                  Expanded(
                    child: Padding(
                      padding: const EdgeInsets.fromLTRB(4, 10, 14, 12),
                      child: DecoratedBox(
                        decoration: BoxDecoration(
                          color: mBg,
                          borderRadius: BorderRadius.circular(
                            MeiloX.wideContentRadius,
                          ),
                          boxShadow: [
                            BoxShadow(
                              color: Colors.black.withValues(alpha: 0.07),
                              blurRadius: 28,
                              offset: const Offset(0, 10),
                              spreadRadius: -8,
                            ),
                          ],
                        ),
                        child: ClipRRect(
                          borderRadius: BorderRadius.circular(
                            MeiloX.wideContentRadius,
                          ),
                          child: Stack(
                            fit: StackFit.expand,
                            children: [
                              IndexedStack(
                                index: _tab,
                                children: [
                                  for (var i = 0; i < 4; i++)
                                    TickerMode(
                                      enabled: i == _tab,
                                      child: RepaintBoundary(child: _page(i)),
                                    ),
                                ],
                              ),
                              Positioned(
                                left: 20,
                                right: 20,
                                bottom: 14,
                                child: Center(
                                  child: ConstrainedBox(
                                    constraints: const BoxConstraints(
                                      maxWidth: 760,
                                    ),
                                    child: const RepaintBoundary(
                                      child: LandscapeMiniPlayerCapsule(),
                                    ),
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// 宽屏左侧导航栏：品牌标题、搜索入口、四个主要页面与底部账号卡片。
class _Sidebar extends StatelessWidget {
  const _Sidebar({
    required this.tab,
    required this.onSelect,
    required this.onSearch,
  });

  final int tab;
  final ValueChanged<int> onSelect;
  final VoidCallback onSearch;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 22, 8, 18),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: const EdgeInsets.only(left: 8),
            child: Row(
              children: [
                Container(
                  width: 38,
                  height: 38,
                  decoration: BoxDecoration(
                    color: mAccent,
                    borderRadius: BorderRadius.circular(11),
                  ),
                  child: const Icon(
                    Icons.music_note_rounded,
                    color: Colors.white,
                    size: 25,
                  ),
                ),
                const SizedBox(width: 10),
                const Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      '音乐',
                      style: TextStyle(
                        fontSize: 21,
                        height: 1.15,
                        fontWeight: FontWeight.w800,
                        color: mText,
                      ),
                    ),
                    Text(
                      '网易云音乐',
                      style: TextStyle(
                        fontSize: 11.5,
                        height: 1.35,
                        color: mText2,
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
          const SizedBox(height: 20),
          _SidebarSearch(onTap: onSearch),
          const SizedBox(height: 22),
          const Padding(
            padding: EdgeInsets.only(left: 10, bottom: 8),
            child: Text(
              '浏览',
              style: TextStyle(
                fontSize: 12,
                fontWeight: FontWeight.w600,
                color: mText2,
                letterSpacing: 0.4,
              ),
            ),
          ),
          _SidebarNavItem(
            icon: Icons.home_rounded,
            label: '首页',
            selected: tab == 0,
            onTap: () => onSelect(0),
          ),
          _SidebarNavItem(
            icon: Icons.explore_rounded,
            label: '发现',
            selected: tab == 1,
            onTap: () => onSelect(1),
          ),
          _SidebarNavItem(
            icon: Icons.library_music_rounded,
            label: '媒体库',
            selected: tab == 2,
            onTap: () => onSelect(2),
          ),
          _SidebarNavItem(
            icon: Icons.settings_rounded,
            label: '设置',
            selected: tab == 3,
            onTap: () => onSelect(3),
          ),
          const Spacer(),
          _SidebarAccount(onTap: () => onSelect(3)),
        ],
      ),
    );
  }
}

class _SidebarSearch extends StatelessWidget {
  const _SidebarSearch({required this.onTap});

  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: onTap,
      child: Container(
        height: 42,
        padding: const EdgeInsets.symmetric(horizontal: 12),
        decoration: BoxDecoration(
          color: Colors.white.withValues(alpha: 0.82),
          borderRadius: BorderRadius.circular(13),
          border: Border.all(color: Colors.white.withValues(alpha: 0.9)),
          boxShadow: [
            BoxShadow(
              color: Colors.black.withValues(alpha: 0.045),
              blurRadius: 12,
              offset: const Offset(0, 3),
            ),
          ],
        ),
        child: const Row(
          children: [
            Icon(Icons.search_rounded, size: 19, color: mText2),
            SizedBox(width: 8),
            Expanded(
              child: Text(
                '搜索歌曲、歌手、歌单',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(fontSize: 13.5, color: mText2),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _SidebarNavItem extends StatelessWidget {
  const _SidebarNavItem({
    required this.icon,
    required this.label,
    required this.selected,
    required this.onTap,
  });

  final IconData icon;
  final String label;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final color = selected ? mAccent : mText;
    return Padding(
      padding: const EdgeInsets.only(bottom: 4),
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: onTap,
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 180),
          curve: Curves.easeOut,
          height: 46,
          padding: const EdgeInsets.symmetric(horizontal: 12),
          decoration: BoxDecoration(
            color: selected
                ? mAccent.withValues(alpha: 0.11)
                : Colors.transparent,
            borderRadius: BorderRadius.circular(13),
          ),
          child: Row(
            children: [
              Icon(icon, size: 23, color: color),
              const SizedBox(width: 12),
              Expanded(
                child: Text(
                  label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 15,
                    fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
                    color: color,
                  ),
                ),
              ),
              if (selected)
                Container(
                  width: 6,
                  height: 6,
                  decoration: const BoxDecoration(
                    color: mAccent,
                    shape: BoxShape.circle,
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }
}

class _SidebarAccount extends StatelessWidget {
  const _SidebarAccount({required this.onTap});

  final VoidCallback onTap;

  Future<void> _login(BuildContext context) async {
    final ok = await showLoginSheet(context);
    if (ok == true && context.mounted) showToast(context, '登录成功');
  }

  @override
  Widget build(BuildContext context) {
    final api = AppScope.of(context).api;
    return ListenableBuilder(
      listenable: api,
      builder: (context, _) {
        final logged = api.isLoggedIn;
        final profile = api.profile;
        return GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: logged ? onTap : () => _login(context),
          child: Container(
            padding: const EdgeInsets.all(10),
            decoration: BoxDecoration(
              color: Colors.white.withValues(alpha: 0.78),
              borderRadius: BorderRadius.circular(16),
              border: Border.all(color: Colors.white.withValues(alpha: 0.9)),
            ),
            child: Row(
              children: [
                ClipOval(
                  child: logged && profile != null
                      ? NetImage(
                          url: profile.avatarUrl,
                          width: 36,
                          height: 36,
                          requestSize: 120,
                          placeholderIconSize: 18,
                        )
                      : Container(
                          width: 36,
                          height: 36,
                          color: mFill,
                          child: const Icon(
                            Icons.person_rounded,
                            size: 20,
                            color: mText2,
                          ),
                        ),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(
                        logged ? (profile?.nickname ?? '已登录') : '未登录',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          fontSize: 13.5,
                          fontWeight: FontWeight.w600,
                          color: mText,
                        ),
                      ),
                      const SizedBox(height: 1),
                      Text(
                        logged ? '网易云音乐账号' : '点击登录同步歌单',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(fontSize: 11, color: mText2),
                      ),
                    ],
                  ),
                ),
                const Icon(
                  Icons.chevron_right_rounded,
                  size: 20,
                  color: mText3,
                ),
              ],
            ),
          ),
        );
      },
    );
  }
}

/// 应用底色：极淡的环境渐变 + 几团柔和的彩色光斑（顶部淡蓝紫、左下淡粉、
/// 右下淡青、中下淡金）。液态玻璃下方没有内容时也能透出柔和的色彩层次，
/// 接近 Apple Music 浅色界面里玻璃背后的彩色背景。
class _AppBackdrop extends StatelessWidget {
  const _AppBackdrop();

  @override
  Widget build(BuildContext context) {
    return const IgnorePointer(
      child: Stack(
        fit: StackFit.expand,
        children: [
          DecoratedBox(
            decoration: BoxDecoration(
              gradient: LinearGradient(
                begin: Alignment.topCenter,
                end: Alignment.bottomCenter,
                colors: [
                  Color(0xFFF3F2FA),
                  Color(0xFFFCFCFE),
                  Color(0xFFFFFFFF),
                  Color(0xFFF7F5F0),
                ],
                stops: [0.0, 0.26, 0.60, 1.0],
              ),
            ),
          ),
          // 顶部淡蓝紫
          DecoratedBox(
            decoration: BoxDecoration(
              gradient: RadialGradient(
                center: Alignment(-0.75, -0.95),
                radius: 1.05,
                colors: [Color(0x66B9C6FF), Color(0x00B9C6FF)],
              ),
            ),
          ),
          // 左下淡粉
          DecoratedBox(
            decoration: BoxDecoration(
              gradient: RadialGradient(
                center: Alignment(-0.95, 0.78),
                radius: 0.95,
                colors: [Color(0x59FFBEDB), Color(0x00FFBEDB)],
              ),
            ),
          ),
          // 右下淡青
          DecoratedBox(
            decoration: BoxDecoration(
              gradient: RadialGradient(
                center: Alignment(0.95, 0.86),
                radius: 0.95,
                colors: [Color(0x59B5EEFF), Color(0x00B5EEFF)],
              ),
            ),
          ),
          // 中下淡金
          DecoratedBox(
            decoration: BoxDecoration(
              gradient: RadialGradient(
                center: Alignment(0.35, 0.55),
                radius: 0.75,
                colors: [Color(0x3DFFD9A8), Color(0x00FFD9A8)],
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// 选中项背后的玻璃「透镜」：在导航胶囊的玻璃之上再叠一层更亮的半透白胶囊
/// 与白色高光边，形成凸起的透镜感（对应 MeiloX 截图中选中的首页）。
class _GlassIndicator extends StatelessWidget {
  const _GlassIndicator();

  @override
  Widget build(BuildContext context) {
    return DecoratedBox(
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(26),
        gradient: LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [
            Colors.white.withValues(alpha: 0.42),
            Colors.white.withValues(alpha: 0.18),
          ],
        ),
        border: Border.all(
          color: Colors.white.withValues(alpha: 0.65),
          width: 1.0,
        ),
        boxShadow: [
          BoxShadow(
            color: Colors.white.withValues(alpha: 0.35),
            blurRadius: 10,
            offset: const Offset(0, -1),
            spreadRadius: -2,
          ),
          BoxShadow(
            color: Colors.black.withValues(alpha: 0.05),
            blurRadius: 6,
            offset: const Offset(0, 2),
          ),
        ],
      ),
      child: const SizedBox.expand(),
    );
  }
}

class _TabButton extends StatefulWidget {
  const _TabButton({
    required this.label,
    required this.icon,
    required this.active,
    required this.onTap,
  });

  final String label;
  final IconData icon;
  final bool active;
  final VoidCallback onTap;

  @override
  State<_TabButton> createState() => _TabButtonState();
}

class _TabButtonState extends State<_TabButton> {
  bool _pressed = false;

  @override
  Widget build(BuildContext context) {
    final color = widget.active ? mAccent : mText;
    return Expanded(
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTapDown: (_) => setState(() => _pressed = true),
        onTapUp: (_) => setState(() => _pressed = false),
        onTapCancel: () => setState(() => _pressed = false),
        onTap: widget.onTap,
        child: AnimatedScale(
          scale: _pressed ? 0.92 : 1.0,
          duration: const Duration(milliseconds: 140),
          curve: Curves.easeOut,
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Icon(widget.icon, size: 27, color: color),
              const SizedBox(height: 0.5),
              Text(
                widget.label,
                maxLines: 1,
                style: TextStyle(
                  fontSize: 10.5,
                  height: 1.15,
                  fontWeight: widget.active ? FontWeight.w600 : FontWeight.w500,
                  color: color,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
