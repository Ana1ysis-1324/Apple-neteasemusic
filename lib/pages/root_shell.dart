import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../theme.dart';
import '../widgets/glass.dart';
import '../widgets/meilox_ui.dart';
import '../widgets/mini_player.dart';
import 'charts_page.dart';
import 'home_page.dart';
import 'library_page.dart';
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
    Navigator.of(context).push(
      MaterialPageRoute(builder: (_) => const SearchPage()),
    );
  }

  Widget _page(int i) {
    if (!_visited.contains(i)) return const SizedBox.shrink();
    return _pages[i] ??= _createPage(i);
  }

  @override
  Widget build(BuildContext context) {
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
        border: Border.all(color: Colors.white.withValues(alpha: 0.65), width: 1.0),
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
