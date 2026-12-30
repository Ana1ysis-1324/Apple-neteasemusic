import 'package:flutter/foundation.dart' show kDebugMode, kIsWeb;
import 'package:flutter/material.dart';

import '../api/netease_client.dart' show kUserAgent;
import '../models.dart';
import '../perf_mode.dart';
import '../theme.dart';

void showToast(BuildContext context, String message) {
  final m = ScaffoldMessenger.maybeOf(context);
  if (m == null) return;
  final route = ModalRoute.of(context);
  final isRoot = route == null || route.isFirst;
  // 主界面底部有液态玻璃导航与悬浮迷你播放器，提示条需要抬到它们上方。
  final bottom = isRoot
      ? MediaQuery.paddingOf(context).bottom + 8 + 60 + 8 + 50 + 12
      : 16.0;
  m.hideCurrentSnackBar();
  m.showSnackBar(
    SnackBar(
      content: Text(message),
      duration: const Duration(seconds: 2),
      margin: EdgeInsets.fromLTRB(16, 0, 16, bottom),
    ),
  );
}

/// 网络图片：圆角、占位、淡入、错误逐级回退（原图 → 备用 CDN 节点 → 图片代理 → 占位）
class NetImage extends StatefulWidget {
  const NetImage({
    super.key,
    required this.url,
    this.width,
    this.height,
    this.radius = 0,
    this.fit = BoxFit.cover,
    this.requestSize,
    this.placeholderIconSize = 22,
    this.filterQuality,
  });

  final String url;
  final double? width;
  final double? height;
  final double radius;
  final BoxFit fit;
  final int? requestSize;
  final double placeholderIconSize;

  /// 缩放插值质量。占位为 null 时使用平台默认值；
  /// 用在「超小图放大铺满」的模糊背景上时传 [FilterQuality.high] 可获得平滑渐变。
  final FilterQuality? filterQuality;

  @override
  State<NetImage> createState() => _NetImageState();
}

class _NetImageState extends State<NetImage> {
  int _attempt = 0;
  List<String>? _urls;
  String? _urlKey;

  @override
  void didUpdateWidget(covariant NetImage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.url != widget.url || oldWidget.requestSize != widget.requestSize) {
      _attempt = 0;
      _urls = null;
      _urlKey = null;
    }
  }

  /// 实际请求 / 解码的图片边长：流畅模式（老设备）下缩小约 25%，
  /// 降低下载流量、解码内存与纹理上传开销。
  int? get _requestSize {
    final req = widget.requestSize;
    if (req == null) return null;
    if (!perfMode.lite) return req;
    final scaled = (req * 0.75).round();
    return scaled < 48 ? 48 : scaled;
  }

  /// 生成候选加载地址：原图 → 网易云备用节点 → 公共图片代理（仅移动/桌面端）。
  /// 结果按 url + requestSize 缓存，列表重建时不再重复解析字符串。
  List<String> _candidates() {
    final raw = widget.url;
    if (raw.isEmpty) return const [];
    final req = _requestSize;
    final key = '$raw|$req';
    if (_urlKey == key && _urls != null) return _urls!;
    final primary = req != null ? sizedPic(raw, req) : raw;
    final list = <String>[primary];
    if (!kIsWeb) {
      final uri = Uri.tryParse(primary);
      if (uri != null) {
        final host = uri.host.toLowerCase();
        final isNetease = host == 'music.126.net' || host.endsWith('.music.126.net');
        if (isNetease) {
          // 1) 同路径换到备用 CDN 节点（p1/p2/p3 在部分网络下会被 CDN 拒绝，p4 实测稳定）
          if (!host.startsWith('p4.')) {
            list.add(uri.replace(host: 'p4.music.126.net').toString());
          }
          // 2) 图片代理兜底（国内网络可能无法访问，仅作最后尝试）
          final bare = primary.replaceFirst(RegExp(r'^https?://'), '');
          list.add('https://images.weserv.nl/?url=${Uri.encodeComponent(bare)}');
        }
      }
    }
    _urlKey = key;
    _urls = list;
    return list;
  }

  /// 解码尺寸上限：按显示尺寸 × 设备像素比解码，避免 48dp 小封面解码整张 500px 大图，
  /// 可明显降低内存占用与纹理上传开销、提升列表滚动流畅度。
  int? _cacheWidth(BuildContext context) {
    final dpr = MediaQuery.devicePixelRatioOf(context);
    final w = widget.width;
    final req = _requestSize;
    if (w != null && w > 0) {
      var px = (w * dpr).ceil();
      if (req != null && px > req) px = req;
      return px < 1 ? 1 : px;
    }
    return req;
  }

  @override
  Widget build(BuildContext context) {
    watchAppTheme(context);
    watchPerfMode(context);
    final placeholder = Container(
      width: widget.width,
      height: widget.height,
      color: mFill,
      alignment: Alignment.center,
      child: Icon(Icons.music_note_rounded, color: mText3, size: widget.placeholderIconSize),
    );
    final urls = _candidates();
    if (urls.isEmpty) {
      return _wrap(placeholder);
    }
    final idx = _attempt < urls.length ? _attempt : urls.length - 1;
    final current = urls[idx];
    final child = Image.network(
      current,
      key: ValueKey(current),
      width: widget.width,
      height: widget.height,
      fit: widget.fit,
      filterQuality:
          widget.filterQuality ??
          (perfMode.lite ? FilterQuality.low : FilterQuality.medium),
      cacheWidth: _cacheWidth(context),
      gaplessPlayback: true,
      // 网易云 CDN 会拒绝无 UA 的请求；Web 端由浏览器处理
      headers: kIsWeb ? null : const {'User-Agent': kUserAgent},
      errorBuilder: (_, error, __) {
        if (idx + 1 < urls.length) {
          // 下一帧切换候选地址，避免在 build 阶段直接 setState
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (mounted && _attempt == idx) {
              setState(() => _attempt = idx + 1);
            }
          });
        } else if (kDebugMode) {
          debugPrint('NetImage failed: ${widget.url} ($error)');
        }
        return placeholder;
      },
      frameBuilder: (_, image, frame, syncLoaded) {
        if (syncLoaded || frame != null) return image;
        return placeholder;
      },
    );
    return _wrap(child);
  }

  Widget _wrap(Widget child) {
    if (widget.radius > 0) {
      return ClipRRect(borderRadius: BorderRadius.circular(widget.radius), child: child);
    }
    return child;
  }
}

class SectionHeader extends StatelessWidget {
  const SectionHeader({super.key, required this.title, this.subtitle, this.onMore, this.moreText = '查看全部'});

  final String title;
  final String? subtitle;
  final VoidCallback? onMore;
  final String moreText;

  @override
  Widget build(BuildContext context) {
    watchAppTheme(context);
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 22, 8, 10),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.end,
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(title, style: TextStyle(fontSize: 20, fontWeight: FontWeight.w700, letterSpacing: -0.3, color: mText)),
                if (subtitle != null)
                  Padding(
                    padding: const EdgeInsets.only(top: 2),
                    child: Text(subtitle!, style: TextStyle(fontSize: 13, color: mText2)),
                  ),
              ],
            ),
          ),
          if (onMore != null)
            TextButton(
              onPressed: onMore,
              style: TextButton.styleFrom(
                foregroundColor: mAccent,
                padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                minimumSize: Size.zero,
                tapTargetSize: MaterialTapTargetSize.shrinkWrap,
              ),
              child: Text(moreText, style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w500)),
            ),
        ],
      ),
    );
  }
}

class EmptyView extends StatelessWidget {
  const EmptyView({super.key, required this.icon, required this.title, this.desc, this.action});

  final IconData icon;
  final String title;
  final String? desc;
  final Widget? action;

  @override
  Widget build(BuildContext context) {
    watchAppTheme(context);
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(32),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon, size: 48, color: mText3),
            const SizedBox(height: 14),
            Text(title, style: TextStyle(fontSize: 17, fontWeight: FontWeight.w600, color: mText)),
            if (desc != null) ...[
              const SizedBox(height: 6),
              Text(desc!, textAlign: TextAlign.center, style: TextStyle(fontSize: 13.5, color: mText2, height: 1.45)),
            ],
            if (action != null) ...[const SizedBox(height: 20), action!],
          ],
        ),
      ),
    );
  }
}

class AppButton extends StatelessWidget {
  const AppButton({
    super.key,
    required this.label,
    this.icon,
    this.onTap,
    this.primary = true,
    this.small = false,
    this.busy = false,
  });

  final String label;
  final IconData? icon;
  final VoidCallback? onTap;
  final bool primary;
  final bool small;
  final bool busy;

  @override
  Widget build(BuildContext context) {
    watchAppTheme(context);
    final bg = primary ? mAccent : mFill;
    final fg = primary ? Colors.white : mText;
    final pad = small ? const EdgeInsets.symmetric(horizontal: 14, vertical: 8) : const EdgeInsets.symmetric(horizontal: 22, vertical: 12);
    return Opacity(
      opacity: onTap == null || busy ? 0.6 : 1,
      child: Material(
        color: bg,
        shape: const StadiumBorder(),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: onTap == null || busy ? null : onTap,
          child: Padding(
            padding: pad,
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (busy)
                  SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2, color: fg))
                else if (icon != null)
                  Icon(icon, size: small ? 16 : 19, color: fg),
                if (busy || icon != null) const SizedBox(width: 6),
                Text(label, style: TextStyle(color: fg, fontSize: small ? 13.5 : 15.5, fontWeight: FontWeight.w600)),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// 歌曲行（列表通用）
class SongTile extends StatelessWidget {
  const SongTile({
    super.key,
    required this.song,
    this.number,
    this.isCurrent = false,
    this.isPlaying = false,
    this.onTap,
    this.showCover = true,
    this.trailing,
    this.showAlbum = false,
  });

  final Song song;
  final int? number;
  final bool isCurrent;
  final bool isPlaying;
  final VoidCallback? onTap;
  final bool showCover;
  final Widget? trailing;
  final bool showAlbum;

  @override
  Widget build(BuildContext context) {
    watchAppTheme(context);
    final sub = showAlbum && song.album.name.isNotEmpty ? '${song.artistsText} — ${song.album.name}' : song.artistsText;
    return InkWell(
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 7),
        child: Row(
          children: [
            if (number != null)
              SizedBox(
                width: 30,
                child: isCurrent
                    ? Icon(Icons.graphic_eq_rounded, color: mAccent, size: 18)
                    : Text('$number', style: TextStyle(color: mText2, fontSize: 14.5, fontFeatures: [FontFeature.tabularFigures()])),
              ),
            if (showCover) ...[
              NetImage(url: song.cover, width: 46, height: 46, radius: 6, requestSize: 120),
              const SizedBox(width: 12),
            ] else if (number == null) ...[
              const SizedBox(width: 4),
            ],
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    song.name,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(fontSize: 15.5, fontWeight: FontWeight.w500, color: isCurrent ? mAccent : mText, height: 1.25),
                  ),
                  const SizedBox(height: 2),
                  Text(sub, maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: 13, color: mText2, height: 1.25)),
                ],
              ),
            ),
            if (trailing != null)
              trailing!
            else
              Padding(
                padding: const EdgeInsets.only(left: 8),
                child: Text(fmtDuration(song.duration), style: TextStyle(fontSize: 12.5, color: mText2, fontFeatures: [FontFeature.tabularFigures()])),
              ),
          ],
        ),
      ),
    );
  }
}

class PlaylistCard extends StatelessWidget {
  const PlaylistCard({super.key, required this.playlist, required this.onTap});

  final Playlist playlist;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    watchAppTheme(context);
    final desc = playlist.isChart && playlist.updateFrequency.isNotEmpty
        ? playlist.updateFrequency
        : (playlist.trackCount > 0 ? '${playlist.trackCount} 首歌曲' : playlist.description);
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: onTap,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          AspectRatio(
            aspectRatio: 1,
            child: Stack(
              fit: StackFit.expand,
              children: [
                NetImage(url: playlist.cover, radius: 12, requestSize: 400),
                if (playlist.playCount > 0)
                  Positioned(
                    right: 7,
                    top: 7,
                    child: Container(
                      padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 3),
                      decoration: BoxDecoration(color: const Color(0x73000000), borderRadius: BorderRadius.circular(999)),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          const Icon(Icons.play_arrow_rounded, size: 12, color: Colors.white),
                          const SizedBox(width: 2),
                          Text(fmtCount(playlist.playCount), style: const TextStyle(fontSize: 11, color: Colors.white, fontWeight: FontWeight.w600, height: 1.1)),
                        ],
                      ),
                    ),
                  ),
              ],
            ),
          ),
          const SizedBox(height: 7),
          Text(playlist.name, maxLines: 2, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: 14.5, fontWeight: FontWeight.w500, height: 1.25, color: mText)),
          const SizedBox(height: 3),
          Text(desc.isEmpty ? ' ' : desc, maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: 12.2, color: mText2, height: 1.2)),
        ],
      ),
    );
  }
}

class AppLoading extends StatelessWidget {
  const AppLoading({super.key, this.label});
  final String? label;

  @override
  Widget build(BuildContext context) {
    watchAppTheme(context);
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(32),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            SizedBox(width: 26, height: 26, child: CircularProgressIndicator(strokeWidth: 2.4, color: mAccent)),
            if (label != null) ...[
              const SizedBox(height: 14),
              Text(label!, style: TextStyle(color: mText2, fontSize: 13.5)),
            ],
          ],
        ),
      ),
    );
  }
}
