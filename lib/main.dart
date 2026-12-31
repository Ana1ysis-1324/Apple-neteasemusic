import 'dart:async';
import 'dart:io' show Platform;

import 'package:audio_service/audio_service.dart';
import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/gestures.dart' show PointerDeviceKind;
import 'package:flutter/material.dart';
import 'package:g1455/g1455.dart';
import 'package:just_audio_media_kit/just_audio_media_kit.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'api/netease_client.dart';
import 'app_scope.dart';
import 'audio/audio_store.dart';
import 'audio/listen_store.dart';
import 'pages/root_shell.dart';
import 'perf_mode.dart';
import 'player/media_session.dart';
import 'player/player_controller.dart';
import 'player/usb_audio.dart';
import 'theme.dart';
import 'widgets/glass.dart';
import 'widgets/page_transitions.dart';

final GlobalKey<ScaffoldMessengerState> rootMessengerKey =
    GlobalKey<ScaffoldMessengerState>();

/// 桌面端允许按住鼠标左键拖拽滚动列表（Flutter 默认只接受触摸 / 触控板 / 手写笔），
/// 这样首页的横向推荐卡片在 Windows 上既能用鼠标拖拽、也能用滚轮左右滑动。
class _AppScrollBehavior extends MaterialScrollBehavior {
  const _AppScrollBehavior();

  @override
  Set<PointerDeviceKind> get dragDevices => {
    ...super.dragDevices,
    PointerDeviceKind.mouse,
  };
}

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  // Windows 端 just_audio 没有官方原生实现，改用 media_kit（libmpv）作为音频后端。
  // 必须在创建任何 AudioPlayer 之前注册；Android / iOS 仍使用 just_audio 原生实现。
  if (!kIsWeb && Platform.isWindows) {
    try {
      JustAudioMediaKit.title = '音乐';
      JustAudioMediaKit.ensureInitialized(windows: true, linux: false);
    } catch (e) {
      debugPrint('JustAudioMediaKit init failed: $e');
    }
  }
  final prefs = await SharedPreferences.getInstance();
  // 先恢复外观设置（跟随系统 / 浅色 / 深色），再根据浅深色设置状态栏样式。
  await appTheme.init(prefs);
  // 老设备 / 低配设备自动启用「流畅模式」（关闭液态玻璃、降低图片精度等）。
  await perfMode.init(prefs);
  // 外接独占输出（Android USB 独占 / Windows WASAPI 独占 / iOS USB 外接优化）：
  // 恢复开关与所选设备。
  await usbAudio.init(prefs);
  applySystemUi();
  if (!perfMode.lite) {
    // 预编译液态玻璃着色器（g1455），避免首帧先无玻璃再突然出现。
    // 流畅模式下不使用液态玻璃，无需预编译。
    try {
      await GlassHost.precache(group: false, ripple: false);
    } catch (_) {}
  }
  final api = NetEaseClient(prefs);
  final store = AudioStore(prefs, api);
  await store.init();
  // 本地听歌统计（听歌时长 / 听歌足迹 / 历史听歌记录），由播放器在播放时累计。
  final listenStore = ListenStore(prefs);
  await listenStore.init();
  store.onToast = (msg) {
    final m = rootMessengerKey.currentState;
    if (m == null) return;
    m.hideCurrentSnackBar();
    m.showSnackBar(
      SnackBar(content: Text(msg), duration: const Duration(seconds: 2)),
    );
  };
  final player = PlayerController(api, store, listenStore: listenStore);
  // 系统媒体控制（通知栏 / 锁屏 / 控制中心媒体面板 / 耳机与蓝牙按键）。
  // 初始化失败不影响应用本身播放，仅少掉系统控制入口。
  try {
    await AudioService.init(
      builder: () => PlayerMediaHandler(player),
      config: const AudioServiceConfig(
        androidNotificationChannelId:
            'com.applemusic.apple_music_netease.playback',
        androidNotificationChannelName: '音乐播放',
        androidNotificationChannelDescription: '正在播放的歌曲与播放控制',
        androidNotificationIcon: 'drawable/ic_stat_music',
        androidStopForegroundOnPause: false,
        fastForwardInterval: Duration(seconds: 15),
        rewindInterval: Duration(seconds: 15),
      ),
    );
  } catch (e) {
    debugPrint('AudioService init failed: $e');
  }
  player.onToast = (msg) {
    final m = rootMessengerKey.currentState;
    if (m == null) return;
    m.hideCurrentSnackBar();
    m.showSnackBar(
      SnackBar(content: Text(msg), duration: const Duration(seconds: 2)),
    );
  };
  // 后台校验登录态（不阻塞启动）
  unawaited(() async {
    try {
      await api.refreshProfile();
    } catch (_) {}
  }());
  runApp(
    AmApp(api: api, player: player, store: store, listenStore: listenStore),
  );
}

class AmApp extends StatefulWidget {
  const AmApp({
    super.key,
    required this.api,
    required this.player,
    required this.store,
    required this.listenStore,
  });

  final NetEaseClient api;
  final PlayerController player;
  final AudioStore store;
  final ListenStore listenStore;

  @override
  State<AmApp> createState() => _AmAppState();
}

class _AmAppState extends State<AmApp> with WidgetsBindingObserver {
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    appTheme.addListener(_onThemeChanged);
    perfMode.addListener(_onPerfModeChanged);
  }

  @override
  void dispose() {
    appTheme.removeListener(_onThemeChanged);
    perfMode.removeListener(_onPerfModeChanged);
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  void _onThemeChanged() {
    applySystemUi();
    if (mounted) setState(() {});
  }

  void _onPerfModeChanged() {
    if (mounted) setState(() {});
  }

  /// 系统切换深浅色时，仅「跟随系统」模式需要重建。
  @override
  void didChangePlatformBrightness() {
    appTheme.updateSystemBrightness(
      WidgetsBinding.instance.platformDispatcher.platformBrightness,
    );
  }

  /// 切到后台 / 退出前把听歌统计立即落盘，避免 4 秒防抖窗口内丢数据。
  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.paused ||
        state == AppLifecycleState.inactive ||
        state == AppLifecycleState.detached) {
      unawaited(widget.listenStore.flush());
    }
  }

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: '音乐',
      debugShowCheckedModeBanner: false,
      scrollBehavior: const _AppScrollBehavior(),
      theme: buildLightTheme(),
      darkTheme: buildDarkMeiloXTheme(),
      themeMode: appTheme.mode,
      // 切换深浅色时立即生效，不做逐帧颜色插值（页面颜色读取当前配色表）。
      themeAnimationDuration: Duration.zero,
      scaffoldMessengerKey: rootMessengerKey,
      // 跟踪所有路由转场（push / pop / 预测返回手势），供玻璃材质在转场期间
      // 降级为静态底色。
      navigatorObservers: <NavigatorObserver>[RouteActivityObserver()],
      builder: (context, child) {
        // AppScope 提供全局依赖；正常模式下外层再包一层 GlassHost：位于
        // Navigator 之上，统一捕获所有页面（含弹层）下方的内容，供每个玻璃
        // 表面做折射 / 模糊 / 染色 / 边缘高光。
        // 流畅模式不使用液态玻璃，直接跳过 GlassHost（不做背景捕获与着色器）。
        final Widget scope = AppScope(
          api: widget.api,
          player: widget.player,
          store: widget.store,
          listenStore: widget.listenStore,
          child: MediaQuery.withClampedTextScaling(
            minScaleFactor: 0.9,
            maxScaleFactor: 1.2,
            child: child ?? const SizedBox.shrink(),
          ),
        );
        if (perfMode.lite) return PerformanceScope(mode: perfMode, child: scope);
        return PerformanceScope(
          mode: perfMode,
          child: GlassHost(finish: GlassStyles.clear, child: scope),
        );
      },
      home: const RootShell(),
    );
  }
}
