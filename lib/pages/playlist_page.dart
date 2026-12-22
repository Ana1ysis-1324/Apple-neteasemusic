import 'dart:math';

import 'package:flutter/material.dart';

import '../app_scope.dart';
import '../models.dart';
import '../player/player_controller.dart';
import '../theme.dart';
import '../widgets/common.dart';
import '../widgets/cover_palette.dart';
import '../widgets/meilox_ui.dart';
import '../widgets/mini_player.dart';

class PlaylistPage extends StatefulWidget {
  const PlaylistPage({
    super.key,
    required this.id,
    this.initialName,
    this.initialCover,
  });

  final int id;
  final String? initialName;
  final String? initialCover;

  @override
  State<PlaylistPage> createState() => _PlaylistPageState();
}

class _PlaylistPageState extends State<PlaylistPage> {
  PlaylistDetail? _detail;
  bool _loading = true;
  String? _error;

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
      final d = await api.playlistDetail(widget.id);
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

  @override
  Widget build(BuildContext context) {
    watchAppTheme(context);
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
              icon: Icon(
                Icons.arrow_back_ios_new_rounded,
                size: 20,
                color: mText,
              ),
              padding: EdgeInsets.zero,
            ),
          ),
          title: Text(
            widget.initialName ?? '歌单',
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
        body: _loading
            ? const MeiloXLoading(label: '正在加载歌单…')
            : MeiloXEmpty(
                icon: Icons.cloud_off_rounded,
                title: '歌单加载失败',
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
    final pl = d.playlist;
    final tracks = d.tracks;
    return Scaffold(
      backgroundColor: mBg,
      extendBody: true,
      bottomNavigationBar: const MiniPlayer(safeBottom: true),
      // 只监听「当前歌曲」变化：播放/暂停、进度、歌词切换等通知不再让整页重建。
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
                        icon: Icon(
                          Icons.arrow_back_ios_new_rounded,
                          size: 20,
                          color: mText,
                        ),
                        padding: EdgeInsets.zero,
                      ),
                    ),
                    title: Text(
                      pl.name,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 16.5,
                        fontWeight: FontWeight.w600,
                        color: mText,
                      ),
                    ),
                  ),
                  SliverToBoxAdapter(
                    child: RepaintBoundary(
                      child: _header(context, pl, tracks, player),
                    ),
                  ),
                  if (tracks.isEmpty)
                    const SliverFillRemaining(
                      hasScrollBody: false,
                      child: MeiloXEmpty(
                        icon: Icons.music_off_rounded,
                        title: '歌单里还没有歌曲',
                      ),
                    )
                  else
                    SliverList.builder(
                      itemCount: tracks.length,
                      itemBuilder: (_, i) => Column(
                        children: [
                          SongTile(
                            song: tracks[i],
                            showCover: true,
                            showAlbum: true,
                            isCurrent: tracks[i].id == curId,
                            onTap: () => player.playQueue(tracks, start: i),
                          ),
                          if (i < tracks.length - 1)
                            Padding(
                              padding: const EdgeInsets.only(left: 74),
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
    Playlist pl,
    List<Song> tracks,
    PlayerController player,
  ) {
    final tags = pl.tags.where((t) => t.isNotEmpty).toList();
    final subParts = <String>[
      '${pl.trackCount > 0 ? pl.trackCount : tracks.length} 首歌曲',
    ];
    if (tags.isNotEmpty) subParts.add(tags.take(3).join(' / '));
    return ClipRect(
      child: Stack(
        children: [
          Positioned.fill(child: _HeaderBackdrop(cover: pl.cover)),
          Padding(
            padding: const EdgeInsets.fromLTRB(24, 6, 24, 14),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Container(
                  decoration: BoxDecoration(
                    borderRadius: BorderRadius.circular(14),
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
                    url: pl.cover,
                    width: 150,
                    height: 150,
                    radius: 14,
                    requestSize: 500,
                    placeholderIconSize: 40,
                  ),
                ),
                const SizedBox(height: 14),
                Text(
                  pl.name,
                  textAlign: TextAlign.center,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 22,
                    fontWeight: FontWeight.w800,
                    letterSpacing: -0.3,
                    height: 1.25,
                    color: mText,
                  ),
                ),
                const SizedBox(height: 8),
                Row(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    if (pl.creatorAvatar.isNotEmpty) ...[
                      ClipOval(
                        child: NetImage(
                          url: pl.creatorAvatar,
                          width: 20,
                          height: 20,
                          requestSize: 60,
                          placeholderIconSize: 10,
                        ),
                      ),
                      const SizedBox(width: 6),
                    ],
                    Flexible(
                      child: Text(
                        pl.creatorName.isEmpty ? '网易云音乐' : pl.creatorName,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 13,
                          color: mText,
                          fontWeight: FontWeight.w500,
                        ),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 4),
                Text(
                  subParts.join(' · '),
                  style: TextStyle(fontSize: 12, color: mText2),
                ),
                if (pl.description.trim().isNotEmpty) ...[
                  const SizedBox(height: 8),
                  Text(
                    pl.description.trim(),
                    textAlign: TextAlign.center,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 12.5,
                      color: mText2,
                      height: 1.4,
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
                      onTap: tracks.isEmpty
                          ? null
                          : () => player.playQueue(tracks),
                    ),
                    const SizedBox(width: 10),
                    AppButton(
                      label: '随机播放',
                      icon: Icons.shuffle_rounded,
                      primary: false,
                      onTap: tracks.isEmpty
                          ? null
                          : () {
                              if (!player.shuffle) player.toggleShuffle();
                              player.playQueue(
                                tracks,
                                start: Random().nextInt(tracks.length),
                              );
                            },
                    ),
                  ],
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

/// 歌单头部背景：用封面主色的浅色调渐变，替代原来对封面做 sigma=55 的高斯模糊。
///
/// 全面屏侧滑 / 预测返回时整页会被逐帧缩放位移，`ImageFiltered` 的大半径模糊
/// 每帧都要按新的变换重新栅格化，是返回手势卡顿的主要来源；换成两段纯色渐变后
/// 没有任何模糊 pass，同时保留了专辑色调的氛围，观感更干净。
class _HeaderBackdrop extends StatefulWidget {
  const _HeaderBackdrop({required this.cover});

  final String cover;

  @override
  State<_HeaderBackdrop> createState() => _HeaderBackdropState();
}

class _HeaderBackdropState extends State<_HeaderBackdrop> {
  Color? _tone;

  @override
  void initState() {
    super.initState();
    _resolve();
  }

  @override
  void didUpdateWidget(covariant _HeaderBackdrop oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.cover != widget.cover) _resolve();
  }

  void _resolve() {
    final cover = widget.cover;
    if (cover.isEmpty) {
      _tone = null;
      return;
    }
    final hit = CoverPalette.cached(cover);
    if (hit != null) {
      _tone = hit;
      return;
    }
    _tone = null;
    CoverPalette.colorOf(cover).then((color) {
      if (!mounted || widget.cover != cover || color == null) return;
      setState(() => _tone = color);
    });
  }

  LinearGradient _gradient(Color? tone) {
    if (appTheme.isDark) {
      if (tone == null) {
        return const LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [Color(0xFF1C1C1E), Color(0xFF111113), Color(0xFF000000)],
          stops: [0.0, 0.55, 1.0],
        );
      }
      final hsl = HSLColor.fromColor(tone);
      final sat = hsl.saturation.clamp(0.18, 0.42);
      final top = HSLColor.fromAHSL(1, hsl.hue, sat, 0.20).toColor();
      final mid = HSLColor.fromAHSL(1, hsl.hue, sat * 0.7, 0.10).toColor();
      return LinearGradient(
        begin: Alignment.topCenter,
        end: Alignment.bottomCenter,
        colors: [top, mid, mBg],
        stops: const [0.0, 0.55, 1.0],
      );
    }
    if (tone == null) {
      return const LinearGradient(
        begin: Alignment.topCenter,
        end: Alignment.bottomCenter,
        colors: [Color(0xFFF2F2F6), Color(0xFFFAFAFD), Color(0xFFFFFFFF)],
        stops: [0.0, 0.55, 1.0],
      );
    }
    final hsl = HSLColor.fromColor(tone);
    final hue = hsl.hue;
    final sat = hsl.saturation.clamp(0.24, 0.58);
    final top = HSLColor.fromAHSL(1, hue, sat, 0.85).toColor();
    final mid = HSLColor.fromAHSL(1, hue, sat * 0.72, 0.945).toColor();
    return LinearGradient(
      begin: Alignment.topCenter,
      end: Alignment.bottomCenter,
      colors: [top, mid, Colors.white],
      stops: const [0.0, 0.55, 1.0],
    );
  }

  @override
  Widget build(BuildContext context) {
    watchAppTheme(context);
    return AnimatedContainer(
      duration: const Duration(milliseconds: 420),
      curve: Curves.easeOut,
      decoration: BoxDecoration(gradient: _gradient(_tone)),
    );
  }
}
