import 'dart:math';

import 'package:flutter/material.dart';

import '../app_scope.dart';
import '../models.dart';
import '../player/player_controller.dart';
import '../theme.dart';
import '../widgets/common.dart';
import '../widgets/meilox_ui.dart';
import '../widgets/mini_player.dart';
import 'artist_page.dart';

/// 专辑页：封面 + 专辑信息 + 简介 + 歌曲列表。
class AlbumPage extends StatefulWidget {
  const AlbumPage({
    super.key,
    required this.id,
    this.initialName,
    this.initialCover,
  });

  final int id;
  final String? initialName;
  final String? initialCover;

  @override
  State<AlbumPage> createState() => _AlbumPageState();
}

class _AlbumPageState extends State<AlbumPage> {
  AlbumDetail? _detail;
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
      final d = await api.albumDetail(widget.id);
      if (!mounted) return;
      setState(() {
        _detail = d;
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

  String _dateText(int ms) {
    if (ms <= 0) return '';
    final d = DateTime.fromMillisecondsSinceEpoch(ms);
    return '${d.year}年${d.month}月${d.day}日';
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
            widget.initialName ?? '专辑',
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
            ? const MeiloXLoading(label: '正在加载专辑…')
            : MeiloXEmpty(
                icon: Icons.cloud_off_rounded,
                title: '专辑加载失败',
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
    final songs = d.songs;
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
                      d.name,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        fontSize: 16.5,
                        fontWeight: FontWeight.w600,
                        color: mText,
                      ),
                    ),
                  ),
                  SliverToBoxAdapter(child: _header(context, d, songs, player)),
                  if (songs.isEmpty)
                    const SliverFillRemaining(
                      hasScrollBody: false,
                      child: MeiloXEmpty(
                        icon: Icons.music_off_rounded,
                        title: '专辑里还没有歌曲',
                      ),
                    )
                  else
                    SliverList.builder(
                      itemCount: songs.length,
                      itemBuilder: (_, i) => Column(
                        children: [
                          SongTile(
                            song: songs[i],
                            number: i + 1,
                            showCover: false,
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
    AlbumDetail d,
    List<Song> songs,
    PlayerController player,
  ) {
    final meta = <String>[
      '专辑',
      if (d.publishTime > 0) _dateText(d.publishTime),
      if (songs.isNotEmpty) '${songs.length} 首歌曲',
    ];
    final desc = d.description.trim();
    return Padding(
      padding: const EdgeInsets.fromLTRB(24, 4, 24, 14),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(16),
              boxShadow: [
                BoxShadow(
                  color: Colors.black.withValues(alpha: 0.20),
                  blurRadius: 26,
                  offset: const Offset(0, 12),
                  spreadRadius: -8,
                ),
              ],
            ),
            child: NetImage(
              url: d.cover.isNotEmpty ? d.cover : (widget.initialCover ?? ''),
              width: 172,
              height: 172,
              radius: 16,
              requestSize: 500,
              placeholderIconSize: 40,
            ),
          ),
          const SizedBox(height: 14),
          Text(
            d.name,
            textAlign: TextAlign.center,
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            style: const TextStyle(
              fontSize: 22,
              fontWeight: FontWeight.w800,
              letterSpacing: -0.3,
              height: 1.25,
              color: mText,
            ),
          ),
          const SizedBox(height: 8),
          GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: d.artistId > 0
                ? () => Navigator.of(context).push(
                    MaterialPageRoute(
                      builder: (_) =>
                          ArtistPage(id: d.artistId, initialName: d.artistName),
                    ),
                  )
                : null,
            child: Text(
              d.artistName.isEmpty ? '未知歌手' : d.artistName,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: 15,
                fontWeight: FontWeight.w600,
                color: d.artistId > 0 ? mAccent : mText,
              ),
            ),
          ),
          const SizedBox(height: 4),
          Text(
            meta.join(' · '),
            style: const TextStyle(fontSize: 12.2, color: mText2),
          ),
          if (desc.isNotEmpty) ...[
            const SizedBox(height: 8),
            GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTap: () => setState(() => _expandedDesc = !_expandedDesc),
              child: Text(
                desc,
                textAlign: TextAlign.center,
                maxLines: _expandedDesc ? null : 3,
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
                label: '播放',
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
