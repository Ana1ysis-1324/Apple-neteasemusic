/// iOS 灵动岛 / 锁屏实时活动歌词同步。
///
/// 通过 MethodChannel 把当前歌曲、歌词行与播放进度推给原生
/// `LiveActivityBridge`（`ios/Runner/LiveActivityBridge.swift`），
/// 由 WidgetKit 扩展 `LyricWidgetExtension` 渲染在灵动岛与锁屏上。
/// 仅 iOS 16.2+ 生效，其它平台 / 更低系统版本自动跳过，不影响播放。
library;

import 'dart:async';
import 'dart:io' show Platform;

import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/services.dart';

import 'lyric.dart';
import 'player_controller.dart';

class LiveActivitySync {
  LiveActivitySync(this._controller) {
    if (!_platformSupported) return;
    _controller.addListener(_schedulePush);
    _controller.currentListenable.addListener(_schedulePush);
    // 播放中定时刷新进度与歌词，避免只靠事件驱动导致进度条停滞。
    _timer = Timer.periodic(const Duration(seconds: 3), (_) => _schedulePush());
    unawaited(_init());
  }

  static const MethodChannel _channel = MethodChannel(
    'com.applemusic.apple_music_netease/live_activity',
  );

  static bool get _platformSupported => !kIsWeb && Platform.isIOS;

  final PlayerController _controller;
  Timer? _timer;
  Timer? _debounce;
  bool _supported = false;
  String _lastPayload = '';

  Future<void> _init() async {
    try {
      final ok = await _channel.invokeMethod<bool>('isSupported') ?? false;
      _supported = ok;
      if (ok) _schedulePush();
    } catch (_) {
      // 原生通道未注册（iOS < 16.2）或实时活动被系统禁用。
      _supported = false;
    }
  }

  void _schedulePush() {
    if (!_supported) return;
    _debounce?.cancel();
    _debounce = Timer(const Duration(milliseconds: 250), _push);
  }

  void _push() {
    if (!_supported) return;
    final c = _controller;
    final song = c.current;
    if (song == null) return;
    final line = _resolveLine(c);
    final args = <String, Object>{
      'title': song.name,
      'artist': song.artistsText,
      'lyric': line?.text ?? '',
      'translation': line?.translation ?? '',
      'isPlaying': c.playing && !c.loadingTrack,
      'positionMs': c.position.inMilliseconds,
      'durationMs': c.duration.inMilliseconds,
      // 临时诊断字段：灵动岛拿不到歌词时直接显示，便于排查数据链路。
      'debug': 'n=${c.lyrics.length} i=${c.lyricIndex} p=${c.position.inSeconds}',
    };
    final key = args.values.join('\u0001');
    if (key == _lastPayload) return;
    _lastPayload = key;
    unawaited(_send(args));
  }

  /// 按当前播放位置直接定位歌词行，不依赖控制器里的 `lyricIndex` 是否及时刷新。
  /// 还没唱到第一句时先显示第一句，避免前奏阶段一直停在占位文案。
  static LyricLine? _resolveLine(PlayerController c) {
    final lines = c.lyrics;
    if (lines.isEmpty) return null;
    final ms = c.position.inMilliseconds;
    var lo = 0;
    var hi = lines.length - 1;
    var idx = -1;
    while (lo <= hi) {
      final mid = (lo + hi) >> 1;
      if (lines[mid].time.inMilliseconds <= ms) {
        idx = mid;
        lo = mid + 1;
      } else {
        hi = mid - 1;
      }
    }
    if (idx < 0) idx = c.lyricIndex;
    if (idx < 0) idx = 0;
    if (idx >= lines.length) idx = lines.length - 1;
    return lines[idx];
  }

  Future<void> _send(Map<String, Object> args) async {
    try {
      final ok = await _channel.invokeMethod<bool>('update', args);
      if (ok != true) _lastPayload = '';
    } catch (_) {
      _lastPayload = '';
    }
  }

  Future<void> _end() async {
    try {
      await _channel.invokeMethod<void>('end');
    } catch (_) {}
  }

  void dispose() {
    _timer?.cancel();
    _debounce?.cancel();
    _controller.removeListener(_schedulePush);
    _controller.currentListenable.removeListener(_schedulePush);
    if (_supported) unawaited(_end());
  }
}
