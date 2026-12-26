import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';

import '../models.dart';
import '../theme.dart';
import 'common.dart';

/// 让横向列表在桌面端也能直接用鼠标滚轮左右滚动。
///
/// Flutter 桌面端默认只把竖向滚轮交给纵向列表（横向列表需要按住 Shift 或拖拽），
/// 这里在滚轮的竖向分量占主导时接管事件并驱动横向滚动控制器；
/// 触控板横向双指滑动、按住 Shift 的滚轮仍交给列表自身处理。
class HorizontalWheelScroll extends StatefulWidget {
  const HorizontalWheelScroll({super.key, required this.builder});

  final Widget Function(BuildContext context, ScrollController controller)
  builder;

  @override
  State<HorizontalWheelScroll> createState() => _HorizontalWheelScrollState();
}

class _HorizontalWheelScrollState extends State<HorizontalWheelScroll> {
  final ScrollController _controller = ScrollController();

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  void _handlePointerSignal(PointerSignalEvent event) {
    if (event is! PointerScrollEvent) return;
    final scrollDelta = event.scrollDelta;
    // 竖向滚轮占主导时换算成横向滚动；触控板横向滑动 / Shift+滚轮则用横向分量。
    // 注意：Listener 收到事件时指针信号归解器已经判定由本组件处理，这里必须自己
    // 完成滚动，不能再注册回调或直接忽略，否则列表自身也不会再处理这个事件。
    final delta = scrollDelta.dy.abs() >= scrollDelta.dx.abs()
        ? scrollDelta.dy
        : scrollDelta.dx;
    if (delta == 0 || !_controller.hasClients) return;
    final pos = _controller.position;
    final target = (pos.pixels + delta)
        .clamp(pos.minScrollExtent, pos.maxScrollExtent)
        .toDouble();
    if ((target - pos.pixels).abs() < 0.5) return;
    _controller.animateTo(
      target,
      duration: const Duration(milliseconds: 160),
      curve: Curves.easeOutCubic,
    );
  }

  @override
  Widget build(BuildContext context) {
    return Listener(
      onPointerSignal: _handlePointerSignal,
      child: widget.builder(context, _controller),
    );
  }
}

/// 首页 / 发现页通用的分区标题（大号粗体 + 可选副标题 / 更多）。
class RecommendSectionTitle extends StatelessWidget {
  const RecommendSectionTitle({
    super.key,
    required this.title,
    this.subtitle,
    this.onMore,
    this.moreText = '查看全部',
  });

  final String title;
  final String? subtitle;
  final VoidCallback? onMore;
  final String moreText;

  @override
  Widget build(BuildContext context) {
    watchAppTheme(context);
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 12, 12, 12),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.end,
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  title,
                  style: TextStyle(
                    fontSize: 20,
                    fontWeight: FontWeight.w700,
                    letterSpacing: -0.3,
                    height: 1.25,
                    color: mText,
                  ),
                ),
                if (subtitle != null && subtitle!.isNotEmpty)
                  Padding(
                    padding: const EdgeInsets.only(top: 3),
                    child: Text(
                      subtitle!,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 12.5,
                        color: mText2,
                        height: 1.25,
                      ),
                    ),
                  ),
              ],
            ),
          ),
          if (onMore != null)
            GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTap: onMore,
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 4),
                child: Text(
                  moreText,
                  style: TextStyle(
                    fontSize: 13.5,
                    fontWeight: FontWeight.w500,
                    color: mAccent,
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }
}

/// 小圆形按钮角标（歌曲 / 播客封面右下角的播放 / 耳机图标）。
class _CornerBadge extends StatelessWidget {
  const _CornerBadge({required this.icon});

  final IconData icon;

  @override
  Widget build(BuildContext context) {
    watchAppTheme(context);
    return Container(
      width: 26,
      height: 26,
      decoration: const BoxDecoration(
        color: Color(0x8C000000),
        shape: BoxShape.circle,
      ),
      alignment: Alignment.center,
      child: Icon(icon, size: 26 * 0.58, color: Colors.white),
    );
  }
}

/// 封面加轻微描边（仿 iOS / MeiloX 专辑封面边缘）。
class _Artwork extends StatelessWidget {
  const _Artwork({
    required this.url,
    required this.radius,
    required this.size,
    this.badge,
  });

  final String url;
  final double radius;
  final double size;
  final Widget? badge;

  @override
  Widget build(BuildContext context) {
    watchAppTheme(context);
    return SizedBox(
      width: size,
      height: size,
      child: Stack(
        fit: StackFit.expand,
        children: [
          NetImage(url: url, radius: radius, requestSize: 360),
          DecoratedBox(
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(radius),
              border: Border.all(color: mHairline, width: 0.5),
            ),
          ),
          if (badge != null) Positioned(right: 7, bottom: 7, child: badge!),
        ],
      ),
    );
  }
}

/// 新歌速递横向卡片：封面 + 歌名 + 歌手，点击直接播放。
class RecommendSongCard extends StatelessWidget {
  const RecommendSongCard({
    super.key,
    required this.song,
    required this.onTap,
    this.width = 136,
  });

  static const double textHeight = 46;

  final Song song;
  final VoidCallback onTap;
  final double width;

  @override
  Widget build(BuildContext context) {
    watchAppTheme(context);
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: onTap,
      child: SizedBox(
        width: width,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            _Artwork(
              url: song.cover,
              radius: 12,
              size: width,
              badge: const _CornerBadge(icon: Icons.play_arrow_rounded),
            ),
            const SizedBox(height: 8),
            SizedBox(
              height: 20,
              child: Text(
                song.name,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: 14,
                  fontWeight: FontWeight.w500,
                  height: 1.3,
                  color: mText,
                ),
              ),
            ),
            const SizedBox(height: 2),
            SizedBox(
              height: 17,
              child: Text(
                song.artistsText,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(fontSize: 12.2, height: 1.3, color: mText2),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// 新碟上架横向卡片：封面 + 专辑名 + 歌手。
class RecommendAlbumCard extends StatelessWidget {
  const RecommendAlbumCard({
    super.key,
    required this.album,
    required this.onTap,
    this.width = 146,
  });

  final Album album;
  final VoidCallback onTap;
  final double width;

  @override
  Widget build(BuildContext context) {
    watchAppTheme(context);
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: onTap,
      child: SizedBox(
        width: width,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            _Artwork(url: album.cover, radius: 12, size: width),
            const SizedBox(height: 8),
            SizedBox(
              height: 20,
              child: Text(
                album.name,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: 14,
                  fontWeight: FontWeight.w500,
                  height: 1.3,
                  color: mText,
                ),
              ),
            ),
            const SizedBox(height: 2),
            SizedBox(
              height: 17,
              child: Text(
                album.artistName.isEmpty ? '未知歌手' : album.artistName,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(fontSize: 12.2, height: 1.3, color: mText2),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// 热门歌手横向圆形头像。
class RecommendArtistCircle extends StatelessWidget {
  const RecommendArtistCircle({
    super.key,
    required this.artist,
    required this.onTap,
    this.width = 92,
  });

  final ArtistSummary artist;
  final VoidCallback onTap;
  final double width;

  @override
  Widget build(BuildContext context) {
    watchAppTheme(context);
    final avatarSize = width - 16;
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: onTap,
      child: SizedBox(
        width: width,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            ClipOval(
              child: NetImage(
                url: artist.avatar,
                width: avatarSize,
                height: avatarSize,
                requestSize: 240,
              ),
            ),
            const SizedBox(height: 8),
            SizedBox(
              height: 18,
              child: Text(
                artist.name,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                textAlign: TextAlign.center,
                style: TextStyle(
                  fontSize: 13,
                  fontWeight: FontWeight.w500,
                  height: 1.3,
                  color: mText,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// 推荐播客 / 电台节目横向卡片：封面 + 节目名 + 主播 / 收听数。
class RecommendProgramCard extends StatelessWidget {
  const RecommendProgramCard({
    super.key,
    required this.program,
    required this.onTap,
    this.width = 150,
  });

  final DjProgram program;
  final VoidCallback onTap;
  final double width;

  @override
  Widget build(BuildContext context) {
    watchAppTheme(context);
    final sub = [
      if (program.djName.isNotEmpty) program.djName,
      if (program.listenerCount > 0) '${fmtCount(program.listenerCount)} 收听',
    ].join(' · ');
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: onTap,
      child: SizedBox(
        width: width,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            _Artwork(
              url: program.cover,
              radius: 12,
              size: width,
              badge: const _CornerBadge(icon: Icons.headphones_rounded),
            ),
            const SizedBox(height: 8),
            SizedBox(
              height: 38,
              child: Text(
                program.name,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: 13.8,
                  fontWeight: FontWeight.w500,
                  height: 1.32,
                  color: mText,
                ),
              ),
            ),
            const SizedBox(height: 3),
            SizedBox(
              height: 16,
              child: Text(
                sub.isEmpty ? '播客' : sub,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(fontSize: 12, height: 1.3, color: mText2),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
