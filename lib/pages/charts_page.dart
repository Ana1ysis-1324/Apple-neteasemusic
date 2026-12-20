import 'package:flutter/material.dart';

import '../app_scope.dart';
import '../models.dart';
import '../theme.dart';
import '../widgets/common.dart';
import '../widgets/meilox_ui.dart';
import 'playlist_page.dart';
import 'settings_page.dart';

/// MeiloX 风格「发现」页：大标题 + 双列歌单/榜单卡片网格。
class ChartsPage extends StatefulWidget {
  const ChartsPage({super.key});

  @override
  State<ChartsPage> createState() => _ChartsPageState();
}

class _ChartsPageState extends State<ChartsPage> {
  List<Playlist>? _list;
  bool _loading = true;
  String? _error;
  bool _collapsed = false;
  final ScrollController _scroll = ScrollController();

  @override
  void initState() {
    super.initState();
    _scroll.addListener(_onScroll);
    WidgetsBinding.instance.addPostFrameCallback((_) => _load());
  }

  @override
  void dispose() {
    _scroll.removeListener(_onScroll);
    _scroll.dispose();
    super.dispose();
  }

  void _onScroll() {
    if (!_scroll.hasClients) return;
    final collapsed = _scroll.offset > 64;
    if (collapsed != _collapsed) setState(() => _collapsed = collapsed);
  }

  Future<void> _load() async {
    if (!mounted) return;
    final api = AppScope.of(context).api;
    setState(() {
      if (_list == null) _loading = true;
      _error = null;
    });
    try {
      final l = await api.toplist();
      if (!mounted) return;
      setState(() {
        _list = l;
        _loading = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        if (_list == null) {
          _error = e is ApiException ? e.message : '加载失败，请检查网络后重试';
        }
      });
      if (_list != null) showToast(context, '刷新失败，请稍后重试');
    }
  }

  @override
  Widget build(BuildContext context) {
    final w = MediaQuery.sizeOf(context).width;
    final cols = w >= 960 ? 4 : (w >= 640 ? 3 : 2);
    return Scaffold(
      backgroundColor: mBg,
      body: RefreshIndicator(
        color: mAccent,
        backgroundColor: mBg,
        onRefresh: _load,
        child: CustomScrollView(
          controller: _scroll,
          physics: const AlwaysScrollableScrollPhysics(parent: BouncingScrollPhysics()),
          slivers: [
            MeiloXSliverHeader(
              title: '发现',
              collapsed: _collapsed,
              actions: [
                MeiloXProfilePill(
                  onProfileTap: () => Navigator.of(context).push(
                    MaterialPageRoute(builder: (_) => const SettingsPage()),
                  ),
                ),
              ],
            ),
            if (_loading && _list == null)
              const SliverFillRemaining(
                hasScrollBody: false,
                child: MeiloXLoading(label: '正在获取榜单…'),
              )
            else if (_list == null)
              SliverFillRemaining(
                hasScrollBody: false,
                child: MeiloXEmpty(
                  icon: Icons.cloud_off_rounded,
                  title: '榜单加载失败',
                  desc: _error,
                  action: AppButton(label: '重试', icon: Icons.refresh_rounded, onTap: _load),
                ),
              )
            else if (_list!.isEmpty)
              const SliverFillRemaining(
                hasScrollBody: false,
                child: MeiloXEmpty(icon: Icons.explore_outlined, title: '暂无内容'),
              )
            else ...[
              SliverToBoxAdapter(
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(16, 12, 16, 12),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.end,
                    children: [
                      const Expanded(
                        child: Text(
                          '排行榜',
                          style: TextStyle(
                            fontSize: 20,
                            fontWeight: FontWeight.w700,
                            letterSpacing: -0.3,
                            color: mText,
                          ),
                        ),
                      ),
                      Text(
                        '${_list!.length} 个榜单',
                        style: const TextStyle(fontSize: 12.5, color: mText2),
                      ),
                    ],
                  ),
                ),
              ),
              SliverPadding(
                padding: const EdgeInsets.fromLTRB(16, 0, 16, 24),
                sliver: SliverGrid(
                  gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                    crossAxisCount: cols,
                    crossAxisSpacing: 14,
                    mainAxisSpacing: 20,
                    childAspectRatio: 0.74,
                  ),
                  delegate: SliverChildBuilderDelegate(
                    (context, i) {
                      final p = _list![i];
                      return PlaylistCard(
                        playlist: p,
                        onTap: () => Navigator.of(context).push(
                          MaterialPageRoute(
                            builder: (_) => PlaylistPage(
                              id: p.id,
                              initialName: p.name,
                              initialCover: p.cover,
                            ),
                          ),
                        ),
                      );
                    },
                    childCount: _list!.length,
                  ),
                ),
              ),
              SliverToBoxAdapter(
                child: SizedBox(height: MeiloX.bottomInset(context)),
              ),
            ],
          ],
        ),
      ),
    );
  }
}
