import 'dart:async';
import 'dart:io';

import 'package:audio_service/audio_service.dart';
import 'package:http/http.dart' as http;
import 'package:path_provider/path_provider.dart';

import '../api/netease_client.dart' show kUserAgent;
import '../models.dart';
import 'player_controller.dart';

/// 系统媒体控制桥接：把通知栏 / 锁屏 / 控制中心（状态栏媒体面板）/
/// 耳机线控与蓝牙按键的播放指令转发给应用内的 [PlayerController]，
/// 并把当前歌曲、播放状态、进度同步给系统的 MediaSession。
///
/// 有了它，Android 的控制中心、锁屏、通知栏以及蓝牙耳机上的
/// 上一首 / 播放暂停 / 下一首 / 拖动进度条 都能直接控制应用播放。
class PlayerMediaHandler extends BaseAudioHandler {
  PlayerMediaHandler(this._controller) {
    _controller.currentListenable.addListener(_syncMediaItem);
    _controller.addListener(_syncPlaybackState);
    _syncMediaItem();
    _syncPlaybackState();
  }

  final PlayerController _controller;

  String _lastMediaKey = '';
  bool _stopped = false;

  /* -------------------------- 系统指令 → 应用 -------------------------- */

  @override
  Future<void> play() async {
    _stopped = false;
    await _controller.play();
  }

  @override
  Future<void> pause() async {
    await _controller.pause();
  }

  @override
  Future<void> stop() async {
    await _controller.pause();
    _stopped = true;
    await super.stop();
  }

  @override
  Future<void> skipToNext() async {
    await _controller.next();
  }

  @override
  Future<void> skipToPrevious() async {
    await _controller.previous();
  }

  @override
  Future<void> seek(Duration position) async {
    await _controller.seek(position);
  }

  @override
  Future<void> fastForward() async {
    final target = _controller.position + const Duration(seconds: 15);
    final dur = _controller.duration;
    await _controller.seek(dur > Duration.zero && target > dur ? dur : target);
  }

  @override
  Future<void> rewind() async {
    final target = _controller.position - const Duration(seconds: 15);
    await _controller.seek(target < Duration.zero ? Duration.zero : target);
  }

  /* -------------------------- 应用 → 系统状态 -------------------------- */

  void _syncMediaItem() {
    final song = _controller.current;
    if (song == null) return;
    final art = song.cover.isNotEmpty ? sizedPic(song.cover, 360) : null;
    final key = '${song.id}|${art ?? ''}';
    if (key == _lastMediaKey) return;
    _lastMediaKey = key;
    final item = MediaItem(
      id: '${song.id}',
      album: song.album.name,
      title: song.name,
      artist: song.artistsText,
      duration: song.duration > 0
          ? Duration(milliseconds: song.duration)
          : null,
    );
    // 先同步文字信息（锁屏 / 控制中心立即显示），封面稍后补齐。
    mediaItem.add(item);
    if (art != null) unawaited(_loadArtwork(art, key, item));
  }

  /// 自己带 User-Agent 下载封面到临时目录，再以 file:// 交给系统。
  ///
  /// audio_service 自带的 http 封面下载不带网易云要求的 UA，
  /// 会被 CDN 拒绝；走本地文件可以保证控制中心 / 锁屏能显示专辑封面。
  Future<void> _loadArtwork(String url, String key, MediaItem item) async {
    try {
      final dir = await getTemporaryDirectory();
      final name = 'now_playing_art_${url.hashCode}.img';
      final file = File('${dir.path}/$name');
      if (!file.existsSync() || file.lengthSync() == 0) {
        final resp = await http
            .get(Uri.parse(url), headers: const {'User-Agent': kUserAgent})
            .timeout(const Duration(seconds: 8));
        if (resp.statusCode != 200 || resp.bodyBytes.isEmpty) return;
        await file.writeAsBytes(resp.bodyBytes, flush: true);
      }
      if (_lastMediaKey != key) return;
      mediaItem.add(item.copyWith(artUri: Uri.file(file.path)));
    } catch (_) {
      // 封面加载失败不影响媒体控制本身，系统会显示默认图标。
    }
  }

  void _syncPlaybackState() {
    final c = _controller;
    if (c.current == null) return;
    if (c.playing) _stopped = false;
    if (_stopped) return;

    final processing = c.loadingTrack
        ? AudioProcessingState.loading
        : c.buffering
            ? AudioProcessingState.buffering
            : AudioProcessingState.ready;
    final playing = c.playing && !c.loadingTrack;

    playbackState.add(
      PlaybackState(
        controls: [
          MediaControl.skipToPrevious,
          if (playing) MediaControl.pause else MediaControl.play,
          MediaControl.skipToNext,
        ],
        systemActions: const {
          MediaAction.seek,
          MediaAction.seekForward,
          MediaAction.seekBackward,
        },
        androidCompactActionIndices: const [0, 1, 2],
        processingState: processing,
        playing: playing,
        updatePosition: c.position,
        bufferedPosition: c.bufferedPosition,
        speed: 1.0,
        queueIndex: c.index >= 0 ? c.index : null,
      ),
    );
  }
}
