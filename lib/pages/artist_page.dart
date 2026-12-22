import 'dart:math';

import 'package:flutter/material.dart';

import '../app_scope.dart';
import '../models.dart';
import '../player/player_controller.dart';
import '../theme.dart';
import '../widgets/adaptive.dart';
import '../widgets/common.dart';
import '../widgets/meilox_ui.dart';
import '../widgets/mini_player.dart';
import '../widgets/recommend_cards.dart';
import 'album_page.dart';

/// 歌手页：头像 + 简介 + 热门歌曲 + 专辑横滑。
class ArtistPage extends StatefulWidget {
  const ArtistPage({
    super.key,
    required this.id,
    this.initialName,
    this.initialAvatar,
  });

  final int id;
  final String? initialName;
  final String? initialAvatar;

  @override
  State<ArtistPage> createState() => _ArtistPageState();
}

class _ArtistPageState extends State<ArtistPage> {
  ArtistDetail? _detail;
  List<Album> _albums = const [];
  bool _loading = true;
  String? _error;
  bool _expandedDesc = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => _load());
  }

  Future<void> _load() async {
    if (!mounted) return;
    final api = AppScope.of(context).api;
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final detailF = api.artistDetail(widget.id);
      final albumsF = api
          .artistAlbums(widget.id, limit: 12)
          .catchError((_) => const <Album>[]);
      final detail = await detailF;
      final albums = await albumsF;
      if (!mounted) return;
      setState(() {
        _detail = detail;
        _albums = albums;
        _loading = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _error = e is ApiException ? e.message : '加载失败，请检查网络后重试';
      });
    }
  }

  void _openAlbum(Album a) {
    Navigator.of(context).push(
      MaterialPageRoute(
        builder: (_) =>
            AlbumPage(id: a.id, initialName: a.name, initialCover: a.cover),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final d = _detail;
    if (d == null) {
      return Scaffold(
        backgroundColor: mBg,
        appBar: AppBar(
          backgroundColor: mBg,
          surfaceTintColor: Colors.transparent,
          elevation: 0,
          leading: Center(
            child: IconButton(
              onPressed: () => Navigator.of(context).maybePop(),
              icon: const Icon(
                Icons.arrow_back_ios_new_rounded,
                size: 20,
                color: mText,
              ),
              padding: EdgeInsets.zero,
            ),
          ),
          title: Text(
            widget.initialName ?? '歌手',
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: const TextStyle(
              fontSize: 17,
              fontWeight: FontWeight.w600,
              color: mText,
            ),
          ),
        ),
        bottomNavigationBar: const MiniPlayer(safeBottom: true),
        body: _loading
            ? const MeiloXLoading(label: '正在加载歌手…')
            : MeiloXEmpty(
                icon: Icons.cloud_off_rounded,
                title: '歌手信息加载失败',
                desc: _error,
                action: AppButton(
                  label: '重试',
                  icon: Icons.refresh_rounded,
                  onTap: _load,
                ),
              ),
      );
    }
    final player = AppScope.of(context).player;
    final artist = d.artist;
    final songs = d.hotSongs;
    return Scaffold(
      backgroundColor: mBg,
      extendBody: true,
      bottomNavigationBar: const MiniPlayer(safeBottom: true),
      body: ValueListenableBuilder<Song?>(
        valueListenable: player.currentListenable,
        builder: (context, song, _) {
          final curId = song?.id;
          return Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 980),
              child: CustomScrollView(
                physics: const BouncingScrollPhysics(
                  parent: AlwaysScrollableScrollPhysics(),
                ),
                slivers: [
                  SliverAppBar(
                    pinned: true,
                    backgroundColor: Colors.transparent,
                    surfaceTintColor: Colors.transparent,
                    elevation: 0,
                    scrolledUnderElevation: 0,
                    flexibleSpace: const GlassBarBackground(opacity: 0.28),
                    leading: Center(
                      child: IconButton(
                        onPressed: () => Navigator.of(context).maybePop(),
                        icon: const Icon(
                          Icons.arrow_back_ios_new_rounded,
                          size: 20,
                          color: mText,
                        ),
                        padding: EdgeInsets.zero,
                      ),
                    ),
                    title: Text(
                      artist.name,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        fontSize: 16.5,
                        fontWeight: FontWeight.w600,
                        color: mText,
                      ),
                    ),
                  ),
                  SliverToBoxAdapter(
                    child: _header(context, artist, songs, player),
                  ),
                  if (_albums.isNotEmpty) ...[
                    const SliverToBoxAdapter(
                      child: RecommendSectionTitle(title: '专辑'),
                    ),
                    SliverToBoxAdapter(
                      child: SizedBox(
                        height: 204,
                        child: ListView.separated(
                          scrollDirection: Axis.horizontal,
                          physics: const BouncingScrollPhysics(),
                          padding: const EdgeInsets.symmetric(horizontal: 16),
                          itemCount: _albums.length,
                          separatorBuilder: (_, __) =>
                              const SizedBox(width: 12),
                          itemBuilder: (context, i) => RecommendAlbumCard(
                            album: _albums[i],
                            onTap: () => _openAlbum(_albums[i]),
                          ),
                        ),
                      ),
                    ),
                  ],
                  if (songs.isNotEmpty) ...[
                    SliverToBoxAdapter(
                      child: RecommendSectionTitle(
                        title: '热门歌曲',
                        subtitle: '共 ${songs.length} 首',
                      ),
                    ),
                    SliverList.builder(
                      itemCount: songs.length,
                      itemBuilder: (_, i) => Column(
                        children: [
                          SongTile(
                            song: songs[i],
                            number: i + 1,
                            showCover: false,
                            showAlbum: true,
                            isCurrent: songs[i].id == curId,
                            onTap: () => player.playQueue(songs, start: i),
                          ),
                          if (i < songs.length - 1)
                            Padding(
                              padding: const EdgeInsets.only(left: 46),
                              child: Container(height: 0.5, color: mSeparator),
                            ),
                        ],
                      ),
                    ),
                  ],
                  SliverToBoxAdapter(
                    child: SizedBox(
                      height: 94 + MediaQuery.paddingOf(context).bottom,
                    ),
                  ),
                ],
              ),
            ),
          );
        },
      ),
    );
  }

  Widget _header(
    BuildContext context,
    ArtistSummary artist,
    List<Song> songs,
    PlayerController player,
  ) {
    final avatar = artist.avatar.isNotEmpty
        ? artist.avatar
        : (widget.initialAvatar ?? '');
    final avatarSize = usesTabletWide(context) ? 132.0 : 118.0;
    final stats = <String>[
      if (artist.musicSize > 0) '单曲 ${artist.musicSize}',
      if (artist.albumSize > 0) '专辑 ${artist.albumSize}',
    ];
    final desc = artist.briefDesc.trim();
    return Padding(
      padding: const EdgeInsets.fromLTRB(24, 4, 24, 14),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              boxShadow: [
                BoxShadow(
                  color: Colors.black.withValues(alpha: 0.16),
                  blurRadius: 22,
                  offset: const Offset(0, 10),
                  spreadRadius: -8,
                ),
              ],
            ),
            child: ClipOval(
              child: NetImage(
                url: avatar,
                width: avatarSize,
                height: avatarSize,
                requestSize: 400,
                placeholderIconSize: 36,
              ),
            ),
          ),
          const SizedBox(height: 14),
          Text(
            artist.name,
            textAlign: TextAlign.center,
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            style: const TextStyle(
              fontSize: 24,
              fontWeight: FontWeight.w800,
              letterSpacing: -0.4,
              height: 1.2,
              color: mText,
            ),
          ),
          if (artist.aliasText.isNotEmpty) ...[
            const SizedBox(height: 4),
            Text(
              artist.aliasText,
              textAlign: TextAlign.center,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(fontSize: 13, color: mText2),
            ),
          ],
          if (stats.isNotEmpty) ...[
            const SizedBox(height: 4),
            Text(
              stats.join(' · '),
              style: const TextStyle(fontSize: 12.2, color: mText2),
            ),
          ],
          if (desc.isNotEmpty) ...[
            const SizedBox(height: 10),
            GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTap: () => setState(() => _expandedDesc = !_expandedDesc),
              child: Text(
                desc,
                textAlign: TextAlign.center,
                maxLines: _expandedDesc ? null : 4,
                overflow: _expandedDesc ? null : TextOverflow.ellipsis,
                style: const TextStyle(
                  fontSize: 12.5,
                  color: mText2,
                  height: 1.45,
                ),
              ),
            ),
          ],
          const SizedBox(height: 14),
          Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              AppButton(
                label: '播放热门',
                icon: Icons.play_arrow_rounded,
                onTap: songs.isEmpty ? null : () => player.playQueue(songs),
              ),
              const SizedBox(width: 10),
              AppButton(
                label: '随机播放',
                icon: Icons.shuffle_rounded,
                primary: false,
                onTap: songs.isEmpty
                    ? null
                    : () {
                        if (!player.shuffle) player.toggleShuffle();
                        player.playQueue(
                          songs,
                          start: Random().nextInt(songs.length),
                        );
                      },
              ),
            ],
          ),
        ],
      ),
    );
  }
}
