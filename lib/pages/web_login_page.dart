import 'dart:async';
import 'dart:io' show Platform;

import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_inappwebview/flutter_inappwebview.dart';

import '../app_scope.dart';
import '../models.dart';
import '../theme.dart';

/// 网页登录是否可用（Android / iOS 的原生 WebView，以及 Windows 的 WebView2）
bool get webLoginSupported =>
    !kIsWeb && (Platform.isAndroid || Platform.isIOS || Platform.isWindows);

/// 打开内置网页登录：加载网易云官方登录页，登录成功后自动读取 Cookie 并完成登录。
Future<bool?> openWebLogin(BuildContext context) {
  return Navigator.of(context)
      .push<bool>(
        MaterialPageRoute(
          builder: (_) => Theme(
            data: buildAppTheme(),
            child: const AnnotatedRegion<SystemUiOverlayStyle>(
              value: SystemUiOverlayStyle(
                statusBarColor: Colors.transparent,
                statusBarIconBrightness: Brightness.light,
                statusBarBrightness: Brightness.dark,
              ),
              child: WebLoginPage(),
            ),
          ),
        ),
      )
      .whenComplete(applySystemUi);
}

class WebLoginPage extends StatefulWidget {
  const WebLoginPage({super.key});

  @override
  State<WebLoginPage> createState() => _WebLoginPageState();
}

class _WebLoginPageState extends State<WebLoginPage> {
  final CookieManager _cookies = CookieManager.instance();
  InAppWebViewController? _controller;
  Timer? _poll;
  bool _checking = false;
  bool _finishing = false;
  String? _error;
  String? _triedMusicU;
  double _progress = 0;

  @override
  void initState() {
    super.initState();
    // 清掉旧的网页登录态，避免误读上一个账号的 Cookie
    unawaited(_cookies.deleteAllCookies().catchError((_) => false));
    _poll = Timer.periodic(
      const Duration(milliseconds: 1500),
      (_) => _checkCookies(),
    );
  }

  @override
  void dispose() {
    _poll?.cancel();
    super.dispose();
  }

  Future<void> _checkCookies() async {
    if (_checking || _finishing || !mounted) return;
    _checking = true;
    try {
      final jar = <String, String>{};
      for (final host in ['https://music.163.com', 'https://y.music.163.com']) {
        try {
          final list = await _cookies.getCookies(url: WebUri(host));
          for (final c in list) {
            if (c.name.isNotEmpty && c.value.isNotEmpty) jar[c.name] = c.value;
          }
        } catch (_) {}
      }
      final musicU = jar['MUSIC_U'] ?? '';
      if (musicU.length > 20 && musicU != _triedMusicU) {
        _triedMusicU = musicU;
        await _finishLogin(jar);
      }
    } finally {
      _checking = false;
    }
  }

  Future<void> _finishLogin(Map<String, String> jar) async {
    if (!mounted) return;
    final api = AppScope.of(context).api;
    final cookieStr = jar.entries.map((e) => '${e.key}=${e.value}').join('; ');
    setState(() {
      _finishing = true;
      _error = null;
    });
    try {
      await api.loginWithCookie(cookieStr);
      if (!mounted) return;
      Navigator.of(context).pop(true);
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _finishing = false;
        _error = e is ApiException
            ? '已检测到登录，但校验失败：${e.message}'
            : '登录校验失败，请点击重试';
      });
    }
  }

  void _retryCheck() {
    _triedMusicU = null;
    setState(() => _error = null);
    _checkCookies();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: kBg,
      body: SafeArea(
        child: Column(
          children: [
            _topBar(),
            Expanded(
              child: Stack(
                children: [
                  InAppWebView(
                    initialUrlRequest: URLRequest(
                      url: WebUri('https://music.163.com/login'),
                    ),
                    initialSettings: InAppWebViewSettings(
                      javaScriptEnabled: true,
                      domStorageEnabled: true,
                      databaseEnabled: true,
                      thirdPartyCookiesEnabled: true,
                      supportZoom: true,
                      transparentBackground: false,
                    ),
                    onWebViewCreated: (c) => _controller = c,
                    onLoadStart: (_, __) {
                      if (!mounted) return;
                      if (_error != null) setState(() => _error = null);
                    },
                    onProgressChanged: (_, progress) {
                      if (!mounted) return;
                      setState(() => _progress = progress / 100);
                    },
                    onLoadStop: (_, __) async {
                      if (!mounted) return;
                      setState(() => _progress = 1);
                      await _checkCookies();
                    },
                    onReceivedError: (_, request, error) {
                      if (!mounted) return;
                      if (request.isForMainFrame ?? true) {
                        setState(() => _error = '官方登录页加载失败，请检查网络后重试');
                      }
                    },
                  ),
                  if (_progress < 1 && !_finishing)
                    Positioned(
                      top: 0,
                      left: 0,
                      right: 0,
                      child: LinearProgressIndicator(
                        value: _progress > 0 ? _progress : null,
                        minHeight: 2,
                        backgroundColor: Colors.transparent,
                        color: kAccent,
                      ),
                    ),
                  if (_error != null && !_finishing)
                    Positioned(
                      left: 12,
                      right: 12,
                      bottom: 12,
                      child: Container(
                        padding: const EdgeInsets.fromLTRB(14, 10, 8, 10),
                        decoration: BoxDecoration(
                          color: const Color(0xF22C2C2E),
                          borderRadius: BorderRadius.circular(12),
                        ),
                        child: Row(
                          children: [
                            const Icon(
                              Icons.error_outline_rounded,
                              size: 18,
                              color: Color(0xFFFF9F0A),
                            ),
                            const SizedBox(width: 8),
                            Expanded(
                              child: Text(
                                _error!,
                                style: const TextStyle(
                                  fontSize: 13,
                                  color: Colors.white,
                                  height: 1.4,
                                ),
                              ),
                            ),
                            TextButton(
                              onPressed: _retryCheck,
                              style: TextButton.styleFrom(
                                foregroundColor: kAccent,
                                minimumSize: Size.zero,
                              ),
                              child: const Text(
                                '重试',
                                style: TextStyle(fontWeight: FontWeight.w600),
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  if (_finishing)
                    Positioned.fill(
                      child: Container(
                        color: const Color(0xB3000000),
                        alignment: Alignment.center,
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          children: const [
                            SizedBox(
                              width: 28,
                              height: 28,
                              child: CircularProgressIndicator(
                                strokeWidth: 2.4,
                                color: Colors.white,
                              ),
                            ),
                            SizedBox(height: 14),
                            Text(
                              '登录成功，正在同步账号…',
                              style: TextStyle(
                                fontSize: 14,
                                color: Colors.white,
                                fontWeight: FontWeight.w500,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _topBar() {
    return Container(
      height: 54,
      color: kBg,
      padding: const EdgeInsets.only(right: 4),
      child: Row(
        children: [
          IconButton(
            icon: const Icon(Icons.close_rounded),
            color: Colors.white,
            onPressed: () => Navigator.of(context).maybePop(),
          ),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisAlignment: MainAxisAlignment.center,
              children: const [
                Text(
                  '网易云官方网页登录',
                  style: TextStyle(fontSize: 16, fontWeight: FontWeight.w600),
                ),
                Text(
                  '短信、密码或扫码均可，登录后自动返回',
                  style: TextStyle(fontSize: 11.5, color: kSub, height: 1.4),
                ),
              ],
            ),
          ),
          IconButton(
            icon: const Icon(Icons.refresh_rounded, size: 21),
            color: kSub,
            onPressed: () => _controller?.reload(),
          ),
        ],
      ),
    );
  }
}
