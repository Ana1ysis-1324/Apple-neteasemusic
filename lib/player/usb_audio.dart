/// USB / 外接解码耳放输出（三端统一服务）。
///
/// - Android：原生 USB 独占引擎（libusb UAC1/UAC2 等时传输，绕过系统混音器）；
/// - Windows：原生 WASAPI Exclusive 独占引擎（Media Foundation 解码，绕过系统混音器）；
/// - iOS：系统不允许第三方 App 直接占有 USB 音频接口，提供「USB 外接输出优化」——
///   检测 USB DAC 路由，把 AVAudioSession 切到与曲目一致的采样率并关闭混音；
///
/// Android / Windows 由原生引擎接管播放（[usesNativeEngine] 为 true）；
/// iOS 仍由 just_audio（AVPlayer）播放，本服务只负责会话配置。
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io' show Platform;

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'audio_probe.dart';

/// 一个可见的输出设备（Android 为 USB 音频设备，Windows 为音频输出端点，
/// iOS 为当前路由中的 USB 音频输出）。
class UsbDeviceEntry {
  const UsbDeviceEntry({
    required this.id,
    required this.name,
    required this.vendorId,
    required this.productId,
    required this.hasPermission,
    this.isUsb = false,
    this.isDefault = false,
  });

  final String id;
  final String name;
  final int vendorId;
  final int productId;
  final bool hasPermission;
  final bool isUsb;
  final bool isDefault;

  factory UsbDeviceEntry.fromMap(Map<dynamic, dynamic> m) {
    return UsbDeviceEntry(
      id: (m['id'] ?? '').toString(),
      name: (m['name'] ?? '音频输出设备').toString(),
      vendorId: (m['vendorId'] as num?)?.toInt() ?? 0,
      productId: (m['productId'] as num?)?.toInt() ?? 0,
      hasPermission: m['hasPermission'] == true,
      isUsb: m['isUsb'] == true,
      isDefault: m['isDefault'] == true,
    );
  }
}

/// 外接独占输出的全局服务（设置、设备列表与当前会话状态）。
class UsbAudioService extends ChangeNotifier {
  static const MethodChannel _androidControl = MethodChannel(
    'com.applemusic.apple_music_netease/usb_control',
  );
  static const EventChannel _androidEvents = EventChannel(
    'com.applemusic.apple_music_netease/usb_events',
  );
  static const MethodChannel _winControl = MethodChannel(
    'com.applemusic.apple_music_netease/win_exclusive_control',
  );
  static const MethodChannel _iosControl = MethodChannel(
    'com.applemusic.apple_music_netease/ios_usb_control',
  );
  static const EventChannel _iosEvents = EventChannel(
    'com.applemusic.apple_music_netease/ios_usb_events',
  );

  static const _kEnabled = 'usb_exclusive_enabled';
  static const _kBitPerfect = 'usb_bit_perfect';
  static const _kDevice = 'usb_device_id';

  SharedPreferences? _prefs;
  StreamSubscription? _eventSub;
  Timer? _winTimer;
  bool _winPolling = false;

  /// 当前平台：android / windows / ios / other。
  String _platform = 'other';

  bool get isAndroidPlatform => _platform == 'android';
  bool get isWindowsPlatform => _platform == 'windows';
  bool get isIosPlatform => _platform == 'ios';

  /// 是否由原生独占引擎接管播放（Android / Windows）；iOS 为系统会话优化。
  bool get usesNativeEngine => isAndroidPlatform || isWindowsPlatform;

  /// 当前平台是否支持（Android 原生库加载成功 / Windows 原生引擎可用 / iOS 恒可用）。
  bool supported = false;

  bool _enabled = false;
  bool _bitPerfect = false;
  String? _selectedDeviceId;
  bool _inited = false;

  List<UsbDeviceEntry> devices = const [];

  /// 当前会话运行状态：idle / opening / playing / paused / completed / stopped / error。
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

  /// 播放中的输出错误（设备拔出、传输失败、解码失败等）。
  Stream<String> get errorStream => _errorCtrl.stream;

  /// 当前曲目播放完成（设备侧数据已全部播完）。
  Stream<void> get completedStream => _completedCtrl.stream;

  bool get enabled => _enabled;
  bool get bitPerfect => _bitPerfect;
  String? get selectedDeviceId => _selectedDeviceId;
  bool get inited => _inited;

  UsbDeviceEntry? get selectedDevice {
    if (isIosPlatform) {
      // iOS 由系统路由到当前 USB 音频输出，取列表中的第一个。
      return devices.isNotEmpty ? devices.first : null;
    }
    for (final d in devices) {
      if (d.id == _selectedDeviceId) return d;
    }
    return null;
  }

  /// 已开启且输出设备当前在线。
  bool get ready {
    if (!supported || !_enabled) return false;
    if (isIosPlatform) return devices.isNotEmpty;
    return _selectedDeviceId != null && selectedDevice != null;
  }

  bool get isPlaying => runtimeState == 'playing';

  Future<void> init(SharedPreferences prefs) async {
    _prefs = prefs;
    _enabled = prefs.getBool(_kEnabled) ?? false;
    _bitPerfect = prefs.getBool(_kBitPerfect) ?? false;
    _selectedDeviceId = prefs.getString(_kDevice);
    _inited = true;
    if (!kIsWeb && Platform.isAndroid) {
      _platform = 'android';
      try {
        supported = await _androidControl.invokeMethod<bool>('isSupported') ??
            false;
      } catch (_) {
        supported = false;
      }
      if (supported) {
        try {
          _eventSub = _androidEvents.receiveBroadcastStream().listen(
            _onEvent,
            onError: (Object e) {},
          );
        } catch (_) {}
        unawaited(refreshDevices());
      }
    } else if (!kIsWeb && Platform.isWindows) {
      _platform = 'windows';
      try {
        supported = await _winControl.invokeMethod<bool>('isSupported') ?? false;
      } catch (_) {
        supported = false;
      }
      if (supported) {
        unawaited(refreshDevices());
      }
    } else if (!kIsWeb && Platform.isIOS) {
      _platform = 'ios';
      try {
        supported = await _iosControl.invokeMethod<bool>('isSupported') ?? false;
      } catch (_) {
        supported = false;
      }
      if (supported) {
        try {
          _eventSub = _iosEvents.receiveBroadcastStream().listen(
            _onEvent,
            onError: (Object e) {},
          );
        } catch (_) {}
        await refreshDevices();
      }
    }
    notifyListeners();
  }

  Future<void> setEnabled(bool value) async {
    if (_enabled == value) return;
    _enabled = value;
    await _prefs?.setBool(_kEnabled, value);
    if (value) {
      await refreshDevices();
      if (isWindowsPlatform) {
        // Windows 首次开启时自动选中第一个 USB 音频设备，没有则等用户手动选择。
        final cur = _selectedDeviceId;
        if (cur == null || !devices.any((d) => d.id == cur)) {
          UsbDeviceEntry? pick;
          for (final d in devices) {
            if (d.isUsb) {
              pick = d;
              break;
            }
          }
          if (pick != null) {
            await _persistDevice(pick.id);
          }
        }
      }
    } else {
      if (isIosPlatform) unawaited(_restoreIosSession());
      if (isWindowsPlatform) _stopWinPoll();
    }
    notifyListeners();
  }

  Future<void> setBitPerfect(bool value) async {
    if (_bitPerfect == value) return;
    _bitPerfect = value;
    await _prefs?.setBool(_kBitPerfect, value);
    notifyListeners();
  }

  Future<void> _persistDevice(String? id) async {
    _selectedDeviceId = id;
    if (id == null) {
      await _prefs?.remove(_kDevice);
    } else {
      await _prefs?.setString(_kDevice, id);
    }
  }

  Future<void> selectDevice(String? id) async {
    if (_selectedDeviceId == id) return;
    await _persistDevice(id);
    notifyListeners();
  }

  void _setDevicesFromJson(String? raw) {
    if (raw == null) return;
    dynamic decoded;
    try {
      decoded = jsonDecode(raw);
    } catch (_) {
      return;
    }
    if (decoded is Map && decoded['devices'] is List) {
      final list = <UsbDeviceEntry>[];
      for (final item in decoded['devices'] as List) {
        if (item is Map) list.add(UsbDeviceEntry.fromMap(item));
      }
      devices = list;
      notifyListeners();
    }
  }

  Future<List<UsbDeviceEntry>> refreshDevices() async {
    if (!supported) return devices;
    try {
      if (isWindowsPlatform) {
        final raw = await _winControl.invokeMethod<String>('listDevices');
        _setDevicesFromJson(raw);
      } else if (isIosPlatform) {
        final raw = await _iosControl.invokeMethod<String>('listDevices');
        _setDevicesFromJson(raw);
      } else if (isAndroidPlatform) {
        final res = await _androidControl.invokeMethod<dynamic>('listDevices');
        if (res is Map && res['devices'] is List) {
          final list = <UsbDeviceEntry>[];
          for (final item in res['devices'] as List) {
            if (item is Map) list.add(UsbDeviceEntry.fromMap(item));
          }
          devices = list;
          notifyListeners();
        }
      }
    } catch (_) {}
    return devices;
  }

  Future<bool> requestPermission(String deviceId) async {
    if (!supported) return false;
    if (isWindowsPlatform || isIosPlatform) return true;
    try {
      final res = await _androidControl.invokeMethod<dynamic>(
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

  /// 打开独占输出并开始解码/播放。返回原生层的结果 Map（ok / error / rate / bits ...）。
  ///
  /// 仅 Android / Windows 原生引擎使用；iOS 走 [optimizeIosForUrl]。
  Future<Map<String, dynamic>> open({
    required String deviceId,
    required String url,
    Map<String, String>? headers,
    int startMs = 0,
    bool bitPerfect = false,
    bool autoplay = true,
  }) async {
    positionListenable.value = Duration.zero;
    duration = Duration.zero;
    sessionInfo = null;
    lastError = null;
    runtimeState = 'opening';
    notifyListeners();
    if (isWindowsPlatform) {
      return _openWindows(
        deviceId: deviceId,
        url: url,
        startMs: startMs,
        bitPerfect: bitPerfect,
        autoplay: autoplay,
      );
    }
    if (!isAndroidPlatform) {
      runtimeState = 'error';
      lastError = 'unsupported';
      notifyListeners();
      return {'ok': false, 'error': 'unsupported'};
    }
    try {
      final res = await _androidControl.invokeMethod<dynamic>('open', {
        'deviceId': deviceId,
        'url': url,
        'headers': headers ?? const <String, String>{},
        'startMs': startMs,
        'bitPerfect': bitPerfect,
        'autoplay': autoplay,
      });
      final map = res is Map
          ? Map<String, dynamic>.from(res)
          : <String, dynamic>{};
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

  Future<Map<String, dynamic>> _openWindows({
    required String deviceId,
    required String url,
    required int startMs,
    required bool bitPerfect,
    required bool autoplay,
  }) async {
    try {
      final ok = await _winControl.invokeMethod<dynamic>('open', {
        'deviceId': deviceId,
        'url': url,
        'startMs': startMs,
        'bitPerfect': bitPerfect,
        'autoplay': autoplay,
      });
      if (ok != true) {
        runtimeState = 'error';
        lastError = 'open_failed';
        notifyListeners();
        return {'ok': false, 'error': 'open_failed'};
      }
    } catch (_) {
      runtimeState = 'error';
      lastError = 'open_failed';
      notifyListeners();
      return {'ok': false, 'error': 'open_failed'};
    }
    final deadline = DateTime.now().add(const Duration(seconds: 15));
    while (true) {
      if (DateTime.now().isAfter(deadline)) {
        try {
          await _winControl.invokeMethod('stop');
        } catch (_) {}
        runtimeState = 'error';
        lastError = 'open_timeout';
        notifyListeners();
        return {'ok': false, 'error': 'open_timeout'};
      }
      await Future<void>.delayed(const Duration(milliseconds: 50));
      String? raw;
      try {
        raw = await _winControl.invokeMethod<String>('poll');
      } catch (_) {
        raw = null;
      }
      if (raw == null) continue;
      Map<String, dynamic> map;
      try {
        map = Map<String, dynamic>.from(jsonDecode(raw) as Map);
      } catch (_) {
        continue;
      }
      final st = (map['state'] ?? '').toString();
      if (st == 'opening' || st == 'idle') continue;
      if (st == 'error') {
        final err = (map['error'] ?? 'open_failed').toString();
        runtimeState = 'error';
        lastError = err.isEmpty ? 'open_failed' : err;
        notifyListeners();
        return {'ok': false, 'error': lastError};
      }
      if (st == 'playing' || st == 'paused' || st == 'completed') {
        final durMs = (map['durationMs'] as num?)?.toInt() ?? 0;
        final info = <String, dynamic>{...map, 'ok': true};
        sessionInfo = info;
        duration = Duration(milliseconds: durMs > 0 ? durMs : 0);
        if (startMs > 0) {
          positionListenable.value = Duration(milliseconds: startMs);
        }
        runtimeState = st;
        _startWinPoll();
        notifyListeners();
        return info;
      }
    }
  }

  void _startWinPoll() {
    _winTimer?.cancel();
    _winTimer = Timer.periodic(const Duration(milliseconds: 100), (_) {
      unawaited(_pollWin());
    });
    unawaited(_pollWin());
  }

  void _stopWinPoll() {
    _winTimer?.cancel();
    _winTimer = null;
  }

  Future<void> _pollWin() async {
    if (_winPolling || !isWindowsPlatform) return;
    _winPolling = true;
    try {
      final raw = await _winControl.invokeMethod<String>('poll');
      if (raw != null) _applyWinPoll(raw);
    } catch (_) {
    } finally {
      _winPolling = false;
    }
  }

  void _applyWinPoll(String raw) {
    dynamic decoded;
    try {
      decoded = jsonDecode(raw);
    } catch (_) {
      return;
    }
    if (decoded is! Map) return;
    final map = Map<String, dynamic>.from(decoded);
    final st = (map['state'] ?? '').toString();
    final posMs = (map['positionMs'] as num?)?.toInt() ?? 0;
    final pos = Duration(milliseconds: posMs < 0 ? 0 : posMs);
    if ((runtimeState == 'playing' ||
            runtimeState == 'paused' ||
            runtimeState == 'completed' ||
            runtimeState == 'opening') &&
        pos != positionListenable.value) {
      positionListenable.value = pos;
    }
    if (st == 'opening' || st == 'idle') return;
    if (st == 'playing' || st == 'paused') {
      final prevInfo = sessionInfo;
      final changed =
          prevInfo == null ||
          prevInfo['rate'] != map['rate'] ||
          prevInfo['bits'] != map['bits'] ||
          prevInfo['resampled'] != map['resampled'] ||
          prevInfo['bitPerfect'] != map['bitPerfect'];
      sessionInfo = <String, dynamic>{...?prevInfo, ...map, 'ok': true};
      final durMs = (map['durationMs'] as num?)?.toInt() ?? 0;
      if (durMs > 0 && duration.inMilliseconds != durMs) {
        duration = Duration(milliseconds: durMs);
      }
      if (st != runtimeState || changed) {
        runtimeState = st;
        notifyListeners();
      }
      return;
    }
    if (st != runtimeState) {
      runtimeState = st;
      if (st == 'error') {
        final code = (map['error'] ?? 'error').toString();
        lastError = code.isEmpty ? 'error' : code;
        _errorCtrl.add(lastError!);
      } else if (st == 'completed') {
        _completedCtrl.add(null);
      }
      notifyListeners();
    }
  }

  /// iOS：按当前曲目设置系统音频会话（切换采样率、缩短缓冲、关闭混音）。
  Future<void> optimizeIosForUrl(
    String url,
    String source, {
    Map<String, String>? headers,
  }) async {
    if (!isIosPlatform || !ready) return;
    ProbedAudioFormat? fmt;
    try {
      fmt = await probeAudioFormat(
        url: url,
        source: source,
        headers: headers,
        timeout: const Duration(seconds: 2),
      );
    } catch (_) {}
    final wantedRate = fmt?.sampleRate ?? 0;
    final wantedBits = fmt?.bitDepth ?? 0;
    try {
      final res = await _iosControl.invokeMethod<dynamic>('configure', {
        'sampleRate': wantedRate,
        'bitDepth': wantedBits,
      });
      if (res is Map) {
        final m = Map<String, dynamic>.from(res);
        final actual = (m['sessionRate'] as num?)?.toInt() ?? 0;
        sessionInfo = <String, dynamic>{
          'srcRate': wantedRate,
          'srcBits': wantedBits,
          'srcChannels': fmt?.channels ?? 0,
          'rate': actual,
          'sessionRate': actual,
          'bits': wantedBits,
          'matched': wantedRate > 0 && actual == wantedRate,
          'bitPerfect': wantedRate > 0 && actual == wantedRate,
          'resampled': wantedRate > 0 && actual != wantedRate,
          'usb': m['usb'] == true,
          'deviceName': (m['deviceName'] ?? '').toString(),
        };
        notifyListeners();
      }
    } catch (_) {}
  }

  Future<void> _restoreIosSession() async {
    if (!isIosPlatform) return;
    sessionInfo = null;
    try {
      await _iosControl.invokeMethod('restore');
    } catch (_) {}
  }

  Future<void> play() async {
    if (!supported) return;
    if (isIosPlatform) return;
    try {
      if (isWindowsPlatform) {
        await _winControl.invokeMethod('play');
      } else {
        await _androidControl.invokeMethod('play');
      }
      if (runtimeState == 'paused' ||
          runtimeState == 'opening' ||
          runtimeState == 'completed') {
        runtimeState = 'playing';
        notifyListeners();
      }
    } catch (_) {}
  }

  Future<void> pause() async {
    if (!supported) return;
    if (isIosPlatform) return;
    try {
      if (isWindowsPlatform) {
        await _winControl.invokeMethod('pause');
      } else {
        await _androidControl.invokeMethod('pause');
      }
      if (runtimeState == 'playing' || runtimeState == 'opening') {
        runtimeState = 'paused';
        notifyListeners();
      }
    } catch (_) {}
  }

  Future<void> seek(Duration d) async {
    if (!supported) return;
    if (isIosPlatform) return;
    positionListenable.value = d;
    try {
      if (isWindowsPlatform) {
        await _winControl.invokeMethod('seek', {
          'positionMs': d.inMilliseconds,
        });
        if (runtimeState == 'completed') runtimeState = 'paused';
      } else {
        await _androidControl.invokeMethod('seek', {
          'positionMs': d.inMilliseconds,
        });
      }
    } catch (_) {}
  }

  /// 独占输出音量（Windows：非比特完美模式下作为软件增益，跟随应用单独音量）。
  Future<void> setVolume(double v) async {
    if (!supported || !isWindowsPlatform) return;
    try {
      await _winControl.invokeMethod('setVolume', {'volume': v});
    } catch (_) {}
  }

  Future<void> stop() async {
    if (!supported) return;
    if (isIosPlatform) return;
    try {
      if (isWindowsPlatform) {
        _stopWinPoll();
        await _winControl.invokeMethod('stop');
      } else {
        await _androidControl.invokeMethod('stop');
      }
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
        if (isIosPlatform && devices.isEmpty) {
          unawaited(_restoreIosSession());
        }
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

  String _fmtKhz(num rate) {
    final r = rate.toDouble();
    if (r % 1000 == 0) return '${(r / 1000).round()}kHz';
    return '${(r / 1000).toStringAsFixed(1)}kHz';
  }

  /// 供设置页显示的一句话状态。
  String get statusText {
    if (!supported) {
      if (isIosPlatform) return '当前系统不支持 USB 外接输出优化';
      return '当前设备不支持独占输出';
    }
    if (!enabled) return '已关闭';
    if (isIosPlatform) {
      final dev = selectedDevice;
      if (dev == null) return '未检测到 USB 音频设备';
      final info = sessionInfo;
      final srcRate = (info?['srcRate'] as num?)?.toInt() ?? 0;
      final outRate = (info?['sessionRate'] as num?)?.toInt() ?? 0;
      final matched = info?['matched'] == true;
      final parts = <String>['已连接：${dev.name}'];
      if (srcRate > 0) parts.add('曲目 ${_fmtKhz(srcRate)}');
      if (outRate > 0) parts.add('输出 ${_fmtKhz(outRate)}');
      if (matched) parts.add('采样率已匹配');
      return parts.join(' · ');
    }
    final info = sessionInfo;
    if (info != null &&
        (runtimeState == 'playing' || runtimeState == 'paused')) {
      final rate = (info['rate'] ?? info['srcRate'] ?? 0) as num;
      final bits = (info['bits'] ?? info['srcBits'] ?? 0) as num;
      final bp = info['bitPerfect'] == true;
      final resampled = info['resampled'] == true;
      if (isWindowsPlatform) {
        final parts = <String>[
          '${_fmtKhz(rate)} / ${bits}bit',
          'WASAPI 独占',
          if (bp)
            '比特完美'
          else if (resampled)
            '已重采样',
        ];
        return parts.join(' · ');
      }
      final proto = (info['protocol'] as num?)?.toInt() ?? 0;
      final fb = info['feedback'] == true;
      final parts = <String>[
        '${_fmtKhz(rate)} / ${bits}bit',
        proto == 2 ? 'UAC2' : 'UAC1',
        if (bp)
          '比特完美'
        else if (resampled)
          '已重采样'
        else
          '独占输出',
        if (fb) '异步反馈时钟',
      ];
      return parts.join(' · ');
    }
    final dev = selectedDevice;
    if (dev == null) return '未选择输出设备';
    if (isWindowsPlatform) return '已选择：${dev.name}';
    return dev.hasPermission ? '已选择：${dev.name}' : '已选择：${dev.name}（需要授权）';
  }

  @override
  void dispose() {
    _winTimer?.cancel();
    _eventSub?.cancel();
    _errorCtrl.close();
    _completedCtrl.close();
    positionListenable.dispose();
    super.dispose();
  }
}

/// 全局单例（与 perfMode 一致，main 中先 init）。
final UsbAudioService usbAudio = UsbAudioService();
