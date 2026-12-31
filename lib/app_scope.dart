import 'package:flutter/widgets.dart';

import 'api/netease_client.dart';
import 'audio/audio_store.dart';
import 'audio/listen_store.dart';
import 'player/player_controller.dart';

/// 全局依赖注入：接口客户端 + 播放器 + 本地缓存 / 下载管理 + 本地听歌统计
class AppScope extends InheritedWidget {
  const AppScope({
    super.key,
    required this.api,
    required this.player,
    required this.store,
    required this.listenStore,
    required super.child,
  });

  final NetEaseClient api;
  final PlayerController player;
  final AudioStore store;
  final ListenStore listenStore;

  static AppScope of(BuildContext context) {
    final scope = context.dependOnInheritedWidgetOfExactType<AppScope>();
    assert(scope != null, 'AppScope not found in widget tree');
    return scope!;
  }

  @override
  bool updateShouldNotify(AppScope oldWidget) =>
      api != oldWidget.api ||
      player != oldWidget.player ||
      store != oldWidget.store ||
      listenStore != oldWidget.listenStore;
}
