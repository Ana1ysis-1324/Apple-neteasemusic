import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../api/netease_client.dart';
import '../app_scope.dart';
import '../audio/audio_store.dart';
import '../models.dart';
import '../player/player_controller.dart';
import '../theme.dart';
import 'common.dart';
import 'quality_sheet.dart';

/// 播放页「更多操作」弹层（样式参考 MeiloX：浅灰底 + 顶部圆形按钮 + 白色圆角卡片列表）。
Future<void> showNowPlayingActions(
  BuildContext context, {
  required Song song,
  VoidCallback? onOpenQueue,
}) {
  final scope = AppScope.of(context);
  return showModalBottomSheet<void>(
    context: context,
    backgroundColor: Colors.transparent,
    isScrollControlled: true,
    barrierColor: const Color(0x52000000),
    // 播放页处于固定的深色主题下，弹层与弹窗统一改用当前应用外观主题。
    builder: (_) => Theme(
      data: buildMeiloXTheme(),
      child: _MoreActionsSheet(
        pageContext: context,
        song: song,
        api: scope.api,
        player: scope.player,
        store: scope.store,
        onOpenQueue: onOpenQueue,
      ),
    ),
  );
}

class _MoreActionsSheet extends StatefulWidget {
  const _MoreActionsSheet({
    required this.pageContext,
    required this.song,
    required this.api,
    required this.player,
    required this.store,
    this.onOpenQueue,
  });

  final BuildContext pageContext;
  final Song song;
  final NetEaseClient api;
  final PlayerController player;
  final AudioStore store;
  final VoidCallback? onOpenQueue;

  @override
  State<_MoreActionsSheet> createState() => _MoreActionsSheetState();
}

class _MoreActionsSheetState extends State<_MoreActionsSheet> {
  late final Listenable _listenable = Listenable.merge([
    widget.player,
    widget.store,
  ]);

  void _toast(String msg) => widget.store.onToast?.call(msg);

  Future<bool?> _confirm(String title, String content, String action) {
    return showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(title),
        content: Text(content, style: const TextStyle(height: 1.45)),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(false),
            child: Text('取消', style: TextStyle(color: mText2)),
          ),
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(true),
            child: Text(
              action,
              style: TextStyle(color: mAccent, fontWeight: FontWeight.w600),
            ),
          ),
        ],
      ),
    );
  }

  void _openQueue() {
    final cb = widget.onOpenQueue;
    Navigator.of(context).pop();
    cb?.call();
  }

  /* ---------------------------- 添加到歌单 ---------------------------- */

  Future<void> _addToPlaylist() async {
    if (widget.song.id <= 0) {
      Navigator.of(context).pop();
      _toast('本地音乐暂不支持添加到歌单');
      return;
    }
    final api = widget.api;
    if (!api.isLoggedIn) {
      Navigator.of(context).pop();
      _toast('请先登录后再添加到歌单');
      return;
    }
    final uid = api.profile?.userId ?? 0;
    if (uid <= 0) {
      Navigator.of(context).pop();
      _toast('账号信息加载中，请稍后再试');
      return;
    }
    final picked = await showModalBottomSheet<Playlist>(
      context: context,
      backgroundColor: Colors.transparent,
      isScrollControlled: true,
      builder: (_) => Theme(
        data: buildMeiloXTheme(),
        child: _PlaylistPickerSheet(api: api, uid: uid),
      ),
    );
    if (picked == null || !mounted) return;
    Navigator.of(context).pop();
    final song = widget.song;
    try {
      await api.addSongToPlaylist(picked.id, song.id);
      _toast('已添加到「${picked.name}」');
    } catch (e) {
      _toast(e is ApiException ? e.message : '添加到歌单失败，请稍后重试');
    }
  }

  /* ---------------------------- 下载 ---------------------------- */

  Future<void> _onDownloadTap() async {
    final store = widget.store;
    final song = widget.song;
    if (song.id <= 0) {
      _toast('本地音乐已保存在设备中，无需下载');
      return;
    }
    if (store.isDownloaded(song.id)) {
      final sure = await _confirm(
        '删除下载',
        '将删除《${song.name}》的离线文件，再次播放时会重新在线加载。',
        '删除',
      );
      if (sure != true || !mounted) return;
      await store.deleteDownload(song.id);
      _toast('已删除《${song.name}》的下载');
      return;
    }
    if (store.isDownloading(song.id)) {
      final p = store.downloadProgress(song.id);
      _toast(
        p != null && p > 0
            ? '《${song.name}》正在下载 ${(p * 100).clamp(0, 100).round()}%'
            : '《${song.name}》正在下载中…',
      );
      return;
    }
    final pageCtx = widget.pageContext;
    Navigator.of(context).pop();
    final quality = await showQualityPickerSheet(
      pageCtx,
      title: '选择下载音质',
      note: '受会员或版权限制时会自动降级到可下载的音质',
    );
    if (quality == null) return;
    unawaited(store.downloadSong(song, quality: quality));
  }

  /* ---------------------------- 分享 / 信息 / 删除 ---------------------------- */

  Future<void> _share() async {
    final s = widget.song;
    if (s.id <= 0) {
      await Clipboard.setData(
        ClipboardData(text: '《${s.name}》- ${s.artistsText}'),
      );
      if (!mounted) return;
      Navigator.of(context).pop();
      _toast('已复制歌曲信息，可粘贴分享');
      return;
    }
    final link = 'https://music.163.com/song?id=${s.id}';
    await Clipboard.setData(
      ClipboardData(text: '《${s.name}》- ${s.artistsText} $link'),
    );
    if (!mounted) return;
    Navigator.of(context).pop();
    _toast('已复制歌曲链接，可粘贴分享');
  }

  Future<void> _showInfo() async {
    final s = widget.song;
    final store = widget.store;
    final local = store.findLocal(s.id);
    final status = s.id <= 0
        ? '本地导入（离线可播）'
        : store.isDownloaded(s.id)
        ? '已下载（离线可播）'
        : (local != null ? '已缓存（离线可播）' : '未缓存（播放时自动缓存）');
    await showDialog<void>(
      context: context,
      builder: (ctx) => Theme(
        data: buildMeiloXTheme(),
        child: AlertDialog(
          title: const Text('歌曲信息'),
          content: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                _InfoRow('歌名', s.name),
                _InfoRow('歌手', s.artistsText),
                _InfoRow('专辑', s.album.name.isEmpty ? '未知专辑' : s.album.name),
                _InfoRow(
                  '时长',
                  fmtDuration(s.duration).isEmpty
                      ? '未知'
                      : fmtDuration(s.duration),
                ),
                _InfoRow('歌曲 ID', s.id <= 0 ? '本地音乐' : '${s.id}'),
                _InfoRow('本地文件', status),
                if (local != null) _InfoRow('占用空间', fmtBytes(local.sizeBytes)),
                if (local != null && local.quality.isNotEmpty)
                  _InfoRow(
                    '音质',
                    kQualityLabels[local.quality] ?? local.quality,
                  ),
                if (local != null) _InfoRow('播放次数', '${local.playCount} 次'),
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(ctx).pop(),
              child: Text(
                '知道了',
                style: TextStyle(color: mAccent, fontWeight: FontWeight.w600),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Future<void> _deleteLocal() async {
    final song = widget.song;
    final sure = await _confirm(
      '删除本地文件',
      song.id <= 0
          ? '将删除应用内保存的《${song.name}》副本，设备上其他位置的原文件不受影响。'
          : '将删除《${song.name}》的本地下载 / 缓存文件，再次播放时会重新在线加载。',
      '删除',
    );
    if (sure != true || !mounted) return;
    final removed = await widget.store.deleteLocal(song.id);
    if (!mounted) return;
    Navigator.of(context).pop();
    _toast(removed ? '已删除本地文件' : '没有可删除的本地文件');
  }

  @override
  Widget build(BuildContext context) {
    watchAppTheme(context);
    final bottom = MediaQuery.of(context).padding.bottom;
    final song = widget.song;
    return Container(
      decoration: BoxDecoration(
        color: mGrouped,
        borderRadius: BorderRadius.vertical(top: Radius.circular(28)),
      ),
      padding: EdgeInsets.only(bottom: bottom + 16),
      child: SafeArea(
        top: false,
        bottom: false,
        child: ListenableBuilder(
          listenable: _listenable,
          builder: (context, _) {
            final player = widget.player;
            final store = widget.store;
            final isLocalSong = song.id <= 0;
            final liked = player.isLiked(song.id);
            final downloaded = store.isDownloaded(song.id);
            final downloading = store.isDownloading(song.id);
            final progress = store.downloadProgress(song.id);
            final hasLocal = store.findLocal(song.id) != null;
            String? dlTrailing;
            if (downloading) {
              dlTrailing = (progress != null && progress > 0)
                  ? '${(progress * 100).clamp(0, 100).round()}%'
                  : '下载中';
            } else if (downloaded) {
              dlTrailing = '已下载';
            }

            return Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                const SizedBox(height: 8),
                _handle(),
                const SizedBox(height: 12),
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 16),
                  child: Row(
                    children: [
                      _RoundButton(
                        icon: Icons.queue_music_rounded,
                        tooltip: '播放队列',
                        onTap: _openQueue,
                      ),
                      Expanded(
                        child: Text(
                          '更多操作',
                          textAlign: TextAlign.center,
                          style: TextStyle(
                            fontSize: 18,
                            fontWeight: FontWeight.w700,
                            color: mText,
                            letterSpacing: -0.2,
                          ),
                        ),
                      ),
                      _RoundButton(
                        icon: liked
                            ? Icons.favorite_rounded
                            : Icons.favorite_border_rounded,
                        iconColor: liked ? mAccent : mText,
                        tooltip: liked ? '取消喜欢' : '喜欢',
                        onTap: player.toggleLike,
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 12),
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 16),
                  child: DecoratedBox(
                    decoration: BoxDecoration(
                      color: mCard,
                      borderRadius: BorderRadius.circular(20),
                    ),
                    child: ClipRRect(
                      borderRadius: BorderRadius.circular(20),
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          _ActionRow(
                            icon: Icons.playlist_add_rounded,
                            label: '添加到歌单',
                            onTap: _addToPlaylist,
                          ),
                          _rowDivider(),
                          _ActionRow(
                            icon: Icons.queue_music_rounded,
                            label: '查看播放队列',
                            onTap: _openQueue,
                          ),
                          _rowDivider(),
                          if (!isLocalSong) ...[
                            _ActionRow(
                              icon: downloaded
                                  ? Icons.download_done_rounded
                                  : Icons.download_rounded,
                              label: '下载',
                              trailing: dlTrailing,
                              onTap: _onDownloadTap,
                            ),
                            _rowDivider(),
                          ],
                          _ActionRow(
                            icon: Icons.ios_share_rounded,
                            label: '分享',
                            onTap: _share,
                          ),
                          _rowDivider(),
                          _ActionRow(
                            icon: Icons.info_outline_rounded,
                            label: '歌曲信息',
                            onTap: _showInfo,
                          ),
                          if (hasLocal) ...[
                            _rowDivider(),
                            _ActionRow(
                              icon: Icons.delete_outline_rounded,
                              label: '删除',
                              onTap: _deleteLocal,
                            ),
                          ],
                        ],
                      ),
                    ),
                  ),
                ),
              ],
            );
          },
        ),
      ),
    );
  }

  Widget _handle() => Container(
    width: 40,
    height: 4.5,
    decoration: BoxDecoration(
      color: mText3,
      borderRadius: BorderRadius.circular(4),
    ),
  );

  Widget _rowDivider() => Padding(
    padding: const EdgeInsets.only(left: 58),
    child: Container(height: 0.5, color: mSeparator),
  );
}

class _RoundButton extends StatelessWidget {
  const _RoundButton({
    required this.icon,
    required this.onTap,
    this.iconColor,
    this.tooltip,
  });

  final IconData icon;
  final VoidCallback onTap;
  final Color? iconColor;
  final String? tooltip;

  @override
  Widget build(BuildContext context) {
    watchAppTheme(context);
    Widget btn = GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: onTap,
      child: Container(
        width: 44,
        height: 44,
        decoration: BoxDecoration(
          color: mCard,
          shape: BoxShape.circle,
          boxShadow: [
            BoxShadow(
              color: Colors.black.withValues(alpha: 0.06),
              blurRadius: 10,
              offset: const Offset(0, 2),
            ),
          ],
        ),
        alignment: Alignment.center,
        child: Icon(icon, size: 22, color: iconColor ?? mText),
      ),
    );
    if (tooltip != null) btn = Tooltip(message: tooltip!, child: btn);
    return btn;
  }
}

class _ActionRow extends StatelessWidget {
  const _ActionRow({
    required this.icon,
    required this.label,
    required this.onTap,
    this.trailing,
  });

  final IconData icon;
  final String label;
  final VoidCallback onTap;
  final String? trailing;

  @override
  Widget build(BuildContext context) {
    watchAppTheme(context);
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: onTap,
      child: SizedBox(
        height: 56,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 18),
          child: Row(
            children: [
              Icon(icon, size: 23, color: mAccent),
              const SizedBox(width: 16),
              Expanded(
                child: Text(
                  label,
                  style: TextStyle(
                    fontSize: 16.5,
                    fontWeight: FontWeight.w400,
                    color: mText,
                  ),
                ),
              ),
              if (trailing != null) ...[
                Text(
                  trailing!,
                  style: TextStyle(fontSize: 13.5, color: mText2),
                ),
                const SizedBox(width: 2),
              ],
              Icon(Icons.chevron_right_rounded, size: 22, color: mText3),
            ],
          ),
        ),
      ),
    );
  }
}

class _InfoRow extends StatelessWidget {
  const _InfoRow(this.label, this.value);

  final String label;
  final String value;

  @override
  Widget build(BuildContext context) {
    watchAppTheme(context);
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 5),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(
            width: 76,
            child: Text(label, style: TextStyle(fontSize: 13.5, color: mText2)),
          ),
          Expanded(
            child: Text(
              value,
              style: TextStyle(fontSize: 13.5, color: mText, height: 1.35),
            ),
          ),
        ],
      ),
    );
  }
}

/// 添加到歌单：列出当前账号创建的歌单（不含「我喜欢的音乐」）。
class _PlaylistPickerSheet extends StatefulWidget {
  const _PlaylistPickerSheet({required this.api, required this.uid});

  final NetEaseClient api;
  final int uid;

  @override
  State<_PlaylistPickerSheet> createState() => _PlaylistPickerSheetState();
}

class _PlaylistPickerSheetState extends State<_PlaylistPickerSheet> {
  bool _loading = true;
  String? _error;
  List<Playlist> _items = const [];

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      final all = await widget.api.userPlaylist(widget.uid);
      final mine = all
          .where(
            (p) =>
                !p.isLikedPlaylist &&
                (p.ownerId == widget.uid || p.creatorId == widget.uid),
          )
          .toList();
      if (!mounted) return;
      setState(() {
        _items = mine;
        _loading = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _error = e is ApiException ? e.message : '加载歌单失败';
        _loading = false;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    watchAppTheme(context);
    final maxH = MediaQuery.of(context).size.height * 0.62;
    final bottom = MediaQuery.of(context).padding.bottom;
    return Container(
      constraints: BoxConstraints(maxHeight: maxH),
      decoration: BoxDecoration(
        color: mGrouped,
        borderRadius: BorderRadius.vertical(top: Radius.circular(28)),
      ),
      padding: EdgeInsets.only(bottom: bottom + 12),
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
              padding: EdgeInsets.fromLTRB(20, 14, 20, 10),
              child: Text(
                '添加到歌单',
                style: TextStyle(
                  fontSize: 18,
                  fontWeight: FontWeight.w700,
                  color: mText,
                ),
              ),
            ),
            Flexible(child: _body()),
          ],
        ),
      ),
    );
  }

  Widget _body() {
    if (_loading) {
      return const Padding(
        padding: EdgeInsets.symmetric(vertical: 40),
        child: Center(
          child: SizedBox(
            width: 24,
            height: 24,
            child: CircularProgressIndicator(strokeWidth: 2.4),
          ),
        ),
      );
    }
    if (_error != null) {
      return Padding(
        padding: const EdgeInsets.symmetric(vertical: 32),
        child: Text(
          _error!,
          textAlign: TextAlign.center,
          style: TextStyle(fontSize: 14, color: mText2),
        ),
      );
    }
    if (_items.isEmpty) {
      return Padding(
        padding: EdgeInsets.symmetric(vertical: 32),
        child: Text(
          '还没有创建的歌单，先去网易云音乐创建吧',
          textAlign: TextAlign.center,
          style: TextStyle(fontSize: 14, color: mText2),
        ),
      );
    }
    return ListView.separated(
      shrinkWrap: true,
      padding: const EdgeInsets.fromLTRB(16, 2, 16, 6),
      physics: const BouncingScrollPhysics(),
      itemCount: _items.length,
      separatorBuilder: (_, _) => const SizedBox(height: 8),
      itemBuilder: (context, i) {
        final p = _items[i];
        return GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: () => Navigator.of(context).pop(p),
          child: Container(
            decoration: BoxDecoration(
              color: mCard,
              borderRadius: BorderRadius.circular(14),
            ),
            padding: const EdgeInsets.all(10),
            child: Row(
              children: [
                NetImage(
                  url: p.cover,
                  width: 46,
                  height: 46,
                  radius: 8,
                  requestSize: 160,
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        p.name,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 15,
                          fontWeight: FontWeight.w500,
                          color: mText,
                        ),
                      ),
                      const SizedBox(height: 2),
                      Text(
                        '${p.trackCount} 首',
                        style: TextStyle(fontSize: 12.5, color: mText2),
                      ),
                    ],
                  ),
                ),
                Icon(Icons.chevron_right_rounded, size: 22, color: mText3),
              ],
            ),
          ),
        );
      },
    );
  }
}
