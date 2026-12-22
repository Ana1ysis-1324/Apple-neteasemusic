import 'dart:math';

import 'package:flutter/material.dart';

import '../app_scope.dart';
import '../models.dart';
import '../theme.dart';
import '../widgets/common.dart';
import '../widgets/meilox_ui.dart';
import '../widgets/mini_player.dart';

/// 通用歌曲列表页：每日推荐 / 心动模式 / 新歌速递等（MeiloX 浅色风格）。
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
    watchAppTheme(context);
    final player = AppScope.of(context).player;
    return Scaffold(
      backgroundColor: mBg,
      extendBody: true,
      extendBodyBehindAppBar: true,
      appBar: AppBar(
        backgroundColor: Colors.transparent,
        surfaceTintColor: Colors.transparent,
        elevation: 0,
        scrolledUnderElevation: 0,
        flexibleSpace: const GlassBarBackground(opacity: 0.30),
        leading: Center(
          child: IconButton(
            onPressed: () => Navigator.of(context).maybePop(),
            icon: Icon(
              Icons.arrow_back_ios_new_rounded,
              size: 20,
              color: mText,
            ),
            padding: EdgeInsets.zero,
          ),
        ),
        title: Text(
          title,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: TextStyle(
            fontSize: 17,
            fontWeight: FontWeight.w600,
            color: mText,
          ),
        ),
      ),
      bottomNavigationBar: const MiniPlayer(safeBottom: true),
      // 只监听「当前歌曲」变化：播放/暂停、进度、歌词切换等通知不再让整页重建。
      body: ValueListenableBuilder<Song?>(
        valueListenable: player.currentListenable,
        builder: (context, song, _) {
          final curId = song?.id;
          final topInset = MediaQuery.paddingOf(context).top + kToolbarHeight;
          return Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 980),
              child: CustomScrollView(
                physics: const BouncingScrollPhysics(
                  parent: AlwaysScrollableScrollPhysics(),
                ),
                slivers: [
                  SliverToBoxAdapter(
                    child: Padding(
                      padding: EdgeInsets.fromLTRB(16, 6 + topInset, 16, 14),
                      child: Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          if (cover != null && cover!.isNotEmpty)
                            Padding(
                              padding: const EdgeInsets.only(right: 14),
                              child: Container(
                                decoration: BoxDecoration(
                                  borderRadius: BorderRadius.circular(12),
                                  boxShadow: [
                                    BoxShadow(
                                      color: Colors.black.withValues(
                                        alpha: 0.14,
                                      ),
                                      blurRadius: 18,
                                      offset: const Offset(0, 8),
                                      spreadRadius: -6,
                                    ),
                                  ],
                                ),
                                child: NetImage(
                                  url: cover!,
                                  width: 118,
                                  height: 118,
                                  radius: 12,
                                  requestSize: 360,
                                  placeholderIconSize: 34,
                                ),
                              ),
                            ),
                          Expanded(
                            child: Padding(
                              padding: const EdgeInsets.only(top: 2),
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text(
                                    title,
                                    maxLines: 2,
                                    overflow: TextOverflow.ellipsis,
                                    style: TextStyle(
                                      fontSize: 23,
                                      fontWeight: FontWeight.w800,
                                      letterSpacing: -0.4,
                                      height: 1.2,
                                      color: mText,
                                    ),
                                  ),
                                  const SizedBox(height: 6),
                                  Text(
                                    subtitle ?? '${songs.length} 首歌曲',
                                    maxLines: 2,
                                    overflow: TextOverflow.ellipsis,
                                    style: TextStyle(
                                      fontSize: 13,
                                      color: mText2,
                                      height: 1.35,
                                    ),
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
                                            : () => _playAll(
                                                context,
                                                shuffle: true,
                                              ),
                                      ),
                                    ],
                                  ),
                                ],
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                  if (songs.isEmpty)
                    const SliverFillRemaining(
                      hasScrollBody: false,
                      child: MeiloXEmpty(
                        icon: Icons.music_off_rounded,
                        title: '暂无歌曲',
                      ),
                    )
                  else
                    SliverList.builder(
                      itemCount: songs.length,
                      itemBuilder: (_, i) => SongTile(
                        song: songs[i],
                        isCurrent: songs[i].id == curId,
                        onTap: () => player.playQueue(songs, start: i),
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
}
