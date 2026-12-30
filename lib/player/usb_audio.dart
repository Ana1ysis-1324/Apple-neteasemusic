/// USB 独占输出（Android）：外接 USB 解码耳放 / 小尾巴直连。
///
/// 原生侧通过 UsbManager 获取设备授权，用 libusb 等时传输把 PCM 直接送给 UAC1/UAC2
/// 解码设备，绕过系统混音器；解码使用 MediaExtractor + MediaCodec。
library;

import 'dart:async';
import 'dart:io' show Platform;

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// 一个可见的 USB 音频设备。
class UsbDeviceEntry {
  const UsbDeviceEntry({
    required this.id,
    required this.name,
    required this.vendorId,
    required this.productId,
    required this.hasPermission,
  });

  final String id;
  final String name;
  final int vendorId;
  final int productId;
  final bool hasPermission;

  factory UsbDeviceEntry.fromMap(Map<dynamic, dynamic> m) {
    return UsbDeviceEntry(
      id: (m['id'] ?? '').toString(),
      name: (m['name'] ?? 'USB 音频设备').toString(),
      vendorId: (m['vendorId'] as num?)?.toInt() ?? 0,
      productId: (m['productId'] as num?)?.toInt() ?? 0,
      hasPermission: m['hasPermission'] == true,
    );
  }
}

/// USB 独占输出的全局服务（设置、设备列表与当前会话状态）。
class UsbAudioService extends ChangeNotifier {
  static const MethodChannel _control = MethodChannel(
    'com.applemusic.apple_music_netease/usb_control',
  );
  static const EventChannel _events = EventChannel(
    'com.applemusic.apple_music_netease/usb_events',
  );

  static const _kEnabled = 'usb_exclusive_enabled';
  static const _kBitPerfect = 'usb_bit_perfect';
  static const _kDevice = 'usb_device_id';

  SharedPreferences? _prefs;
  StreamSubscription? _eventSub;

  /// 当前平台是否支持（仅 Android 且原生库加载成功）。
  bool supported = false;

  bool _enabled = false;
  bool _bitPerfect = false;
  String? _selectedDeviceId;
  bool _inited = false;

  List<UsbDeviceEntry> devices = const [];

  /// 当前 USB 会话的运行状态：idle / opening / playing / paused / completed / stopped / error。
  String runtimeState = 'idle';
  Map<String, dynamic>? sessionInfo;
  String? lastError;

  /// 高频播放位置（只随进度变化，不触发本对象的 notifyListeners）。
  final ValueNotifier<Duration> positionListenable = ValueNotifier(
    Duration.zero,
  );
  Duration duration = Duration.zero;

  final StreamController<String> _errorCtrl = StreamController.broadcast();
  final StreamController<void> _completedCtrl = StreamController.broadcast();

  /// 播放中的 USB 错误（设备拔出、传输失败、解码失败等）。
  Stream<String> get errorStream => _errorCtrl.stream;

  /// 当前曲目播放完成（DAC 侧数据已全部播完）。
  Stream<void> get completedStream => _completedCtrl.stream;

  bool get enabled => _enabled;
  bool get bitPerfect => _bitPerfect;
  String? get selectedDeviceId => _selectedDeviceId;
  bool get inited => _inited;

  UsbDeviceEntry? get selectedDevice {
    for (final d in devices) {
      if (d.id == _selectedDeviceId) return d;
    }
    return null;
  }

  /// 已开启且所选设备当前在线。
  bool get ready =>
      supported && _enabled && _selectedDeviceId != null && selectedDevice != null;

  bool get isPlaying => runtimeState == 'playing';

  Future<void> init(SharedPreferences prefs) async {
    _prefs = prefs;
    _enabled = prefs.getBool(_kEnabled) ?? false;
    _bitPerfect = prefs.getBool(_kBitPerfect) ?? false;
    _selectedDeviceId = prefs.getString(_kDevice);
    _inited = true;
    if (Platform.isAndroid) {
      try {
        final ok = await _control.invokeMethod<bool>('isSupported') ?? false;
        supported = ok;
      } catch (_) {
        supported = false;
      }
      if (supported) {
        try {
          _eventSub = _events.receiveBroadcastStream().listen(
            _onEvent,
            onError: (Object e) {},
          );
        } catch (_) {}
        unawaited(refreshDevices());
      }
    }
    notifyListeners();
  }

  Future<void> setEnabled(bool value) async {
    if (_enabled == value) return;
    _enabled = value;
    await _prefs?.setBool(_kEnabled, value);
    if (value) unawaited(refreshDevices());
    notifyListeners();
  }

  Future<void> setBitPerfect(bool value) async {
    if (_bitPerfect == value) return;
    _bitPerfect = value;
    await _prefs?.setBool(_kBitPerfect, value);
    notifyListeners();
  }

  Future<void> selectDevice(String? id) async {
    if (_selectedDeviceId == id) return;
    _selectedDeviceId = id;
    if (id == null) {
      await _prefs?.remove(_kDevice);
    } else {
      await _prefs?.setString(_kDevice, id);
    }
    notifyListeners();
  }

  Future<List<UsbDeviceEntry>> refreshDevices() async {
    if (!supported) return devices;
    try {
      final res = await _control.invokeMethod<dynamic>('listDevices');
      if (res is Map && res['devices'] is List) {
        final list = <UsbDeviceEntry>[];
        for (final item in res['devices'] as List) {
          if (item is Map) list.add(UsbDeviceEntry.fromMap(item));
        }
        devices = list;
        notifyListeners();
      }
    } catch (_) {}
    return devices;
  }

  Future<bool> requestPermission(String deviceId) async {
    if (!supported) return false;
    try {
      final res = await _control.invokeMethod<dynamic>(
        'requestPermission',
        {'deviceId': deviceId},
      );
      final granted = res is Map && res['granted'] == true;
      await refreshDevices();
      return granted;
    } catch (_) {
      return false;
    }
  }

  /// 打开 USB 输出并开始解码/播放。返回原生层的结果 Map（ok / error / rate / bits ...）。
  Future<Map<String, dynamic>> open({
    required String deviceId,
    required String url,
    Map<String, String>? headers,
    int startMs = 0,
    bool bitPerfect = false,
  }) async {
    positionListenable.value = Duration.zero;
    duration = Duration.zero;
    sessionInfo = null;
    lastError = null;
    runtimeState = 'opening';
    notifyListeners();
    try {
      final res = await _control.invokeMethod<dynamic>('open', {
        'deviceId': deviceId,
        'url': url,
        'headers': headers ?? const <String, String>{},
        'startMs': startMs,
        'bitPerfect': bitPerfect,
      });
      final map = res is Map ? Map<String, dynamic>.from(res) : <String, dynamic>{};
      if (map['ok'] == true) {
        sessionInfo = map;
        final ms = (map['durationMs'] as num?)?.toInt() ?? 0;
        duration = Duration(milliseconds: ms > 0 ? ms : 0);
        if (startMs > 0) {
          positionListenable.value = Duration(milliseconds: startMs);
        }
        notifyListeners();
      } else {
        runtimeState = 'error';
        lastError = (map['error'] ?? 'open_failed').toString();
        notifyListeners();
      }
      return map;
    } on PlatformException catch (e) {
      runtimeState = 'error';
      lastError = e.message ?? e.code;
      notifyListeners();
      return {'ok': false, 'error': lastError};
    } catch (e) {
      runtimeState = 'error';
      lastError = e.toString();
      notifyListeners();
      return {'ok': false, 'error': lastError};
    }
  }

  Future<void> play() async {
    if (!supported) return;
    try {
      await _control.invokeMethod('play');
      if (runtimeState == 'paused' || runtimeState == 'opening') {
        runtimeState = 'playing';
        notifyListeners();
      }
    } catch (_) {}
  }

  Future<void> pause() async {
    if (!supported) return;
    try {
      await _control.invokeMethod('pause');
      if (runtimeState == 'playing' || runtimeState == 'opening') {
        runtimeState = 'paused';
        notifyListeners();
      }
    } catch (_) {}
  }

  Future<void> seek(Duration d) async {
    if (!supported) return;
    positionListenable.value = d;
    try {
      await _control.invokeMethod('seek', {'positionMs': d.inMilliseconds});
    } catch (_) {}
  }

  Future<void> stop() async {
    if (!supported) return;
    try {
      await _control.invokeMethod('stop');
    } catch (_) {}
    runtimeState = 'stopped';
    notifyListeners();
  }

  void _onEvent(dynamic raw) {
    if (raw is! Map) return;
    final map = Map<String, dynamic>.from(raw);
    switch (map['type']) {
      case 'devices':
        final list = <UsbDeviceEntry>[];
        final rawList = map['devices'];
        if (rawList is List) {
          for (final item in rawList) {
            if (item is Map) list.add(UsbDeviceEntry.fromMap(item));
          }
        }
        devices = list;
        notifyListeners();
        break;
      case 'state':
        final st = (map['state'] ?? '').toString();
        if (st.isNotEmpty && st != runtimeState) {
          runtimeState = st;
          notifyListeners();
        }
        break;
      case 'position':
        final ms = (map['positionMs'] as num?)?.toInt() ?? 0;
        final p = Duration(milliseconds: ms < 0 ? 0 : ms);
        if (p != positionListenable.value) positionListenable.value = p;
        break;
      case 'completed':
        _completedCtrl.add(null);
        break;
      case 'error':
        final code = (map['code'] ?? 'error').toString();
        lastError = code;
        runtimeState = 'error';
        _errorCtrl.add(code);
        notifyListeners();
        break;
      case 'native_unavailable':
        supported = false;
        notifyListeners();
        break;
    }
  }

  /// 供设置页显示的一句话状态。
  String get statusText {
    if (!supported) return '当前设备不支持 USB 独占输出';
    if (!enabled) return '已关闭';
    final info = sessionInfo;
    if (info != null && (runtimeState == 'playing' || runtimeState == 'paused')) {
      final rate = info['rate'] ?? info['srcRate'] ?? 0;
      final bits = info['bits'] ?? info['srcBits'] ?? 0;
      final khz = ((rate as num) / 1000).toStringAsFixed(rate % 1000 == 0 ? 0 : 1);
      final proto = (info['protocol'] as num?)?.toInt() ?? 0;
      final bp = info['bitPerfect'] == true;
      final resampled = info['resampled'] == true;
      final fb = info['feedback'] == true;
      final parts = <String>[
        '${khz}kHz / ${bits}bit',
        proto == 2 ? 'UAC2' : 'UAC1',
        if (bp) '比特完美' else if (resampled) '已重采样' else '独占输出',
        if (fb) '异步反馈时钟',
      ];
      return parts.join(' · ');
    }
    final dev = selectedDevice;
    if (dev == null) return '未选择输出设备';
    return dev.hasPermission ? '已选择：${dev.name}' : '已选择：${dev.name}（需要授权）';
  }

  @override
  void dispose() {
    _eventSub?.cancel();
    _errorCtrl.close();
    _completedCtrl.close();
    positionListenable.dispose();
    super.dispose();
  }
}

/// 全局单例（与 perfMode 一致，main 中先 init）。
final UsbAudioService usbAudio = UsbAudioService();
