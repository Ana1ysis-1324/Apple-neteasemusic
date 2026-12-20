import 'package:flutter/material.dart';

import '../app_scope.dart';
import '../models.dart';
import '../theme.dart';
import '../widgets/common.dart';
import '../widgets/meilox_ui.dart';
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
  bool _collapsed = false;
  final ScrollController _scroll = ScrollController();

  @override
  void initState() {
    super.initState();
    _scroll.addListener(_onScroll);
  }

  @override
  void dispose() {
    _scroll.removeListener(_onScroll);
    _scroll.dispose();
    _urlCtrl.dispose();
    super.dispose();
  }

  void _onScroll() {
    if (!_scroll.hasClients) return;
    final collapsed = _scroll.offset > 64;
    if (collapsed != _collapsed) setState(() => _collapsed = collapsed);
  }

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
        title: const Text('退出登录'),
        content: const Text('退出后需要重新登录，才能查看你的歌单和每日推荐。'),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(false),
            child: const Text('取消', style: TextStyle(color: mText2)),
          ),
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(true),
            child: const Text('退出登录', style: TextStyle(color: mAccent, fontWeight: FontWeight.w600)),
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
      backgroundColor: mGrouped,
      body: ListenableBuilder(
        listenable: api,
        builder: (context, _) {
          return CustomScrollView(
            controller: _scroll,
            physics: const AlwaysScrollableScrollPhysics(parent: BouncingScrollPhysics()),
            slivers: [
              MeiloXSliverHeader(
                title: '设置',
                collapsed: _collapsed,
                showBack: !widget.isTab,
                background: mGrouped,
              ),
              SliverToBoxAdapter(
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
                                child: const Padding(
                                  padding: EdgeInsets.symmetric(horizontal: 4, vertical: 8),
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
                                child: const Padding(
                                  padding: EdgeInsets.symmetric(horizontal: 4, vertical: 8),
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
                    _sectionLabel('音源'),
                    _card(
                      child: Column(
                        children: [
                          Padding(
                            padding: const EdgeInsets.fromLTRB(16, 10, 8, 10),
                            child: Row(
                              children: [
                                const Expanded(
                                  child: Column(
                                    crossAxisAlignment: CrossAxisAlignment.start,
                                    children: [
                                      Text(
                                        '备用解析音源',
                                        style: TextStyle(fontSize: 15.5, fontWeight: FontWeight.w500, color: mText),
                                      ),
                                      SizedBox(height: 3),
                                      Text(
                                        '官方接口拿不到地址时，用第三方服务兜底',
                                        style: TextStyle(fontSize: 12.5, color: mText2, height: 1.35),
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
                            padding: const EdgeInsets.fromLTRB(16, 12, 16, 14),
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                const Text(
                                  '解析服务地址（Meting 协议，{id} 代表歌曲 ID）',
                                  style: TextStyle(fontSize: 12.5, color: mText2, height: 1.4),
                                ),
                                const SizedBox(height: 8),
                                Opacity(
                                  opacity: _fallback ? 1 : 0.45,
                                  child: TextField(
                                    controller: _urlCtrl,
                                    enabled: _fallback,
                                    style: const TextStyle(fontSize: 13.5, height: 1.4, color: mText),
                                    autocorrect: false,
                                    keyboardType: TextInputType.url,
                                    decoration: InputDecoration(
                                      filled: true,
                                      fillColor: mFill,
                                      hintText: 'https://example.com/api?type=url&id={id}',
                                      hintStyle: const TextStyle(color: mText3, fontSize: 13),
                                      border: OutlineInputBorder(
                                        borderRadius: BorderRadius.circular(10),
                                        borderSide: BorderSide.none,
                                      ),
                                      enabledBorder: OutlineInputBorder(
                                        borderRadius: BorderRadius.circular(10),
                                        borderSide: BorderSide.none,
                                      ),
                                      focusedBorder: OutlineInputBorder(
                                        borderRadius: BorderRadius.circular(10),
                                        borderSide: const BorderSide(color: mAccent, width: 1),
                                      ),
                                      disabledBorder: OutlineInputBorder(
                                        borderRadius: BorderRadius.circular(10),
                                        borderSide: BorderSide.none,
                                      ),
                                      contentPadding: const EdgeInsets.all(12),
                                    ),
                                  ),
                                ),
                                const SizedBox(height: 8),
                                Row(
                                  crossAxisAlignment: CrossAxisAlignment.end,
                                  children: [
                                    const Expanded(
                                      child: Text(
                                        '默认使用 api.injahow.cn 的公共解析服务，也可以换成你自己搭建的地址。只影响官方拿不到地址的歌曲。',
                                        style: TextStyle(fontSize: 12, color: mText2, height: 1.5),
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
                          const _AboutRow('版本', '1.1.0 (11)'),
                          const _InsetDivider(),
                          const _AboutRow('界面风格', 'MeiloX'),
                          const _InsetDivider(),
                          const _AboutRow('音乐来源', '网易云音乐'),
                        ],
                      ),
                    ),
                    const Padding(
                      padding: EdgeInsets.fromLTRB(20, 4, 20, 0),
                      child: Text(
                        '本应用为个人学习作品：主界面与播放页参考 MeiloX / Apple Music 风格，音乐数据与账号登录均来自网易云音乐官方网页接口，仅供交流学习使用，请支持正版音乐。',
                        style: TextStyle(fontSize: 12, color: mText2, height: 1.55),
                      ),
                    ),
                    SizedBox(height: 32 + MeiloX.bottomInset(context)),
                  ],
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
          style: const TextStyle(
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
                    child: Icon(icon ?? Icons.person_rounded, size: 24, color: mText2),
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
                  style: const TextStyle(fontSize: 15.5, fontWeight: FontWeight.w600, color: mText),
                ),
                const SizedBox(height: 2),
                Text(subtitle, style: const TextStyle(fontSize: 12.5, color: mText2)),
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
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 15),
      child: Row(
        children: [
          Expanded(
            child: Text(label, style: const TextStyle(fontSize: 15, color: mText)),
          ),
          Text(value, style: const TextStyle(fontSize: 14, color: mText2)),
        ],
      ),
    );
  }
}
