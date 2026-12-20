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

  void _select(int i) {
    if (i == _tab) return;
    HapticFeedback.selectionClick();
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
        body: BackdropGroup(
          child: Stack(
            children: [
              // 底色：极淡的环境渐变，让顶部/底部液态玻璃能透出层次而不是纯白。
              const Positioned.fill(child: _AppBackdrop()),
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
                child: LiquidGlass(
                  borderRadius: BorderRadius.circular(MeiloX.navHeight / 2),
                  blurSigma: MeiloX.glassBlur,
                  saturation: MeiloX.glassSaturation,
                  tintOpacity: MeiloX.glassTint,
                  grouped: true,
                  child: LayoutBuilder(
                    builder: (context, cons) {
                      final slot = cons.maxWidth / 4;
                      return Stack(
                        children: [
                          AnimatedPositioned(
                            duration: const Duration(milliseconds: 340),
                            curve: Curves.easeOutCubic,
                            left: _tab * slot,
                            top: (MeiloX.navHeight - 52) / 2,
                            width: slot,
                            height: 52,
                            child: _GlassIndicator(),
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
                    blurSigma: MeiloX.glassBlur,
                    saturation: MeiloX.glassSaturation,
                    tintOpacity: MeiloX.glassTint,
                    grouped: true,
                    child: const Center(
                      child: Icon(Icons.search_rounded, size: 32, color: mText),
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// 应用底色：极淡的环境渐变（顶部淡灰紫 → 白 → 底部淡暖灰），
/// 让液态玻璃透出背景层次时更接近 Apple Music。
class _AppBackdrop extends StatelessWidget {
  const _AppBackdrop();

  @override
  Widget build(BuildContext context) {
    return const IgnorePointer(
      child: DecoratedBox(
        decoration: BoxDecoration(
          gradient: LinearGradient(
            begin: Alignment.topCenter,
            end: Alignment.bottomCenter,
            colors: [
              Color(0xFFF1F0F6),
              Color(0xFFFAFAFC),
              Color(0xFFFFFFFF),
              Color(0xFFF6F4EF),
            ],
            stops: [0.0, 0.24, 0.62, 1.0],
          ),
        ),
      ),
    );
  }
}

/// 选中项背后的玻璃透镜：导航胶囊内的第二层玻璃。
/// 下方已是模糊过的材质，这里不再重复 `BackdropFilter`，只用更亮的白色染色
/// 与高光描边形成「凸起的透镜」效果，省掉一次背景模糊。
class _GlassIndicator extends StatelessWidget {
  @override
  Widget build(BuildContext context) {
    return LiquidGlass(
      borderRadius: BorderRadius.circular(26),
      blur: false,
      tint: Colors.white,
      tintOpacity: 0.26,
      shadow: false,
      borderStrength: 0.9,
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
