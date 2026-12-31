import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../api/netease_client.dart';
import '../app_info.dart';
import '../app_scope.dart';
import '../audio/audio_store.dart';
import '../models.dart';
import '../perf_mode.dart';
import '../player/player_controller.dart';
import '../player/usb_audio.dart';
import '../theme.dart';
import '../widgets/common.dart';
import '../widgets/meilox_ui.dart';
import '../widgets/quality_sheet.dart';
import 'equalizer_page.dart';
import 'login_sheet.dart';
import 'profile_page.dart';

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
    _listenable ??= Listenable.merge([scope.api, scope.store, usbAudio]);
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
    if (mounted) showToast(context, _cacheLimitToast(picked));
  }

  String _cacheLimitToast(int v) {
    if (v == AudioStore.maxCacheUnlimited) {
      return '缓存上限已设为无限制，不再自动清理旧缓存';
    }
    if (v == 0) return '已关闭歌曲缓存，播放时不再写入本地缓存';
    return '缓存上限已设为 $v 首，超出后自动删除旧缓存';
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

  Future<void> _toggleUsbBitPerfect(bool v) async {
    if (v) {
      final ok = await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: const Text('开启比特完美模式？'),
          content: const Text(
            '比特完美模式不施加软件音量（应用音量条不生效）与淡入淡出，音频以满幅输出到所选设备。\n\n'
            '请先调低小尾巴 / 耳放的硬件音量或系统媒体音量，避免音量过大损伤听力与设备。',
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('取消'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: const Text('仍要开启'),
            ),
          ],
        ),
      );
      if (ok != true) return;
    }
    await usbAudio.setBitPerfect(v);
    if (mounted) {
      showToast(context, v ? '已开启比特完美模式' : '已关闭比特完美模式');
    }
  }

  Future<void> _pickUsbDevice() async {
    await usbAudio.refreshDevices();
    if (!mounted) return;
    final picked = await showModalBottomSheet<String>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (_) => _UsbDeviceSheet(selectedId: usbAudio.selectedDeviceId),
    );
    if (picked == null || !mounted) return;
    if (picked == '__refresh__') {
      await _pickUsbDevice();
      return;
    }
    if (picked == '__none__') {
      await usbAudio.selectDevice(null);
      if (mounted) showToast(context, '已切换为系统音频输出');
      return;
    }
    UsbDeviceEntry? dev;
    for (final d in usbAudio.devices) {
      if (d.id == picked) {
        dev = d;
        break;
      }
    }
    if (dev == null) return;
    if (!dev.hasPermission) {
      final granted = await usbAudio.requestPermission(dev.id);
      if (!granted) {
        if (mounted) showToast(context, '未获得 USB 设备授权');
        return;
      }
    }
    await usbAudio.selectDevice(dev.id);
    if (mounted) showToast(context, '已选择 ${dev.name}');
  }

  Future<void> _pickPerfMode() async {
    final current = perfMode.pref;
    final picked = await showModalBottomSheet<String>(
      context: context,
      backgroundColor: Colors.transparent,
      isScrollControlled: true,
      builder: (_) => Theme(
        data: buildMeiloXTheme(),
        child: _PerfModeSheet(current: current, autoLite: perfMode.autoOn),
      ),
    );
    if (picked == null || picked == current) return;
    await perfMode.setMode(picked);
    if (mounted) {
      setState(() {});
      showToast(
        context,
        picked == 'auto'
            ? '已恢复自动：流畅模式${perfMode.lite ? '开启' : '关闭'}'
            : (picked == 'on' ? '已开启流畅模式' : '已关闭流畅模式'),
      );
    }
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

  /// 点击账号头像 / 昵称区域：已登录进入个人资料页，未登录先登录。
  Future<void> _openProfile() async {
    var api = AppScope.of(context).api;
    if (!api.isLoggedIn) {
      await _login();
      if (!mounted) return;
      api = AppScope.of(context).api;
    }
    if (!api.isLoggedIn || !mounted) return;
    Navigator.of(context).push(
      MaterialPageRoute(builder: (_) => const ProfilePage()),
    );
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
                                  subtitle: '网易云音乐账号 · 点击查看个人资料',
                                  onTap: _openProfile,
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
                        _sectionLabel('性能'),
                        _card(
                          child: _SettingValueRow(
                            title: '流畅模式（老设备优化）',
                            value: perfMode.modeLabel,
                            onTap: _pickPerfMode,
                          ),
                        ),
                        Padding(
                          padding: EdgeInsets.fromLTRB(20, 8, 20, 0),
                          child: Text(
                            '${perfMode.device != null ? '检测到 ${perfMode.device!.summary}。' : ''}'
                            '开启后会关闭液态玻璃、歌词逐行模糊等重特效，并降低封面图片精度，减少动画与背景叠加，提升老设备（如 Android 7 / 8）的流畅度；自动模式会在 Android 8.1 及以下或内存小于 3GB 的设备上开启。',
                            style: TextStyle(
                              fontSize: 12,
                              color: mText2,
                              height: 1.5,
                            ),
                          ),
                        ),
                        if (usbAudio.supported) ...[
                          _sectionLabel(
                            usbAudio.isIosPlatform
                                ? 'USB 外接输出优化'
                                : (usbAudio.isWindowsPlatform
                                      ? '独占输出（WASAPI Exclusive）'
                                      : 'USB 独占输出'),
                          ),
                          _card(
                            child: Column(
                              children: [
                                _SettingSwitch(
                                  title: usbAudio.isIosPlatform
                                      ? 'USB 外接输出优化（小尾巴）'
                                      : (usbAudio.isWindowsPlatform
                                            ? 'USB 独占输出（小尾巴 / DAC 直连）'
                                            : 'USB 独占输出（小尾巴直连）'),
                                  desc: usbAudio.isIosPlatform
                                      ? '检测 USB DAC 并按曲目采样率配置系统音频会话，减少系统重采样'
                                      : (usbAudio.isWindowsPlatform
                                            ? 'WASAPI 独占模式绕过 Windows 混音器，把 PCM 直接写入所选输出设备（USB DAC / 小尾巴、声卡、HDMI）'
                                            : '绕过系统混音，把音频直接发给外接 USB 解码耳放 / 小尾巴（需 Android 7.0+）'),
                                  value: usbAudio.enabled,
                                  onChanged: (v) async {
                                    await usbAudio.setEnabled(v);
                                    if (v) await usbAudio.refreshDevices();
                                    if (mounted) {
                                      if (usbAudio.isIosPlatform) {
                                        showToast(
                                          context,
                                          v
                                              ? (usbAudio.ready
                                                    ? '已开启 USB 外接输出优化'
                                                    : '已开启：连接 USB 小尾巴后自动生效')
                                              : '已关闭 USB 外接输出优化',
                                        );
                                      } else if (usbAudio.isWindowsPlatform) {
                                        showToast(
                                          context,
                                          v
                                              ? '已开启独占输出，播放时优先使用所选设备'
                                              : '已关闭独占输出，恢复系统音频输出',
                                        );
                                      } else {
                                        showToast(
                                          context,
                                          v
                                              ? '已开启 USB 独占输出，播放时优先使用 USB 设备'
                                              : '已关闭 USB 独占输出，恢复系统音频输出',
                                        );
                                      }
                                    }
                                  },
                                ),
                                if (usbAudio.enabled) ...[
                                  const _InsetDivider(),
                                  if (usbAudio.isIosPlatform) ...[
                                    _SettingValueRow(
                                      title: 'USB 音频设备',
                                      value:
                                          usbAudio.selectedDevice?.name ??
                                          '未检测到（请连接小尾巴）',
                                      onTap: () async {
                                        await usbAudio.refreshDevices();
                                        if (mounted) {
                                          showToast(
                                            context,
                                            usbAudio.devices.isEmpty
                                                ? '未检测到 USB 音频输出设备'
                                                : '已刷新 USB 设备列表',
                                          );
                                        }
                                      },
                                    ),
                                  ] else ...[
                                    _SettingValueRow(
                                      title: '输出设备',
                                      value:
                                          usbAudio.selectedDevice?.name ??
                                          (usbAudio.isWindowsPlatform
                                              ? '选择输出设备（USB DAC / 声卡）'
                                              : '选择小尾巴 / DAC'),
                                      onTap: _pickUsbDevice,
                                    ),
                                    const _InsetDivider(),
                                    _SettingSwitch(
                                      title: '比特完美模式（实验性）',
                                      desc:
                                          '保持源采样率与位深，关闭软件音量与淡入淡出；请先调低小尾巴的硬件音量再开启',
                                      value: usbAudio.bitPerfect,
                                      onChanged: _toggleUsbBitPerfect,
                                    ),
                                  ],
                                ],
                              ],
                            ),
                          ),
                          Padding(
                            padding: const EdgeInsets.fromLTRB(20, 8, 20, 0),
                            child: Text(
                              usbAudio.isIosPlatform
                                  ? (usbAudio.enabled
                                        ? '状态：${usbAudio.statusText}。\niOS 不允许第三方 App 直接占有 USB 音频接口，音频仍由系统路由到 USB DAC；开启后会在每首歌开始前探测源采样率，把系统音频会话切到对应采样率并缩短缓冲、关闭混音，尽量以原采样率输出。蓝牙 / 扬声器输出不受影响。'
                                        : '连接 USB 小尾巴 / DAC 后开启：系统会自动把声音路由到 USB 设备，本功能在此基础上按曲目采样率配置系统音频会话，减少系统重采样。')
                                  : (usbAudio.isWindowsPlatform
                                        ? (usbAudio.enabled
                                              ? '状态：${usbAudio.statusText}。\n播放时以 WASAPI 独占模式写入所选输出设备；设备不支持源采样率时会自动重采样回退，打开失败或设备被拔出时自动回退系统音频。独占期间其他应用无法向该设备发声（系统会提示设备被占用），智能过渡与均衡器不生效。'
                                              : '把小尾巴 / USB DAC 插入电脑后开启，并在上方选择输出设备（USB 设备会排在列表前面）。支持任意 WAVEFORMATEXTENSIBLE PCM 格式的输出端点；未选择设备时不会启用独占。')
                                        : (usbAudio.enabled
                                              ? '状态：${usbAudio.statusText}。\n播放时自动使用 USB 独占输出；设备不在线、格式不兼容或传输中断时会自动回退系统音频。独占输出仅支持 UAC1/UAC2 的 PCM 等时传输，开启后智能过渡与均衡器不生效。'
                                              : '把小尾巴 / USB 解码耳放插入手机后开启，并在上方选择输出设备。支持 UAC1 / UAC2 的 PCM 立体声输出。')),
                              style: TextStyle(
                                fontSize: 12,
                                color: mText2,
                                height: 1.5,
                              ),
                            ),
                          ),
                        ],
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
                                value: store.maxCachedSongsLabel,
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
                            '播放过的歌曲会自动缓存到本地，再次播放无需重新加载。超过数量上限时，先从只听过一次的歌曲开始，按时间从早到晚删除旧缓存；设为「不缓存」时不再写入新缓存（此前已缓存的歌曲会被清除），设为「无限制」时不自动清理。已下载的歌曲不受上限影响。',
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
                              const _AboutRow('版本', kAppVersionLabel),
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
    VoidCallback? onTap,
    required Widget trailing,
  }) {
    final body = Row(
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
      ],
    );
    return Padding(
      padding: const EdgeInsets.fromLTRB(14, 10, 14, 10),
      child: Row(
        children: [
          Expanded(
            child: onTap == null
                ? body
                : GestureDetector(
                    behavior: HitTestBehavior.opaque,
                    onTap: onTap,
                    child: body,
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

/// 性能模式选择面板（自动 / 始终开启 / 始终关闭）。
class _PerfModeSheet extends StatelessWidget {
  const _PerfModeSheet({required this.current, required this.autoLite});

  final String current;
  final bool autoLite;

  @override
  Widget build(BuildContext context) {
    watchAppTheme(context);
    final options = <(String, String, IconData)>[
      (
        'auto',
        '自动（当前${autoLite ? '开启' : '关闭'}）',
        Icons.auto_awesome_rounded,
      ),
      ('on', '始终开启', Icons.bolt_rounded),
      ('off', '始终关闭', Icons.hd_rounded),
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
                  '流畅模式',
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
                  '自动：Android 8.1 及以下或内存小于 3GB 的设备自动开启\n'
                  '开启：关闭液态玻璃、歌词模糊与部分动画，降低图片精度',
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

/// 缓存歌曲数量上限选择面板：不缓存（0 首）/ 常用上限 / 无限制 / 自定义。
class _CacheLimitSheet extends StatelessWidget {
  const _CacheLimitSheet({required this.current, required this.options});

  final int current;
  final List<int> options;

  Future<void> _pickCustom(BuildContext context) async {
    final entered = await showDialog<int>(
      context: context,
      builder: (_) => _CacheLimitInputDialog(
        initial: current > 0 ? '$current' : '',
      ),
    );
    if (entered == null || !context.mounted) return;
    Navigator.of(context).pop(entered);
  }

  @override
  Widget build(BuildContext context) {
    watchAppTheme(context);
    final presets = options.where((v) => v > 0).toList()..sort();
    final custom = current > 0 && !presets.contains(current);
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
              if (options.contains(0))
                _option(
                  context,
                  value: 0,
                  label: '不缓存',
                  desc: '播放时不再把歌曲缓存到本地，此前已缓存的会被清除',
                  selected: current == 0,
                ),
              for (final v in presets)
                _option(context, value: v, label: '$v 首', selected: current == v),
              if (options.contains(AudioStore.maxCacheUnlimited))
                _option(
                  context,
                  value: AudioStore.maxCacheUnlimited,
                  label: '无限制',
                  desc: '不自动清理旧缓存，占用空间需手动清除',
                  selected: current == AudioStore.maxCacheUnlimited,
                ),
              GestureDetector(
                behavior: HitTestBehavior.opaque,
                onTap: () => _pickCustom(context),
                child: Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 20,
                    vertical: 13,
                  ),
                  child: Row(
                    children: [
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              '自定义',
                              style: TextStyle(
                                fontSize: 15.5,
                                fontWeight: FontWeight.w500,
                                color: mText,
                              ),
                            ),
                            const SizedBox(height: 2),
                            Text(
                              custom
                                  ? '当前为 $current 首，点击可修改'
                                  : '输入 ${AudioStore.minCustomCacheSongs}–${AudioStore.maxCustomCacheSongs} 之间的数量',
                              style: TextStyle(
                                fontSize: 12,
                                color: mText2,
                                height: 1.35,
                              ),
                            ),
                          ],
                        ),
                      ),
                      if (custom)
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

  Widget _option(
    BuildContext context, {
    required int value,
    required String label,
    String? desc,
    required bool selected,
  }) {
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: () => Navigator.of(context).pop(value),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 13),
        child: Row(
          children: [
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    label,
                    style: TextStyle(
                      fontSize: 15.5,
                      fontWeight: FontWeight.w500,
                      color: mText,
                    ),
                  ),
                  if (desc != null) ...[
                    const SizedBox(height: 2),
                    Text(
                      desc,
                      style: TextStyle(
                        fontSize: 12,
                        color: mText2,
                        height: 1.35,
                      ),
                    ),
                  ],
                ],
              ),
            ),
            if (selected) Icon(Icons.check_rounded, size: 22, color: mAccent),
          ],
        ),
      ),
    );
  }
}

/// 自定义缓存上限输入框：返回 1–99999 之间的整数，取消返回 null。
class _CacheLimitInputDialog extends StatefulWidget {
  const _CacheLimitInputDialog({required this.initial});

  final String initial;

  @override
  State<_CacheLimitInputDialog> createState() => _CacheLimitInputDialogState();
}

class _CacheLimitInputDialogState extends State<_CacheLimitInputDialog> {
  late final TextEditingController _ctrl;
  String? _error;

  @override
  void initState() {
    super.initState();
    _ctrl = TextEditingController(text: widget.initial);
  }

  @override
  void dispose() {
    _ctrl.dispose();
    super.dispose();
  }

  void _submit() {
    final v = int.tryParse(_ctrl.text.trim());
    if (v == null ||
        v < AudioStore.minCustomCacheSongs ||
        v > AudioStore.maxCustomCacheSongs) {
      setState(() {
        _error =
            '请输入 ${AudioStore.minCustomCacheSongs}–${AudioStore.maxCustomCacheSongs} 之间的整数';
      });
      return;
    }
    Navigator.of(context).pop(v);
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: const Text('自定义缓存上限'),
      content: TextField(
        controller: _ctrl,
        autofocus: true,
        keyboardType: TextInputType.number,
        inputFormatters: [
          FilteringTextInputFormatter.digitsOnly,
          LengthLimitingTextInputFormatter(5),
        ],
        textInputAction: TextInputAction.done,
        onSubmitted: (_) => _submit(),
        onChanged: (_) {
          if (_error != null) setState(() => _error = null);
        },
        decoration: InputDecoration(
          suffixText: '首',
          hintText: '例如 300',
          errorText: _error,
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('取消'),
        ),
        FilledButton(onPressed: _submit, child: const Text('确定')),
      ],
    );
  }
}

class _UsbDeviceSheet extends StatelessWidget {
  const _UsbDeviceSheet({required this.selectedId});

  final String? selectedId;

  @override
  Widget build(BuildContext context) {
    watchAppTheme(context);
    final devices = usbAudio.devices;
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
                  usbAudio.isWindowsPlatform ? '选择独占输出设备' : '选择 USB 输出设备',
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
                  usbAudio.isWindowsPlatform
                      ? '列出当前所有可用的音频输出端点，USB DAC / 小尾巴排在前面并标记 USB；独占期间其他应用无法向该设备发声。'
                      : '把小尾巴 / USB 解码耳放插入手机后会自动出现；首次使用需要授权。',
                  textAlign: TextAlign.center,
                  style: TextStyle(fontSize: 12.5, color: mText2, height: 1.4),
                ),
              ),
              if (devices.isEmpty)
                Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 20,
                    vertical: 18,
                  ),
                  child: Row(
                    children: [
                      Icon(Icons.usb_off_rounded, size: 22, color: mText3),
                      const SizedBox(width: 12),
                      Expanded(
                        child: Text(
                          usbAudio.isWindowsPlatform
                              ? '未检测到可用的音频输出设备'
                              : '未检测到 USB 音频设备，请确认已通过 OTG 连接小尾巴 / DAC',
                          style: TextStyle(
                            fontSize: 14,
                            color: mText2,
                            height: 1.4,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              for (final d in devices)
                GestureDetector(
                  behavior: HitTestBehavior.opaque,
                  onTap: () => Navigator.of(context).pop(d.id),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 20,
                      vertical: 12,
                    ),
                    child: Row(
                      children: [
                        Icon(
                          usbAudio.isWindowsPlatform
                              ? (d.isUsb
                                    ? Icons.usb_rounded
                                    : Icons.speaker_rounded)
                              : Icons.headphones_rounded,
                          size: 22,
                          color: usbAudio.isWindowsPlatform && !d.isUsb
                              ? mText2
                              : mAccent,
                        ),
                        const SizedBox(width: 14),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                d.name,
                                style: TextStyle(
                                  fontSize: 15.5,
                                  fontWeight: FontWeight.w500,
                                  color: mText,
                                ),
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                              ),
                              const SizedBox(height: 2),
                              Text(
                                usbAudio.isWindowsPlatform
                                    ? '${d.isUsb ? 'USB 音频' : '音频输出'}${d.isDefault ? ' · 系统默认' : ''}'
                                    : '${d.vendorId.toRadixString(16).toUpperCase().padLeft(4, '0')}:'
                                          '${d.productId.toRadixString(16).toUpperCase().padLeft(4, '0')}'
                                          ' · ${d.hasPermission ? '已授权' : '点击授权并选择'}',
                                style: TextStyle(fontSize: 12, color: mText2),
                              ),
                            ],
                          ),
                        ),
                        if (d.id == selectedId)
                          Icon(Icons.check_rounded, size: 22, color: mAccent),
                      ],
                    ),
                  ),
                ),
              const SizedBox(height: 4),
              Divider(height: 1, color: mText3.withValues(alpha: 0.25)),
              GestureDetector(
                behavior: HitTestBehavior.opaque,
                onTap: () => Navigator.of(context).pop('__refresh__'),
                child: Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 20,
                    vertical: 13,
                  ),
                  child: Row(
                    children: [
                      Icon(Icons.refresh_rounded, size: 22, color: mAccent),
                      const SizedBox(width: 14),
                      Text(
                        '刷新设备列表',
                        style: TextStyle(
                          fontSize: 15,
                          fontWeight: FontWeight.w500,
                          color: mText,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
              GestureDetector(
                behavior: HitTestBehavior.opaque,
                onTap: () => Navigator.of(context).pop('__none__'),
                child: Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 20,
                    vertical: 13,
                  ),
                  child: Row(
                    children: [
                      Icon(Icons.speaker_rounded, size: 22, color: mText2),
                      const SizedBox(width: 14),
                      Text(
                        usbAudio.isWindowsPlatform
                            ? '不使用独占（系统音频输出）'
                            : '不使用 USB（系统音频输出）',
                        style: TextStyle(
                          fontSize: 15,
                          fontWeight: FontWeight.w500,
                          color: mText,
                        ),
                      ),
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
