/// Windows「应用单独音量」桥接。
///
/// 对应 Windows 设置 → 系统 → 声音 → 音量合成器 中本应用的音量滑条：
/// 原生侧（`windows/runner/app_volume.cpp`）通过 Core Audio 的
/// `ISimpleAudioVolume` 读写当前进程音频会话的主音量，因此应用内音量条与
/// 系统音量合成器是同一份数据——任一侧调整，另一侧都会同步。
library;

import 'dart:io' show Platform;

import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/services.dart';

class AppVolumeBridge {
  AppVolumeBridge._();

  static final AppVolumeBridge instance = AppVolumeBridge._();

  static const MethodChannel _channel = MethodChannel(
    'com.applemusic.apple_music_netease/app_volume',
  );

  /// 只有 Windows 原生侧注册了该通道；Android / iOS 走系统媒体音量，不使用它。
  bool get isSupported => !kIsWeb && Platform.isWindows;

  /// 读取系统里本应用的音量（0..1）。
  ///
  /// 返回 null 表示当前还没有本应用的音频会话（应用尚未发出过声音，
  /// 音量合成器里还没出现本应用），或平台不支持。
  Future<double?> getVolume() async {
    if (!isSupported) return null;
    try {
      final v = await _channel.invokeMethod<double>('getVolume');
      if (v == null) return null;
      return v.clamp(0.0, 1.0).toDouble();
    } catch (_) {
      return null;
    }
  }

  /// 把本应用的系统音量写为 [value]（0..1），成功返回 true。
  ///
  /// 返回 false 通常是因为还没有音频会话（尚未出声），需要稍后重试。
  Future<bool> setVolume(double value) async {
    if (!isSupported) return false;
    try {
      final ok = await _channel.invokeMethod<bool>(
        'setVolume',
        value.clamp(0.0, 1.0).toDouble(),
      );
      return ok ?? false;
    } catch (_) {
      return false;
    }
  }
}
