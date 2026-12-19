import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:qr_flutter/qr_flutter.dart';

import '../api/netease_client.dart';
import '../app_scope.dart';
import '../models.dart';
import '../theme.dart';
import '../widgets/common.dart';
import 'web_login_page.dart';

Future<bool?> showLoginSheet(BuildContext context) {
  return showModalBottomSheet<bool>(
    context: context,
    isScrollControlled: true,
    backgroundColor: Colors.transparent,
    barrierColor: Colors.black.withValues(alpha: 0.55),
    builder: (_) => const LoginSheet(),
  );
}

enum _QrPhase { loading, ready, scanned, expired, error, limited, success }

class LoginSheet extends StatefulWidget {
  const LoginSheet({super.key});

  @override
  State<LoginSheet> createState() => _LoginSheetState();
}

class _LoginSheetState extends State<LoginSheet> {
  int _tab = 0;
  _QrPhase _phase = _QrPhase.loading;
  String _status = '';
  String? _key;
  String? _url;
  Timer? _timer;
  bool _polling = false;
  int _unknown = 0;

  final TextEditingController _cookieCtrl = TextEditingController();
  bool _cookieBusy = false;
  String _cookieError = '';

  // 手机号登录
  static final RegExp _phoneRe = RegExp(r'^1[3-9]\d{9}$');
  final TextEditingController _phoneCtrl = TextEditingController();
  final TextEditingController _codeCtrl = TextEditingController();
  final TextEditingController _pwdCtrl = TextEditingController();
  bool _usePassword = false;
  bool _pwdVisible = false;
  bool _sendingCode = false;
  bool _codeSent = false;
  bool _phoneBusy = false;
  int _countdown = 0;
  Timer? _countTimer;
  String _phoneError = '';
  String _phoneInfo = '';

  NetEaseClient get _api => AppScope.of(context).api;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => _startQr());
    _phoneCtrl.addListener(_onPhoneChanged);
  }

  @override
  void dispose() {
    _timer?.cancel();
    _countTimer?.cancel();
    _cookieCtrl.dispose();
    _phoneCtrl.removeListener(_onPhoneChanged);
    _phoneCtrl.dispose();
    _codeCtrl.dispose();
    _pwdCtrl.dispose();
    super.dispose();
  }

  void _onPhoneChanged() {
    if (mounted) setState(() {});
  }

  bool get _phoneValid => _phoneRe.hasMatch(_phoneCtrl.text.trim());

  void _startCountdown() {
    _countTimer?.cancel();
    setState(() => _countdown = 60);
    _countTimer = Timer.periodic(const Duration(seconds: 1), (t) {
      if (!mounted) {
        t.cancel();
        return;
      }
      if (_countdown <= 1) {
        t.cancel();
        setState(() => _countdown = 0);
      } else {
        setState(() => _countdown--);
      }
    });
  }

  Future<void> _sendCode() async {
    FocusScope.of(context).unfocus();
    final phone = _phoneCtrl.text.trim();
    if (!_phoneRe.hasMatch(phone)) {
      setState(() {
        _phoneError = '请输入正确的 11 位手机号';
        _phoneInfo = '';
      });
      return;
    }
    setState(() {
      _sendingCode = true;
      _phoneError = '';
      _phoneInfo = '';
    });
    try {
      await _api.sendLoginCaptcha(phone);
      if (!mounted) return;
      setState(() {
        _sendingCode = false;
        _codeSent = true;
        _phoneInfo = '验证码已发送至 $phone，请注意查收';
      });
      _startCountdown();
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _sendingCode = false;
        _phoneError = e is ApiException ? e.message : '验证码发送失败，请稍后重试';
      });
    }
  }

  Future<void> _submitPhone() async {
    FocusScope.of(context).unfocus();
    final phone = _phoneCtrl.text.trim();
    if (!_phoneRe.hasMatch(phone)) {
      setState(() {
        _phoneError = '请输入正确的 11 位手机号';
        _phoneInfo = '';
      });
      return;
    }
    if (_usePassword) {
      if (_pwdCtrl.text.isEmpty) {
        setState(() => _phoneError = '请输入登录密码');
        return;
      }
    } else if (_codeCtrl.text.trim().isEmpty) {
      setState(() => _phoneError = '请输入短信验证码');
      return;
    }
    setState(() {
      _phoneBusy = true;
      _phoneError = '';
      _phoneInfo = '';
    });
    try {
      await _api.loginWithCellphone(
        phone,
        captcha: _usePassword ? '' : _codeCtrl.text.trim(),
        password: _usePassword ? _pwdCtrl.text : '',
      );
      if (!mounted) return;
      Navigator.of(context).pop(true);
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _phoneBusy = false;
        _phoneError = e is ApiException ? e.message : '登录失败，请稍后重试';
      });
    }
  }

  void _stopPoll() {
    _timer?.cancel();
    _timer = null;
    _polling = false;
  }

  Future<void> _startQr() async {
    _stopPoll();
    _unknown = 0;
    if (!mounted) return;
    setState(() {
      _phase = _QrPhase.loading;
      _status = '正在获取二维码…';
      _key = null;
      _url = null;
    });
    try {
      final k = await _api.qrKey();
      if (!mounted) return;
      setState(() {
        _key = k.key;
        _url = k.url;
        _phase = _QrPhase.ready;
        _status = '打开网易云音乐 App，扫一扫登录';
      });
      _timer = Timer.periodic(const Duration(seconds: 2), (_) => _pollQr());
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _phase = _QrPhase.error;
        _status = e is ApiException ? e.message : '获取二维码失败，请检查网络';
      });
    }
  }

  Future<void> _pollQr() async {
    final key = _key;
    if (key == null || _polling || _timer == null) return;
    _polling = true;
    try {
      final r = await _api.qrCheck(key);
      if (!mounted) return;
      if (r.code == 800) {
        _stopPoll();
        setState(() {
          _phase = _QrPhase.expired;
          _status = '二维码已过期，点击刷新';
        });
      } else if (r.code == 801) {
        _unknown = 0;
        if (_phase != _QrPhase.ready) {
          setState(() {
            _phase = _QrPhase.ready;
            _status = '打开网易云音乐 App，扫一扫登录';
          });
        }
      } else if (r.code == 802) {
        _unknown = 0;
        setState(() {
          _phase = _QrPhase.scanned;
          _status = '已扫码，请在手机上确认登录';
        });
      } else if (r.code == 803) {
        _stopPoll();
        setState(() {
          _phase = _QrPhase.success;
          _status = '登录成功';
        });
        await Future.delayed(const Duration(milliseconds: 350));
        if (mounted) Navigator.of(context).pop(true);
      } else if (r.code == 8821) {
        _stopPoll();
        setState(() {
          _phase = _QrPhase.limited;
          _status = '账号触发了网易云安全验证（8821），请改用网页登录';
        });
      } else {
        _unknown++;
        if (_unknown >= 4) {
          _stopPoll();
          setState(() {
            _phase = _QrPhase.limited;
            _status = '扫码登录被限制，请改用网页登录';
          });
        }
      }
    } catch (_) {
      _unknown++;
      if (_unknown >= 4 && mounted) {
        _stopPoll();
        setState(() {
          _phase = _QrPhase.limited;
          _status = '扫码登录被限制，请改用网页登录';
        });
      }
    } finally {
      _polling = false;
    }
  }

  Future<void> _submitCookie() async {
    FocusScope.of(context).unfocus();
    final text = _cookieCtrl.text.trim();
    if (text.isEmpty) {
      setState(() => _cookieError = '请先粘贴 Cookie');
      return;
    }
    setState(() {
      _cookieBusy = true;
      _cookieError = '';
    });
    try {
      await _api.loginWithCookie(text);
      if (!mounted) return;
      Navigator.of(context).pop(true);
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _cookieBusy = false;
        _cookieError = e is ApiException ? e.message : '登录失败，请检查 Cookie 是否有效';
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final bottomInset = MediaQuery.viewInsetsOf(context).bottom;
    final screenH = MediaQuery.sizeOf(context).height;
    final sheetH = bottomInset > 0 ? (screenH - bottomInset) : screenH * 0.84;
    return Padding(
      padding: EdgeInsets.only(bottom: bottomInset),
      child: Container(
        height: sheetH.clamp(320.0, screenH * 0.9),
        decoration: const BoxDecoration(
          color: kCard,
          borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
        ),
        child: SafeArea(
          top: false,
          child: Column(
            children: [
              const SizedBox(height: 10),
              Container(width: 36, height: 4, decoration: BoxDecoration(color: const Color(0xFF48484A), borderRadius: BorderRadius.circular(2))),
              Padding(
                padding: const EdgeInsets.fromLTRB(20, 8, 8, 0),
                child: Row(
                  children: [
                    const Expanded(child: Text('登录网易云音乐', style: TextStyle(fontSize: 20, fontWeight: FontWeight.w700))),
                    IconButton(
                      icon: const Icon(Icons.close_rounded),
                      color: kSub,
                      onPressed: () => Navigator.of(context).maybePop(),
                    ),
                  ],
                ),
              ),
              Padding(padding: const EdgeInsets.fromLTRB(20, 4, 20, 12), child: _segmented()),
              Expanded(
                child: switch (_tab) {
                  0 => _qrView(),
                  1 => _phoneView(),
                  2 => _webView(),
                  _ => _cookieView(),
                },
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _segmented() {
    Widget btn(String label, int idx) {
      final active = _tab == idx;
      return Expanded(
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: () => setState(() => _tab = idx),
          child: Container(
            alignment: Alignment.center,
            decoration: BoxDecoration(
              color: active ? kCard3 : Colors.transparent,
              borderRadius: BorderRadius.circular(8),
            ),
            child: Text(label, style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w600, color: active ? Colors.white : kSub)),
          ),
        ),
      );
    }

    return Container(
      height: 38,
      padding: const EdgeInsets.all(2),
      decoration: BoxDecoration(color: kCard2, borderRadius: BorderRadius.circular(10)),
      child: Row(children: [btn('扫码登录', 0), btn('手机号登录', 1), btn('网页登录', 2), btn('Cookie', 3)]),
    );
  }

  Widget _qrView() {
    final statusColor = switch (_phase) {
      _QrPhase.scanned => const Color(0xFFFFD60A),
      _QrPhase.expired || _QrPhase.error || _QrPhase.limited => const Color(0xFFFF9F0A),
      _QrPhase.success => const Color(0xFF30D158),
      _ => kSub,
    };
    return SingleChildScrollView(
      padding: const EdgeInsets.fromLTRB(24, 4, 24, 20),
      child: Column(
        children: [
          const SizedBox(height: 4),
          Container(
            width: 232,
            height: 232,
            decoration: BoxDecoration(color: Colors.white, borderRadius: BorderRadius.circular(16)),
            clipBehavior: Clip.antiAlias,
            child: _qrContent(),
          ),
          const SizedBox(height: 16),
          Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              if (_phase == _QrPhase.ready || _phase == _QrPhase.scanned) ...[
                const SizedBox(width: 14, height: 14, child: CircularProgressIndicator(strokeWidth: 1.8, color: Colors.white54)),
                const SizedBox(width: 8),
              ],
              Flexible(
                child: Text(
                  _status,
                  textAlign: TextAlign.center,
                  style: TextStyle(fontSize: 14, fontWeight: FontWeight.w500, color: statusColor),
                ),
              ),
            ],
          ),
          const SizedBox(height: 16),
          Container(
            padding: const EdgeInsets.all(12),
            decoration: BoxDecoration(color: kCard2, borderRadius: BorderRadius.circular(12)),
            child: const Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Icon(Icons.info_outline_rounded, size: 18, color: kSub),
                SizedBox(width: 8),
                Expanded(
                  child: Text(
                    '打开手机上的网易云音乐 App → 点右上角「扫一扫」，扫描二维码并在手机上确认登录。',
                    style: TextStyle(fontSize: 12.5, color: kSub, height: 1.5),
                  ),
                ),
              ],
            ),
          ),
          if (_phase == _QrPhase.limited) ...[
            const SizedBox(height: 14),
            Wrap(
              spacing: 10,
              runSpacing: 8,
              alignment: WrapAlignment.center,
              children: [
                AppButton(label: '改用网页登录', icon: Icons.language_rounded, small: true, onTap: () => setState(() => _tab = 2)),
                AppButton(label: '手机号登录', icon: Icons.smartphone_rounded, small: true, primary: false, onTap: () => setState(() => _tab = 1)),
                AppButton(label: 'Cookie 登录', icon: Icons.key_rounded, small: true, primary: false, onTap: () => setState(() => _tab = 3)),
              ],
            ),
          ],
        ],
      ),
    );
  }

  Widget _qrContent() {
    switch (_phase) {
      case _QrPhase.loading:
        return const Center(child: SizedBox(width: 28, height: 28, child: CircularProgressIndicator(strokeWidth: 2.4, color: Colors.black45)));
      case _QrPhase.error:
        return Center(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Icon(Icons.wifi_off_rounded, size: 40, color: Colors.black38),
              const SizedBox(height: 8),
              TextButton(onPressed: _startQr, child: const Text('重试', style: TextStyle(color: Colors.black87, fontWeight: FontWeight.w600))),
            ],
          ),
        );
      case _QrPhase.expired:
        return Stack(
          fit: StackFit.expand,
          children: [
            if (_url != null)
              Opacity(
                opacity: 0.15,
                child: QrImageView(data: _url!, version: QrVersions.auto, backgroundColor: Colors.white, padding: const EdgeInsets.all(8)),
              ),
            Center(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  const Text('二维码已过期', style: TextStyle(fontSize: 14, color: Colors.black87, fontWeight: FontWeight.w600)),
                  const SizedBox(height: 10),
                  AppButton(label: '刷新二维码', small: true, onTap: _startQr),
                ],
              ),
            ),
          ],
        );
      case _QrPhase.limited:
        return Center(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Icon(Icons.link_off_rounded, size: 40, color: Colors.black38),
              const SizedBox(height: 8),
              TextButton(onPressed: _startQr, child: const Text('重新获取', style: TextStyle(color: Colors.black87, fontWeight: FontWeight.w600))),
            ],
          ),
        );
      case _QrPhase.ready:
      case _QrPhase.scanned:
      case _QrPhase.success:
        if (_url == null) {
          return const Center(child: SizedBox(width: 28, height: 28, child: CircularProgressIndicator(strokeWidth: 2.4, color: Colors.black45)));
        }
        return QrImageView(
          data: _url!,
          version: QrVersions.auto,
          backgroundColor: Colors.white,
          padding: const EdgeInsets.all(10),
        );
    }
  }

  InputDecoration _phoneDeco(String hint) {
    return InputDecoration(
      filled: true,
      fillColor: kCard2,
      hintText: hint,
      hintStyle: const TextStyle(color: kSub2, fontSize: 14),
      counterText: '',
      border: OutlineInputBorder(borderRadius: BorderRadius.circular(12), borderSide: BorderSide.none),
      enabledBorder: OutlineInputBorder(borderRadius: BorderRadius.circular(12), borderSide: BorderSide.none),
      focusedBorder: OutlineInputBorder(borderRadius: BorderRadius.circular(12), borderSide: const BorderSide(color: kAccent, width: 1)),
      contentPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 13),
    );
  }

  Widget _phoneView() {
    final canSend = _phoneValid && _countdown == 0 && !_sendingCode;
    return SingleChildScrollView(
      padding: const EdgeInsets.fromLTRB(20, 4, 20, 24),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Text('手机号登录', style: TextStyle(fontSize: 14.5, fontWeight: FontWeight.w600)),
          const SizedBox(height: 6),
          Text(
            _usePassword ? '使用网易云音乐账号绑定的手机号和登录密码登录。' : '使用网易云音乐绑定的手机号获取短信验证码登录；未注册的手机号验证后将自动创建账号。',
            style: const TextStyle(fontSize: 12.5, color: kSub, height: 1.55),
          ),
          const SizedBox(height: 14),
          Row(
            children: [
              Container(
                height: 46,
                padding: const EdgeInsets.symmetric(horizontal: 12),
                alignment: Alignment.center,
                decoration: BoxDecoration(color: kCard2, borderRadius: BorderRadius.circular(12)),
                child: const Text('+86', style: TextStyle(fontSize: 14.5, fontWeight: FontWeight.w500)),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: TextField(
                  controller: _phoneCtrl,
                  keyboardType: TextInputType.phone,
                  maxLength: 11,
                  inputFormatters: [FilteringTextInputFormatter.digitsOnly],
                  style: const TextStyle(fontSize: 15, letterSpacing: 0.5),
                  onChanged: (_) {
                    if (_phoneError.isNotEmpty || _phoneInfo.isNotEmpty) {
                      setState(() {
                        _phoneError = '';
                        _phoneInfo = '';
                      });
                    }
                  },
                  decoration: _phoneDeco('请输入手机号'),
                ),
              ),
            ],
          ),
          const SizedBox(height: 10),
          if (!_usePassword)
            Row(
              children: [
                Expanded(
                  child: TextField(
                    controller: _codeCtrl,
                    keyboardType: TextInputType.number,
                    maxLength: 6,
                    inputFormatters: [FilteringTextInputFormatter.digitsOnly],
                    style: const TextStyle(fontSize: 15, letterSpacing: 1.5),
                    onChanged: (_) {
                      if (_phoneError.isNotEmpty) setState(() => _phoneError = '');
                    },
                    onSubmitted: (_) => _submitPhone(),
                    decoration: _phoneDeco('请输入短信验证码'),
                  ),
                ),
                const SizedBox(width: 8),
                GestureDetector(
                  behavior: HitTestBehavior.opaque,
                  onTap: canSend ? _sendCode : null,
                  child: Container(
                    height: 46,
                    constraints: const BoxConstraints(minWidth: 110),
                    padding: const EdgeInsets.symmetric(horizontal: 12),
                    alignment: Alignment.center,
                    decoration: BoxDecoration(
                      color: canSend ? kAccent : kCard3,
                      borderRadius: BorderRadius.circular(12),
                    ),
                    child: _sendingCode
                        ? const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white))
                        : Text(
                            _countdown > 0 ? '${_countdown}s 后重发' : (_codeSent ? '重新获取' : '获取验证码'),
                            style: TextStyle(fontSize: 13.5, fontWeight: FontWeight.w600, color: canSend ? Colors.white : kSub),
                          ),
                  ),
                ),
              ],
            )
          else
            TextField(
              controller: _pwdCtrl,
              obscureText: !_pwdVisible,
              style: const TextStyle(fontSize: 15),
              onChanged: (_) {
                if (_phoneError.isNotEmpty) setState(() => _phoneError = '');
              },
              onSubmitted: (_) => _submitPhone(),
              decoration: _phoneDeco('请输入登录密码').copyWith(
                suffixIcon: IconButton(
                  icon: Icon(_pwdVisible ? Icons.visibility_off_rounded : Icons.visibility_rounded, size: 20, color: kSub),
                  onPressed: () => setState(() => _pwdVisible = !_pwdVisible),
                ),
              ),
            ),
          if (_phoneInfo.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(top: 8),
              child: Row(
                children: [
                  const Icon(Icons.check_circle_rounded, size: 15, color: Color(0xFF30D158)),
                  const SizedBox(width: 5),
                  Expanded(child: Text(_phoneInfo, style: const TextStyle(fontSize: 12.5, color: Color(0xFF30D158)))),
                ],
              ),
            ),
          if (_phoneError.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(top: 8),
              child: Text(_phoneError, style: const TextStyle(fontSize: 13, color: Color(0xFFFF6B6B))),
            ),
          if (_phoneError.contains('网页登录'))
            Padding(
              padding: const EdgeInsets.only(top: 10),
              child: AppButton(label: '去网页登录', icon: Icons.language_rounded, small: true, onTap: () => setState(() => _tab = 2)),
            ),
          const SizedBox(height: 18),
          Center(
            child: AppButton(
              label: _usePassword ? '密码登录' : '验证码登录',
              icon: Icons.login_rounded,
              busy: _phoneBusy,
              onTap: _phoneBusy ? null : _submitPhone,
            ),
          ),
          const SizedBox(height: 2),
          Center(
            child: TextButton(
              onPressed: _phoneBusy
                  ? null
                  : () => setState(() {
                        _usePassword = !_usePassword;
                        _phoneError = '';
                        _phoneInfo = '';
                      }),
              style: TextButton.styleFrom(foregroundColor: kAccent, minimumSize: Size.zero, padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8)),
              child: Text(_usePassword ? '使用短信验证码登录' : '使用密码登录', style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w500)),
            ),
          ),
          Container(
            margin: const EdgeInsets.only(top: 2),
            padding: const EdgeInsets.all(12),
            decoration: BoxDecoration(color: kCard2, borderRadius: BorderRadius.circular(12)),
            child: const Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Icon(Icons.info_outline_rounded, size: 18, color: kSub),
                SizedBox(width: 8),
                Expanded(
                  child: Text(
                    '短信验证码有时会受风控影响收不到，或提示「请切换其他登录方式」；可改用「网页登录」在官方页面登录，或使用密码登录、Cookie 登录。',
                    style: TextStyle(fontSize: 12, color: kSub, height: 1.5),
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Future<void> _openWebLogin() async {
    if (!webLoginSupported) {
      showToast(context, '网页登录仅支持 Android / iOS 手机端');
      return;
    }
    final ok = await openWebLogin(context);
    if (ok == true && mounted) Navigator.of(context).pop(true);
  }

  Widget _webView() {
    return SingleChildScrollView(
      padding: const EdgeInsets.fromLTRB(20, 4, 20, 24),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Text('官方网页登录（推荐）', style: TextStyle(fontSize: 14.5, fontWeight: FontWeight.w600)),
          const SizedBox(height: 6),
          const Text(
            '在 App 内置浏览器里打开网易云官方登录页，用短信验证码、密码或扫码完成登录，登录成功后会自动返回并同步账号。遇到「请切换其他登录方式或升级新版本再试」（8821）时，这是最稳妥的方式。',
            style: TextStyle(fontSize: 12.5, color: kSub, height: 1.55),
          ),
          const SizedBox(height: 16),
          Center(
            child: AppButton(
              label: '打开官方登录页',
              icon: Icons.language_rounded,
              onTap: _openWebLogin,
            ),
          ),
          if (!webLoginSupported) ...[
            const SizedBox(height: 10),
            const Center(
              child: Text('网页登录目前仅支持 Android / iOS 手机端', style: TextStyle(fontSize: 12, color: Color(0xFFFF9F0A))),
            ),
          ],
          const SizedBox(height: 18),
          Container(
            padding: const EdgeInsets.all(12),
            decoration: BoxDecoration(color: kCard2, borderRadius: BorderRadius.circular(12)),
            child: const Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text('操作步骤', style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600)),
                SizedBox(height: 8),
                Text(
                  '1. 点击上方按钮，等待网易云官方登录页加载完成；\n2. 在页面里选择手机号验证码 / 密码 / 扫码登录；\n3. 登录成功后页面会自动关闭，回到 App 即为已登录状态。',
                  style: TextStyle(fontSize: 12.5, color: kSub, height: 1.65),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _cookieView() {
    return SingleChildScrollView(
      padding: const EdgeInsets.fromLTRB(20, 4, 20, 24),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Text('从浏览器复制 Cookie 粘贴到下方', style: TextStyle(fontSize: 14.5, fontWeight: FontWeight.w600)),
          const SizedBox(height: 6),
          const Text(
            '在电脑浏览器打开 music.163.com 并登录 → 按 F12 打开开发者工具 → 在 Network（网络）里任意请求的请求头中找到 Cookie，或在 Application → Cookies 中复制 music.163.com 的整串 Cookie（必须包含 MUSIC_U）。',
            style: TextStyle(fontSize: 12.5, color: kSub, height: 1.55),
          ),
          const SizedBox(height: 12),
          TextField(
            controller: _cookieCtrl,
            maxLines: 5,
            minLines: 4,
            autocorrect: false,
            enableSuggestions: false,
            keyboardType: TextInputType.multiline,
            style: const TextStyle(fontSize: 13, height: 1.45),
            onChanged: (_) {
              if (_cookieError.isNotEmpty) setState(() => _cookieError = '');
            },
            decoration: InputDecoration(
              filled: true,
              fillColor: kCard2,
              hintText: 'MUSIC_U=...; __csrf=...',
              hintStyle: const TextStyle(color: kSub2, fontSize: 13),
              border: OutlineInputBorder(borderRadius: BorderRadius.circular(12), borderSide: BorderSide.none),
              enabledBorder: OutlineInputBorder(borderRadius: BorderRadius.circular(12), borderSide: BorderSide.none),
              focusedBorder: OutlineInputBorder(borderRadius: BorderRadius.circular(12), borderSide: const BorderSide(color: kAccent, width: 1)),
              contentPadding: const EdgeInsets.all(12),
            ),
          ),
          if (_cookieError.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(top: 8),
              child: Text(_cookieError, style: const TextStyle(fontSize: 13, color: Color(0xFFFF6B6B))),
            ),
          const SizedBox(height: 18),
          Center(child: AppButton(label: '登录', icon: Icons.login_rounded, busy: _cookieBusy, onTap: _cookieBusy ? null : _submitCookie)),
        ],
      ),
    );
  }
}
