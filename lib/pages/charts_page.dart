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
import 'playlist_page.dart';
import 'settings_page.dart';

/// 发现页：仿 MeiloX 推荐流。
///
/// 顶部为风格分类胶囊（全部 / 华语 / 流行 …），「全部」展示混合推荐
/// （编辑精选大卡 + 推荐歌单网格 + 新歌速递 + 新碟上架 + 热门歌手 + 推荐播客 +
/// 少量排行榜），选择具体风格后展示该风格的热门歌单（首张为大卡）。
class ChartsPage extends StatefulWidget {
  const ChartsPage({super.key});

  @override
  State<ChartsPage> createState() => _ChartsPageState();
}

class _ChartsPageState extends State<ChartsPage> {
  static const List<String> _categories = [
    '全部',
    '华语',
    '流行',
    '摇滚',
    '民谣',
    '电子',
    '说唱',
    '爵士',
    '古典',
    '轻音乐',
    '影视原声',
  ];

  String _category = '全部';
  final Map<String, DiscoverFeed> _feeds = {};
  bool _loading = true;
  String? _error;
  final ScrollController _scroll = ScrollController();

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => _load());
  }

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  Future<void> _load({bool force = false}) async {
    if (!mounted) return;
    final api = AppScope.of(context).api;
    final cat = _category;
    if (force) {
      api.clearDiscoveryCache();
    }
    final cached = _feeds[cat];
    setState(() {
      _loading = cached == null;
      _error = null;
    });
    try {
      final feed = await api.loadDiscover(category: cat);
      if (!mounted) return;
      _feeds[cat] = feed;
      if (_category == cat) {
        setState(() {
          _loading = false;
          _error = null;
        });
      }
    } catch (e) {
      if (!mounted) return;
      final msg = e is ApiException ? e.message : '加载失败，请检查网络后重试';
      if (_category == cat) {
        setState(() {
          _loading = false;
          if (cached == null) _error = msg;
        });
        if (cached != null) showToast(context, '刷新失败：$msg');
      }
    }
  }

  void _selectCategory(String cat) {
    if (cat == _category) return;
    HapticFeedback.selectionClick();
    setState(() {
      _category = cat;
      _error = null;
      _loading = !_feeds.containsKey(cat);
    });
    if (!_feeds.containsKey(cat)) _load();
  }

  void _openPlaylist(Playlist p) {
    Navigator.of(context).push(
      MaterialPageRoute(
        builder: (_) =>
            PlaylistPage(id: p.id, initialName: p.name, initialCover: p.cover),
      ),
    );
  }

  void _openAlbum(Album a) {
    Navigator.of(context).push(
      MaterialPageRoute(
        builder: (_) =>
            AlbumPage(id: a.id, initialName: a.name, initialCover: a.cover),
      ),
    );
  }

  void _openArtist(ArtistSummary a) {
    Navigator.of(context).push(
      MaterialPageRoute(
        builder: (_) =>
            ArtistPage(id: a.id, initialName: a.name, initialAvatar: a.avatar),
      ),
    );
  }

  void _playSong(List<Song> songs, int index) {
    AppScope.of(context).player.playQueue(songs, start: index);
  }

  Future<void> _showAllCharts() async {
    final api = AppScope.of(context).api;
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (ctx) => _AllChartsSheet(
        api: api,
        onOpen: (p) {
          Navigator.of(ctx).pop();
          _openPlaylist(p);
        },
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    watchAppTheme(context);
    final size = MediaQuery.sizeOf(context);
    final w = size.width;
    final wide = usesTabletWide(context);
    final cols = w >= 1000 ? 5 : (w >= 760 ? 4 : (w >= 560 ? 3 : 2));
    const hPad = 16.0;
    const gap = 12.0;
    final itemW = (w - hPad * 2 - gap * (cols - 1)) / cols;
    final feed = _feeds[_category];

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
              title: '发现',
              controller: _scroll,
              actions: [
                if (!wide)
                  MeiloXProfilePill(
                    onProfileTap: () => Navigator.of(context).push(
                      MaterialPageRoute(builder: (_) => const SettingsPage()),
                    ),
                  ),
              ],
            ),
            SliverToBoxAdapter(
              child: SizedBox(
                height: 46,
                child: ListView.separated(
                  scrollDirection: Axis.horizontal,
                  physics: const BouncingScrollPhysics(),
                  padding: const EdgeInsets.symmetric(horizontal: hPad),
                  itemCount: _categories.length,
                  separatorBuilder: (_, __) => const SizedBox(width: 8),
                  itemBuilder: (context, i) => _CategoryChip(
                    label: _categories[i],
                    selected: _categories[i] == _category,
                    onTap: () => _selectCategory(_categories[i]),
                  ),
                ),
              ),
            ),
            if (_loading && feed == null)
              const SliverFillRemaining(
                hasScrollBody: false,
                child: MeiloXLoading(label: '正在为你推荐…'),
              )
            else if (feed == null)
              SliverFillRemaining(
                hasScrollBody: false,
                child: MeiloXEmpty(
                  icon: Icons.cloud_off_rounded,
                  title: '推荐加载失败',
                  desc: _error,
                  action: AppButton(
                    label: '重试',
                    icon: Icons.refresh_rounded,
                    onTap: _load,
                  ),
                ),
              )
            else if (feed.isEmpty)
              const SliverFillRemaining(
                hasScrollBody: false,
                child: MeiloXEmpty(
                  icon: Icons.explore_outlined,
                  title: '这个分类暂时没有内容',
                  desc: '换一个风格看看吧',
                ),
              )
            else ...[
              ..._buildFeed(feed, wide: wide, cols: cols, itemW: itemW),
              SliverToBoxAdapter(
                child: SizedBox(height: MeiloX.bottomInset(context)),
              ),
            ],
          ],
        ),
      ),
    );
  }

  List<Widget> _buildFeed(
    DiscoverFeed feed, {
    required bool wide,
    required int cols,
    required double itemW,
  }) {
    final slivers = <Widget>[];
    final isAll = _category == '全部';
    final playlists = feed.playlists;
    if (playlists.isNotEmpty) {
      slivers.add(
        SliverToBoxAdapter(
          child: RecommendSectionTitle(
            title: isAll ? '为你推荐' : '$_category · 热门歌单',
            subtitle: isAll ? '根据你的口味精选' : '「$_category」风格下最受欢迎的歌单',
          ),
        ),
      );
      final showHero = !wide && playlists.length >= 3;
      if (showHero) {
        slivers.add(
          SliverToBoxAdapter(
            child: Padding(
              padding: const EdgeInsets.fromLTRB(16, 0, 16, 14),
              child: _DiscoverHeroCard(
                playlist: playlists.first,
                onTap: () => _openPlaylist(playlists.first),
              ),
            ),
          ),
        );
      }
      final rest = showHero ? playlists.sublist(1) : playlists;
      if (rest.isNotEmpty) {
        slivers.add(
          SliverPadding(
            padding: const EdgeInsets.symmetric(horizontal: 16),
            sliver: SliverGrid(
              gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                crossAxisCount: cols,
                crossAxisSpacing: 12,
                mainAxisSpacing: 16,
                mainAxisExtent: itemW + 62,
              ),
              delegate: SliverChildBuilderDelegate(
                (context, i) => _DiscoverPlaylistCard(
                  playlist: rest[i],
                  onTap: () => _openPlaylist(rest[i]),
                ),
                childCount: rest.length,
              ),
            ),
          ),
        );
      }
    }
    if (!isAll) return slivers;

    if (feed.songs.isNotEmpty) {
      slivers.add(
        const SliverToBoxAdapter(child: RecommendSectionTitle(title: '新歌速递')),
      );
      slivers.add(
        SliverToBoxAdapter(
          child: SizedBox(
            height: 190,
            child: ListView.separated(
              scrollDirection: Axis.horizontal,
              physics: const BouncingScrollPhysics(),
              padding: const EdgeInsets.symmetric(horizontal: 16),
              itemCount: feed.songs.length,
              separatorBuilder: (_, __) => const SizedBox(width: 12),
              itemBuilder: (context, i) => RecommendSongCard(
                song: feed.songs[i],
                onTap: () => _playSong(feed.songs, i),
              ),
            ),
          ),
        ),
      );
    }
    if (feed.albums.isNotEmpty) {
      slivers.add(
        const SliverToBoxAdapter(child: RecommendSectionTitle(title: '新碟上架')),
      );
      slivers.add(
        SliverToBoxAdapter(
          child: SizedBox(
            height: 198,
            child: ListView.separated(
              scrollDirection: Axis.horizontal,
              physics: const BouncingScrollPhysics(),
              padding: const EdgeInsets.symmetric(horizontal: 16),
              itemCount: feed.albums.length,
              separatorBuilder: (_, __) => const SizedBox(width: 12),
              itemBuilder: (context, i) => RecommendAlbumCard(
                album: feed.albums[i],
                onTap: () => _openAlbum(feed.albums[i]),
              ),
            ),
          ),
        ),
      );
    }
    if (feed.artists.isNotEmpty) {
      slivers.add(
        const SliverToBoxAdapter(child: RecommendSectionTitle(title: '热门歌手')),
      );
      slivers.add(
        SliverToBoxAdapter(
          child: SizedBox(
            height: 108,
            child: ListView.separated(
              scrollDirection: Axis.horizontal,
              physics: const BouncingScrollPhysics(),
              padding: const EdgeInsets.symmetric(horizontal: 16),
              itemCount: feed.artists.length,
              separatorBuilder: (_, __) => const SizedBox(width: 8),
              itemBuilder: (context, i) => RecommendArtistCircle(
                artist: feed.artists[i],
                onTap: () => _openArtist(feed.artists[i]),
              ),
            ),
          ),
        ),
      );
    }
    if (feed.programs.isNotEmpty) {
      slivers.add(
        const SliverToBoxAdapter(
          child: RecommendSectionTitle(title: '推荐播客', subtitle: '换个方式听点有意思的'),
        ),
      );
      slivers.add(
        SliverToBoxAdapter(
          child: SizedBox(
            height: 218,
            child: ListView.separated(
              scrollDirection: Axis.horizontal,
              physics: const BouncingScrollPhysics(),
              padding: const EdgeInsets.symmetric(horizontal: 16),
              itemCount: feed.programs.length,
              separatorBuilder: (_, __) => const SizedBox(width: 12),
              itemBuilder: (context, i) => RecommendProgramCard(
                program: feed.programs[i],
                onTap: () => _playSong([feed.programs[i].song], 0),
              ),
            ),
          ),
        ),
      );
    }
    if (feed.charts.isNotEmpty) {
      final charts = feed.charts.take(4).toList();
      slivers.add(
        SliverToBoxAdapter(
          child: RecommendSectionTitle(
            title: '排行榜',
            subtitle: '看看大家最近都在听什么',
            onMore: _showAllCharts,
          ),
        ),
      );
      slivers.add(
        SliverPadding(
          padding: const EdgeInsets.symmetric(horizontal: 16),
          sliver: SliverGrid(
            gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
              crossAxisCount: cols,
              crossAxisSpacing: 12,
              mainAxisSpacing: 16,
              mainAxisExtent: itemW + 62,
            ),
            delegate: SliverChildBuilderDelegate(
              (context, i) => _DiscoverPlaylistCard(
                playlist: charts[i],
                showSubtitle: true,
                onTap: () => _openPlaylist(charts[i]),
              ),
              childCount: charts.length,
            ),
          ),
        ),
      );
    }
    return slivers;
  }
}

/// 顶部风格分类胶囊（选中为强调色实心，未选中为浅灰底）。
class _CategoryChip extends StatelessWidget {
  const _CategoryChip({
    required this.label,
    required this.selected,
    required this.onTap,
  });

  final String label;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    watchAppTheme(context);
    return Center(
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: onTap,
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 180),
          curve: Curves.easeOut,
          padding: const EdgeInsets.symmetric(horizontal: 15, vertical: 7),
          decoration: BoxDecoration(
            color: selected ? mAccent : mFill,
            borderRadius: BorderRadius.circular(50),
          ),
          child: Text(
            label,
            style: TextStyle(
              fontSize: 14,
              fontWeight: selected ? FontWeight.w600 : FontWeight.w500,
              color: selected ? Colors.white : mText,
              height: 1.2,
            ),
          ),
        ),
      ),
    );
  }
}

/// 发现页精选大卡（仿 MeiloX SourceDiscoverCard featured）：1.12 比例封面、
/// 底部黑色渐变、左上音符、底部标题 / 播放量。
class _DiscoverHeroCard extends StatelessWidget {
  const _DiscoverHeroCard({required this.playlist, required this.onTap});

  final Playlist playlist;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    watchAppTheme(context);
    final caption = playlist.tags.isNotEmpty
        ? playlist.tags.first
        : (playlist.creatorName.isNotEmpty ? playlist.creatorName : '编辑精选');
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: onTap,
      child: AspectRatio(
        aspectRatio: 1.12,
        child: ClipRRect(
          borderRadius: BorderRadius.circular(22),
          child: Stack(
            fit: StackFit.expand,
            children: [
              NetImage(
                url: playlist.cover,
                requestSize: 800,
                placeholderIconSize: 0,
              ),
              const DecoratedBox(
                decoration: BoxDecoration(
                  gradient: LinearGradient(
                    begin: Alignment.topCenter,
                    end: Alignment.bottomCenter,
                    colors: [
                      Color(0x00000000),
                      Color(0x00000000),
                      Color(0xB8000000),
                    ],
                    stops: [0.0, 0.5, 1.0],
                  ),
                ),
              ),
              const Positioned(
                left: 18,
                top: 18,
                child: Icon(
                  Icons.music_note_rounded,
                  size: 36,
                  color: Colors.white,
                ),
              ),
              Positioned(
                left: 18,
                right: 18,
                bottom: 18,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      caption,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        fontSize: 12.5,
                        color: Color(0xD1FFFFFF),
                        height: 1.2,
                      ),
                    ),
                    const SizedBox(height: 4),
                    Text(
                      playlist.name,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        fontSize: 22,
                        fontWeight: FontWeight.w700,
                        letterSpacing: -0.3,
                        color: Colors.white,
                        height: 1.22,
                      ),
                    ),
                    if (playlist.playCount > 0) ...[
                      const SizedBox(height: 6),
                      Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          const Icon(
                            Icons.play_arrow_rounded,
                            size: 16,
                            color: Color(0xD1FFFFFF),
                          ),
                          const SizedBox(width: 2),
                          Text(
                            fmtCount(playlist.playCount),
                            style: const TextStyle(
                              fontSize: 13,
                              color: Color(0xD1FFFFFF),
                              fontWeight: FontWeight.w500,
                            ),
                          ),
                        ],
                      ),
                    ],
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// 发现页歌单 / 榜单网格卡片（仿 MeiloX SourceDiscoverCard）：方形封面 +
/// 右上角播放量角标 + 下方标题（可带副标题）。
class _DiscoverPlaylistCard extends StatelessWidget {
  const _DiscoverPlaylistCard({
    required this.playlist,
    required this.onTap,
    this.showSubtitle = false,
  });

  final Playlist playlist;
  final VoidCallback onTap;
  final bool showSubtitle;

  @override
  Widget build(BuildContext context) {
    watchAppTheme(context);
    final subtitle = showSubtitle
        ? (playlist.isChart && playlist.updateFrequency.isNotEmpty
              ? playlist.updateFrequency
              : (playlist.trackCount > 0
                    ? '${playlist.trackCount} 首歌曲'
                    : playlist.description))
        : '';
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: onTap,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          AspectRatio(
            aspectRatio: 1,
            child: Stack(
              fit: StackFit.expand,
              children: [
                NetImage(url: playlist.cover, radius: 16, requestSize: 400),
                DecoratedBox(
                  decoration: BoxDecoration(
                    borderRadius: const BorderRadius.all(Radius.circular(16)),
                    border: Border.fromBorderSide(
                      BorderSide(color: mHairline, width: 0.5),
                    ),
                  ),
                ),
                if (playlist.playCount > 0)
                  Positioned(
                    right: 6,
                    top: 6,
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 7,
                        vertical: 3,
                      ),
                      decoration: BoxDecoration(
                        color: const Color(0x6B000000),
                        borderRadius: BorderRadius.circular(50),
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          const Icon(
                            Icons.play_arrow_rounded,
                            size: 12,
                            color: Colors.white,
                          ),
                          const SizedBox(width: 2),
                          Text(
                            fmtCount(playlist.playCount),
                            style: const TextStyle(
                              fontSize: 11,
                              fontWeight: FontWeight.w600,
                              color: Colors.white,
                              height: 1.1,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
              ],
            ),
          ),
          const SizedBox(height: 7),
          Text(
            playlist.name,
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              fontSize: 13.8,
              fontWeight: FontWeight.w500,
              height: 1.3,
              color: mText,
            ),
          ),
          if (showSubtitle && subtitle.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(top: 2),
              child: Text(
                subtitle,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: 11.8,
                  height: 1.2,
                  color: mText2,
                ),
              ),
            ),
        ],
      ),
    );
  }
}

/// 全部排行榜底部弹层（网格展示所有榜单）。
class _AllChartsSheet extends StatefulWidget {
  const _AllChartsSheet({required this.api, required this.onOpen});

  final NetEaseClient api;
  final ValueChanged<Playlist> onOpen;

  @override
  State<_AllChartsSheet> createState() => _AllChartsSheetState();
}

class _AllChartsSheetState extends State<_AllChartsSheet> {
  List<Playlist>? _list;
  String? _error;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    if (!mounted) return;
    setState(() => _error = null);
    try {
      final l = await widget.api.toplist();
      if (!mounted) return;
      setState(() => _list = l);
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _error = e is ApiException ? e.message : '加载失败，请稍后重试';
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    watchAppTheme(context);
    final maxH = MediaQuery.sizeOf(context).height * 0.86;
    return Container(
      height: maxH,
      decoration: BoxDecoration(
        color: mBg,
        borderRadius: BorderRadius.vertical(top: Radius.circular(26)),
      ),
      child: Column(
        children: [
          const SizedBox(height: 10),
          Container(
            width: 38,
            height: 4.5,
            decoration: BoxDecoration(
              color: mText3,
              borderRadius: BorderRadius.circular(3),
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 14, 8, 8),
            child: Row(
              children: [
                Expanded(
                  child: Text(
                    '全部排行榜',
                    style: TextStyle(
                      fontSize: 20,
                      fontWeight: FontWeight.w700,
                      letterSpacing: -0.3,
                      color: mText,
                    ),
                  ),
                ),
                IconButton(
                  onPressed: () => Navigator.of(context).pop(),
                  icon: Icon(Icons.close_rounded, color: mText2),
                ),
              ],
            ),
          ),
          Expanded(child: _body()),
        ],
      ),
    );
  }

  Widget _body() {
    final list = _list;
    if (list == null) {
      if (_error != null) {
        return MeiloXEmpty(
          icon: Icons.cloud_off_rounded,
          title: '榜单加载失败',
          desc: _error,
          action: AppButton(
            label: '重试',
            icon: Icons.refresh_rounded,
            onTap: _load,
          ),
        );
      }
      return const MeiloXLoading(label: '正在获取榜单…');
    }
    return LayoutBuilder(
      builder: (context, cons) {
        final w = cons.maxWidth;
        final cols = w >= 960 ? 4 : (w >= 640 ? 3 : 2);
        return GridView.builder(
          physics: const BouncingScrollPhysics(),
          padding: EdgeInsets.fromLTRB(
            16,
            4,
            16,
            20 + MediaQuery.paddingOf(context).bottom,
          ),
          gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
            crossAxisCount: cols,
            crossAxisSpacing: 14,
            mainAxisSpacing: 20,
            childAspectRatio: 0.74,
          ),
          itemCount: list.length,
          itemBuilder: (context, i) => PlaylistCard(
            playlist: list[i],
            onTap: () => widget.onOpen(list[i]),
          ),
        );
      },
    );
  }
}
