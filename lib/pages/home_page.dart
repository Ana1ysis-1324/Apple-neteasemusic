import 'dart:math' show max, min;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../api/netease_client.dart';
import '../app_scope.dart';
import '../models.dart';
import '../theme.dart';
import '../widgets/adaptive.dart';
import '../widgets/common.dart';
import '../widgets/meilox_ui.dart';
import '../widgets/recommend_cards.dart';
import 'album_page.dart';
import 'artist_page.dart';
import 'login_sheet.dart';
import 'playlist_page.dart';
import 'profile_page.dart';
import 'songs_page.dart';

/// MeiloX 风格首页：大标题 + 问候语 + 推荐大卡 + 三行歌曲分页 + 歌单卡片。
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
  final ScrollController _scroll = ScrollController();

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
    _scroll.dispose();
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

  Future<void> _load({bool force = false}) async {
    final api = _api;
    if (api == null || !mounted) return;
    if (force) api.clearDiscoveryCache();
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

  String _greeting() {
    final h = DateTime.now().hour;
    if (h < 6) return '夜深了';
    if (h < 12) return '早上好';
    if (h < 14) return '中午好';
    if (h < 18) return '下午好';
    return '晚上好';
  }

  String _todayText() {
    final now = DateTime.now();
    const weekdays = ['周一', '周二', '周三', '周四', '周五', '周六', '周日'];
    return '${now.month}月${now.day}日 ${weekdays[now.weekday - 1]}';
  }

  Future<void> _showLogin() async {
    final ok = await showLoginSheet(context);
    if (ok == true && mounted) showToast(context, '登录成功');
  }

  Future<List<Song>> _fetchDaily() async {
    final api = _api!;
    if (api.isLoggedIn) {
      try {
        final list = await api.recommendSongs();
        if (list.isNotEmpty) return list;
      } catch (_) {}
    }
    return const [];
  }

  Future<void> _openDaily(BuildContext context, HomeData d) async {
    final api = AppScope.of(context).api;
    if (!api.isLoggedIn) {
      await _showLogin();
      return;
    }
    var songs = d.daily;
    if (songs.isEmpty) {
      showToast(context, '正在获取每日推荐…');
      songs = await _fetchDaily();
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

  Future<void> _openHeart(BuildContext context, HomeData d) async {
    final api = AppScope.of(context).api;
    if (!api.isLoggedIn) {
      await _showLogin();
      return;
    }
    var songs = d.daily;
    if (songs.isEmpty) {
      showToast(context, '正在生成心动模式…');
      songs = await _fetchDaily();
      if (!context.mounted) return;
      if (songs.isEmpty) {
        showToast(context, '心动模式暂时无法获取，请稍后再试');
        return;
      }
    }
    if (!context.mounted) return;
    Navigator.of(context).push(
      MaterialPageRoute(
        builder: (_) => SongsPage(
          title: '心动模式',
          songs: songs,
          cover: songs.first.cover,
          subtitle: '红心歌曲和相似推荐 · ${songs.length} 首',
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

  void _openSongCollection(
    BuildContext context,
    String title,
    List<Song> songs, {
    String? subtitle,
  }) {
    if (songs.isEmpty) return;
    Navigator.of(context).push(
      MaterialPageRoute(
        builder: (_) => SongsPage(
          title: title,
          songs: songs,
          cover: songs.first.cover,
          subtitle: subtitle,
        ),
      ),
    );
  }

  void _openAlbum(BuildContext context, Album a) {
    Navigator.of(context).push(
      MaterialPageRoute(
        builder: (_) =>
            AlbumPage(id: a.id, initialName: a.name, initialCover: a.cover),
      ),
    );
  }

  void _openArtist(BuildContext context, ArtistSummary a) {
    Navigator.of(context).push(
      MaterialPageRoute(
        builder: (_) =>
            ArtistPage(id: a.id, initialName: a.name, initialAvatar: a.avatar),
      ),
    );
  }

  /// 点击右上角账号头像：未登录先登录，已登录进入个人资料页。
  Future<void> _openProfile() async {
    var api = _api;
    if (api == null || !api.isLoggedIn) {
      await _showLogin();
      if (!mounted) return;
      api = _api;
    }
    if (api == null || !api.isLoggedIn || !mounted) return;
    Navigator.of(context).push(
      MaterialPageRoute(builder: (_) => const ProfilePage()),
    );
  }

  void _onSourceTap() {
    final api = _api;
    if (api == null || !api.isLoggedIn) {
      _showLogin();
      return;
    }
    showToast(context, '当前音源：网易云音乐');
  }

  Future<void> _showSongSheet(
    BuildContext context,
    List<Song> songs,
    int index,
  ) async {
    final song = songs[index];
    final player = AppScope.of(context).player;
    HapticFeedback.lightImpact();
    await showModalBottomSheet<void>(
      context: context,
      backgroundColor: Colors.transparent,
      builder: (ctx) => SafeArea(
        top: false,
        child: Container(
          decoration: BoxDecoration(
            color: mBg,
            borderRadius: BorderRadius.vertical(top: Radius.circular(26)),
          ),
          padding: const EdgeInsets.fromLTRB(20, 10, 20, 16),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Container(
                width: 38,
                height: 4.5,
                decoration: BoxDecoration(
                  color: mText3,
                  borderRadius: BorderRadius.circular(3),
                ),
              ),
              const SizedBox(height: 16),
              Row(
                children: [
                  NetImage(
                    url: song.cover,
                    width: 56,
                    height: 56,
                    radius: 8,
                    requestSize: 200,
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          song.name,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                            fontSize: 16,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                        const SizedBox(height: 3),
                        Text(
                          song.artistsText,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(fontSize: 13, color: mText2),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 14),
              _SheetAction(
                icon: Icons.play_arrow_rounded,
                label: '立即播放',
                onTap: () {
                  Navigator.of(ctx).pop();
                  player.playQueue(songs, start: index);
                },
              ),
              const SizedBox(height: 8),
              _SheetAction(
                icon: Icons.close_rounded,
                label: '取消',
                onTap: () => Navigator.of(ctx).pop(),
              ),
            ],
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    watchAppTheme(context);
    if (_loading && _data == null) {
      return const Scaffold(
        backgroundColor: Colors.transparent,
        body: MeiloXLoading(label: '正在为你加载…'),
      );
    }
    final d = _data;
    if (d == null) {
      return Scaffold(
        backgroundColor: Colors.transparent,
        body: MeiloXEmpty(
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

    final wide = usesTabletWide(context);
    final heroW = wide ? 282.0 : 225.0;
    final heroH = wide ? 344.0 : 300.0;
    final cardW = wide ? 172.0 : 146.0;
    final listH = wide ? 256.0 : 230.0;
    final dailySongs = d.daily;
    // 登录后优先展示每日推荐（更贴合个人口味）；未登录回退到新歌速递。
    final recSongs = dailySongs.isNotEmpty ? dailySongs : d.newSongs;
    final seed = recSongs.isNotEmpty
        ? recSongs.first.name
        : (d.recommend.isNotEmpty ? d.recommend.first.name : '你的口味');
    final recTitle = dailySongs.isNotEmpty ? '根据「$seed」为你推荐' : '新歌速递';
    final dailyCover = dailySongs.isNotEmpty
        ? dailySongs.first.cover
        : (d.recommend.isNotEmpty ? d.recommend.first.cover : '');
    final heartCover = dailySongs.length > 1
        ? dailySongs[1].cover
        : (recSongs.isNotEmpty
              ? recSongs.first.cover
              : (d.recommend.length > 1 ? d.recommend[1].cover : ''));

    // 顶部推荐大卡：两个每日模式 + 各推荐模块的精选内容卡片，横向滑动查看。
    const heroIconColor = Color(0xFFD8D8DC);
    final heroes = <_HeroCardData>[
      _HeroCardData(
        cover: dailyCover,
        icon: const _DayCalendarGlyph(),
        extLabel: '每日推荐',
        title: '符合你口味的新鲜好歌',
        onTap: () => _openDaily(context, d),
      ),
      _HeroCardData(
        cover: heartCover,
        icon: const Icon(
          Icons.monitor_heart_rounded,
          size: 17,
          color: heroIconColor,
        ),
        extLabel: '心动模式',
        title: '红心歌曲和相似推荐',
        onTap: () => _openHeart(context, d),
      ),
      if (d.newSongs.isNotEmpty)
        _HeroCardData(
          cover: d.newSongs.first.cover,
          icon: const Icon(
            Icons.fiber_new_rounded,
            size: 18,
            color: heroIconColor,
          ),
          extLabel: '新歌速递',
          title: '刚刚发布的新鲜好歌',
          onTap: () => _openSongCollection(
            context,
            '新歌速递',
            d.newSongs,
            subtitle: '最近发布的新鲜好歌 · ${d.newSongs.length} 首',
          ),
        ),
      for (final p in d.dailyPlaylists.take(3))
        _HeroCardData(
          cover: p.cover,
          icon: const Icon(
            Icons.event_available_rounded,
            size: 17,
            color: heroIconColor,
          ),
          extLabel: '每日歌单',
          title: p.name,
          titleMaxLines: 2,
          onTap: () => _openPlaylist(context, p),
        ),
      for (final p in d.recommend.take(3))
        _HeroCardData(
          cover: p.cover,
          icon: const Icon(
            Icons.queue_music_rounded,
            size: 18,
            color: heroIconColor,
          ),
          extLabel: '推荐歌单',
          title: p.name,
          titleMaxLines: 2,
          onTap: () => _openPlaylist(context, p),
        ),
      for (final p in d.toplist.take(2))
        _HeroCardData(
          cover: p.cover,
          icon: const Icon(
            Icons.leaderboard_rounded,
            size: 17,
            color: heroIconColor,
          ),
          extLabel: '排行榜',
          title: p.name,
          onTap: () => _openPlaylist(context, p),
        ),
      for (final a in d.albums.take(2))
        _HeroCardData(
          cover: a.cover,
          icon: const Icon(Icons.album_rounded, size: 18, color: heroIconColor),
          extLabel: '新碟上架',
          title: a.name,
          titleMaxLines: 2,
          onTap: () => _openAlbum(context, a),
        ),
      for (final a in d.artists.take(2))
        _HeroCardData(
          cover: a.avatar,
          icon: const Icon(Icons.mic_rounded, size: 17, color: heroIconColor),
          extLabel: '热门歌手',
          title: a.name,
          onTap: () => _openArtist(context, a),
        ),
      for (final p in d.programs.take(2))
        _HeroCardData(
          cover: p.cover,
          icon: const Icon(
            Icons.podcasts_rounded,
            size: 17,
            color: heroIconColor,
          ),
          extLabel: '推荐播客',
          title: p.name,
          titleMaxLines: 2,
          onTap: () => AppScope.of(context).player.playQueue([p.song]),
        ),
    ];

    return Scaffold(
      backgroundColor: Colors.transparent,
      body: RefreshIndicator(
        color: mAccent,
        backgroundColor: mBg,
        onRefresh: () => _load(force: true),
        child: CustomScrollView(
          controller: _scroll,
          physics: const AlwaysScrollableScrollPhysics(
            parent: BouncingScrollPhysics(),
          ),
          slivers: [
            MeiloXSliverHeader(
              title: '首页',
              controller: _scroll,
              actions: [
                if (!usesTabletWide(context))
                  MeiloXProfilePill(
                    onSourceTap: _onSourceTap,
                    onProfileTap: _openProfile,
                  ),
              ],
            ),
            SliverToBoxAdapter(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Padding(
                    padding: const EdgeInsets.fromLTRB(22, 18, 22, 0),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          _greeting(),
                          style: TextStyle(
                            fontSize: 20,
                            fontWeight: FontWeight.w700,
                            letterSpacing: -0.2,
                            color: mText,
                          ),
                        ),
                        const SizedBox(height: 3),
                        Text(
                          '${_todayText()} · 为你准备了新的推荐',
                          style: TextStyle(
                            fontSize: 13,
                            color: mText2,
                            height: 1.3,
                          ),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(height: 26),
                  SizedBox(
                    height: heroH,
                    child: HorizontalWheelScroll(
                      builder: (context, controller) => ListView.separated(
                        controller: controller,
                        scrollDirection: Axis.horizontal,
                        physics: const BouncingScrollPhysics(),
                        padding: const EdgeInsets.symmetric(horizontal: 16),
                        itemCount: heroes.length,
                        separatorBuilder: (_, __) => const SizedBox(width: 12),
                        itemBuilder: (context, i) {
                          final h = heroes[i];
                          return _RecommendHeroCard(
                            cover: h.cover,
                            width: heroW,
                            height: heroH,
                            icon: h.icon,
                            extLabel: h.extLabel,
                            title: h.title,
                            titleMaxLines: h.titleMaxLines,
                            onTap: h.onTap,
                          );
                        },
                      ),
                    ),
                  ),
                  if (recSongs.isNotEmpty) ...[
                    const SizedBox(height: 16),
                    RecommendSectionTitle(title: recTitle),
                    _ThreeColumnSongList(
                      songs: recSongs,
                      onTap: (i) =>
                          AppScope.of(context).player
                              .playQueue(recSongs, start: i),
                      onMore: (i) => _showSongSheet(context, recSongs, i),
                    ),
                  ],
                  if (dailySongs.isNotEmpty && d.newSongs.isNotEmpty) ...[
                    const SizedBox(height: 16),
                    const RecommendSectionTitle(
                      title: '新歌速递',
                      subtitle: '刚刚发布的新鲜好歌',
                    ),
                    SizedBox(
                      height: 186,
                      child: HorizontalWheelScroll(
                        builder: (context, controller) => ListView.separated(
                          controller: controller,
                          scrollDirection: Axis.horizontal,
                          physics: const BouncingScrollPhysics(),
                          padding: const EdgeInsets.symmetric(horizontal: 16),
                          itemCount: d.newSongs.length,
                          separatorBuilder: (_, __) =>
                              const SizedBox(width: 12),
                          itemBuilder: (context, i) => RecommendSongCard(
                            song: d.newSongs[i],
                            onTap: () =>
                                AppScope.of(context).player
                                    .playQueue(d.newSongs, start: i),
                          ),
                        ),
                      ),
                    ),
                  ],
                  if (d.recommend.isNotEmpty) ...[
                    const SizedBox(height: 16),
                    const RecommendSectionTitle(title: '推荐歌单'),
                    SizedBox(
                      height: listH,
                      child: HorizontalWheelScroll(
                        builder: (context, controller) => ListView.separated(
                          controller: controller,
                          scrollDirection: Axis.horizontal,
                          physics: const BouncingScrollPhysics(),
                          padding: const EdgeInsets.symmetric(horizontal: 16),
                          itemCount: d.recommend.length,
                          separatorBuilder: (_, __) =>
                              const SizedBox(width: 12),
                          itemBuilder: (context, i) => SizedBox(
                            width: cardW,
                            child: PlaylistCard(
                              playlist: d.recommend[i],
                              onTap: () =>
                                  _openPlaylist(context, d.recommend[i]),
                            ),
                          ),
                        ),
                      ),
                    ),
                  ],
                  if (d.dailyPlaylists.isNotEmpty) ...[
                    const SizedBox(height: 16),
                    const RecommendSectionTitle(
                      title: '每日歌单',
                      subtitle: '根据你的口味每天更新',
                    ),
                    SizedBox(
                      height: listH,
                      child: HorizontalWheelScroll(
                        builder: (context, controller) => ListView.separated(
                          controller: controller,
                          scrollDirection: Axis.horizontal,
                          physics: const BouncingScrollPhysics(),
                          padding: const EdgeInsets.symmetric(horizontal: 16),
                          itemCount: d.dailyPlaylists.length,
                          separatorBuilder: (_, __) =>
                              const SizedBox(width: 12),
                          itemBuilder: (context, i) => SizedBox(
                            width: cardW,
                            child: PlaylistCard(
                              playlist: d.dailyPlaylists[i],
                              onTap: () =>
                                  _openPlaylist(context, d.dailyPlaylists[i]),
                            ),
                          ),
                        ),
                      ),
                    ),
                  ],
                  if (d.albums.isNotEmpty) ...[
                    const SizedBox(height: 16),
                    const RecommendSectionTitle(
                      title: '新碟上架',
                      subtitle: '最近发布的新专辑',
                    ),
                    SizedBox(
                      height: 198,
                      child: HorizontalWheelScroll(
                        builder: (context, controller) => ListView.separated(
                          controller: controller,
                          scrollDirection: Axis.horizontal,
                          physics: const BouncingScrollPhysics(),
                          padding: const EdgeInsets.symmetric(horizontal: 16),
                          itemCount: d.albums.length,
                          separatorBuilder: (_, __) =>
                              const SizedBox(width: 12),
                          itemBuilder: (context, i) => RecommendAlbumCard(
                            album: d.albums[i],
                            onTap: () => _openAlbum(context, d.albums[i]),
                          ),
                        ),
                      ),
                    ),
                  ],
                  if (d.artists.isNotEmpty) ...[
                    const SizedBox(height: 16),
                    const RecommendSectionTitle(title: '热门歌手'),
                    SizedBox(
                      height: 108,
                      child: HorizontalWheelScroll(
                        builder: (context, controller) => ListView.separated(
                          controller: controller,
                          scrollDirection: Axis.horizontal,
                          physics: const BouncingScrollPhysics(),
                          padding: const EdgeInsets.symmetric(horizontal: 16),
                          itemCount: d.artists.length,
                          separatorBuilder: (_, __) => const SizedBox(width: 8),
                          itemBuilder: (context, i) => RecommendArtistCircle(
                            artist: d.artists[i],
                            onTap: () => _openArtist(context, d.artists[i]),
                          ),
                        ),
                      ),
                    ),
                  ],
                  if (d.programs.isNotEmpty) ...[
                    const SizedBox(height: 16),
                    const RecommendSectionTitle(
                      title: '推荐播客',
                      subtitle: '换个方式听点有意思的',
                    ),
                    SizedBox(
                      height: 218,
                      child: HorizontalWheelScroll(
                        builder: (context, controller) => ListView.separated(
                          controller: controller,
                          scrollDirection: Axis.horizontal,
                          physics: const BouncingScrollPhysics(),
                          padding: const EdgeInsets.symmetric(horizontal: 16),
                          itemCount: d.programs.length,
                          separatorBuilder: (_, __) =>
                              const SizedBox(width: 12),
                          itemBuilder: (context, i) => RecommendProgramCard(
                            program: d.programs[i],
                            onTap: () =>
                                AppScope.of(context).player
                                    .playQueue([d.programs[i].song]),
                          ),
                        ),
                      ),
                    ),
                  ],
                  if (d.toplist.isNotEmpty) ...[
                    const SizedBox(height: 16),
                    const RecommendSectionTitle(title: '排行榜'),
                    SizedBox(
                      height: listH,
                      child: HorizontalWheelScroll(
                        builder: (context, controller) => ListView.separated(
                          controller: controller,
                          scrollDirection: Axis.horizontal,
                          physics: const BouncingScrollPhysics(),
                          padding: const EdgeInsets.symmetric(horizontal: 16),
                          itemCount: d.toplist.length,
                          separatorBuilder: (_, __) =>
                              const SizedBox(width: 12),
                          itemBuilder: (context, i) => SizedBox(
                            width: cardW,
                            child: PlaylistCard(
                              playlist: d.toplist[i],
                              onTap: () => _openPlaylist(context, d.toplist[i]),
                            ),
                          ),
                        ),
                      ),
                    ),
                  ],
                  SizedBox(height: MeiloX.bottomInset(context) + 8),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// 顶部推荐大卡的数据：封面、图标、分类标签、标题与点击行为。
class _HeroCardData {
  const _HeroCardData({
    required this.cover,
    required this.icon,
    required this.extLabel,
    required this.title,
    required this.onTap,
    this.titleMaxLines = 1,
  });

  final String cover;
  final Widget icon;
  final String extLabel;
  final String title;
  final VoidCallback onTap;
  final int titleMaxLines;
}

/// 顶部推荐卡片：封面通栏、底部黑色渐隐、图标 + 标签 + 标题。
class _RecommendHeroCard extends StatelessWidget {
  const _RecommendHeroCard({
    required this.cover,
    required this.icon,
    required this.extLabel,
    required this.title,
    required this.onTap,
    this.width = 225,
    this.height = 300,
    this.titleMaxLines = 1,
  });

  final String cover;
  final Widget icon;
  final String extLabel;
  final String title;
  final VoidCallback onTap;
  final double width;
  final double height;
  final int titleMaxLines;

  @override
  Widget build(BuildContext context) {
    watchAppTheme(context);
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: onTap,
      child: Container(
        width: width,
        height: height,
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(14),
          color: const Color(0xFF111112),
          boxShadow: [
            BoxShadow(
              color: Colors.black.withValues(alpha: 0.12),
              blurRadius: 16,
              offset: const Offset(0, 6),
              spreadRadius: -6,
            ),
          ],
        ),
        clipBehavior: Clip.antiAlias,
        child: Stack(
          fit: StackFit.expand,
          children: [
            if (cover.isNotEmpty)
              NetImage(url: cover, requestSize: 500, placeholderIconSize: 0)
            else
              const DecoratedBox(
                decoration: BoxDecoration(
                  gradient: LinearGradient(
                    begin: Alignment.topCenter,
                    end: Alignment.bottomCenter,
                    colors: [
                      Color(0xFF3C3C3E),
                      Color(0xFF1A1A1C),
                      Color(0xFF050505),
                    ],
                  ),
                ),
              ),
            const DecoratedBox(
              decoration: BoxDecoration(
                gradient: LinearGradient(
                  begin: Alignment.topCenter,
                  end: Alignment.bottomCenter,
                  colors: [
                    Color(0x0D000000),
                    Color(0x00000000),
                    Color(0x66000000),
                    Color(0xE0000000),
                  ],
                  stops: [0.0, 0.45, 0.80, 1.0],
                ),
              ),
            ),
            Positioned(
              left: 16,
              right: 16,
              bottom: 16,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      icon,
                      const SizedBox(width: 6),
                      Expanded(
                        child: Text(
                          extLabel,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                            fontSize: 13.5,
                            fontWeight: FontWeight.w500,
                            color: Color(0xFFD8D8DC),
                            height: 1.2,
                          ),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 5),
                  Text(
                    title,
                    maxLines: titleMaxLines,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      fontSize: 14.5,
                      fontWeight: FontWeight.w600,
                      color: Colors.white,
                      height: 1.25,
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

class _DayCalendarGlyph extends StatelessWidget {
  const _DayCalendarGlyph();

  @override
  Widget build(BuildContext context) {
    watchAppTheme(context);
    final day = DateTime.now().day.toString();
    return SizedBox(
      width: 16,
      height: 16,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(
            width: 14,
            height: 3,
            decoration: BoxDecoration(
              color: const Color(0xFFD8D8DC),
              borderRadius: BorderRadius.circular(1.5),
            ),
          ),
          const SizedBox(height: 1),
          Container(
            width: 16,
            height: 12,
            alignment: Alignment.center,
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(3),
              border: Border.all(color: const Color(0xFFD8D8DC), width: 1.2),
            ),
            child: Text(
              day,
              style: const TextStyle(
                fontSize: 7.5,
                fontWeight: FontWeight.w800,
                color: Color(0xFFD8D8DC),
                height: 1.0,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// MeiloX 首页三行歌曲分页：每次滑动一列，右侧露出下一列。
class _ThreeColumnSongList extends StatelessWidget {
  const _ThreeColumnSongList({
    required this.songs,
    required this.onTap,
    required this.onMore,
  });

  final List<Song> songs;
  final ValueChanged<int> onTap;
  final ValueChanged<int> onMore;

  @override
  Widget build(BuildContext context) {
    watchAppTheme(context);
    final wide = usesTabletWide(context);
    return LayoutBuilder(
      builder: (context, cons) {
        final avail = cons.maxWidth;
        final peek = wide ? 56.0 : 36.0;
        final columnWidth = max(
          200.0,
          min(wide ? 440.0 : 304.0, avail - 32 - peek),
        );
        final columns = (songs.length + 2) ~/ 3;
        return SizedBox(
          height: 160,
          child: ListView.builder(
            scrollDirection: Axis.horizontal,
            physics: const BouncingScrollPhysics(),
            padding: const EdgeInsets.symmetric(horizontal: 16),
            itemCount: columns,
            itemBuilder: (context, col) {
              return SizedBox(
                width: columnWidth,
                child: Padding(
                  padding: EdgeInsets.only(right: col == columns - 1 ? 0 : 12),
                  child: Column(
                    children: [
                      for (var r = 0; r < 3; r++)
                        if (col * 3 + r < songs.length)
                          _HomeSongRow(
                            song: songs[col * 3 + r],
                            onTap: () => onTap(col * 3 + r),
                            onMore: () => onMore(col * 3 + r),
                            showDivider:
                                r < 2 && (col * 3 + r + 1) < songs.length,
                          ),
                    ],
                  ),
                ),
              );
            },
          ),
        );
      },
    );
  }
}

class _HomeSongRow extends StatelessWidget {
  const _HomeSongRow({
    required this.song,
    required this.onTap,
    required this.onMore,
    required this.showDivider,
  });

  final Song song;
  final VoidCallback onTap;
  final VoidCallback onMore;
  final bool showDivider;

  @override
  Widget build(BuildContext context) {
    watchAppTheme(context);
    return SizedBox(
      height: showDivider ? 56 : 48,
      child: Stack(
        children: [
          SizedBox(
            height: 48,
            child: GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTap: onTap,
              child: Row(
                children: [
                  Container(
                    decoration: BoxDecoration(
                      borderRadius: BorderRadius.circular(4),
                      border: Border.all(color: mHairline, width: 0.5),
                    ),
                    child: NetImage(
                      url: song.cover,
                      width: 48,
                      height: 48,
                      radius: 3.5,
                      requestSize: 160,
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      mainAxisAlignment: MainAxisAlignment.center,
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          song.name,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 14.5,
                            fontWeight: FontWeight.w400,
                            color: mText,
                            height: 19 / 14.5,
                          ),
                        ),
                        const SizedBox(height: 1),
                        Text(
                          song.artistsText,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 12.2,
                            fontWeight: FontWeight.w400,
                            color: mText2,
                            height: 17 / 12.2,
                          ),
                        ),
                      ],
                    ),
                  ),
                  GestureDetector(
                    behavior: HitTestBehavior.opaque,
                    onTap: onMore,
                    child: SizedBox(
                      width: 40,
                      height: 48,
                      child: Center(
                        child: Icon(
                          Icons.more_horiz_rounded,
                          size: 22,
                          color: mText2,
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
          if (showDivider)
            Positioned(
              left: 60,
              right: 0,
              bottom: 0,
              height: 8,
              child: Center(child: Container(height: 0.5, color: mSeparator)),
            ),
        ],
      ),
    );
  }
}

class _SheetAction extends StatelessWidget {
  const _SheetAction({
    required this.icon,
    required this.label,
    required this.onTap,
  });

  final IconData icon;
  final String label;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    watchAppTheme(context);
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: onTap,
      child: Container(
        height: 50,
        decoration: BoxDecoration(
          color: mFill,
          borderRadius: BorderRadius.circular(14),
        ),
        padding: const EdgeInsets.symmetric(horizontal: 14),
        child: Row(
          children: [
            Icon(icon, size: 22, color: mText),
            const SizedBox(width: 10),
            Text(
              label,
              style: TextStyle(
                fontSize: 15.5,
                fontWeight: FontWeight.w500,
                color: mText,
              ),
            ),
          ],
        ),
      ),
    );
  }
}
