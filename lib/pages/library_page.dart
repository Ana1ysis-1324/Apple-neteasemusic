import 'package:flutter/material.dart';

import '../api/netease_client.dart';
import '../app_scope.dart';
import '../models.dart';
import '../theme.dart';
import '../widgets/adaptive.dart';
import '../widgets/common.dart';
import '../widgets/meilox_ui.dart';
import 'downloaded_music.dart';
import 'login_sheet.dart';
import 'playlist_page.dart';
import 'profile_page.dart';
import 'songs_page.dart';

/// MeiloX 风格「媒体库」页：账号信息 + 每日推荐 / 歌单列表 / 已下载音乐。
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

  /// 歌单分块当前选中项：0 = 创建的歌单，1 = 收藏的歌单，2 = 已下载音乐。
  int _segment = 0;
  final ScrollController _scroll = ScrollController();
  final GlobalKey _playlistKey = GlobalKey();

  @override
  void dispose() {
    _scroll.dispose();
    _api?.removeListener(_onApiChanged);
    super.dispose();
  }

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

  /// 点击头像 / 账号行：已登录进入个人资料页，未登录先登录。
  Future<void> _openProfile() async {
    final api = _api;
    if (api == null || !api.isLoggedIn) {
      await _openLogin();
      return;
    }
    if (!mounted) return;
    Navigator.of(context).push(
      MaterialPageRoute(builder: (_) => const ProfilePage()),
    );
  }

  Future<void> _openDaily() async {
    final api = _api;
    if (api == null || _dailyBusy) return;
    if (!api.isLoggedIn) {
      await _openLogin();
      return;
    }
    setState(() => _dailyBusy = true);
    try {
      final songs = await api.recommendSongs();
      if (!mounted) return;
      if (songs.isEmpty) {
        showToast(context, '每日推荐暂时无法获取，请稍后再试');
        return;
      }
      Navigator.of(context).push(
        MaterialPageRoute(
          builder: (_) => SongsPage(
            title: '每日推荐',
            songs: songs,
            cover: songs.first.cover,
            subtitle: '${songs.length} 首歌曲 · 每日更新',
          ),
        ),
      );
    } catch (e) {
      if (mounted) {
        showToast(context, e is ApiException ? e.message : '获取每日推荐失败');
      }
    } finally {
      if (mounted) setState(() => _dailyBusy = false);
    }
  }

  void _scrollToPlaylists() {
    final ctx = _playlistKey.currentContext;
    if (ctx != null) {
      Scrollable.ensureVisible(
        ctx,
        duration: const Duration(milliseconds: 360),
        curve: Curves.easeOutCubic,
        alignment: 0.12,
      );
    }
  }

  void _openPlaylist(Playlist p) {
    Navigator.of(context).push(
      MaterialPageRoute(
        builder: (_) =>
            PlaylistPage(id: p.id, initialName: p.name, initialCover: p.cover),
      ),
    );
  }

  /// 是否为「我收藏的歌单」：网易云用 `subscribed` 标记收藏，同时用
  /// `ownerId`（创建者）兜底（部分接口不返回 subscribed）。
  bool _isCollected(Playlist p) {
    if (p.subscribed) return true;
    return p.ownerId > 0 && p.ownerId != _uid;
  }

  @override
  Widget build(BuildContext context) {
    watchAppTheme(context);
    final api = _api;
    if (api == null) return const SizedBox.shrink();
    return ListenableBuilder(
      listenable: api,
      builder: (context, _) {
        if (!api.isLoggedIn) return _loggedOutView();
        final profile = api.profile;
        if (profile == null) {
          return const Scaffold(
            backgroundColor: Colors.transparent,
            body: MeiloXLoading(label: '正在同步账号…'),
          );
        }
        return _loggedInView(api, profile);
      },
    );
  }

  Widget _header() {
    return MeiloXSliverHeader(
      title: '媒体库',
      controller: _scroll,
      actions: [
        if (!usesTabletWide(context))
          MeiloXProfilePill(
            onSourceTap: () {
              final api = _api;
              if (api == null || !api.isLoggedIn) {
                _openLogin();
              } else {
                showToast(context, '当前音源：网易云音乐');
              }
            },
            onProfileTap: _openProfile,
          ),
      ],
    );
  }

  Widget _loggedOutView() {
    return Scaffold(
      backgroundColor: Colors.transparent,
      body: CustomScrollView(
        controller: _scroll,
        physics: const AlwaysScrollableScrollPhysics(
          parent: BouncingScrollPhysics(),
        ),
        slivers: [
          _header(),
          SliverFillRemaining(
            hasScrollBody: false,
            child: Padding(
              padding: const EdgeInsets.fromLTRB(24, 30, 24, 120),
              child: Column(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  Container(
                    width: 84,
                    height: 84,
                    decoration: BoxDecoration(
                      color: mFill,
                      shape: BoxShape.circle,
                    ),
                    child: Icon(
                      Icons.library_music_rounded,
                      size: 38,
                      color: mText2,
                    ),
                  ),
                  const SizedBox(height: 18),
                  Text(
                    '登录网易云音乐',
                    style: TextStyle(
                      fontSize: 21,
                      fontWeight: FontWeight.w700,
                      color: mText,
                    ),
                  ),
                  const SizedBox(height: 8),
                  Text(
                    '登录后可同步你的歌单、每日推荐与喜欢的音乐',
                    textAlign: TextAlign.center,
                    style: TextStyle(fontSize: 14, color: mText2, height: 1.5),
                  ),
                  const SizedBox(height: 22),
                  AppButton(
                    label: '登录 / 注册',
                    icon: Icons.language_rounded,
                    onTap: _openLogin,
                  ),
                  const SizedBox(height: 28),
                  // 未登录也能管理本地导入与已下载的音乐。
                  ListenableBuilder(
                    listenable: AppScope.of(context).store,
                    builder: (context, _) {
                      final store = AppScope.of(context).store;
                      final n = store.downloadCount + store.localCount;
                      return GestureDetector(
                        behavior: HitTestBehavior.opaque,
                        onTap: () => Navigator.of(context).push(
                          MaterialPageRoute(
                            builder: (_) => const OfflineMusicPage(),
                          ),
                        ),
                        child: Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 16,
                            vertical: 14,
                          ),
                          decoration: BoxDecoration(
                            color: mCard,
                            borderRadius: BorderRadius.circular(16),
                          ),
                          child: Row(
                            children: [
                              Icon(
                                Icons.download_done_rounded,
                                color: mAccent,
                                size: 24,
                              ),
                              const SizedBox(width: 12),
                              Expanded(
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Text(
                                      '已下载音乐',
                                      style: TextStyle(
                                        fontSize: 15,
                                        fontWeight: FontWeight.w600,
                                        color: mText,
                                      ),
                                    ),
                                    const SizedBox(height: 2),
                                    Text(
                                      n > 0 ? '共 $n 首，可离线播放或添加本地音乐' : '添加本地音乐，离线也能听',
                                      style: TextStyle(
                                        fontSize: 12.5,
                                        color: mText2,
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                              Icon(
                                Icons.chevron_right_rounded,
                                color: mText3,
                                size: 24,
                              ),
                            ],
                          ),
                        ),
                      );
                    },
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
    final created = _playlists.where((p) => !_isCollected(p)).toList();
    final collected = _playlists.where(_isCollected).toList();
    final scope = AppScope.of(context);
    return Scaffold(
      backgroundColor: Colors.transparent,
      body: RefreshIndicator(
        color: mAccent,
        backgroundColor: mBg,
        onRefresh: () async => _refresh(),
        child: CustomScrollView(
          controller: _scroll,
          physics: const AlwaysScrollableScrollPhysics(
            parent: BouncingScrollPhysics(),
          ),
          slivers: [
            _header(),
            SliverToBoxAdapter(
              child: Padding(
                padding: const EdgeInsets.fromLTRB(16, 8, 16, 6),
                child: GestureDetector(
                  behavior: HitTestBehavior.opaque,
                  onTap: _openProfile,
                  child: Row(
                    children: [
                      ClipOval(
                        child: NetImage(
                          url: profile.avatarUrl,
                          width: 58,
                          height: 58,
                          requestSize: 200,
                          placeholderIconSize: 24,
                        ),
                      ),
                      const SizedBox(width: 14),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              profile.nickname,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                fontSize: 21,
                                fontWeight: FontWeight.w700,
                                color: mText,
                              ),
                            ),
                            const SizedBox(height: 3),
                            Text(
                              '网易云音乐账号',
                              style: TextStyle(fontSize: 13, color: mText2),
                            ),
                          ],
                        ),
                      ),
                      Icon(
                        Icons.chevron_right_rounded,
                        color: mText3,
                        size: 24,
                      ),
                    ],
                  ),
                ),
              ),
            ),
            SliverToBoxAdapter(
              child: Padding(
                padding: const EdgeInsets.fromLTRB(16, 12, 16, 4),
                child: Row(
                  children: [
                    Expanded(
                      child: _QuickTile(
                        label: '每日推荐',
                        sub: '符合你口味的新鲜好歌',
                        icon: Icons.calendar_month_rounded,
                        gradient: const [Color(0xFFFC4A3B), Color(0xFFD92D22)],
                        foreground: Colors.white,
                        busy: _dailyBusy,
                        onTap: _openDaily,
                      ),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: _QuickTile(
                        label: '我的歌单',
                        sub: '创建 ${created.length} · 收藏 ${collected.length}',
                        icon: Icons.queue_music_rounded,
                        gradient: [mFill, mFill2],
                        foreground: mText,
                        onTap: _scrollToPlaylists,
                      ),
                    ),
                  ],
                ),
              ),
            ),
            SliverToBoxAdapter(
              child: KeyedSubtree(
                key: _playlistKey,
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(16, 20, 16, 10),
                  child: ListenableBuilder(
                    listenable: scope.store,
                    builder: (context, _) => _PlaylistSegmentBar(
                      index: _segment,
                      createdCount: created.length,
                      collectedCount: collected.length,
                      downloadedCount:
                          scope.store.downloadCount + scope.store.localCount,
                      onChanged: (i) => setState(() => _segment = i),
                    ),
                  ),
                ),
              ),
            ),
            if (_segment == 2)
              buildOfflineMusicSliver(
                context: context,
                store: scope.store,
                player: scope.player,
                showTitle: false,
              )
            else if (_loading && _playlists.isEmpty)
              const SliverToBoxAdapter(
                child: Padding(
                  padding: EdgeInsets.symmetric(vertical: 40),
                  child: MeiloXLoading(label: '正在同步歌单…'),
                ),
              )
            else if (_error != null && _playlists.isEmpty)
              SliverToBoxAdapter(
                child: Padding(
                  padding: const EdgeInsets.symmetric(vertical: 24),
                  child: MeiloXEmpty(
                    icon: Icons.cloud_off_rounded,
                    title: '歌单加载失败',
                    desc: _error,
                    action: AppButton(
                      label: '重试',
                      icon: Icons.refresh_rounded,
                      onTap: _refresh,
                    ),
                  ),
                ),
              )
            else if (_segment == 0)
              if (created.isEmpty)
                _emptyHint('还没有创建的歌单', '在网易云音乐里新建歌单后会显示在这里')
              else
                _playlistGrid(created, cols)
            else if (collected.isEmpty)
              _emptyHint('还没有收藏的歌单', '在网易云音乐里收藏歌单后会显示在这里')
            else
              _playlistGrid(collected, cols),
            SliverToBoxAdapter(
              child: SizedBox(height: MeiloX.bottomInset(context)),
            ),
          ],
        ),
      ),
    );
  }

  Widget _emptyHint(String title, String desc) {
    return SliverToBoxAdapter(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 0, 16, 4),
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 20),
          decoration: BoxDecoration(
            color: mFill,
            borderRadius: BorderRadius.circular(14),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                title,
                style: TextStyle(
                  fontSize: 14.5,
                  fontWeight: FontWeight.w600,
                  color: mText,
                ),
              ),
              const SizedBox(height: 4),
              Text(
                desc,
                style: TextStyle(
                  fontSize: 12.5,
                  color: mText2,
                  height: 1.4,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _playlistGrid(List<Playlist> items, int cols) {
    return SliverPadding(
      padding: const EdgeInsets.symmetric(horizontal: 16),
      sliver: SliverGrid(
        gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
          crossAxisCount: cols,
          crossAxisSpacing: 14,
          mainAxisSpacing: 20,
          childAspectRatio: 0.74,
        ),
        delegate: SliverChildBuilderDelegate(
          (context, i) => PlaylistCard(
            playlist: items[i],
            onTap: () => _openPlaylist(items[i]),
          ),
          childCount: items.length,
        ),
      ),
    );
  }
}

/// 歌单切换分段控件：创建的歌单 / 收藏的歌单，带各自数量。
class _PlaylistSegmentBar extends StatelessWidget {
  const _PlaylistSegmentBar({
    required this.index,
    required this.createdCount,
    required this.collectedCount,
    required this.downloadedCount,
    required this.onChanged,
  });

  final int index;
  final int createdCount;
  final int collectedCount;
  final int downloadedCount;
  final ValueChanged<int> onChanged;

  @override
  Widget build(BuildContext context) {
    watchAppTheme(context);
    return Container(
      height: 46,
      padding: const EdgeInsets.all(4),
      decoration: BoxDecoration(
        color: mFill,
        borderRadius: BorderRadius.circular(23),
      ),
      child: Row(
        children: [
          Expanded(
            child: _tab(
              selected: index == 0,
              title: '创建的歌单',
              count: createdCount,
              onTap: () => onChanged(0),
            ),
          ),
          Expanded(
            child: _tab(
              selected: index == 1,
              title: '收藏的歌单',
              count: collectedCount,
              onTap: () => onChanged(1),
            ),
          ),
          Expanded(
            child: _tab(
              selected: index == 2,
              title: '已下载',
              count: downloadedCount,
              onTap: () => onChanged(2),
            ),
          ),
        ],
      ),
    );
  }

  Widget _tab({
    required bool selected,
    required String title,
    required int count,
    required VoidCallback onTap,
  }) {
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: onTap,
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 180),
        curve: Curves.easeOut,
        decoration: BoxDecoration(
          color: selected ? mCard : Colors.transparent,
          borderRadius: BorderRadius.circular(19),
          boxShadow: selected
              ? [
                  BoxShadow(
                    color: mHairline,
                    blurRadius: 8,
                    offset: const Offset(0, 2),
                  ),
                ]
              : null,
        ),
        alignment: Alignment.center,
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Flexible(
              child: Text(
                title,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: 14,
                  fontWeight: selected ? FontWeight.w600 : FontWeight.w500,
                  color: selected ? mText : mText2,
                ),
              ),
            ),
            const SizedBox(width: 5),
            Text(
              '$count',
              style: TextStyle(
                fontSize: 12,
                fontWeight: selected ? FontWeight.w600 : FontWeight.w500,
                color: selected ? mText2 : mText3,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _QuickTile extends StatelessWidget {
  const _QuickTile({
    required this.label,
    required this.sub,
    required this.icon,
    required this.gradient,
    required this.foreground,
    required this.onTap,
    this.busy = false,
  });

  final String label;
  final String sub;
  final IconData icon;
  final List<Color> gradient;
  final Color foreground;
  final VoidCallback onTap;
  final bool busy;

  @override
  Widget build(BuildContext context) {
    watchAppTheme(context);
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: busy ? null : onTap,
      child: Container(
        height: 94,
        padding: const EdgeInsets.fromLTRB(14, 12, 14, 12),
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(16),
          gradient: LinearGradient(
            begin: Alignment.topLeft,
            end: Alignment.bottomRight,
            colors: gradient,
          ),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            Row(
              children: [
                Icon(icon, size: 18, color: foreground),
                const Spacer(),
                if (busy)
                  SizedBox(
                    width: 15,
                    height: 15,
                    child: CircularProgressIndicator(
                      strokeWidth: 2,
                      color: foreground,
                    ),
                  )
                else
                  Icon(
                    Icons.arrow_forward_rounded,
                    size: 17,
                    color: foreground.withValues(alpha: 0.75),
                  ),
              ],
            ),
            Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  label,
                  style: TextStyle(
                    fontSize: 15.5,
                    fontWeight: FontWeight.w700,
                    color: foreground,
                    height: 1.2,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  sub,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 11.5,
                    color: foreground.withValues(alpha: 0.72),
                    height: 1.2,
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}
