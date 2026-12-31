import 'dart:math';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';

import '../api/netease_client.dart' show kQualityLabels;
import '../app_scope.dart';
import '../audio/audio_store.dart';
import '../models.dart';
import '../player/player_controller.dart';
import '../theme.dart';
import '../widgets/common.dart';
import '../widgets/meilox_ui.dart';
import '../widgets/mini_player.dart';

/// 打开系统文件选择器并导入本地音乐，返回成功导入的数量。
Future<int> pickAndImportLocalMusic(BuildContext context) async {
  final store = AppScope.of(context).store;
  if (!store.ready) {
    showToast(context, '当前设备不支持本地保存');
    return 0;
  }
  List<PlatformFile> files;
  try {
    files = await FilePicker.pickFiles(
      dialogTitle: '选择本地音乐',
      type: FileType.custom,
      allowedExtensions: AudioStore.localAudioExtensions,
    );
  } catch (e) {
    if (context.mounted) showToast(context, '无法打开文件选择器');
    return 0;
  }
  if (files.isEmpty) return 0;
  if (context.mounted) {
    showToast(context, '正在导入 ${files.length} 个文件…');
  }
  var ok = 0;
  for (final f in files) {
    final path = f.path;
    AudioEntry? entry;
    try {
      entry = await store.addLocalMusic(
        fileName: f.name,
        sourcePath: path,
        byteStream: path == null ? f.readAsByteStream() : null,
      );
    } catch (_) {
      entry = null;
    }
    if (entry != null) ok++;
  }
  if (context.mounted) {
    if (ok == files.length) {
      showToast(context, '已添加 $ok 首本地音乐');
    } else if (ok > 0) {
      showToast(context, '已添加 $ok 首，${files.length - ok} 首导入失败');
    } else {
      showToast(context, '导入失败，请确认文件为常见音频格式');
    }
  }
  return ok;
}

/// 长按已下载列表里的歌曲：删除本地文件 / 移出已下载音乐列表。
Future<void> showOfflineEntryActions(
  BuildContext context,
  AudioEntry entry,
) async {
  final store = AppScope.of(context).store;
  final action = await showModalBottomSheet<String>(
    context: context,
    backgroundColor: Colors.transparent,
    builder: (_) => _OfflineActionSheet(entry: entry),
  );
  if (action == null || !context.mounted) return;
  if (action == 'remove') {
    await store.removeFromOfflineList(entry.songId);
    if (context.mounted) {
      showToast(
        context,
        entry.local ? '已移出列表，设备上的原始文件不受影响' : '已移出已下载列表，文件保留为普通缓存',
      );
    }
    return;
  }
  if (action == 'delete') {
    final isLocal = entry.local;
    final sure = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(isLocal ? '删除本地文件' : '删除本地文件'),
        content: Text(
          isLocal
              ? '将删除应用内保存的《${entry.name}》音频副本并移出列表，设备上的原始文件不受影响。'
              : '将删除《${entry.name}》的离线音频文件并移出已下载列表，再次播放时会重新在线加载。',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(false),
            child: Text(
              '取消',
              style: TextStyle(color: mText2, fontWeight: FontWeight.w500),
            ),
          ),
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(true),
            child: Text(
              '删除',
              style: TextStyle(color: mAccent, fontWeight: FontWeight.w600),
            ),
          ),
        ],
      ),
    );
    if (sure != true || !context.mounted) return;
    final removed = await store.deleteOfflineEntry(entry.songId);
    if (context.mounted) {
      showToast(context, removed ? '已删除本地文件' : '没有可删除的本地文件');
    }
  }
}

/// 已下载音乐列表（下载的在线歌曲 + 本地导入的音乐），返回可直接放入
/// `CustomScrollView` 的 sliver；嵌入媒体库「已下载」分段或独立页面使用。
Widget buildOfflineMusicSliver({
  required BuildContext context,
  required AudioStore store,
  required PlayerController player,
  bool showTitle = true,
}) {
  return ListenableBuilder(
    listenable: store,
    builder: (context, _) {
      watchAppTheme(context);
      final entries = store.offlineEntries;
      final songs = entries
          .map((e) => e.toSong())
          .toList(growable: false);
      final totalBytes = store.downloadBytes + store.localBytes;
      return SliverMainAxisGroup(
        slivers: [
          SliverToBoxAdapter(
            child: _OfflineHeader(
              showTitle: showTitle,
              count: entries.length,
              totalBytes: totalBytes,
              localCount: store.localCount,
              onImport: () => pickAndImportLocalMusic(context),
              onPlayAll: entries.isEmpty
                  ? null
                  : () {
                      if (player.shuffle) player.toggleShuffle();
                      player.playQueue(songs);
                      showToast(context, '开始播放已下载音乐');
                    },
              onShuffle: entries.isEmpty
                  ? null
                  : () {
                      if (!player.shuffle) player.toggleShuffle();
                      player.playQueue(
                        songs,
                        start: Random().nextInt(songs.length),
                      );
                      showToast(context, '随机播放已下载音乐');
                    },
            ),
          ),
          if (entries.isEmpty)
            SliverToBoxAdapter(
              child: Padding(
                padding: const EdgeInsets.only(top: 8, bottom: 8),
                child: MeiloXEmpty(
                  icon: Icons.download_done_rounded,
                  title: '还没有已下载的音乐',
                  desc: '在播放页下载歌曲，或点击上方「添加本地音乐」\n导入设备里的音频文件',
                  action: AppButton(
                    label: '添加本地音乐',
                    icon: Icons.add_rounded,
                    small: true,
                    onTap: () => pickAndImportLocalMusic(context),
                  ),
                ),
              ),
            )
          else
            SliverList.builder(
              itemCount: entries.length,
              itemBuilder: (_, i) {
                final e = entries[i];
                return _OfflineTile(
                  entry: e,
                  player: player,
                  onTap: () => player.playQueue(songs, start: i),
                  onLongPress: () => showOfflineEntryActions(context, e),
                );
              },
            ),
        ],
      );
    },
  );
}

class _OfflineHeader extends StatelessWidget {
  const _OfflineHeader({
    required this.showTitle,
    required this.count,
    required this.totalBytes,
    required this.localCount,
    required this.onImport,
    required this.onPlayAll,
    required this.onShuffle,
  });

  final bool showTitle;
  final int count;
  final int totalBytes;
  final int localCount;
  final VoidCallback onImport;
  final VoidCallback? onPlayAll;
  final VoidCallback? onShuffle;

  @override
  Widget build(BuildContext context) {
    watchAppTheme(context);
    final summary = StringBuffer('共 $count 首 · ${fmtBytes(totalBytes)}');
    if (localCount > 0) summary.write(' · 本地导入 $localCount 首');
    return Padding(
      padding: EdgeInsets.fromLTRB(16, showTitle ? 12 : 4, 16, 6),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.center,
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    if (showTitle) ...[
                      Text(
                        '已下载音乐',
                        style: TextStyle(
                          fontSize: 20,
                          fontWeight: FontWeight.w700,
                          letterSpacing: -0.3,
                          color: mText,
                        ),
                      ),
                      const SizedBox(height: 4),
                    ],
                    Text(
                      summary.toString(),
                      style: TextStyle(fontSize: 12.5, color: mText2),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 10),
              AppButton(
                label: '添加本地音乐',
                icon: Icons.add_rounded,
                small: true,
                onTap: onImport,
              ),
            ],
          ),
          const SizedBox(height: 10),
          Row(
            children: [
              AppButton(
                label: '播放全部',
                icon: Icons.play_arrow_rounded,
                small: true,
                primary: false,
                onTap: onPlayAll,
              ),
              const SizedBox(width: 8),
              AppButton(
                label: '随机播放',
                icon: Icons.shuffle_rounded,
                small: true,
                primary: false,
                onTap: onShuffle,
              ),
              const Spacer(),
              Flexible(
                child: Text(
                  '长按歌曲可管理',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(fontSize: 11.5, color: mText3),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

class _OfflineTile extends StatelessWidget {
  const _OfflineTile({
    required this.entry,
    required this.player,
    required this.onTap,
    required this.onLongPress,
  });

  final AudioEntry entry;
  final PlayerController player;
  final VoidCallback onTap;
  final VoidCallback onLongPress;

  String _qualityText(String q) {
    if (q == 'local') return '本地音乐';
    return kQualityLabels[q] ?? (q.isEmpty ? '已下载' : q);
  }

  @override
  Widget build(BuildContext context) {
    watchAppTheme(context);
    final meta =
        '${_qualityText(entry.quality)} · ${fmtBytes(entry.sizeBytes)}';
    final sub = entry.artists.isEmpty ? '未知歌手' : entry.artists;
    return ValueListenableBuilder<Song?>(
      valueListenable: player.currentListenable,
      builder: (context, cur, _) {
        final isCurrent = cur?.id == entry.songId;
        return InkWell(
          onTap: onTap,
          onLongPress: onLongPress,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 7),
            child: Row(
              children: [
                entry.cover.isNotEmpty
                    ? NetImage(
                        url: entry.cover,
                        width: 46,
                        height: 46,
                        radius: 6,
                        requestSize: 120,
                      )
                    : Container(
                        width: 46,
                        height: 46,
                        decoration: BoxDecoration(
                          borderRadius: BorderRadius.circular(6),
                          gradient: const LinearGradient(
                            begin: Alignment.topLeft,
                            end: Alignment.bottomRight,
                            colors: [Color(0xFFFC4A3B), Color(0xFFD92D22)],
                          ),
                        ),
                        alignment: Alignment.center,
                        child: const Icon(
                          Icons.music_note_rounded,
                          color: Colors.white,
                          size: 22,
                        ),
                      ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(
                        entry.name.isEmpty ? '未知歌曲' : entry.name,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 15.5,
                          fontWeight: FontWeight.w500,
                          color: isCurrent ? mAccent : mText,
                          height: 1.25,
                        ),
                      ),
                      const SizedBox(height: 2),
                      Text(
                        sub,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 13,
                          color: mText2,
                          height: 1.25,
                        ),
                      ),
                      const SizedBox(height: 1),
                      Text(
                        meta,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 11.5,
                          color: mText3,
                          height: 1.25,
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(width: 8),
                Text(
                  entry.durationMs > 0
                      ? fmtDuration(entry.durationMs)
                      : '--:--',
                  style: TextStyle(
                    fontSize: 12.5,
                    color: mText2,
                    fontFeatures: const [FontFeature.tabularFigures()],
                  ),
                ),
              ],
            ),
          ),
        );
      },
    );
  }
}

class _OfflineActionSheet extends StatelessWidget {
  const _OfflineActionSheet({required this.entry});

  final AudioEntry entry;

  @override
  Widget build(BuildContext context) {
    watchAppTheme(context);
    final bottom = MediaQuery.of(context).padding.bottom;
    final isLocal = entry.local;
    return Container(
      decoration: BoxDecoration(
        color: mGrouped,
        borderRadius: const BorderRadius.vertical(top: Radius.circular(24)),
      ),
      padding: EdgeInsets.only(bottom: bottom + 14),
      child: SafeArea(
        top: false,
        bottom: false,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const SizedBox(height: 8),
            Container(
              width: 40,
              height: 4.5,
              decoration: BoxDecoration(
                color: mText3,
                borderRadius: BorderRadius.circular(4),
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(24, 14, 24, 12),
              child: Column(
                children: [
                  Text(
                    entry.name.isEmpty ? '未知歌曲' : entry.name,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 16,
                      fontWeight: FontWeight.w700,
                      color: mText,
                    ),
                  ),
                  const SizedBox(height: 3),
                  Text(
                    isLocal ? '本地音乐' : '已下载',
                    style: TextStyle(fontSize: 12.5, color: mText2),
                  ),
                ],
              ),
            ),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16),
              child: DecoratedBox(
                decoration: BoxDecoration(
                  color: mCard,
                  borderRadius: BorderRadius.circular(18),
                ),
                child: ClipRRect(
                  borderRadius: BorderRadius.circular(18),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      _ActionItem(
                        icon: Icons.playlist_remove_rounded,
                        title: '移出已下载音乐列表',
                        desc: isLocal
                            ? '从列表移除，不影响设备上的原始文件'
                            : '文件保留为普通缓存，仍可离线播放',
                        color: mText,
                        onTap: () => Navigator.of(context).pop('remove'),
                      ),
                      Padding(
                        padding: const EdgeInsets.only(left: 58),
                        child: Container(height: 0.5, color: mSeparator),
                      ),
                      _ActionItem(
                        icon: Icons.delete_outline_rounded,
                        title: '删除本地文件',
                        desc: isLocal
                            ? '删除应用内保存的副本并移出列表'
                            : '删除离线音频文件并移出已下载列表',
                        color: mAccent,
                        onTap: () => Navigator.of(context).pop('delete'),
                      ),
                    ],
                  ),
                ),
              ),
            ),
            const SizedBox(height: 10),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16),
              child: SizedBox(
                width: double.infinity,
                child: AppButton(
                  label: '取消',
                  primary: false,
                  onTap: () => Navigator.of(context).pop(),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _ActionItem extends StatelessWidget {
  const _ActionItem({
    required this.icon,
    required this.title,
    required this.desc,
    required this.color,
    required this.onTap,
  });

  final IconData icon;
  final String title;
  final String desc;
  final Color color;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    watchAppTheme(context);
    return InkWell(
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(18, 13, 18, 13),
        child: Row(
          children: [
            Icon(icon, size: 23, color: color == mText ? mAccent : color),
            const SizedBox(width: 16),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    title,
                    style: TextStyle(
                      fontSize: 16,
                      fontWeight: FontWeight.w500,
                      color: color,
                    ),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    desc,
                    style: TextStyle(fontSize: 12, color: mText2),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// 独立的「已下载音乐」页（未登录时从媒体库进入）。
class OfflineMusicPage extends StatefulWidget {
  const OfflineMusicPage({super.key});

  @override
  State<OfflineMusicPage> createState() => _OfflineMusicPageState();
}

class _OfflineMusicPageState extends State<OfflineMusicPage> {
  final ScrollController _scroll = ScrollController();

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    watchAppTheme(context);
    final scope = AppScope.of(context);
    return Scaffold(
      backgroundColor: mBg,
      extendBody: true,
      bottomNavigationBar: const MiniPlayer(safeBottom: true),
      body: CustomScrollView(
        controller: _scroll,
        physics: const AlwaysScrollableScrollPhysics(
          parent: BouncingScrollPhysics(),
        ),
        slivers: [
          MeiloXSliverHeader(
            title: '已下载音乐',
            controller: _scroll,
            showBack: true,
            expandedHeight: 108,
          ),
          buildOfflineMusicSliver(
            context: context,
            store: scope.store,
            player: scope.player,
          ),
          SliverToBoxAdapter(
            child: SizedBox(height: 110 + MeiloX.bottomInset(context)),
          ),
        ],
      ),
    );
  }
}
