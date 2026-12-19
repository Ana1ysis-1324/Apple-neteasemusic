import 'package:flutter/material.dart';

import '../theme.dart';
import '../widgets/mini_player.dart';
import 'charts_page.dart';
import 'home_page.dart';
import 'library_page.dart';
import 'search_page.dart';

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
    setState(() {
      _tab = i;
      _visited.add(i);
    });
  }

  Widget _page(int i) {
    if (!_visited.contains(i)) return const SizedBox.shrink();
    switch (i) {
      case 0:
        return HomePage(onOpenTab: _select);
      case 1:
        return const ChartsPage();
      case 2:
        return const SearchPage();
      default:
        return const LibraryPage();
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: kBg,
      body: IndexedStack(
        index: _tab,
        children: [for (var i = 0; i < 4; i++) _page(i)],
      ),
      bottomNavigationBar: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          const MiniPlayer(),
          Container(
            decoration: const BoxDecoration(
              color: Color(0xFF141416),
              border: Border(top: BorderSide(color: Color(0x14FFFFFF), width: 0.5)),
            ),
            child: SafeArea(
              top: false,
              child: SizedBox(
                height: 52,
                child: Row(
                  children: [
                    _TabItem(icon: Icons.home_outlined, activeIcon: Icons.home_rounded, label: '首页', active: _tab == 0, onTap: () => _select(0)),
                    _TabItem(icon: Icons.leaderboard_outlined, activeIcon: Icons.leaderboard_rounded, label: '排行榜', active: _tab == 1, onTap: () => _select(1)),
                    _TabItem(icon: Icons.search_rounded, activeIcon: Icons.search_rounded, label: '搜索', active: _tab == 2, onTap: () => _select(2)),
                    _TabItem(icon: Icons.library_music_outlined, activeIcon: Icons.library_music_rounded, label: '资料库', active: _tab == 3, onTap: () => _select(3)),
                  ],
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _TabItem extends StatelessWidget {
  const _TabItem({
    required this.icon,
    required this.activeIcon,
    required this.label,
    required this.active,
    required this.onTap,
  });

  final IconData icon;
  final IconData activeIcon;
  final String label;
  final bool active;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final color = active ? kAccent : kSub;
    return Expanded(
      child: InkWell(
        onTap: onTap,
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Icon(active ? activeIcon : icon, size: 25, color: color),
            const SizedBox(height: 2),
            Text(label, style: TextStyle(fontSize: 10.5, fontWeight: FontWeight.w500, color: color)),
          ],
        ),
      ),
    );
  }
}
