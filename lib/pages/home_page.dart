import 'dart:math' show min;

import 'package:flutter/material.dart';

import '../api/netease_client.dart';
import '../app_scope.dart';
import '../models.dart';
import '../theme.dart';
import '../widgets/common.dart';
import 'login_sheet.dart';
import 'playlist_page.dart';
import 'settings_page.dart';
import 'songs_page.dart';

class HomePage extends StatefulWidget {
  const HomePage({super.key, this.onOpenTab});

  final ValueChanged<int>? onOpenTab;

  @override
  State<HomePage> createState() => _HomePageState();
}

class _HomePageState extends State<HomePage> {
  NetEaseClient? _api;
  HomeData? _data;
  bool _loading = true;
  String? _error;
  bool _started = false;
  bool _wasLogged = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final api = AppScope.of(context).api;
    if (!identical(api, _api)) {
      _api?.removeListener(_onApiChanged);
      _api = api..addListener(_onApiChanged);
      _wasLogged = api.isLoggedIn;
    }
    if (!_started) {
      _started = true;
      _load();
    }
  }

  @override
  void dispose() {
    _api?.removeListener(_onApiChanged);
    super.dispose();
  }

  void _onApiChanged() {
    final api = _api;
    if (api == null) return;
    if (api.isLoggedIn != _wasLogged) {
      _wasLogged = api.isLoggedIn;
      _load();
    }
  }

  Future<void> _load() async {
    final api = _api;
    if (api == null || !mounted) return;
    if (_data == null) {
      setState(() {
        _loading = true;
        _error = null;
      });
    }
    try {
      final d = await api.loadHome();
      if (!mounted) return;
      setState(() {
        _data = d;
        _loading = false;
        _error = null;
      });
    } catch (e) {
      if (!mounted) return;
      final msg = e is ApiException ? e.message : '加载失败，请检查网络后重试';
      setState(() {
        _loading = false;
        if (_data == null) _error = msg;
      });
      if (_data != null) showToast(context, '刷新失败：$msg');
    }
  }

  String _todayText() {
    final now = DateTime.now();
    const weekdays = ['周一', '周二', '周三', '周四', '周五', '周六', '周日'];
    return '${now.month}月${now.day}日 ${weekdays[now.weekday - 1]}';
  }

  Future<void> _openDaily(BuildContext context, HomeData d) async {
    final api = AppScope.of(context).api;
    if (!api.isLoggedIn) {
      final ok = await showLoginSheet(context);
      if (ok == true && context.mounted) showToast(context, '登录成功');
      return;
    }
    var songs = d.daily;
    if (songs.isEmpty) {
      showToast(context, '正在获取每日推荐…');
      try {
        songs = await api.recommendSongs();
      } catch (_) {
        songs = [];
      }
      if (!context.mounted) return;
      if (songs.isEmpty) {
        showToast(context, '每日推荐暂时无法获取，请稍后再试');
        return;
      }
    }
    if (!context.mounted) return;
    Navigator.of(context).push(
      MaterialPageRoute(
        builder: (_) => SongsPage(
          title: '每日推荐',
          songs: songs,
          cover: songs.first.cover,
          subtitle: '${songs.length} 首歌曲 · ${_todayText()}',
        ),
      ),
    );
  }

  void _openPlaylist(BuildContext context, Playlist p) {
    Navigator.of(context).push(
      MaterialPageRoute(
        builder: (_) =>
            PlaylistPage(id: p.id, initialName: p.name, initialCover: p.cover),
      ),
    );
  }

  void _openNewSongs(BuildContext context, List<Song> songs) {
    Navigator.of(context).push(
      MaterialPageRoute(
        builder: (_) => SongsPage(
          title: '新歌速递',
          songs: songs,
          cover: songs.isNotEmpty ? songs.first.cover : null,
          subtitle: '${songs.length} 首新歌 · 每日更新',
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    if (_loading && _data == null) {
      return const Scaffold(
        backgroundColor: kBg,
        body: AppLoading(label: '正在为你加载…'),
      );
    }
    final d = _data;
    if (d == null) {
      return Scaffold(
        backgroundColor: kBg,
        body: EmptyView(
          icon: Icons.cloud_off_rounded,
          title: '内容加载失败',
          desc: _error,
          action: AppButton(
            label: '重试',
            icon: Icons.refresh_rounded,
            onTap: _load,
          ),
        ),
      );
    }
    final w = MediaQuery.sizeOf(context).width;
    final cols = w >= 960 ? 4 : (w >= 640 ? 3 : 2);
    final player = AppScope.of(context).player;
    final newCount = min(6, d.newSongs.length);
    return Scaffold(
      backgroundColor: kBg,
      body: RefreshIndicator(
        color: kAccent,
        backgroundColor: kCard,
        onRefresh: _load,
        child: CustomScrollView(
          physics: const AlwaysScrollableScrollPhysics(),
          slivers: [
            SliverAppBar(
              pinned: true,
              backgroundColor: const Color(0xF0000000),
              toolbarHeight: 58,
              titleSpacing: 16,
              title: const Text(
                '现在就听',
                style: TextStyle(
                  fontSize: 26,
                  fontWeight: FontWeight.w800,
                  letterSpacing: -0.5,
                ),
              ),
              actions: [
                Padding(
                  padding: const EdgeInsets.only(right: 6),
                  child: IconButton(
                    icon: const Icon(
                      Icons.settings_rounded,
                      size: 21,
                      color: Colors.white,
                    ),
                    tooltip: '设置',
                    style: IconButton.styleFrom(
                      backgroundColor: const Color(0x24FFFFFF),
                      fixedSize: const Size(38, 38),
                    ),
                    onPressed: () => Navigator.of(context).push(
                      MaterialPageRoute(builder: (_) => const SettingsPage()),
                    ),
                  ),
                ),
              ],
            ),
            SliverToBoxAdapter(
              child: Padding(
                padding: const EdgeInsets.fromLTRB(16, 8, 16, 2),
                child: _dailyCard(context, d),
              ),
            ),
            if (d.recommend.isNotEmpty) ...[
              const SliverToBoxAdapter(
                child: SectionHeader(title: '推荐歌单', subtitle: '根据你的口味精选'),
              ),
              SliverPadding(
                padding: const EdgeInsets.symmetric(horizontal: 16),
                sliver: SliverGrid(
                  gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                    crossAxisCount: cols,
                    crossAxisSpacing: 14,
                    mainAxisSpacing: 18,
                    childAspectRatio: 0.76,
                  ),
                  delegate: SliverChildBuilderDelegate(
                    (context, i) => PlaylistCard(
                      playlist: d.recommend[i],
                      onTap: () => _openPlaylist(context, d.recommend[i]),
                    ),
                    childCount: d.recommend.length,
                  ),
                ),
              ),
            ],
            if (d.newSongs.isNotEmpty) ...[
              SliverToBoxAdapter(
                child: SectionHeader(
                  title: '新歌速递',
                  onMore: () => _openNewSongs(context, d.newSongs),
                ),
              ),
              SliverList.builder(
                itemCount: newCount,
                itemBuilder: (context, i) {
                  final s = d.newSongs[i];
                  return ListenableBuilder(
                    listenable: player,
                    builder: (context, _) => SongTile(
                      song: s,
                      isCurrent: player.current?.id == s.id,
                      onTap: () => player.playQueue(d.newSongs, start: i),
                    ),
                  );
                },
              ),
              if (d.newSongs.length > newCount)
                SliverToBoxAdapter(
                  child: Padding(
                    padding: const EdgeInsets.only(top: 2),
                    child: Center(
                      child: TextButton(
                        onPressed: () => _openNewSongs(context, d.newSongs),
                        child: Text(
                          '查看全部 ${d.newSongs.length} 首',
                          style: const TextStyle(
                            color: kAccent,
                            fontSize: 14,
                            fontWeight: FontWeight.w500,
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
            ],
            const SliverToBoxAdapter(child: SizedBox(height: 26)),
          ],
        ),
      ),
    );
  }

  Widget _dailyCard(BuildContext context, HomeData d) {
    final date = _todayText();
    final logged = _api?.isLoggedIn ?? false;
    final sub = d.daily.isNotEmpty
        ? '${d.daily.length} 首歌曲 · $date'
        : (logged ? '$date · 根据你的口味生成' : '$date · 登录后解锁每日推荐');
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: () => _openDaily(context, d),
      child: Container(
        height: 112,
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(16),
          gradient: const LinearGradient(
            begin: Alignment.topLeft,
            end: Alignment.bottomRight,
            colors: [Color(0xFFFC425D), Color(0xFF8E1B33)],
          ),
        ),
        clipBehavior: Clip.antiAlias,
        child: Stack(
          children: [
            Positioned(
              right: -6,
              bottom: -20,
              child: Icon(
                Icons.auto_awesome_rounded,
                size: 118,
                color: Colors.white.withValues(alpha: 0.12),
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 14, 16, 14),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      const Text(
                        '每日推荐',
                        style: TextStyle(
                          fontSize: 19,
                          fontWeight: FontWeight.w800,
                          letterSpacing: -0.2,
                        ),
                      ),
                      const SizedBox(height: 3),
                      Text(
                        sub,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          fontSize: 12.5,
                          color: Colors.white70,
                        ),
                      ),
                    ],
                  ),
                  Row(
                    children: [
                      Icon(
                        logged
                            ? Icons.play_circle_fill_rounded
                            : Icons.lock_outline_rounded,
                        size: 19,
                        color: Colors.white,
                      ),
                      const SizedBox(width: 6),
                      Text(
                        logged ? '立即播放' : '登录后开启',
                        style: const TextStyle(
                          fontSize: 13,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ],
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
