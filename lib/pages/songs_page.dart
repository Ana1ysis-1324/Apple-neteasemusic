import 'dart:math';

import 'package:flutter/material.dart';

import '../app_scope.dart';
import '../models.dart';
import '../theme.dart';
import '../widgets/common.dart';
import '../widgets/mini_player.dart';

/// 通用歌曲列表页：每日推荐 / 新歌速递等
class SongsPage extends StatelessWidget {
  const SongsPage({
    super.key,
    required this.title,
    required this.songs,
    this.subtitle,
    this.cover,
  });

  final String title;
  final List<Song> songs;
  final String? subtitle;
  final String? cover;

  void _playAll(BuildContext context, {bool shuffle = false}) {
    if (songs.isEmpty) return;
    final player = AppScope.of(context).player;
    if (shuffle) {
      if (!player.shuffle) player.toggleShuffle();
      player.playQueue(songs, start: Random().nextInt(songs.length));
      showToast(context, '随机播放《$title》');
    } else {
      player.playQueue(songs);
      showToast(context, '开始播放《$title》');
    }
  }

  @override
  Widget build(BuildContext context) {
    final player = AppScope.of(context).player;
    return Scaffold(
      backgroundColor: kBg,
      appBar: AppBar(
        title: Text(
          title,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: const TextStyle(fontSize: 17, fontWeight: FontWeight.w600),
        ),
      ),
      bottomNavigationBar: const MiniPlayer(safeBottom: true),
      body: ListenableBuilder(
        listenable: player,
        builder: (context, _) {
          final curId = player.current?.id;
          return CustomScrollView(
            slivers: [
              SliverToBoxAdapter(
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(16, 6, 16, 14),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      if (cover != null && cover!.isNotEmpty)
                        Padding(
                          padding: const EdgeInsets.only(right: 14),
                          child: NetImage(
                            url: cover!,
                            width: 112,
                            height: 112,
                            radius: 10,
                            requestSize: 300,
                            placeholderIconSize: 34,
                          ),
                        ),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              title,
                              style: const TextStyle(
                                fontSize: 24,
                                fontWeight: FontWeight.w800,
                                letterSpacing: -0.4,
                                height: 1.2,
                              ),
                            ),
                            const SizedBox(height: 5),
                            Text(
                              subtitle ?? '${songs.length} 首歌曲',
                              style: const TextStyle(fontSize: 13, color: kSub),
                            ),
                            const SizedBox(height: 12),
                            Row(
                              children: [
                                AppButton(
                                  label: '播放',
                                  icon: Icons.play_arrow_rounded,
                                  small: true,
                                  onTap: songs.isEmpty
                                      ? null
                                      : () => _playAll(context),
                                ),
                                const SizedBox(width: 8),
                                AppButton(
                                  label: '随机',
                                  icon: Icons.shuffle_rounded,
                                  primary: false,
                                  small: true,
                                  onTap: songs.isEmpty
                                      ? null
                                      : () => _playAll(context, shuffle: true),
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
              if (songs.isEmpty)
                const SliverFillRemaining(
                  hasScrollBody: false,
                  child: EmptyView(
                    icon: Icons.music_off_rounded,
                    title: '暂无歌曲',
                  ),
                )
              else
                SliverList.builder(
                  itemCount: songs.length,
                  itemBuilder: (_, i) => SongTile(
                    song: songs[i],
                    number: i + 1,
                    isCurrent: songs[i].id == curId,
                    onTap: () => player.playQueue(songs, start: i),
                  ),
                ),
              const SliverToBoxAdapter(child: SizedBox(height: 28)),
            ],
          );
        },
      ),
    );
  }
}
