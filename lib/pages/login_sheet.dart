import 'dart:async';
import 'dart:io' show Platform;

import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../app_scope.dart';
import '../models.dart';
import '../theme.dart';
import '../widgets/common.dart';
import 'web_login_page.dart';

/// 登录弹层：手机端保留内置网页登录；Windows 等桌面端使用手机号验证码登录。
Future<bool?> showLoginSheet(BuildContext context) {
  return showModalBottomSheet<bool>(
    context: context,
    isScrollControlled: true,
    backgroundColor: Colors.transparent,
    barrierColor: Colors.black.withValues(alpha: 0.35),
    constraints: const BoxConstraints(maxWidth: 520),
    builder: (_) => const LoginSheet(),
  );
}

class LoginSheet extends StatefulWidget {
  const LoginSheet({super.key});

  @override
  State<LoginSheet> createState() => _LoginSheetState();
}

class _LoginSheetState extends State<LoginSheet> {
  final TextEditingController _phoneCtrl = TextEditingController();
  final TextEditingController _codeCtrl = TextEditingController();
  final FocusNode _phoneFocus = FocusNode();
  final FocusNode _codeFocus = FocusNode();
  Timer? _timer;
  int _countdown = 0;
  bool _sending = false;
  bool _logging = false;

  static final RegExp _phoneRe = RegExp(r'^1[3-9]\d{9}$');

  @override
  void dispose() {
    _timer?.cancel();
    _phoneCtrl.dispose();
    _codeCtrl.dispose();
    _phoneFocus.dispose();
    _codeFocus.dispose();
    super.dispose();
  }

  Future<void> _openWebLogin() async {
    if (!webLoginSupported) {
      showToast(context, '当前平台不支持网页登录，请使用手机号验证码登录');
      return;
    }
    final ok = await openWebLogin(context);
    if (ok == true && mounted) Navigator.of(context).pop(true);
  }

  void _startCountdown() {
    _timer?.cancel();
    setState(() => _countdown = 60);
    _timer = Timer.periodic(const Duration(seconds: 1), (t) {
      if (!mounted) {
        t.cancel();
        return;
      }
      if (_countdown <= 1) {
        t.cancel();
        setState(() => _countdown = 0);
      } else {
        setState(() => _countdown -= 1);
      }
    });
  }

  Future<void> _sendCode() async {
    if (_sending || _countdown > 0) return;
    final phone = _phoneCtrl.text.trim();
    if (!_phoneRe.hasMatch(phone)) {
      showToast(context, '请输入正确的 11 位手机号');
      return;
    }
    final api = AppScope.of(context).api;
    setState(() => _sending = true);
    try {
      await api.sendLoginCaptcha(phone);
      if (!mounted) return;
      _startCountdown();
      _codeFocus.requestFocus();
      showToast(context, '验证码已发送，请查收短信');
    } catch (e) {
      if (mounted) {
        showToast(context, e is ApiException ? e.message : '验证码发送失败，请稍后重试');
      }
    } finally {
      if (mounted) setState(() => _sending = false);
    }
  }

  Future<void> _login() async {
    if (_logging) return;
    final phone = _phoneCtrl.text.trim();
    final code = _codeCtrl.text.trim();
    if (!_phoneRe.hasMatch(phone)) {
      showToast(context, '请输入正确的 11 位手机号');
      return;
    }
    if (code.length < 4) {
      showToast(context, '请输入短信验证码');
      return;
    }
    FocusScope.of(context).unfocus();
    final api = AppScope.of(context).api;
    setState(() => _logging = true);
    try {
      await api.loginWithCellphone(phone, code);
      if (!mounted) return;
      showToast(context, '登录成功');
      Navigator.of(context).pop(true);
    } catch (e) {
      if (mounted) {
        showToast(context, e is ApiException ? e.message : '登录失败，请稍后重试');
      }
    } finally {
      if (mounted) setState(() => _logging = false);
    }
  }

  Widget _field({
    required TextEditingController controller,
    required FocusNode focusNode,
    required String hint,
    required IconData icon,
    required int maxLength,
    TextInputAction action = TextInputAction.next,
  }) {
    return Container(
      decoration: BoxDecoration(
        color: mFill,
        borderRadius: BorderRadius.circular(14),
      ),
      padding: const EdgeInsets.symmetric(horizontal: 12),
      child: Row(
        children: [
          Icon(icon, size: 19, color: mText2),
          const SizedBox(width: 8),
          Expanded(
            child: TextField(
              controller: controller,
              focusNode: focusNode,
              keyboardType: TextInputType.number,
              textInputAction: action,
              maxLength: maxLength,
              inputFormatters: [FilteringTextInputFormatter.digitsOnly],
              style: const TextStyle(
                fontSize: 15,
                color: mText,
                fontWeight: FontWeight.w600,
              ),
              decoration: InputDecoration(
                hintText: hint,
                hintStyle: const TextStyle(
                  color: mText3,
                  fontWeight: FontWeight.w400,
                ),
                border: InputBorder.none,
                counterText: '',
                isDense: true,
                contentPadding: const EdgeInsets.symmetric(vertical: 15),
              ),
              onSubmitted: action == TextInputAction.done
                  ? (_) => _login()
                  : null,
            ),
          ),
        ],
      ),
    );
  }

  List<Widget> _buildWebLogin() {
    return [
      const Text(
        '将在 App 内打开网易云音乐官方登录页，使用手机号验证码、密码或扫码完成登录。登录成功后页面会自动关闭并返回，无需手动复制任何信息。',
        style: TextStyle(fontSize: 13.5, color: mText2, height: 1.6),
      ),
      const SizedBox(height: 18),
      SizedBox(
        width: double.infinity,
        child: AppButton(
          label: '打开官方登录页',
          icon: Icons.language_rounded,
          onTap: _openWebLogin,
        ),
      ),
      if (!webLoginSupported) ...[
        const SizedBox(height: 10),
        const Center(
          child: Text(
            '网页登录目前仅支持 Android / iOS 手机端',
            style: TextStyle(fontSize: 12, color: Color(0xFFFF9F0A)),
          ),
        ),
      ],
      const SizedBox(height: 18),
      Container(
        padding: const EdgeInsets.all(12),
        decoration: BoxDecoration(
          color: mFill,
          borderRadius: BorderRadius.circular(14),
        ),
        child: const Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              '操作步骤',
              style: TextStyle(
                fontSize: 13,
                fontWeight: FontWeight.w600,
                color: mText,
              ),
            ),
            SizedBox(height: 8),
            Text(
              '1. 点击上方按钮，等待网易云官方登录页加载完成；\n2. 在页面里选择手机号验证码 / 密码 / 扫码登录；\n3. 登录成功后页面会自动关闭，回到 App 即为已登录状态。',
              style: TextStyle(fontSize: 12.5, color: mText2, height: 1.65),
            ),
          ],
        ),
      ),
    ];
  }

  List<Widget> _buildPhoneLogin({bool showTitle = false}) {
    return [
      if (showTitle) ...[
        const Text(
          '方式二：手机号验证码登录',
          style: TextStyle(
            fontSize: 13.5,
            fontWeight: FontWeight.w600,
            color: mText,
          ),
        ),
        const SizedBox(height: 8),
      ],
      const Text(
        '使用网易云音乐账号绑定的手机号，获取短信验证码即可登录。登录后自动同步歌单、收藏与每日推荐。',
        style: TextStyle(fontSize: 13.5, color: mText2, height: 1.6),
      ),
      const SizedBox(height: 16),
      _field(
        controller: _phoneCtrl,
        focusNode: _phoneFocus,
        hint: '手机号',
        icon: Icons.smartphone_rounded,
        maxLength: 11,
      ),
      const SizedBox(height: 10),
      Row(
        children: [
          Expanded(
            child: _field(
              controller: _codeCtrl,
              focusNode: _codeFocus,
              hint: '短信验证码',
              icon: Icons.sms_outlined,
              maxLength: 6,
              action: TextInputAction.done,
            ),
          ),
          const SizedBox(width: 10),
          SizedBox(
            height: 50,
            child: Center(
              child: AppButton(
                label: _countdown > 0 ? '${_countdown}s 后重发' : '获取验证码',
                primary: false,
                small: true,
                busy: _sending,
                onTap: (_sending || _countdown > 0) ? null : _sendCode,
              ),
            ),
          ),
        ],
      ),
      const SizedBox(height: 18),
      SizedBox(
        width: double.infinity,
        child: AppButton(
          label: '登录',
          icon: Icons.login_rounded,
          busy: _logging,
          onTap: _login,
        ),
      ),
      const SizedBox(height: 14),
      const Center(
        child: Text(
          '验证码会发送到你的手机，请勿泄露给他人',
          style: TextStyle(fontSize: 12, color: mText2),
        ),
      ),
    ];
  }

  /// 桌面端（Windows / Linux / macOS）：可使用手机号验证码登录；
  /// 其中 Windows 同时支持内嵌网页登录。
  static bool get _isDesktop =>
      !kIsWeb && !Platform.isAndroid && !Platform.isIOS;

  List<Widget> _buildDesktopWebLogin() {
    return [
      const Text(
        '方式一：官方网页登录',
        style: TextStyle(
          fontSize: 13.5,
          fontWeight: FontWeight.w600,
          color: mText,
        ),
      ),
      const SizedBox(height: 8),
      const Text(
        '在 App 内打开网易云音乐官方登录页，支持手机号验证码、密码或扫码，登录成功后页面会自动关闭并返回。',
        style: TextStyle(fontSize: 13, color: mText2, height: 1.55),
      ),
      const SizedBox(height: 12),
      SizedBox(
        width: double.infinity,
        child: AppButton(
          label: '打开官方登录页',
          icon: Icons.language_rounded,
          onTap: _openWebLogin,
        ),
      ),
    ];
  }

  @override
  Widget build(BuildContext context) {
    final desktop = _isDesktop;
    final webAvailable = webLoginSupported;
    return SafeArea(
      top: false,
      child: Padding(
        padding: EdgeInsets.only(
          bottom: MediaQuery.viewInsetsOf(context).bottom,
        ),
        child: Container(
          decoration: const BoxDecoration(
            color: mBg,
            borderRadius: BorderRadius.vertical(top: Radius.circular(26)),
          ),
          padding: const EdgeInsets.fromLTRB(20, 10, 20, 20),
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Center(
                  child: Container(
                    width: 38,
                    height: 4.5,
                    decoration: BoxDecoration(
                      color: mText3,
                      borderRadius: BorderRadius.circular(3),
                    ),
                  ),
                ),
                const SizedBox(height: 20),
                Row(
                  children: [
                    Container(
                      width: 42,
                      height: 42,
                      decoration: BoxDecoration(
                        color: mAccent.withValues(alpha: 0.12),
                        borderRadius: BorderRadius.circular(12),
                      ),
                      child: Icon(
                        desktop && !webAvailable
                            ? Icons.sms_rounded
                            : Icons.language_rounded,
                        color: mAccent,
                        size: 23,
                      ),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          const Text(
                            '登录网易云音乐',
                            style: TextStyle(
                              fontSize: 19,
                              fontWeight: FontWeight.w700,
                              color: mText,
                            ),
                          ),
                          const SizedBox(height: 3),
                          Text(
                            desktop && !webAvailable
                                ? '手机号验证码登录，登录后自动同步账号'
                                : '通过官方网页登录，登录后自动同步账号',
                            style: const TextStyle(
                              fontSize: 12.5,
                              color: mText2,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 18),
                if (!desktop)
                  ..._buildWebLogin()
                else ...[
                  if (webAvailable) ...[
                    ..._buildDesktopWebLogin(),
                    const SizedBox(height: 18),
                    Row(
                      children: [
                        Expanded(child: Divider(color: mFill2, height: 1)),
                        Padding(
                          padding: const EdgeInsets.symmetric(horizontal: 10),
                          child: Text(
                            '或',
                            style: TextStyle(fontSize: 12, color: mText2),
                          ),
                        ),
                        Expanded(child: Divider(color: mFill2, height: 1)),
                      ],
                    ),
                    const SizedBox(height: 18),
                    ..._buildPhoneLogin(showTitle: true),
                  ] else
                    ..._buildPhoneLogin(),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }
}
