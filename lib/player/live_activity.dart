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
    instance = this;
    if (!_platformSupported) return;
    _controller.addListener(_schedulePush);
    _controller.currentListenable.addListener(_schedulePush);
    // 播放中定时刷新进度与歌词，避免只靠事件驱动导致进度条停滞；
    // 尚未获得系统授权时顺带重试检测，用户去设置里打开后无需重启应用。
    _timer = Timer.periodic(const Duration(seconds: 3), (_) => _tick());
    unawaited(_init());
  }

  /// 全局实例，供设置页的「灵动岛歌词诊断」使用。
  static LiveActivitySync? instance;

  static const MethodChannel _channel = MethodChannel(
    'com.applemusic.apple_music_netease/live_activity',
  );

  static bool get _platformSupported => !kIsWeb && Platform.isIOS;

  final PlayerController _controller;
  Timer? _timer;
  Timer? _debounce;
  bool _supported = false;
  String _lastPayload = '';
  DateTime? _retryAfter;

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

  void _tick() {
    if (!_supported) {
      unawaited(_init());
      return;
    }
    _schedulePush();
  }

  void _schedulePush() {
    if (!_supported) return;
    _debounce?.cancel();
    _debounce = Timer(const Duration(milliseconds: 250), _push);
  }

  void _push() {
    if (!_supported) return;
    final retryAfter = _retryAfter;
    if (retryAfter != null && DateTime.now().isBefore(retryAfter)) return;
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
      if (ok == true) {
        _retryAfter = null;
        return;
      }
    } catch (_) {}
    // 请求失败（例如系统返回 unsupportedTarget）时放慢重试，避免每 3 秒刷一次。
    _lastPayload = '';
    _retryAfter = DateTime.now().add(const Duration(seconds: 12));
  }

  /// 读取原生侧诊断信息（系统开关、扩展是否内置、活动状态、最近错误）。
  Future<Map<String, dynamic>> diagnose() async {
    if (!_platformSupported) return {'error': '仅 iOS 支持实时活动'};
    try {
      final res = await _channel.invokeMethod<Map>('diagnose');
      if (res == null) return {'error': '原生未返回诊断信息'};
      return Map<String, dynamic>.from(res);
    } catch (e) {
      return {'error': '$e'};
    }
  }

  /// 用固定内容请求一张测试卡片，区分「同步逻辑没触发」与「系统/扩展侧没显示」。
  Future<Map<String, dynamic>> showTestActivity() async {
    if (!_platformSupported) {
      return {'ok': false, 'error': '仅 iOS 支持实时活动'};
    }
    try {
      final res = await _channel.invokeMethod<Map>('test');
      if (res == null) return {'ok': false, 'error': '原生未返回结果'};
      return Map<String, dynamic>.from(res);
    } catch (e) {
      return {'ok': false, 'error': '$e'};
    }
  }

  Future<void> endActivity() async {
    if (!_platformSupported) return;
    await _end();
    _lastPayload = '';
  }

  Future<void> openSystemSettings() async {
    if (!_platformSupported) return;
    try {
      await _channel.invokeMethod<void>('openSettings');
    } catch (_) {}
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
