import 'package:flutter/material.dart';

import '../app_scope.dart';
import '../models.dart';
import '../theme.dart';
import '../widgets/common.dart';
import 'login_sheet.dart';

class SettingsPage extends StatefulWidget {
  const SettingsPage({super.key});

  @override
  State<SettingsPage> createState() => _SettingsPageState();
}

class _SettingsPageState extends State<SettingsPage> {
  late TextEditingController _urlCtrl;
  bool _inited = false;
  bool _fallback = true;
  bool _saving = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (!_inited) {
      final api = AppScope.of(context).api;
      _fallback = api.fallbackEnabled;
      _urlCtrl = TextEditingController(text: api.resolverUrl);
      _inited = true;
    }
  }

  @override
  void dispose() {
    _urlCtrl.dispose();
    super.dispose();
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

  Future<void> _login() async {
    final ok = await showLoginSheet(context);
    if (ok == true && mounted) showToast(context, '登录成功');
  }

  Future<void> _logout() async {
    final api = AppScope.of(context).api;
    final sure = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: kCard,
        title: const Text('退出登录', style: TextStyle(fontSize: 18, fontWeight: FontWeight.w700)),
        content: const Text('退出后需要重新登录，才能查看你的歌单和每日推荐。', style: TextStyle(fontSize: 14, color: kSub, height: 1.5)),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(false),
            child: const Text('取消', style: TextStyle(color: kSub)),
          ),
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(true),
            child: const Text('退出登录', style: TextStyle(color: kAccent, fontWeight: FontWeight.w600)),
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
    final api = AppScope.of(context).api;
    return Scaffold(
      backgroundColor: kBg,
      appBar: AppBar(
        title: const Text('设置', style: TextStyle(fontSize: 18, fontWeight: FontWeight.w700)),
      ),
      body: ListenableBuilder(
        listenable: api,
        builder: (context, _) {
          return ListView(
            padding: const EdgeInsets.only(bottom: 32),
            children: [
              _sectionTitle('音源'),
              SwitchListTile(
                title: const Text('备用解析音源', style: TextStyle(fontSize: 15, fontWeight: FontWeight.w500)),
                subtitle: const Text('官方接口拿不到播放地址时，用第三方解析服务兜底', style: TextStyle(fontSize: 12.5, color: kSub, height: 1.4)),
                contentPadding: const EdgeInsets.symmetric(horizontal: 16),
                value: _fallback,
                onChanged: _toggleFallback,
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 8, 16, 4),
                child: Text('解析服务地址（Meting 协议，{id} 代表歌曲 ID）', style: const TextStyle(fontSize: 12.5, color: kSub)),
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 4, 16, 0),
                child: TextField(
                  controller: _urlCtrl,
                  enabled: _fallback,
                  style: const TextStyle(fontSize: 13.5, height: 1.4),
                  autocorrect: false,
                  keyboardType: TextInputType.url,
                  decoration: InputDecoration(
                    filled: true,
                    fillColor: kCard,
                    hintText: 'https://example.com/api?type=url&id={id}',
                    hintStyle: const TextStyle(color: kSub2, fontSize: 13),
                    border: OutlineInputBorder(borderRadius: BorderRadius.circular(10), borderSide: BorderSide.none),
                    enabledBorder: OutlineInputBorder(borderRadius: BorderRadius.circular(10), borderSide: BorderSide.none),
                    focusedBorder: OutlineInputBorder(borderRadius: BorderRadius.circular(10), borderSide: const BorderSide(color: kAccent, width: 1)),
                    disabledBorder: OutlineInputBorder(borderRadius: BorderRadius.circular(10), borderSide: BorderSide.none),
                    contentPadding: const EdgeInsets.all(12),
                  ),
                ),
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 10, 16, 6),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const Expanded(
                      child: Text(
                        '默认使用 api.injahow.cn 的公共解析服务，也可以换成你自己搭建的地址。只影响官方拿不到地址的歌曲。',
                        style: TextStyle(fontSize: 12, color: kSub2, height: 1.5),
                      ),
                    ),
                    const SizedBox(width: 12),
                    AppButton(label: '保存', small: true, busy: _saving, onTap: _saving ? null : _saveUrl),
                  ],
                ),
              ),
              _divider(),
              _sectionTitle('账号'),
              if (api.isLoggedIn)
                ListTile(
                  contentPadding: const EdgeInsets.symmetric(horizontal: 16),
                  leading: ClipOval(
                    child: NetImage(
                      url: api.profile?.avatarUrl ?? '',
                      width: 42,
                      height: 42,
                      requestSize: 120,
                      placeholderIconSize: 18,
                    ),
                  ),
                  title: Text(api.profile?.nickname ?? '已登录', style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w500)),
                  subtitle: const Text('网易云音乐账号', style: TextStyle(fontSize: 12.5, color: kSub)),
                  trailing: TextButton(
                    onPressed: _logout,
                    child: const Text('退出登录', style: TextStyle(color: kAccent, fontSize: 13.5, fontWeight: FontWeight.w600)),
                  ),
                )
              else
                ListTile(
                  contentPadding: const EdgeInsets.symmetric(horizontal: 16),
                  leading: const Icon(Icons.person_outline_rounded, color: kSub),
                  title: const Text('未登录', style: TextStyle(fontSize: 15, fontWeight: FontWeight.w500)),
                  subtitle: const Text('登录后可同步歌单与每日推荐', style: TextStyle(fontSize: 12.5, color: kSub)),
                  trailing: TextButton(
                    onPressed: _login,
                    child: const Text('去登录', style: TextStyle(color: kAccent, fontSize: 13.5, fontWeight: FontWeight.w600)),
                  ),
                ),
              _divider(),
              _sectionTitle('关于'),
              const ListTile(
                contentPadding: EdgeInsets.symmetric(horizontal: 16),
                dense: true,
                title: Text('版本', style: TextStyle(fontSize: 14.5)),
                trailing: Text('1.0.0', style: TextStyle(fontSize: 13, color: kSub)),
              ),
              const Padding(
                padding: EdgeInsets.fromLTRB(16, 4, 16, 8),
                child: Text(
                  '本应用为个人学习作品：界面参考 Apple Music，音乐数据与账号登录均来自网易云音乐官方网页接口，仅供交流学习使用，请支持正版音乐。',
                  style: TextStyle(fontSize: 12, color: kSub2, height: 1.55),
                ),
              ),
            ],
          );
        },
      ),
    );
  }

  Widget _sectionTitle(String s) => Padding(
        padding: const EdgeInsets.fromLTRB(16, 18, 16, 6),
        child: Text(s, style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w600, color: kSub, letterSpacing: 0.4)),
      );

  Widget _divider() => const Padding(
        padding: EdgeInsets.symmetric(vertical: 8),
        child: Divider(height: 1, color: Color(0xFF232325)),
      );
}
