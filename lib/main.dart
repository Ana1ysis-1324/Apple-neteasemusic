import 'dart:async';

import 'package:flutter/material.dart';
import 'package:g1455/g1455.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'api/netease_client.dart';
import 'app_scope.dart';
import 'pages/root_shell.dart';
import 'player/player_controller.dart';
import 'theme.dart';
import 'widgets/glass.dart';

final GlobalKey<ScaffoldMessengerState> rootMessengerKey = GlobalKey<ScaffoldMessengerState>();

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  applySystemUi();
  // 预编译液态玻璃着色器（g1455），避免首帧先无玻璃再突然出现。
  try {
    await GlassHost.precache(group: false, ripple: false);
  } catch (_) {}
  final prefs = await SharedPreferences.getInstance();
  final api = NetEaseClient(prefs);
  final player = PlayerController(api);
  player.onToast = (msg) {
    final m = rootMessengerKey.currentState;
    if (m == null) return;
    m.hideCurrentSnackBar();
    m.showSnackBar(SnackBar(content: Text(msg), duration: const Duration(seconds: 2)));
  };
  // 后台校验登录态（不阻塞启动）
  unawaited(() async {
    try {
      await api.refreshProfile();
    } catch (_) {}
  }());
  runApp(AmApp(api: api, player: player));
}

class AmApp extends StatelessWidget {
  const AmApp({super.key, required this.api, required this.player});

  final NetEaseClient api;
  final PlayerController player;

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: '音乐',
      debugShowCheckedModeBanner: false,
      theme: buildLightTheme(),
      darkTheme: buildLightTheme(),
      themeMode: ThemeMode.light,
      scaffoldMessengerKey: rootMessengerKey,
      builder: (context, child) {
        // GlassHost 位于 Navigator 之上：统一捕获所有页面（含弹层）下方的
        // 内容，供每个玻璃表面做折射 / 模糊 / 染色 / 边缘高光。
        return GlassHost(
          finish: GlassStyles.clear,
          child: AppScope(
            api: api,
            player: player,
            child: MediaQuery.withClampedTextScaling(
              minScaleFactor: 0.9,
              maxScaleFactor: 1.2,
              child: child ?? const SizedBox.shrink(),
            ),
          ),
        );
      },
      home: const RootShell(),
    );
  }
}
