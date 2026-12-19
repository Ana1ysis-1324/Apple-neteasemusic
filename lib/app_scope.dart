import 'package:flutter/widgets.dart';

import 'api/netease_client.dart';
import 'player/player_controller.dart';

/// 全局依赖注入：接口客户端 + 播放器
class AppScope extends InheritedWidget {
  const AppScope({super.key, required this.api, required this.player, required super.child});

  final NetEaseClient api;
  final PlayerController player;

  static AppScope of(BuildContext context) {
    final scope = context.dependOnInheritedWidgetOfExactType<AppScope>();
    assert(scope != null, 'AppScope not found in widget tree');
    return scope!;
  }

  @override
  bool updateShouldNotify(AppScope oldWidget) => api != oldWidget.api || player != oldWidget.player;
}
