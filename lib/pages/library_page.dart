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

class LibraryPage extends StatefulWidget {
  const LibraryPage({super.key});

  @override
  State<LibraryPage> createState() => _LibraryPageState();
}

class _LibraryPageState extends State<LibraryPage> {
  NetEaseClient? _api;
  int _uid = -1;
  List<Playlist> _playlists = [];
  bool _loading = false;
  String? _error;
  bool _dailyBusy = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final api = AppScope.of(context).api;
    if (!identical(api, _api)) {
      _api?.removeListener(_onApiChanged);
      _api = api..addListener(_onApiChanged);
      _uid = -1;
      _sync();
    }
  }

  @override
  void dispose() {
    _api?.removeListener(_onApiChanged);
    super.dispose();
  }

  void _onApiChanged() {
    if (mounted) _sync();
  }

  void _sync() {
    final api = _api;
    if (api == null || !mounted) return;
    final uid = api.isLoggedIn ? (api.profile?.userId ?? 0) : 0;
    if (uid == _uid) {
      setState(() {});
      return;
    }
    _uid = uid;
    if (uid == 0) {
      setState(() {
        _playlists = [];
        _loading = false;
        _error = null;
      });
      return;
    }
    _load(uid);
  }

  Future<void> _load(int uid) async {
    final api = _api;
    if (api == null) return;
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final l = await api.userPlaylist(uid);
      if (!mounted || _uid != uid) return;
      setState(() {
        _playlists = l;
        _loading = false;
      });
    } catch (e) {
      if (!mounted || _uid != uid) return;
      setState(() {
        _loading = false;
        _error = e is ApiException ? e.message : '获取歌单失败';
      });
    }
  }

  void _refresh() {
    final uid = _uid;
    if (uid > 0) _load(uid);
  }

  Future<void> _openLogin() async {
    final ok = await showLoginSheet(context);
    if (ok == true && mounted) showToast(context, '登录成功');
  }

  void _openSettings() {
    Navigator.of(context).push(MaterialPageRoute(builder: (_) => const SettingsPage()));
  }

  Future<void> _openDaily() async {
    final api = _api;
    if (api == null || _dailyBusy) return;
    setState(() => _dailyBusy = true);
    try {
      final songs = await api.recommendSongs();
      if (!mounted) return;
      if (songs.isEmpty) {
        showToast(context, '每日推荐暂时无法获取，请稍后再试');
        return;
      }
      Navigator.of(context).push(MaterialPageRoute(
        builder: (_) => SongsPage(
          title: '每日推荐',
          songs: songs,
          cover: songs.first.cover,
          subtitle: '${songs.length} 首歌曲 · 每日更新',
        ),
      ));
    } catch (e) {
      if (mounted) showToast(context, e is ApiException ? e.message : '获取每日推荐失败');
    } finally {
      if (mounted) setState(() => _dailyBusy = false);
    }
  }

  void _openPlaylist(Playlist p) {
    Navigator.of(context).push(MaterialPageRoute(
      builder: (_) => PlaylistPage(id: p.id, initialName: p.name, initialCover: p.cover),
    ));
  }

  @override
  Widget build(BuildContext context) {
    final api = _api;
    if (api == null) return const SizedBox.shrink();
    return ListenableBuilder(
      listenable: api,
      builder: (context, _) {
        if (!api.isLoggedIn) return _loggedOutView();
        final profile = api.profile;
        if (profile == null) {
          return const Scaffold(backgroundColor: kBg, body: AppLoading(label: '正在同步账号…'));
        }
        return _loggedInView(api, profile);
      },
    );
  }

  Widget _loggedOutView() {
    return Scaffold(
      backgroundColor: kBg,
      body: CustomScrollView(
        slivers: [
          SliverAppBar(
            pinned: true,
            backgroundColor: const Color(0xF0000000),
            toolbarHeight: 58,
            titleSpacing: 16,
            title: const Text('资料库', style: TextStyle(fontSize: 26, fontWeight: FontWeight.w800, letterSpacing: -0.5)),
          ),
          SliverFillRemaining(
            hasScrollBody: false,
            child: Padding(
              padding: const EdgeInsets.fromLTRB(24, 0, 24, 48),
              child: Column(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  const Icon(Icons.library_music_rounded, size: 64, color: kSub2),
                  const SizedBox(height: 18),
                  const Text('登录网易云音乐', style: TextStyle(fontSize: 21, fontWeight: FontWeight.w700)),
                  const SizedBox(height: 8),
                  const Text(
                    '登录后可同步你的歌单、每日推荐与喜欢的音乐',
                    textAlign: TextAlign.center,
                    style: TextStyle(fontSize: 14, color: kSub, height: 1.5),
                  ),
                  const SizedBox(height: 24),
                  AppButton(label: '登录 / 注册', icon: Icons.qr_code_rounded, onTap: _openLogin),
                  const SizedBox(height: 6),
                  TextButton(
                    onPressed: _openSettings,
                    child: const Text('设置', style: TextStyle(fontSize: 14, color: kSub)),
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _loggedInView(NetEaseClient api, Profile profile) {
    final w = MediaQuery.sizeOf(context).width;
    final cols = w >= 960 ? 4 : (w >= 640 ? 3 : 2);
    return Scaffold(
      backgroundColor: kBg,
      body: RefreshIndicator(
        color: kAccent,
        backgroundColor: kCard,
        onRefresh: () async => _refresh(),
        child: CustomScrollView(
          physics: const AlwaysScrollableScrollPhysics(),
          slivers: [
            SliverAppBar(
              pinned: true,
              backgroundColor: const Color(0xF0000000),
              toolbarHeight: 58,
              titleSpacing: 16,
              title: const Text('资料库', style: TextStyle(fontSize: 26, fontWeight: FontWeight.w800, letterSpacing: -0.5)),
              actions: [
                IconButton(
                  icon: const Icon(Icons.settings_rounded, size: 23, color: Colors.white),
                  tooltip: '设置',
                  onPressed: _openSettings,
                ),
                const SizedBox(width: 4),
              ],
            ),
            SliverToBoxAdapter(
              child: Padding(
                padding: const EdgeInsets.fromLTRB(16, 6, 16, 14),
                child: Row(
                  children: [
                    ClipOval(
                      child: NetImage(url: profile.avatarUrl, width: 64, height: 64, requestSize: 200, placeholderIconSize: 26),
                    ),
                    const SizedBox(width: 14),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(profile.nickname, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 22, fontWeight: FontWeight.w800)),
                          const SizedBox(height: 5),
                          Row(
                            children: [
                              if (profile.vipType > 0)
                                Container(
                                  margin: const EdgeInsets.only(right: 6),
                                  padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 1.5),
                                  decoration: BoxDecoration(color: const Color(0xFFE8C27A), borderRadius: BorderRadius.circular(4)),
                                  child: const Text('VIP', style: TextStyle(fontSize: 10, fontWeight: FontWeight.w800, color: Color(0xFF3B2A00), letterSpacing: 0.5)),
                                ),
                              Flexible(
                                child: Text(
                                  '网易云音乐 · ID ${profile.userId}',
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: const TextStyle(fontSize: 12.5, color: kSub),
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
            ),
            SliverToBoxAdapter(child: _dailyEntry()),
            SliverToBoxAdapter(
              child: SectionHeader(
                title: '我的歌单',
                subtitle: _playlists.isEmpty ? null : '${_playlists.length} 个歌单',
              ),
            ),
            if (_loading && _playlists.isEmpty)
              const SliverToBoxAdapter(child: Padding(padding: EdgeInsets.symmetric(vertical: 24), child: AppLoading()))
            else if (_error != null && _playlists.isEmpty)
              SliverToBoxAdapter(
                child: EmptyView(
                  icon: Icons.cloud_off_rounded,
                  title: '歌单加载失败',
                  desc: _error,
                  action: AppButton(label: '重试', icon: Icons.refresh_rounded, onTap: _refresh),
                ),
              )
            else if (_playlists.isEmpty)
              const SliverToBoxAdapter(
                child: EmptyView(icon: Icons.library_music_outlined, title: '还没有歌单', desc: '在网易云音乐里创建或收藏歌单后会显示在这里'),
              )
            else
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
                    (context, i) => PlaylistCard(playlist: _playlists[i], onTap: () => _openPlaylist(_playlists[i])),
                    childCount: _playlists.length,
                  ),
                ),
              ),
            const SliverToBoxAdapter(child: SizedBox(height: 28)),
          ],
        ),
      ),
    );
  }

  Widget _dailyEntry() {
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 2, 16, 0),
      child: Material(
        color: kCard,
        borderRadius: BorderRadius.circular(14),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: _dailyBusy ? null : _openDaily,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 13),
            child: Row(
              children: [
                Container(
                  width: 42,
                  height: 42,
                  decoration: BoxDecoration(
                    borderRadius: BorderRadius.circular(10),
                    gradient: const LinearGradient(colors: [Color(0xFFFB3B55), Color(0xFF9C1E39)]),
                  ),
                  child: const Icon(Icons.auto_awesome_rounded, color: Colors.white, size: 22),
                ),
                const SizedBox(width: 12),
                const Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text('每日推荐', style: TextStyle(fontSize: 15.5, fontWeight: FontWeight.w600)),
                      SizedBox(height: 2),
                      Text('根据你的口味每日更新', style: TextStyle(fontSize: 12.5, color: kSub)),
                    ],
                  ),
                ),
                if (_dailyBusy)
                  const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white54))
                else
                  const Icon(Icons.chevron_right_rounded, color: kSub2),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
