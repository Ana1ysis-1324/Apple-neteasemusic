import 'dart:math';
import 'dart:ui' show ImageFilter;

import 'package:flutter/material.dart' hide RepeatMode;

import '../app_scope.dart';
import '../models.dart';
import '../player/player_controller.dart';
import '../theme.dart';
import '../widgets/common.dart';
import '../widgets/lyrics_view.dart';

void openNowPlaying(BuildContext context) {
  Navigator.of(context).push(
    PageRouteBuilder(
      opaque: true,
      transitionDuration: const Duration(milliseconds: 340),
      reverseTransitionDuration: const Duration(milliseconds: 280),
      pageBuilder: (_, __, ___) => const NowPlayingPage(),
      transitionsBuilder: (_, anim, __, child) => SlideTransition(
        position: Tween<Offset>(begin: const Offset(0, 1), end: Offset.zero)
            .animate(
              CurvedAnimation(
                parent: anim,
                curve: Curves.easeOutCubic,
                reverseCurve: Curves.easeInCubic,
              ),
            ),
        child: child,
      ),
    ),
  );
}

class NowPlayingPage extends StatefulWidget {
  const NowPlayingPage({super.key});

  @override
  State<NowPlayingPage> createState() => _NowPlayingPageState();
}

class _NowPlayingPageState extends State<NowPlayingPage> {
  bool _showLyrics = false;
  double? _dragMs;

  void _toggleLyrics() => setState(() => _showLyrics = !_showLyrics);

  void _openQueue() {
    final player = AppScope.of(context).player;
    showModalBottomSheet<void>(
      context: context,
      backgroundColor: kCard,
      isScrollControlled: true,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(18)),
      ),
      builder: (ctx) {
        return SizedBox(
          height: MediaQuery.sizeOf(ctx).height * 0.62,
          child: Column(
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(18, 16, 18, 12),
                child: ListenableBuilder(
                  listenable: player,
                  builder: (c, _) => Row(
                    children: [
                      const Text(
                        '播放队列',
                        style: TextStyle(
                          fontSize: 17,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                      const Spacer(),
                      Text(
                        '${player.queue.length} 首',
                        style: const TextStyle(fontSize: 13, color: kSub),
                      ),
                    ],
                  ),
                ),
              ),
              const Divider(height: 1, color: kCard2),
              Expanded(
                child: ListenableBuilder(
                  listenable: player,
                  builder: (c, _) {
                    return ListView.builder(
                      padding: const EdgeInsets.symmetric(vertical: 6),
                      itemCount: player.queue.length,
                      itemBuilder: (_, i) {
                        final s = player.queue[i];
                        return SongTile(
                          song: s,
                          isCurrent: i == player.index,
                          isPlaying: i == player.index && player.playing,
                          onTap: () {
                            Navigator.of(ctx).pop();
                            player.playQueue(player.queue, start: i);
                          },
                        );
                      },
                    );
                  },
                ),
              ),
              SizedBox(height: MediaQuery.paddingOf(ctx).bottom),
            ],
          ),
        );
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    final player = AppScope.of(context).player;
    return ListenableBuilder(
      listenable: player,
      builder: (context, _) {
        final song = player.current;
        if (song == null) {
          return Scaffold(
            backgroundColor: kBg,
            body: Center(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  const Icon(Icons.music_note_rounded, size: 54, color: kSub2),
                  const SizedBox(height: 14),
                  const Text(
                    '还没有播放中的歌曲',
                    style: TextStyle(fontSize: 17, fontWeight: FontWeight.w600),
                  ),
                  const SizedBox(height: 18),
                  AppButton(
                    label: '返回',
                    onTap: () => Navigator.of(context).maybePop(),
                  ),
                ],
              ),
            ),
          );
        }
        final durMs = player.duration.inMilliseconds;
        final progress = durMs > 0
            ? (player.position.inMilliseconds / durMs).clamp(0.0, 1.0)
            : 0.0;
        return Scaffold(
          backgroundColor: kBg,
          body: Stack(
            children: [
              Positioned.fill(child: _Background(cover: song.cover)),
              SafeArea(
                child: Column(
                  children: [
                    _topBar(context, player, song),
                    Expanded(
                      child: AnimatedSwitcher(
                        duration: const Duration(milliseconds: 300),
                        switchInCurve: Curves.easeOut,
                        switchOutCurve: Curves.easeIn,
                        child: _showLyrics
                            ? KeyedSubtree(
                                key: const ValueKey('lyrics'),
                                child: _lyricsPanel(player),
                              )
                            : KeyedSubtree(
                                key: const ValueKey('cover'),
                                child: _coverPanel(player, song),
                              ),
                      ),
                    ),
                    _progressBar(context, player, progress, durMs),
                    _controls(player),
                    _bottomBar(player, song),
                  ],
                ),
              ),
            ],
          ),
        );
      },
    );
  }

  Widget _topBar(BuildContext context, PlayerController player, Song song) {
    if (_showLyrics) return _lyricsTopBar(context, player, song);
    return SizedBox(
      height: 50,
      child: Row(
        children: [
          IconButton(
            icon: const Icon(
              Icons.keyboard_arrow_down_rounded,
              size: 32,
              color: Colors.white,
            ),
            onPressed: () => Navigator.of(context).maybePop(),
            tooltip: '收起',
          ),
          Expanded(
            child: Center(
              child: Text(
                '正在播放',
                style: TextStyle(
                  fontSize: 10.5,
                  fontWeight: FontWeight.w700,
                  letterSpacing: 1.8,
                  color: Colors.white.withValues(alpha: 0.56),
                ),
              ),
            ),
          ),
          _roundBtn(
            icon: Icons.more_horiz_rounded,
            color: Colors.white,
            onTap: _openQueue,
            tooltip: '播放队列',
          ),
          const SizedBox(width: 10),
        ],
      ),
    );
  }

  /// 歌词模式顶栏：缩略封面 + 歌名/歌手 + 喜欢 / 更多（Apple Music 样式）
  Widget _lyricsTopBar(
    BuildContext context,
    PlayerController player,
    Song song,
  ) {
    final liked = player.isLiked(song.id);
    return Padding(
      padding: const EdgeInsets.fromLTRB(6, 3, 14, 3),
      child: Row(
        children: [
          SizedBox(
            width: 36,
            height: 42,
            child: IconButton(
              padding: EdgeInsets.zero,
              icon: const Icon(
                Icons.keyboard_arrow_down_rounded,
                size: 26,
                color: Colors.white70,
              ),
              onPressed: () => Navigator.of(context).maybePop(),
              tooltip: '收起',
            ),
          ),
          const SizedBox(width: 4),
          NetImage(
            url: song.cover,
            width: 46,
            height: 46,
            radius: 6,
            requestSize: 160,
            placeholderIconSize: 18,
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                Text(
                  song.name,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    fontSize: 15,
                    fontWeight: FontWeight.w700,
                    letterSpacing: -0.1,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  song.artistsText,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 12.5,
                    fontWeight: FontWeight.w500,
                    color: Colors.white.withValues(alpha: 0.64),
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(width: 8),
          _roundBtn(
            icon: liked ? Icons.star_rounded : Icons.star_border_rounded,
            color: liked ? kAccent : Colors.white,
            onTap: player.toggleLike,
            tooltip: '喜欢',
          ),
          const SizedBox(width: 8),
          _roundBtn(
            icon: Icons.more_horiz_rounded,
            color: Colors.white,
            onTap: _openQueue,
            tooltip: '播放队列',
          ),
        ],
      ),
    );
  }

  Widget _roundBtn({
    required IconData icon,
    required VoidCallback onTap,
    Color color = Colors.white,
    String? tooltip,
  }) {
    final btn = GestureDetector(
      onTap: onTap,
      behavior: HitTestBehavior.opaque,
      child: Container(
        width: 38,
        height: 38,
        decoration: BoxDecoration(
          color: Colors.white.withValues(alpha: 0.16),
          shape: BoxShape.circle,
        ),
        alignment: Alignment.center,
        child: Icon(icon, size: 20, color: color),
      ),
    );
    if (tooltip == null || tooltip.isEmpty) return btn;
    return Tooltip(message: tooltip, child: btn);
  }

  Widget _coverPanel(PlayerController player, Song song) {
    final lyrIdx = player.lyricIndex;
    final preview = (lyrIdx >= 0 && lyrIdx < player.lyrics.length)
        ? player.lyrics[lyrIdx].text
        : (player.lyricLoading ? '' : '暂无歌词');
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Expanded(
          child: LayoutBuilder(
            builder: (context, c) {
              final s = min(
                c.maxWidth - 72,
                c.maxHeight - 16,
              ).clamp(120.0, 360.0);
              return Center(
                child: AnimatedScale(
                  scale: _showLyrics ? 0.94 : 1.0,
                  duration: const Duration(milliseconds: 320),
                  curve: Curves.easeOutCubic,
                  child: Container(
                    width: s,
                    height: s,
                    decoration: BoxDecoration(
                      borderRadius: BorderRadius.circular(10),
                      boxShadow: [
                        BoxShadow(
                          color: Colors.black.withValues(alpha: 0.55),
                          blurRadius: 46,
                          offset: const Offset(0, 18),
                        ),
                      ],
                    ),
                    child: NetImage(
                      url: song.cover,
                      radius: 10,
                      requestSize: 600,
                      placeholderIconSize: 46,
                    ),
                  ),
                ),
              );
            },
          ),
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(26, 16, 26, 0),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                song.name,
                textAlign: TextAlign.left,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(
                  fontSize: 22,
                  fontWeight: FontWeight.w800,
                  letterSpacing: -0.3,
                ),
              ),
              const SizedBox(height: 4),
              Text(
                song.artistsText,
                textAlign: TextAlign.left,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(
                  fontSize: 19,
                  fontWeight: FontWeight.w600,
                  color: kAccent,
                ),
              ),
              if (song.album.name.isNotEmpty) ...[
                const SizedBox(height: 3),
                Text(
                  song.album.name,
                  textAlign: TextAlign.left,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 13.5,
                    fontWeight: FontWeight.w500,
                    color: Colors.white.withValues(alpha: 0.52),
                  ),
                ),
              ],
            ],
          ),
        ),
        SizedBox(
          height: 46,
          child: Center(
            child: GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTap: _toggleLyrics,
              child: Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: 32,
                  vertical: 8,
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Flexible(
                      child: Text(
                        preview,
                        textAlign: TextAlign.center,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          fontSize: 15,
                          fontWeight: FontWeight.w500,
                          color: Colors.white70,
                        ),
                      ),
                    ),
                    const SizedBox(width: 2),
                    const Icon(
                      Icons.keyboard_arrow_up_rounded,
                      size: 18,
                      color: Colors.white38,
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ],
    );
  }

  Widget _lyricsPanel(PlayerController player) {
    if (player.lyricLoading && player.lyrics.isEmpty) {
      return const Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            SizedBox(
              width: 24,
              height: 24,
              child: CircularProgressIndicator(
                strokeWidth: 2.4,
                color: Colors.white38,
              ),
            ),
            SizedBox(height: 14),
            Text(
              '正在加载歌词…',
              style: TextStyle(fontSize: 14, color: Colors.white54),
            ),
          ],
        ),
      );
    }
    if (player.lyrics.isEmpty) {
      return Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Icon(Icons.lyrics_rounded, size: 42, color: Colors.white24),
            const SizedBox(height: 14),
            const Text(
              '暂无歌词',
              style: TextStyle(fontSize: 20, fontWeight: FontWeight.w700),
            ),
            const SizedBox(height: 6),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 32),
              child: Text(
                '${player.current?.name ?? ''} · ${player.current?.artistsText ?? ''}',
                textAlign: TextAlign.center,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(fontSize: 13, color: kSub),
              ),
            ),
          ],
        ),
      );
    }
    return AppleLyricsView(
      key: ValueKey('lyrics-${player.current?.id}'),
      lines: player.lyrics,
      activeIndex: player.lyricIndex,
      onSeek: player.seek,
    );
  }

  Widget _progressBar(
    BuildContext context,
    PlayerController player,
    double progress,
    int durMs,
  ) {
    final value = (_dragMs ?? progress * durMs)
        .clamp(0.0, durMs > 0 ? durMs.toDouble() : 1.0)
        .toDouble();
    final pos = _dragMs != null
        ? Duration(milliseconds: _dragMs!.round())
        : player.position;
    final remainMs = max(0, (durMs > 0 ? durMs : 0) - pos.inMilliseconds);
    return Padding(
      padding: const EdgeInsets.fromLTRB(6, 0, 6, 0),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          SliderTheme(
            data: SliderTheme.of(context).copyWith(
              trackHeight: 3.2,
              activeTrackColor: Colors.white,
              inactiveTrackColor: Colors.white.withValues(alpha: 0.20),
              overlayShape: const RoundSliderOverlayShape(overlayRadius: 16),
              thumbShape: RoundSliderThumbShape(
                enabledThumbRadius: _dragMs != null ? 7 : 3.2,
              ),
            ),
            child: Slider(
              value: value,
              min: 0,
              max: durMs > 0 ? durMs.toDouble() : 1,
              onChanged: durMs > 0 ? (v) => setState(() => _dragMs = v) : null,
              onChangeEnd: durMs > 0
                  ? (v) {
                      player.seek(Duration(milliseconds: v.round()));
                      setState(() => _dragMs = null);
                    }
                  : null,
            ),
          ),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 24),
            child: Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                Text(
                  fmtTime(pos),
                  style: TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w500,
                    color: Colors.white.withValues(alpha: 0.58),
                    fontFeatures: const [FontFeature.tabularFigures()],
                  ),
                ),
                Text(
                  durMs > 0
                      ? '-${fmtTime(Duration(milliseconds: remainMs))}'
                      : fmtTime(player.duration),
                  style: TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w500,
                    color: Colors.white.withValues(alpha: 0.58),
                    fontFeatures: const [FontFeature.tabularFigures()],
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _controls(PlayerController player) {
    final repeatIcon = player.repeatMode == RepeatMode.one
        ? Icons.repeat_one_rounded
        : Icons.repeat_rounded;
    final dim = Colors.white.withValues(alpha: 0.56);
    return Padding(
      padding: const EdgeInsets.only(top: 6, bottom: 2),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: [
          Padding(
            padding: const EdgeInsets.only(left: 12),
            child: IconButton(
              icon: const Icon(Icons.shuffle_rounded),
              iconSize: 20,
              color: player.shuffle ? kAccent : dim,
              padding: EdgeInsets.zero,
              constraints: const BoxConstraints.tightFor(width: 42, height: 42),
              onPressed: player.toggleShuffle,
              tooltip: '随机播放',
            ),
          ),
          IconButton(
            icon: const Icon(Icons.fast_rewind_rounded),
            iconSize: 38,
            color: Colors.white,
            padding: EdgeInsets.zero,
            constraints: const BoxConstraints.tightFor(width: 56, height: 56),
            onPressed: player.previous,
            tooltip: '上一首',
          ),
          GestureDetector(
            onTap: player.toggle,
            behavior: HitTestBehavior.opaque,
            child: SizedBox(
              width: 76,
              height: 76,
              child: Center(
                child: player.loadingTrack
                    ? const SizedBox(
                        width: 30,
                        height: 30,
                        child: CircularProgressIndicator(
                          strokeWidth: 2.6,
                          color: Colors.white70,
                        ),
                      )
                    : Icon(
                        player.playing
                            ? Icons.pause_rounded
                            : Icons.play_arrow_rounded,
                        size: 58,
                        color: Colors.white,
                      ),
              ),
            ),
          ),
          IconButton(
            icon: const Icon(Icons.fast_forward_rounded),
            iconSize: 38,
            color: Colors.white,
            padding: EdgeInsets.zero,
            constraints: const BoxConstraints.tightFor(width: 56, height: 56),
            onPressed: player.next,
            tooltip: '下一首',
          ),
          Padding(
            padding: const EdgeInsets.only(right: 12),
            child: IconButton(
              icon: Icon(repeatIcon),
              iconSize: 20,
              color: player.repeatMode == RepeatMode.off ? dim : kAccent,
              padding: EdgeInsets.zero,
              constraints: const BoxConstraints.tightFor(width: 42, height: 42),
              onPressed: player.cycleRepeatMode,
              tooltip: '循环模式',
            ),
          ),
        ],
      ),
    );
  }

  Widget _bottomBar(PlayerController player, Song song) {
    final liked = player.isLiked(song.id);
    return Padding(
      padding: const EdgeInsets.fromLTRB(24, 0, 24, 4),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.spaceAround,
        children: [
          IconButton(
            icon: const Icon(Icons.lyrics_rounded),
            iconSize: 25,
            color: _showLyrics
                ? Colors.white
                : Colors.white.withValues(alpha: 0.58),
            onPressed: _toggleLyrics,
            tooltip: '歌词',
          ),
          IconButton(
            icon: Icon(
              liked ? Icons.favorite_rounded : Icons.favorite_border_rounded,
            ),
            iconSize: 24,
            color: liked ? kAccent : Colors.white.withValues(alpha: 0.58),
            onPressed: player.toggleLike,
            tooltip: '喜欢',
          ),
          IconButton(
            icon: const Icon(Icons.queue_music_rounded),
            iconSize: 25,
            color: Colors.white.withValues(alpha: 0.58),
            onPressed: _openQueue,
            tooltip: '播放队列',
          ),
        ],
      ),
    );
  }
}

class _Background extends StatelessWidget {
  const _Background({required this.cover});
  final String cover;

  // 略微提高封面饱和度，让模糊背景更接近 Apple Music 的专辑色调
  static const ColorFilter _saturation = ColorFilter.matrix(<double>[
    1.2756,
    -0.2503,
    -0.0253,
    0,
    0,
    -0.0744,
    1.0997,
    -0.0253,
    0,
    0,
    -0.0744,
    -0.2503,
    1.3247,
    0,
    0,
    0,
    0,
    0,
    1,
    0,
  ]);

  @override
  Widget build(BuildContext context) {
    return Stack(
      fit: StackFit.expand,
      children: [
        if (cover.isNotEmpty)
          ColorFiltered(
            colorFilter: _saturation,
            child: ImageFiltered(
              imageFilter: ImageFilter.blur(sigmaX: 72, sigmaY: 72),
              child: Transform.scale(
                scale: 1.35,
                child: NetImage(
                  url: cover,
                  requestSize: 200,
                  placeholderIconSize: 0,
                ),
              ),
            ),
          ),
        const DecoratedBox(
          decoration: BoxDecoration(
            gradient: LinearGradient(
              begin: Alignment.topCenter,
              end: Alignment.bottomCenter,
              colors: [
                Color(0x99000000),
                Color(0x4D000000),
                Color(0x73000000),
                Color(0xD6000000),
                Color(0xFF000000),
              ],
              stops: [0.0, 0.18, 0.55, 0.88, 1.0],
            ),
          ),
        ),
      ],
    );
  }
}
