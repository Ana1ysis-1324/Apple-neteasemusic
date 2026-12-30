import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// 持久化键：'auto' | 'on' | 'off'。
const String kPerfModePrefKey = 'perf_lite_mode';

/// 设备硬件与系统信息（仅 Android 上通过平台通道采集）。
class DeviceProfile {
  const DeviceProfile({
    required this.brand,
    required this.model,
    required this.androidRelease,
    required this.sdkInt,
    required this.totalMemMb,
    required this.lowRamDevice,
    required this.cores,
  });

  final String brand;
  final String model;
  final String androidRelease;
  final int sdkInt;
  final int totalMemMb;
  final bool lowRamDevice;
  final int cores;

  /// 老系统：Android 8.1（API 27）及以下。
  bool get isOldAndroid => sdkInt > 0 && sdkInt <= 27;

  /// 低配硬件：系统标记为低内存设备，或物理内存小于 3GB。
  bool get isLowSpec =>
      lowRamDevice || (totalMemMb > 0 && totalMemMb < 3072);

  String get summary {
    final name = [brand, model].where((s) => s.isNotEmpty).join(' ');
    final parts = <String>[
      if (name.isNotEmpty) name,
      if (androidRelease.isNotEmpty) 'Android $androidRelease',
      if (sdkInt > 0) 'API $sdkInt',
      if (totalMemMb > 0) '$totalMemMb MB 内存',
    ];
    return parts.join(' · ');
  }
}

/// 「流畅模式」（老设备优化）开关与自动检测。
///
/// 开启后：
/// - 关闭液态玻璃（g1455 背景捕获 + 片元着色器），改用静态半透明底色；
/// - 跳过着色器预编译与 GlassHost 背景捕获；
/// - 封面图片请求 / 解码尺寸缩小约 25%，过滤质量降为 low；
/// - 关闭歌词逐行模糊、简化首页背景多层渐变叠加等 GPU 开销。
///
/// 自动模式下，Android 8.1 及以下或内存不足 3GB 的设备默认开启；其他平台默认关闭。
class PerformanceMode extends ChangeNotifier {
  static const MethodChannel _channel = MethodChannel(
    'com.applemusic.apple_music_netease/device',
  );

  SharedPreferences? _prefs;
  String _pref = 'auto';
  DeviceProfile? _device;
  bool _autoLite = false;
  bool _lite = false;

  /// 当前是否启用流畅模式。
  bool get lite => _lite;

  /// 自动检测是否会开启流畅模式。
  bool get autoOn => _autoLite;

  DeviceProfile? get device => _device;

  /// 保存的偏好：'auto' | 'on' | 'off'。
  String get pref => _pref;

  /// 在 runApp 之前调用：读取偏好并采集设备信息。
  Future<void> init(SharedPreferences prefs) async {
    _prefs = prefs;
    _pref = prefs.getString(kPerfModePrefKey) ?? 'auto';
    if (defaultTargetPlatform == TargetPlatform.android) {
      try {
        final m = await _channel.invokeMapMethod<String, dynamic>(
          'getDeviceProfile',
        );
        if (m != null) {
          _device = DeviceProfile(
            brand: (m['brand'] ?? '').toString(),
            model: (m['model'] ?? '').toString(),
            androidRelease: (m['androidRelease'] ?? '').toString(),
            sdkInt: (m['sdkInt'] as num?)?.toInt() ?? 0,
            totalMemMb: (m['totalMemMb'] as num?)?.toInt() ?? 0,
            lowRamDevice: m['lowRamDevice'] == true,
            cores: (m['cores'] as num?)?.toInt() ?? 0,
          );
        }
      } catch (e) {
        debugPrint('DeviceProfile unavailable: $e');
      }
    }
    _autoLite = _device != null && (_device!.isOldAndroid || _device!.isLowSpec);
    _apply();
  }

  void _apply() {
    _lite = switch (_pref) {
      'on' => true,
      'off' => false,
      _ => _autoLite,
    };
  }

  Future<void> setMode(String pref) async {
    if (_pref == pref) return;
    _pref = pref;
    _apply();
    notifyListeners();
    await _prefs?.setString(kPerfModePrefKey, pref);
  }

  String get modeLabel => switch (_pref) {
    'on' => '始终开启',
    'off' => '关闭',
    _ => '自动（当前${_lite ? '开启' : '关闭'}）',
  };
}

final PerformanceMode perfMode = PerformanceMode();

/// 让依赖流畅模式的组件（液态玻璃、图片、背景、歌词等）在模式切换时自动重建，
/// 无需重启应用或重建整个导航栈。
class PerformanceScope extends InheritedNotifier<PerformanceMode> {
  const PerformanceScope({
    super.key,
    required PerformanceMode mode,
    required super.child,
  }) : super(notifier: mode);
}

/// 在 build 中调用：声明对流畅模式的依赖，切换模式时当前组件会重建。
@pragma('vm:prefer-inline')
void watchPerfMode(BuildContext context) {
  context.dependOnInheritedWidgetOfExactType<PerformanceScope>();
}
