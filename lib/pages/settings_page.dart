import 'dart:io' show Platform;

import 'package:flutter/material.dart';

import '../api/netease_client.dart';
import '../app_scope.dart';
import '../audio/audio_store.dart';
import '../models.dart';
import '../player/live_activity.dart';
import '../player/player_controller.dart';
import '../theme.dart';
import '../widgets/common.dart';
import '../widgets/meilox_ui.dart';
import '../widgets/quality_sheet.dart';
import 'equalizer_page.dart';
import 'login_sheet.dart';

/// MeiloX 风格的设置页：分组卡片列表（账号 / 音源 / 关于）。
class SettingsPage extends StatefulWidget {
  const SettingsPage({super.key, this.isTab = false});

  final bool isTab;

  @override
  State<SettingsPage> createState() => _SettingsPageState();
}

class _SettingsPageState extends State<SettingsPage> {
  late TextEditingController _urlCtrl;
  bool _inited = false;
  bool _fallback = true;
  bool _saving = false;
  Listenable? _listenable;
  final ScrollController _scroll = ScrollController();

  @override
  void dispose() {
    _scroll.dispose();
    _urlCtrl.dispose();
    super.dispose();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final scope = AppScope.of(context);
    _listenable ??= Listenable.merge([scope.api, scope.store]);
    if (!_inited) {
      final api = scope.api;
      _fallback = api.fallbackEnabled;
      _urlCtrl = TextEditingController(text: api.resolverUrl);
      _inited = true;
    }
  }

  Future<void> _toggleFallback(bool v) async {
    final api = AppScope.of(context).api;
    setState(() => _fallback = v);
    try {
      await api.updateSettings(fallback: v);
      if (mounted) showToast(context, v ? '已开启备用解析音源' : '已关闭备用解析音源');
    } catch (_) {}
  }

  Future<void> _saveUrl() async {
    final api = AppScope.of(context).api;
    FocusScope.of(context).unfocus();
    setState(() => _saving = true);
    try {
      await api.updateSettings(resolverUrl: _urlCtrl.text);
      if (mounted) showToast(context, '解析服务地址已保存');
    } catch (e) {
      if (mounted) showToast(context, e is ApiException ? e.message : '保存失败');
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  Future<void> _setSetting({
    bool? smartTransition,
    bool? fadeEnabled,
    bool? mixWithOtherApps,
    String? wifiQuality,
    String? cellularQuality,
  }) async {
    final api = AppScope.of(context).api;
    try {
      await api.updateSettings(
        smartTransition: smartTransition,
        fadeEnabled: fadeEnabled,
        mixWithOtherApps: mixWithOtherApps,
        wifiQuality: wifiQuality,
        cellularQuality: cellularQuality,
      );
      if (mounted) setState(() {});
    } catch (e) {
      if (mounted) showToast(context, e is ApiException ? e.message : '设置失败');
    }
  }

  Future<void> _pickQuality({required bool wifi}) async {
    final api = AppScope.of(context).api;
    final current = wifi ? api.wifiQuality : api.cellularQuality;
    final picked = await showQualityPickerSheet(
      context,
      title: wifi ? 'WiFi 下默认音质' : '使用流量时默认音质',
      current: current,
    );
    if (picked == null || picked == current) return;
    await _setSetting(
      wifiQuality: wifi ? picked : null,
      cellularQuality: wifi ? null : picked,
    );
    if (mounted) {
      showToast(context, '已切换为「${kQualityLabels[picked] ?? picked}」');
    }
  }

  Future<void> _pickCacheLimit() async {
    final store = AppScope.of(context).store;
    final picked = await showModalBottomSheet<int>(
      context: context,
      backgroundColor: Colors.transparent,
      isScrollControlled: true,
      builder: (_) => _CacheLimitSheet(
        current: store.maxCachedSongs,
        options: AudioStore.maxCacheOptions,
      ),
    );
    if (picked == null || picked == store.maxCachedSongs) return;
    await store.setMaxCachedSongs(picked);
    if (mounted) {
      showToast(context, '缓存上限已设为 $picked 首，超出后自动删除旧缓存');
    }
  }

  Future<void> _pickThemeMode() async {
    final current = appTheme.mode;
    final picked = await showModalBottomSheet<ThemeMode>(
      context: context,
      backgroundColor: Colors.transparent,
      isScrollControlled: true,
      builder: (_) => Theme(
        data: buildMeiloXTheme(),
        child: _ThemeModeSheet(current: current),
      ),
    );
    if (picked == null || picked == current) return;
    await appTheme.setMode(picked);
  }

  Future<void> _clearCache() async {
    final store = AppScope.of(context).store;
    final count = store.cacheCount;
    if (count == 0) {
      showToast(context, '暂无缓存的歌曲');
      return;
    }
    final sure = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('清除歌曲缓存'),
        content: Text(
          '将删除 $count 首已缓存的歌曲（${fmtBytes(store.cacheBytes)}），'
          '不影响已下载的离线歌曲。',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(false),
            child: Text('取消', style: TextStyle(color: mText2)),
          ),
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(true),
            child: Text(
              '清除',
              style: TextStyle(color: mAccent, fontWeight: FontWeight.w600),
            ),
          ),
        ],
      ),
    );
    if (sure != true) return;
    await store.clearCache();
    if (mounted) showToast(context, '已清除歌曲缓存');
  }

  Future<void> _clearDownloads() async {
    final store = AppScope.of(context).store;
    final count = store.downloadCount;
    if (count == 0) {
      showToast(context, '暂无已下载的歌曲');
      return;
    }
    final sure = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('清除已下载歌曲'),
        content: Text(
          '将删除 $count 首已下载的离线歌曲（${fmtBytes(store.downloadBytes)}），'
          '之后需要重新下载才能离线播放。',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(false),
            child: Text('取消', style: TextStyle(color: mText2)),
          ),
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(true),
            child: Text(
              '清除',
              style: TextStyle(color: mAccent, fontWeight: FontWeight.w600),
            ),
          ),
        ],
      ),
    );
    if (sure != true) return;
    await store.clearDownloads();
    if (mounted) showToast(context, '已清除已下载歌曲');
  }

  Future<void> _login() async {
    final ok = await showLoginSheet(context);
    if (ok == true && mounted) showToast(context, '登录成功');
  }

  Future<void> _logout() async {
    final api = AppScope.of(context).api;
    final sure = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('退出登录'),
        content: const Text('退出后需要重新登录，才能查看你的歌单和每日推荐。'),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(false),
            child: Text('取消', style: TextStyle(color: mText2)),
          ),
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(true),
            child: Text(
              '退出登录',
              style: TextStyle(color: mAccent, fontWeight: FontWeight.w600),
            ),
          ),
        ],
      ),
    );
    if (sure == true) {
      await api.logout();
      if (mounted) {
        showToast(context, '已退出登录');
        setState(() {});
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    watchAppTheme(context);
    final api = AppScope.of(context).api;
    final store = AppScope.of(context).store;
    final player = AppScope.of(context).player;
    return Scaffold(
      backgroundColor: mGrouped,
      body: ListenableBuilder(
        listenable: _listenable ?? api,
        builder: (context, _) {
          return CustomScrollView(
            controller: _scroll,
            physics: const AlwaysScrollableScrollPhysics(
              parent: BouncingScrollPhysics(),
            ),
            slivers: [
              MeiloXSliverHeader(
                title: '设置',
                controller: _scroll,
                showBack: !widget.isTab,
                background: mGrouped,
              ),
              SliverToBoxAdapter(
                child: Center(
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 760),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        _sectionLabel('账号'),
                        _card(
                          child: api.isLoggedIn
                              ? _accountRow(
                                  avatar: api.profile?.avatarUrl ?? '',
                                  title: api.profile?.nickname ?? '已登录',
                                  subtitle: '网易云音乐账号',
                                  trailing: GestureDetector(
                                    behavior: HitTestBehavior.opaque,
                                    onTap: _logout,
                                    child: Padding(
                                      padding: EdgeInsets.symmetric(
                                        horizontal: 4,
                                        vertical: 8,
                                      ),
                                      child: Text(
                                        '退出登录',
                                        style: TextStyle(
                                          fontSize: 14,
                                          fontWeight: FontWeight.w500,
                                          color: mAccent,
                                        ),
                                      ),
                                    ),
                                  ),
                                )
                              : _accountRow(
                                  icon: Icons.person_rounded,
                                  title: '未登录',
                                  subtitle: '登录后可同步歌单与每日推荐',
                                  trailing: GestureDetector(
                                    behavior: HitTestBehavior.opaque,
                                    onTap: _login,
                                    child: Padding(
                                      padding: EdgeInsets.symmetric(
                                        horizontal: 4,
                                        vertical: 8,
                                      ),
                                      child: Text(
                                        '去登录',
                                        style: TextStyle(
                                          fontSize: 14,
                                          fontWeight: FontWeight.w500,
                                          color: mAccent,
                                        ),
                                      ),
                                    ),
                                  ),
                                ),
                        ),
                        _sectionLabel('外观'),
                        _card(
                          child: _SettingValueRow(
                            title: '主题外观',
                            value: appTheme.modeLabel,
                            onTap: _pickThemeMode,
                          ),
                        ),
                        _sectionLabel('播放'),
                        _card(
                          child: Column(
                            children: [
                              _SettingSwitch(
                                title: '智能过渡',
                                desc: '歌曲结尾自动与下一首重叠交叉淡化，过渡更连贯',
                                value: api.smartTransition,
                                onChanged: (v) async {
                                  await _setSetting(smartTransition: v);
                                  if (mounted)
                                    showToast(
                                      context,
                                      v ? '已开启智能过渡' : '已关闭智能过渡',
                                    );
                                },
                              ),
                              const _InsetDivider(),
                              _SettingSwitch(
                                title: '音乐淡入淡出',
                                desc: '开始播放、暂停时音量平滑渐变，不突兀',
                                value: api.fadeEnabled,
                                onChanged: (v) async {
                                  await _setSetting(fadeEnabled: v);
                                  if (mounted)
                                    showToast(
                                      context,
                                      v ? '已开启音乐淡入淡出' : '已关闭音乐淡入淡出',
                                    );
                                },
                              ),
                              const _InsetDivider(),
                              _SettingSwitch(
                                title: '允许与其他应用同时播放',
                                desc: '开启后，其他应用发声时本应用不会自动暂停',
                                value: api.mixWithOtherApps,
                                onChanged: (v) async {
                                  await _setSetting(mixWithOtherApps: v);
                                  if (mounted) {
                                    showToast(
                                      context,
                                      v ? '已允许与其他应用同时播放' : '已关闭，其他应用发声时会自动暂停',
                                    );
                                  }
                                },
                              ),
                              const _InsetDivider(),
                              _SettingValueRow(
                                title: 'WiFi 下默认音质',
                                value:
                                    kQualityLabels[api.wifiQuality] ??
                                    api.wifiQuality,
                                onTap: () => _pickQuality(wifi: true),
                              ),
                              const _InsetDivider(),
                              _SettingValueRow(
                                title: '使用流量时默认音质',
                                value:
                                    kQualityLabels[api.cellularQuality] ??
                                    api.cellularQuality,
                                onTap: () => _pickQuality(wifi: false),
                              ),
                              const _InsetDivider(),
                              _SettingValueRow(
                                title: '均衡器',
                                value: !api.eqEnabled
                                    ? '已关闭'
                                    : (api.eqPreset == 'custom'
                                          ? '自定义'
                                          : eqPresetById(api.eqPreset).name),
                                onTap: () => Navigator.of(context).push(
                                  MaterialPageRoute(
                                    builder: (_) => const EqualizerPage(),
                                  ),
                                ),
                              ),
                              if (player.appVolumeSupported) ...[
                                const _InsetDivider(),
                                _SettingVolumeRow(player: player),
                              ],
                            ],
                          ),
                        ),
                        _sectionLabel('缓存与下载'),
                        _card(
                          child: Column(
                            children: [
                              _SettingValueRow(
                                title: '缓存歌曲数量上限',
                                value: '${store.maxCachedSongs} 首',
                                onTap: _pickCacheLimit,
                              ),
                              const _InsetDivider(),
                              _SettingValueRow(
                                title: '清除歌曲缓存',
                                value:
                                    '${store.cacheCount} 首 · ${fmtBytes(store.cacheBytes)}',
                                onTap: _clearCache,
                              ),
                              const _InsetDivider(),
                              _SettingValueRow(
                                title: '清除已下载歌曲',
                                value:
                                    '${store.downloadCount} 首 · ${fmtBytes(store.downloadBytes)}',
                                onTap: _clearDownloads,
                              ),
                            ],
                          ),
                        ),
                        Padding(
                          padding: EdgeInsets.fromLTRB(20, 8, 20, 0),
                          child: Text(
                            '播放过的歌曲会自动缓存到本地，再次播放无需重新加载。超过数量上限时，先从只听过一次的歌曲开始，按时间从早到晚删除旧缓存；已下载的歌曲不受上限影响。',
                            style: TextStyle(
                              fontSize: 12,
                              color: mText2,
                              height: 1.5,
                            ),
                          ),
                        ),
                        _sectionLabel('音源'),
                        _card(
                          child: Column(
                            children: [
                              Padding(
                                padding: const EdgeInsets.fromLTRB(
                                  16,
                                  10,
                                  8,
                                  10,
                                ),
                                child: Row(
                                  children: [
                                    Expanded(
                                      child: Column(
                                        crossAxisAlignment:
                                            CrossAxisAlignment.start,
                                        children: [
                                          Text(
                                            '备用解析音源',
                                            style: TextStyle(
                                              fontSize: 15.5,
                                              fontWeight: FontWeight.w500,
                                              color: mText,
                                            ),
                                          ),
                                          SizedBox(height: 3),
                                          Text(
                                            '官方接口拿不到地址时，用第三方服务兜底',
                                            style: TextStyle(
                                              fontSize: 12.5,
                                              color: mText2,
                                              height: 1.35,
                                            ),
                                          ),
                                        ],
                                      ),
                                    ),
                                    Switch(
                                      value: _fallback,
                                      onChanged: _toggleFallback,
                                    ),
                                  ],
                                ),
                              ),
                              const _InsetDivider(),
                              Padding(
                                padding: const EdgeInsets.fromLTRB(
                                  16,
                                  12,
                                  16,
                                  14,
                                ),
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Text(
                                      '解析服务地址（Meting 协议，{id} 代表歌曲 ID）',
                                      style: TextStyle(
                                        fontSize: 12.5,
                                        color: mText2,
                                        height: 1.4,
                                      ),
                                    ),
                                    const SizedBox(height: 8),
                                    Opacity(
                                      opacity: _fallback ? 1 : 0.45,
                                      child: TextField(
                                        controller: _urlCtrl,
                                        enabled: _fallback,
                                        style: TextStyle(
                                          fontSize: 13.5,
                                          height: 1.4,
                                          color: mText,
                                        ),
                                        autocorrect: false,
                                        keyboardType: TextInputType.url,
                                        decoration: InputDecoration(
                                          filled: true,
                                          fillColor: mFill,
                                          hintText: 'https://example.com/api?type=url&id={id}',
                                          hintStyle: TextStyle(
                                            color: mText3,
                                            fontSize: 13,
                                          ),
                                          border: OutlineInputBorder(
                                            borderRadius: BorderRadius.circular(
                                              10,
                                            ),
                                            borderSide: BorderSide.none,
                                          ),
                                          enabledBorder: OutlineInputBorder(
                                            borderRadius: BorderRadius.circular(
                                              10,
                                            ),
                                            borderSide: BorderSide.none,
                                          ),
                                          focusedBorder: OutlineInputBorder(
                                            borderRadius: BorderRadius.circular(
                                              10,
                                            ),
                                            borderSide: BorderSide(
                                              color: mAccent,
                                              width: 1,
                                            ),
                                          ),
                                          disabledBorder: OutlineInputBorder(
                                            borderRadius: BorderRadius.circular(
                                              10,
                                            ),
                                            borderSide: BorderSide.none,
                                          ),
                                          contentPadding: const EdgeInsets.all(
                                            12,
                                          ),
                                        ),
                                      ),
                                    ),
                                    const SizedBox(height: 8),
                                    Row(
                                      crossAxisAlignment:
                                          CrossAxisAlignment.end,
                                      children: [
                                        Expanded(
                                          child: Text(
                                            '默认使用 api.injahow.cn 的公共解析服务，也可以换成你自己搭建的地址。只影响官方拿不到地址的歌曲。',
                                            style: TextStyle(
                                              fontSize: 12,
                                              color: mText2,
                                              height: 1.5,
                                            ),
                                          ),
                                        ),
                                        const SizedBox(width: 12),
                                        AppButton(
                                          label: '保存',
                                          small: true,
                                          busy: _saving,
                                          onTap: _saving ? null : _saveUrl,
                                        ),
                                      ],
                                    ),
                                  ],
                                ),
                              ),
                            ],
                          ),
                        ),
                        _sectionLabel('关于'),
                        _card(
                          child: Column(
                            children: [
                              if (Platform.isIOS) ...[
                                _SettingValueRow(
                                  title: '灵动岛歌词诊断',
                                  value: '查看状态',
                                  onTap: _showLiveActivityDiagnostics,
                                ),
                                const _InsetDivider(),
                              ],
                              const _AboutRow('版本', '1.7.1 (33)'),
                              const _InsetDivider(),
                              const _AboutRow('界面风格', 'MeiloX'),
                              const _InsetDivider(),
                              const _AboutRow('音乐来源', '网易云音乐'),
                            ],
                          ),
                        ),
                        Padding(
                          padding: EdgeInsets.fromLTRB(20, 4, 20, 0),
                          child: Text(
                            '本应用为个人学习作品：主界面与播放页参考 MeiloX / Apple Music 风格，音乐数据与账号登录均来自网易云音乐官方网页接口，仅供交流学习使用，请支持正版音乐。',
                            style: TextStyle(
                              fontSize: 12,
                              color: mText2,
                              height: 1.55,
                            ),
                          ),
                        ),
                        SizedBox(height: 32 + MeiloX.bottomInset(context)),
                      ],
                    ),
                  ),
                ),
              ),
            ],
          );
        },
      ),
    );
  }

  /// iOS：查看灵动岛 / 锁屏实时活动的系统授权与运行状态，并可发一张测试卡片。
  Future<void> _showLiveActivityDiagnostics() async {
    final sync = LiveActivitySync.instance;
    var data = <String, dynamic>{};
    String? testResult;
    var loading = true;
    await showDialog<void>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setLocal) {
          Future<void> refresh() async {
            if (sync == null) {
              setLocal(() {
                data = {'error': '同步服务尚未初始化'};
                loading = false;
              });
              return;
            }
            final res = await sync.diagnose();
            if (!ctx.mounted) return;
            setLocal(() {
              data = res;
              loading = false;
            });
          }

          Future<void> runTest() async {
            if (sync == null) return;
            setLocal(() => testResult = '正在请求…');
            final res = await sync.showTestActivity();
            if (!ctx.mounted) return;
            setLocal(
              () => testResult = res['ok'] == true
                  ? '已请求测试卡片：请回到桌面看灵动岛，或锁屏看卡片。若这里显示成功但屏幕没有出现，说明扩展没能被系统加载（多为重签时扩展未签名）。'
                  : '请求失败：${res['error'] ?? '未知错误'}',
            );
            await refresh();
          }

          if (loading && data.isEmpty) {
            WidgetsBinding.instance.addPostFrameCallback((_) {
              if (ctx.mounted) refresh();
            });
          }

          final enabled = data['enabled'] == true;
          final count = data['count'] is int ? data['count'] as int : 0;
          final extFound = data['extensionFound'] == true;
          final lastError = (data['lastError'] as String?) ?? '';
          final states = (data['states'] as String?) ?? '';
          final extVersion = (data['extensionVersion'] as String?) ?? '';
          final mainSupports = data['mainSupports'] == true;
          final mainBundleId = (data['mainBundleId'] as String?) ?? '?';
          final extBundleId = (data['extBundleId'] as String?) ?? '?';
          final mainProfile = (data['mainProfile'] as String?) ?? '?';
          final extProfile = (data['extProfile'] as String?) ?? '?';
          final mainSigned = data['mainSigned'] == true;
          final extSigned = data['extSigned'] == true;
          final extIdOk = extBundleId.startsWith('$mainBundleId.');
          final profileId =
              RegExp(r'id=([^ ]+)').firstMatch(extProfile)?.group(1) ?? '';
          final extProfileOk =
              profileId.endsWith(extBundleId) || profileId.endsWith('.*');
          final unsupported = lastError.contains('unsupportedTarget');

          return AlertDialog(
            title: const Text('灵动岛歌词诊断'),
            content: SizedBox(
              width: 300,
              child: SingleChildScrollView(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    if (data.containsKey('error'))
                      Text(
                        '${data['error']}',
                        style: TextStyle(fontSize: 13, color: mText),
                      )
                    else if (loading)
                      Text(
                        '正在检测…',
                        style: TextStyle(fontSize: 13, color: mText2),
                      )
                    else ...[
                      _diagRow(
                        '实时活动开关',
                        enabled ? '已开启' : '未开启',
                        color: enabled ? null : mAccent,
                      ),
                      _diagRow(
                        '主程序声明',
                        mainSupports ? '已声明 NSSupportsLiveActivities' : '缺失',
                        color: mainSupports ? null : mAccent,
                      ),
                      _diagRow('主程序包名', mainBundleId),
                      _diagRow(
                        '扩展包名',
                        extBundleId,
                        color: extIdOk ? null : mAccent,
                      ),
                      _diagRow(
                        '内置扩展',
                        extFound ? '已找到 $extVersion' : '未找到',
                        color: extFound ? null : mAccent,
                      ),
                      _diagRow(
                        '扩展签名',
                        extFound
                            ? (extSigned ? '已签名' : '未签名（缺 _CodeSignature）')
                            : '-',
                        color: extFound && extSigned ? null : mAccent,
                      ),
                      _diagRow(
                        '扩展描述文件',
                        extProfile,
                        color: extFound && extProfileOk ? null : mAccent,
                      ),
                      _diagRow(
                        '主程序签名',
                        mainSigned ? '已签名' : '未签名',
                        color: mainSigned ? null : mAccent,
                      ),
                      _diagRow('主程序描述文件', mainProfile),
                      _diagRow(
                        '当前活动',
                        count == 0 ? '无' : '$count 个（$states）',
                      ),
                      _diagRow('系统版本', 'iOS ${data['systemVersion'] ?? '?'}'),
                      _diagRow('应用版本', '${data['appVersion'] ?? '?'}'),
                      _diagRow(
                        '最近错误',
                        lastError.isEmpty ? '无' : lastError,
                        color: lastError.isEmpty ? null : mAccent,
                      ),
                      if (!enabled) ...[
                        const SizedBox(height: 8),
                        Text(
                          '系统没有允许本应用显示实时活动。请到 设置 → 音乐 → 实时活动 打开；若锁屏也不显示，再检查 设置 → 面容 ID 与密码 → 实时活动。',
                          style: TextStyle(
                            fontSize: 12,
                            color: mText2,
                            height: 1.45,
                          ),
                        ),
                      ],
                      if (unsupported) ...[
                        const SizedBox(height: 8),
                        Text(
                          'unsupportedTarget：系统不认可本应用启动实时活动的资格。常见原因是重签时扩展没有一起签名，或扩展的描述文件不含扩展包名 / 与主程序 Team 不一致（对比上面的「扩展签名」「扩展描述文件」「包名」）。',
                          style: TextStyle(
                            fontSize: 12,
                            color: mAccent,
                            height: 1.45,
                          ),
                        ),
                      ] else if (extFound && (!extSigned || !extProfileOk)) ...[
                        const SizedBox(height: 8),
                        Text(
                          '扩展签名无效，或其描述文件不包含扩展包名，系统会拒绝加载扩展，灵动岛不会出现。',
                          style: TextStyle(
                            fontSize: 12,
                            color: mAccent,
                            height: 1.45,
                          ),
                        ),
                      ],
                      if (testResult != null) ...[
                        const SizedBox(height: 8),
                        Text(
                          testResult!,
                          style: TextStyle(
                            fontSize: 12.5,
                            color: mText,
                            height: 1.4,
                          ),
                        ),
                      ],
                    ],
                    const SizedBox(height: 12),
                    Wrap(
                      spacing: 8,
                      runSpacing: 8,
                      children: [
                        _diagButton('显示测试卡片', runTest, primary: true),
                        _diagButton('结束卡片', () async {
                          final s = LiveActivitySync.instance;
                          if (s != null) await s.endActivity();
                          await refresh();
                        }),
                        _diagButton(
                          '系统设置',
                          () => LiveActivitySync.instance?.openSystemSettings(),
                        ),
                        _diagButton('刷新', refresh),
                      ],
                    ),
                  ],
                ),
              ),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.of(ctx).pop(),
                child: Text('关闭', style: TextStyle(color: mText2)),
              ),
            ],
          );
        },
      ),
    );
  }

  Widget _diagButton(String label, VoidCallback onTap, {bool primary = false}) {
    return GestureDetector(
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 7),
        decoration: BoxDecoration(
          color: primary ? mAccent : mFill,
          borderRadius: BorderRadius.circular(9),
        ),
        child: Text(
          label,
          style: TextStyle(
            fontSize: 13,
            fontWeight: FontWeight.w600,
            color: primary ? Colors.white : mText,
          ),
        ),
      ),
    );
  }

  Widget _diagRow(String label, String value, {Color? color}) => Padding(
    padding: const EdgeInsets.symmetric(vertical: 3),
    child: Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        SizedBox(
          width: 86,
          child: Text(label, style: TextStyle(fontSize: 13, color: mText2)),
        ),
        Expanded(
          child: Text(
            value,
            style: TextStyle(fontSize: 13, color: color ?? mText, height: 1.35),
          ),
        ),
      ],
    ),
  );

  Widget _sectionLabel(String s) => Padding(
    padding: const EdgeInsets.fromLTRB(20, 20, 20, 8),
    child: Text(
      s,
      style: TextStyle(
        fontSize: 13,
        fontWeight: FontWeight.w600,
        color: mText2,
        letterSpacing: 0.3,
      ),
    ),
  );

  Widget _card({required Widget child}) => Padding(
    padding: const EdgeInsets.symmetric(horizontal: 16),
    child: DecoratedBox(
      decoration: BoxDecoration(
        color: mCard,
        borderRadius: BorderRadius.circular(16),
      ),
      child: child,
    ),
  );

  Widget _accountRow({
    String? avatar,
    IconData? icon,
    required String title,
    required String subtitle,
    required Widget trailing,
  }) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(14, 10, 14, 10),
      child: Row(
        children: [
          ClipOval(
            child: avatar != null && avatar.isNotEmpty
                ? NetImage(
                    url: avatar,
                    width: 44,
                    height: 44,
                    requestSize: 160,
                    placeholderIconSize: 18,
                  )
                : Container(
                    width: 44,
                    height: 44,
                    color: mFill,
                    alignment: Alignment.center,
                    child: Icon(
                      icon ?? Icons.person_rounded,
                      size: 24,
                      color: mText2,
                    ),
                  ),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  title,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 15.5,
                    fontWeight: FontWeight.w600,
                    color: mText,
                  ),
                ),
                const SizedBox(height: 2),
                Text(subtitle, style: TextStyle(fontSize: 12.5, color: mText2)),
              ],
            ),
          ),
          trailing,
        ],
      ),
    );
  }
}

class _InsetDivider extends StatelessWidget {
  const _InsetDivider();

  @override
  Widget build(BuildContext context) {
    watchAppTheme(context);
    return Padding(
      padding: const EdgeInsets.only(left: 16),
      child: Container(height: 0.5, color: mSeparator),
    );
  }
}

class _AboutRow extends StatelessWidget {
  const _AboutRow(this.label, this.value);

  final String label;
  final String value;

  @override
  Widget build(BuildContext context) {
    watchAppTheme(context);
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 15),
      child: Row(
        children: [
          Expanded(
            child: Text(label, style: TextStyle(fontSize: 15, color: mText)),
          ),
          Text(value, style: TextStyle(fontSize: 14, color: mText2)),
        ],
      ),
    );
  }
}

class _SettingSwitch extends StatelessWidget {
  const _SettingSwitch({
    required this.title,
    required this.desc,
    required this.value,
    required this.onChanged,
  });

  final String title;
  final String desc;
  final bool value;
  final ValueChanged<bool> onChanged;

  @override
  Widget build(BuildContext context) {
    watchAppTheme(context);
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 10, 8, 10),
      child: Row(
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  title,
                  style: TextStyle(
                    fontSize: 15.5,
                    fontWeight: FontWeight.w500,
                    color: mText,
                  ),
                ),
                const SizedBox(height: 3),
                Text(
                  desc,
                  style: TextStyle(fontSize: 12.5, color: mText2, height: 1.35),
                ),
              ],
            ),
          ),
          Switch(value: value, onChanged: onChanged),
        ],
      ),
    );
  }
}

class _SettingValueRow extends StatelessWidget {
  const _SettingValueRow({
    required this.title,
    required this.value,
    required this.onTap,
  });

  final String title;
  final String value;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    watchAppTheme(context);
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 15),
        child: Row(
          children: [
            Expanded(
              child: Text(
                title,
                style: TextStyle(
                  fontSize: 15.5,
                  fontWeight: FontWeight.w500,
                  color: mText,
                ),
              ),
            ),
            Text(value, style: TextStyle(fontSize: 14, color: mText2)),
            const SizedBox(width: 4),
            Icon(Icons.chevron_right_rounded, size: 20, color: mText3),
          ],
        ),
      ),
    );
  }
}

/// Windows 应用音量：与系统「音量合成器」中本应用的音量双向同步。
class _SettingVolumeRow extends StatelessWidget {
  const _SettingVolumeRow({required this.player});

  final PlayerController player;

  @override
  Widget build(BuildContext context) {
    watchAppTheme(context);
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 11, 12, 7),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  '应用音量',
                  style: TextStyle(
                    fontSize: 15.5,
                    fontWeight: FontWeight.w500,
                    color: mText,
                  ),
                ),
              ),
              ValueListenableBuilder<double>(
                valueListenable: player.volumeListenable,
                builder: (context, v, _) => Text(
                  '${(v.clamp(0.0, 1.0) * 100).round()}%',
                  style: TextStyle(
                    fontSize: 14,
                    color: mText2,
                    fontFeatures: const [FontFeature.tabularFigures()],
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 3),
          Text(
            '与 Windows 音量合成器中的本应用音量保持同步',
            style: TextStyle(fontSize: 12.5, color: mText2, height: 1.35),
          ),
          const SizedBox(height: 2),
          ValueListenableBuilder<double>(
            valueListenable: player.volumeListenable,
            builder: (context, v, _) => SliderTheme(
              data: SliderTheme.of(context).copyWith(
                trackHeight: 4,
                activeTrackColor: mAccent,
                inactiveTrackColor: mText.withValues(alpha: 0.14),
                thumbColor: mAccent,
                overlayColor: mAccent.withValues(alpha: 0.12),
                trackShape: const RoundedRectSliderTrackShape(),
                thumbShape: const RoundSliderThumbShape(
                  enabledThumbRadius: 7,
                  elevation: 1,
                ),
                overlayShape: const RoundSliderOverlayShape(overlayRadius: 16),
              ),
              child: Slider(
                value: v.clamp(0.0, 1.0).toDouble(),
                padding: EdgeInsets.zero,
                onChanged: player.setAppVolume,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// 外观主题选择面板（跟随系统 / 浅色 / 深色）。
class _ThemeModeSheet extends StatelessWidget {
  const _ThemeModeSheet({required this.current});

  final ThemeMode current;

  @override
  Widget build(BuildContext context) {
    watchAppTheme(context);
    final options = <(ThemeMode, String, IconData)>[
      (ThemeMode.system, '跟随系统', Icons.brightness_auto_rounded),
      (ThemeMode.light, '浅色', Icons.light_mode_rounded),
      (ThemeMode.dark, '深色', Icons.dark_mode_rounded),
    ];
    return SafeArea(
      top: false,
      child: Container(
        decoration: BoxDecoration(
          color: mCard,
          borderRadius: const BorderRadius.vertical(top: Radius.circular(22)),
        ),
        padding: const EdgeInsets.only(top: 8, bottom: 10),
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Container(
                width: 36,
                height: 4,
                margin: const EdgeInsets.only(bottom: 12),
                decoration: BoxDecoration(
                  color: mText3,
                  borderRadius: BorderRadius.circular(999),
                ),
              ),
              Padding(
                padding: const EdgeInsets.only(bottom: 4),
                child: Text(
                  '主题外观',
                  style: TextStyle(
                    fontSize: 17,
                    fontWeight: FontWeight.w700,
                    color: mText,
                  ),
                ),
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(24, 0, 24, 8),
                child: Text(
                  '默认跟随系统自动切换深浅色，也可以手动固定为浅色或深色',
                  textAlign: TextAlign.center,
                  style: TextStyle(fontSize: 12.5, color: mText2, height: 1.4),
                ),
              ),
              for (final (mode, label, icon) in options)
                GestureDetector(
                  behavior: HitTestBehavior.opaque,
                  onTap: () => Navigator.of(context).pop(mode),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 20,
                      vertical: 13,
                    ),
                    child: Row(
                      children: [
                        Icon(icon, size: 22, color: mAccent),
                        const SizedBox(width: 14),
                        Expanded(
                          child: Text(
                            label,
                            style: TextStyle(
                              fontSize: 15.5,
                              fontWeight: FontWeight.w500,
                              color: mText,
                            ),
                          ),
                        ),
                        if (mode == current)
                          Icon(Icons.check_rounded, size: 22, color: mAccent),
                      ],
                    ),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }
}

/// 缓存歌曲数量上限选择面板。
class _CacheLimitSheet extends StatelessWidget {
  const _CacheLimitSheet({required this.current, required this.options});

  final int current;
  final List<int> options;

  @override
  Widget build(BuildContext context) {
    watchAppTheme(context);
    return SafeArea(
      top: false,
      child: Container(
        decoration: BoxDecoration(
          color: mCard,
          borderRadius: BorderRadius.vertical(top: Radius.circular(22)),
        ),
        padding: const EdgeInsets.only(top: 8, bottom: 10),
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Container(
                width: 36,
                height: 4,
                margin: const EdgeInsets.only(bottom: 12),
                decoration: BoxDecoration(
                  color: mText3,
                  borderRadius: BorderRadius.circular(999),
                ),
              ),
              Padding(
                padding: EdgeInsets.only(bottom: 4),
                child: Text(
                  '缓存歌曲数量上限',
                  style: TextStyle(
                    fontSize: 17,
                    fontWeight: FontWeight.w700,
                    color: mText,
                  ),
                ),
              ),
              Padding(
                padding: EdgeInsets.fromLTRB(24, 0, 24, 8),
                child: Text(
                  '超过上限后自动删除旧缓存：优先删除只听过一次的歌曲，按时间从早到晚',
                  textAlign: TextAlign.center,
                  style: TextStyle(fontSize: 12.5, color: mText2, height: 1.4),
                ),
              ),
              for (final v in options)
                GestureDetector(
                  behavior: HitTestBehavior.opaque,
                  onTap: () => Navigator.of(context).pop(v),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 20,
                      vertical: 13,
                    ),
                    child: Row(
                      children: [
                        Expanded(
                          child: Text(
                            '$v 首',
                            style: TextStyle(
                              fontSize: 15.5,
                              fontWeight: FontWeight.w500,
                              color: mText,
                            ),
                          ),
                        ),
                        if (v == current)
                          Icon(Icons.check_rounded, size: 22, color: mAccent),
                      ],
                    ),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }
}
