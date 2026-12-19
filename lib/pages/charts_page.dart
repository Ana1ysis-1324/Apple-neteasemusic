import 'package:flutter/material.dart';

import '../app_scope.dart';
import '../models.dart';
import '../theme.dart';
import '../widgets/common.dart';
import 'playlist_page.dart';

class ChartsPage extends StatefulWidget {
  const ChartsPage({super.key});

  @override
  State<ChartsPage> createState() => _ChartsPageState();
}

class _ChartsPageState extends State<ChartsPage> {
  List<Playlist>? _list;
  bool _loading = true;
  String? _error;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => _load());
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
        if (_list == null) _error = e is ApiException ? e.message : '加载失败，请检查网络后重试';
      });
      if (_list != null) showToast(context, '刷新失败，请稍后重试');
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: kBg,
      body: RefreshIndicator(
        color: kAccent,
        backgroundColor: kCard,
        onRefresh: _load,
        child: CustomScrollView(
          physics: const AlwaysScrollableScrollPhysics(),
          slivers: [
            const SliverAppBar(
              pinned: true,
              backgroundColor: Color(0xF0000000),
              toolbarHeight: 58,
              titleSpacing: 16,
              title: Text('排行榜', style: TextStyle(fontSize: 26, fontWeight: FontWeight.w800, letterSpacing: -0.5)),
            ),
            if (_loading && _list == null)
              const SliverFillRemaining(hasScrollBody: false, child: AppLoading(label: '正在获取榜单…'))
            else if (_list == null)
              SliverFillRemaining(
                hasScrollBody: false,
                child: EmptyView(
                  icon: Icons.cloud_off_rounded,
                  title: '榜单加载失败',
                  desc: _error,
                  action: AppButton(label: '重试', icon: Icons.refresh_rounded, onTap: _load),
                ),
              )
            else if (_list!.isEmpty)
              const SliverFillRemaining(
                hasScrollBody: false,
                child: EmptyView(icon: Icons.leaderboard_outlined, title: '暂无榜单'),
              )
            else ...[
              const SliverToBoxAdapter(child: SizedBox(height: 6)),
              SliverList.builder(
                itemCount: _list!.length,
                itemBuilder: (context, i) => _chartCard(context, _list![i]),
              ),
              const SliverToBoxAdapter(child: SizedBox(height: 24)),
            ],
          ],
        ),
      ),
    );
  }

  Widget _chartCard(BuildContext context, Playlist p) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 6, 16, 6),
      child: Material(
        color: kCard,
        borderRadius: BorderRadius.circular(14),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: () => Navigator.of(context).push(MaterialPageRoute(
            builder: (_) => PlaylistPage(id: p.id, initialName: p.name, initialCover: p.cover),
          )),
          child: Padding(
            padding: const EdgeInsets.all(10),
            child: Row(
              children: [
                NetImage(url: p.cover, width: 88, height: 88, radius: 10, requestSize: 300),
                const SizedBox(width: 14),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(p.name, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 17, fontWeight: FontWeight.w700)),
                      if (p.updateFrequency.isNotEmpty) ...[
                        const SizedBox(height: 4),
                        Text(p.updateFrequency, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 12.5, color: kSub)),
                      ],
                      const SizedBox(height: 4),
                      Text(
                        p.playCount > 0 ? '${p.trackCount} 首歌曲 · ${fmtCount(p.playCount)}次播放' : '${p.trackCount} 首歌曲',
                        style: const TextStyle(fontSize: 12.5, color: kSub2),
                      ),
                    ],
                  ),
                ),
                const Padding(
                  padding: EdgeInsets.only(right: 4),
                  child: Icon(Icons.chevron_right_rounded, color: kSub2),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
