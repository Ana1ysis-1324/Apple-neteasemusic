/// 网易云音乐客户端：登录态、请求队列、风控退避、各业务接口
library;

import 'dart:async';
import 'dart:convert';
import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';

import '../models.dart';
import 'crypto.dart';

const kUserAgent =
    'Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/124.0.0.0 Safari/537.36';

const kDefaultResolver =
    'https://api.injahow.cn/meting/?server=netease&type=url&id={id}';

/// 音质档位（从低到高），与网易云 `level` 参数一致。
const List<String> kQualityLevels = <String>[
  'standard',
  'higher',
  'exhigh',
  'lossless',
  'hires',
];

/// 设置页展示用的音质名称。
const Map<String, String> kQualityLabels = <String, String>{
  'standard': '标准',
  'higher': '较高',
  'exhigh': '高品质',
  'lossless': '无损',
  'hires': 'Hi-Res',
};

/// 设置页展示用的音质说明。
const Map<String, String> kQualityDescriptions = <String, String>{
  'standard': '128 kbps · 省流量',
  'higher': '192 kbps · 均衡',
  'exhigh': '320 kbps · 高品音质',
  'lossless': 'FLAC 无损',
  'hires': '48 kHz / 24 bit 高解析',
};

/// 均衡器参考频段（Hz），与常见 5 段均衡器一致。
const List<double> kEqBandFreqs = <double>[60, 230, 910, 3600, 14000];

/// 均衡器频段标签。
const List<String> kEqBandLabels = <String>[
  '60Hz',
  '230Hz',
  '910Hz',
  '3.6kHz',
  '14kHz',
];

/// 均衡器单段增益的上下限（dB）。
const double kEqGainBound = 12;

/// 均衡器预设：`gains` 为 5 个参考频段的增益（dB），与 [kEqBandFreqs] 一一对应。
class EqPreset {
  const EqPreset(this.id, this.name, this.gains);

  final String id;
  final String name;
  final List<double> gains;
}

/// 内置均衡器预设（参照常见播放器 / 网易云均衡器的风格）。
const List<EqPreset> kEqPresets = <EqPreset>[
  EqPreset('flat', '平坦', <double>[0, 0, 0, 0, 0]),
  EqPreset('pop', '流行', <double>[-1, 2, 4, 2, -1]),
  EqPreset('rock', '摇滚', <double>[5, 3, -1, 3, 5]),
  EqPreset('jazz', '爵士', <double>[3, 1, -1, 1, 3]),
  EqPreset('classical', '古典', <double>[4, 2, -1, 2, 4]),
  EqPreset('electronic', '电子', <double>[5, 3, -1, 2, 5]),
  EqPreset('vocal', '人声', <double>[-2, 0, 4, 3, 0]),
  EqPreset('acoustic', '原声', <double>[3, 1, 0, 2, 3]),
  EqPreset('bass', '低音增强', <double>[6, 4, 0, -1, 0]),
  EqPreset('treble', '高音增强', <double>[0, -1, 1, 4, 5]),
  EqPreset('night', '夜间', <double>[-4, -1, 2, 1, -3]),
];

/// 按 id 查找预设；custom 或未知 id 返回平坦预设。
EqPreset eqPresetById(String id) {
  for (final p in kEqPresets) {
    if (p.id == id) return p;
  }
  return kEqPresets.first;
}

final RegExp _keepCookie = RegExp(
  r'^(MUSIC_U|__csrf|MUSIC_A|NMTID|__remember_me|_ntes_nuid|_ntes_nnid|WNMCID|JSESSIONID-WYYY|MUSIC_SNS|P_INFO)$',
);

class NetEaseClient extends ChangeNotifier {
  NetEaseClient(this._prefs) {
    _restore();
  }

  final SharedPreferences _prefs;
  final http.Client _http = http.Client();
  final Map<String, String> _cookie = {};
  Profile? _profile;
  bool _fallback = true;
  String _resolverUrl = kDefaultResolver;

  // 播放设置（对应网易云音乐的「播放设置」）
  bool _smartTransition = false;
  bool _fadeEnabled = true;
  bool _mixWithOtherApps = false;
  String _wifiQuality = 'exhigh';
  String _cellularQuality = 'standard';

  // 均衡器：默认关闭；eqPreset 为预设 id（'custom' 表示用户手动调过），
  // eqGains 为 5 个参考频段的增益（dB）。
  bool _eqEnabled = false;
  String _eqPreset = 'flat';
  List<double> _eqGains = <double>[0, 0, 0, 0, 0];

  // 当前网络类型缓存（用于选择 WiFi / 流量默认音质）
  static const MethodChannel _networkChannel = MethodChannel(
    'com.applemusic.apple_music_netease/network',
  );
  bool _onWifi = true;
  DateTime? _networkCheckedAt;

  Profile? get profile => _profile;
  bool get fallbackEnabled => _fallback;
  String get resolverUrl => _resolverUrl;
  bool get isLoggedIn => (_cookie['MUSIC_U']?.length ?? 0) > 20;

  bool get smartTransition => _smartTransition;
  bool get fadeEnabled => _fadeEnabled;
  bool get mixWithOtherApps => _mixWithOtherApps;
  String get wifiQuality => _wifiQuality;
  String get cellularQuality => _cellularQuality;
  bool get eqEnabled => _eqEnabled;
  String get eqPreset => _eqPreset;
  List<double> get eqGains => _eqGains;

  /* ============================ 持久化 ============================ */

  void _restore() {
    try {
      final c = _prefs.getString('cookie_jar');
      if (c != null && c.isNotEmpty) {
        final m = jsonDecode(c);
        if (m is Map) {
          m.forEach((k, v) => _cookie[k.toString()] = v.toString());
        }
      }
      final p = _prefs.getString('profile');
      if (p != null && p.isNotEmpty) {
        _profile = Profile.fromJson(
          Map<String, dynamic>.from(jsonDecode(p) as Map),
        );
      }
      _fallback = _prefs.getBool('fallback_enabled') ?? true;
      final r = _prefs.getString('resolver_url');
      if (r != null) _resolverUrl = r;
      _smartTransition = _prefs.getBool('smart_transition') ?? false;
      _fadeEnabled = _prefs.getBool('fade_in_out') ?? true;
      _mixWithOtherApps = _prefs.getBool('mix_other_apps') ?? false;
      final wq = _prefs.getString('quality_wifi');
      if (wq != null && kQualityLevels.contains(wq)) _wifiQuality = wq;
      final cq = _prefs.getString('quality_cellular');
      if (cq != null && kQualityLevels.contains(cq)) _cellularQuality = cq;
      _eqEnabled = _prefs.getBool('eq_enabled') ?? false;
      final ep = _prefs.getString('eq_preset');
      if (ep != null && (ep == 'custom' || kEqPresets.any((p) => p.id == ep))) {
        _eqPreset = ep;
      }
      final eg = _prefs.getStringList('eq_gains');
      if (eg != null && eg.length == kEqBandFreqs.length) {
        _eqGains = eg
            .map(
              (e) => (double.tryParse(e) ?? 0)
                  .clamp(-kEqGainBound, kEqGainBound)
                  .toDouble(),
            )
            .toList();
      } else {
        _eqGains = List<double>.of(eqPresetById(_eqPreset).gains);
      }
    } catch (_) {}
  }

  void _saveSession() {
    try {
      if (_cookie.isEmpty) {
        _prefs.remove('cookie_jar');
      } else {
        _prefs.setString('cookie_jar', jsonEncode(_cookie));
      }
      if (_profile == null) {
        _prefs.remove('profile');
      } else {
        _prefs.setString('profile', jsonEncode(_profile!.toJson()));
      }
    } catch (_) {}
  }

  /* ============================ HTTP 基础 ============================ */

  String _cookieHeader() {
    if (!isLoggedIn) return '';
    return _cookie.entries
        .where((e) => _keepCookie.hasMatch(e.key))
        .map((e) => '${e.key}=${e.value}')
        .join('; ');
  }

  void _absorbCookies(http.Response res) {
    List<String> lines = const [];
    try {
      lines = res.headersSplitValues['set-cookie'] ?? const [];
    } catch (_) {}
    if (lines.isEmpty) return;
    var changed = false;
    for (final line in lines) {
      final first = line.split(';').first;
      final idx = first.indexOf('=');
      if (idx <= 0) continue;
      final name = first.substring(0, idx).trim();
      final value = first.substring(idx + 1).trim();
      if (!_keepCookie.hasMatch(name)) continue;
      if (value.isEmpty ||
          RegExp(
            r'^(deleted|expired)$',
            caseSensitive: false,
          ).hasMatch(value)) {
        if (_cookie.remove(name) != null) changed = true;
      } else if (_cookie[name] != value) {
        _cookie[name] = value;
        changed = true;
      }
    }
    if (changed) _saveSession();
  }

  Uri _buildUri(String path, Map<String, dynamic>? params) {
    final base = 'https://music.163.com$path';
    if (params == null || params.isEmpty) return Uri.parse(base);
    final q = params.entries
        .where((e) => e.value != null)
        .map(
          (e) =>
              '${Uri.encodeQueryComponent(e.key)}=${Uri.encodeQueryComponent(e.value.toString())}',
        )
        .join('&');
    return Uri.parse(q.isEmpty ? base : '$base?$q');
  }

  String _formEncode(Map<String, String> data) => data.entries
      .map(
        (e) =>
            '${Uri.encodeQueryComponent(e.key)}=${Uri.encodeQueryComponent(e.value)}',
      )
      .join('&');

  Map<String, dynamic> _decode(http.Response res) {
    try {
      final body = utf8.decode(res.bodyBytes);
      final j = jsonDecode(body);
      if (j is Map) return Map<String, dynamic>.from(j);
      return {'code': -1, 'message': '响应格式异常'};
    } catch (_) {
      return {'code': -1, 'message': '非 JSON 响应 (HTTP ${res.statusCode})'};
    }
  }

  Map<String, String> _headers({bool form = false}) => {
    if (form) 'Content-Type': 'application/x-www-form-urlencoded',
    'Referer': 'https://music.163.com/',
    if (form) 'Origin': 'https://music.163.com',
    'User-Agent': kUserAgent,
    if (isLoggedIn) 'Cookie': _cookieHeader(),
  };

  Future<http.Response> _sendGet(Uri uri, {Map<String, String>? extra}) => _http
      .get(uri, headers: {..._headers(), ...?extra})
      .timeout(const Duration(seconds: 15));

  Future<http.Response> _sendPost(
    Uri uri,
    String body, {
    Map<String, String>? extra,
  }) => _http
      .post(uri, headers: {..._headers(form: true), ...?extra}, body: body)
      .timeout(const Duration(seconds: 15));

  /* ---- 串行队列：网易云对并发请求较敏感 ---- */

  Future<void> _tail = Future.value();
  DateTime _lastAt = DateTime.fromMillisecondsSinceEpoch(0);
  static const int _queueGapMs = 220;

  Future<T> _queued<T>(Future<T> Function() fn, {int? gap}) {
    final prev = _tail;
    final result = prev.then((_) async {
      final g = gap ?? _queueGapMs;
      final elapsed = DateTime.now().difference(_lastAt).inMilliseconds;
      if (elapsed < g) {
        await Future.delayed(Duration(milliseconds: g - elapsed));
      }
      try {
        return await fn();
      } finally {
        _lastAt = DateTime.now();
      }
    });
    _tail = result.then((_) {}, onError: (_) {});
    return result;
  }

  bool _isBlocked(Map<String, dynamic> j) {
    final code = (j['code'] as num?)?.toInt();
    return code == -462 || code == -405;
  }

  Future<Map<String, dynamic>> _withRetry(
    Future<Map<String, dynamic>> Function() fn,
  ) {
    return _queued(() async {
      final first = await fn();
      if (_isBlocked(first)) {
        await Future.delayed(const Duration(milliseconds: 900));
        final second = await fn();
        if (!_isBlocked(second)) return second;
      }
      return first;
    });
  }

  /* ============================ 三种请求通道 ============================ */

  Future<Map<String, dynamic>> _publicGetOnce(
    String path,
    Map<String, dynamic>? params,
  ) async {
    final res = await _sendGet(_buildUri(path, params));
    _absorbCookies(res);
    return _decode(res);
  }

  Future<Map<String, dynamic>> _publicPostOnce(
    String path,
    Map<String, dynamic> data,
  ) async {
    final form = <String, String>{};
    data.forEach((k, v) {
      if (v != null) form[k] = v.toString();
    });
    final res = await _sendPost(
      Uri.parse('https://music.163.com$path'),
      _formEncode(form),
    );
    _absorbCookies(res);
    return _decode(res);
  }

  Future<Map<String, dynamic>> _weapiOnce(
    String uri,
    Map<String, dynamic> data,
  ) async {
    final path = uri.startsWith('/api/')
        ? uri.replaceFirst('/api/', '/weapi/')
        : uri;
    final payload = <String, dynamic>{
      ...data,
      'csrf_token': _cookie['__csrf'] ?? '',
    };
    final enc = weapiEncrypt(payload);
    final res = await _sendPost(
      Uri.parse('https://music.163.com$path'),
      _formEncode(enc),
    );
    _absorbCookies(res);
    return _decode(res);
  }

  Future<Map<String, dynamic>> _eapiOnce(
    String uri,
    Map<String, dynamic> data,
  ) async {
    final apiPath = uri.startsWith('/api/')
        ? uri
        : '/api/${uri.replaceFirst(RegExp(r'^/+'), '')}';
    final enc = eapiEncrypt(apiPath, data);
    final hostPath = apiPath.replaceFirst('/api/', '/eapi/');
    final res = await _sendPost(
      Uri.parse('https://music.163.com$hostPath'),
      _formEncode(enc),
    );
    _absorbCookies(res);
    return _decode(res);
  }

  Future<Map<String, dynamic>> publicGet(
    String path, [
    Map<String, dynamic>? params,
  ]) => _withRetry(() => _publicGetOnce(path, params));

  Future<Map<String, dynamic>> publicPost(
    String path, [
    Map<String, dynamic>? data,
  ]) => _withRetry(() => _publicPostOnce(path, data ?? {}));

  Future<Map<String, dynamic>> weapiRequest(
    String uri, [
    Map<String, dynamic>? data,
  ]) => _queued(() => _weapiOnce(uri, data ?? {}));

  Future<Map<String, dynamic>> eapiRequest(
    String uri, [
    Map<String, dynamic>? data,
  ]) => _withRetry(() => _eapiOnce(uri, data ?? {}));

  /// 明文接口优先，失败或结果不完整时回退 eapi 通道
  Future<Map<String, dynamic>> smartGet(
    String plainPath,
    Map<String, dynamic> params,
    bool Function(Map<String, dynamic>) isValid, {
    String? eapiPath,
  }) async {
    Map<String, dynamic>? j;
    try {
      j = await publicGet(plainPath, params);
    } catch (_) {}
    if (j != null && isValid(j)) return j;
    try {
      final e = await eapiRequest(eapiPath ?? plainPath, params);
      if (isValid(e)) return e;
    } catch (_) {}
    return j ?? {'code': -1};
  }

  /// 匿名设备注册（可选，仅用于提升未登录时的接口可用性）
  Future<void> ensureAnonymousCookie() async {
    if (_cookie.isNotEmpty) return;
    try {
      final rnd = Random.secure();
      final deviceId = List.generate(
        16,
        (_) => rnd.nextInt(256).toRadixString(16).padLeft(2, '0'),
      ).join();
      final username = base64.encode(
        utf8.encode('$deviceId ${cloudMusicEncodeId(deviceId)}'),
      );
      final j = await eapiRequest('/api/register/anonimous', {
        'username': username,
      });
      if (j['code'] == 200) _saveSession();
    } catch (_) {}
  }

  /* ============================ 内存缓存 ============================ */

  final Map<String, _MemEntry> _mem = {};
  final Map<int, _CachedTrack> _urlCache = {};

  Future<T> _memo<T>(String key, Duration ttl, Future<T> Function() fn) async {
    final hit = _mem[key];
    if (hit != null && hit.expires.isAfter(DateTime.now()))
      return hit.value as T;
    final v = await fn();
    _mem[key] = _MemEntry(v, DateTime.now().add(ttl));
    if (_mem.length > 150) _mem.remove(_mem.keys.first);
    return v;
  }

  void clearCaches() {
    _mem.clear();
    _urlCache.clear();
  }

  /* ============================ 账号 / 登录 ============================ */

  Future<Profile?> refreshProfile({bool notify = true}) async {
    if (!isLoggedIn) {
      _profile = null;
      return null;
    }
    try {
      var j = await publicGet('/api/nuser/account/get', {
        'timestamp': DateTime.now().millisecondsSinceEpoch,
      });
      if (j['profile'] == null &&
          !j.containsKey('account') &&
          j['code'] != 301) {
        // 明文接口被风控时尝试 eapi 通道，避免误判登录失效
        try {
          final e = await eapiRequest('/api/nuser/account/get', {});
          if (e['profile'] != null ||
              e.containsKey('account') ||
              e['code'] == 200)
            j = e;
        } catch (_) {}
      }
      if (j['profile'] is Map) {
        _profile = Profile.fromJson(
          Map<String, dynamic>.from(j['profile'] as Map),
        );
        _saveSession();
        if (notify) notifyListeners();
        return _profile;
      }
      if ((j.containsKey('account') && j['account'] == null) ||
          j['code'] == 301) {
        _cookie.remove('MUSIC_U');
        _profile = null;
        _saveSession();
        clearCaches();
        if (notify) notifyListeners();
        return null;
      }
    } catch (_) {}
    return _profile;
  }

  static final RegExp _phonePattern = RegExp(r'^1[3-9]\d{9}$');

  String _errorMessage(Map<String, dynamic> j, String fallback) {
    final m = (j['message'] ?? j['msg'])?.toString().trim() ?? '';
    return m.isEmpty ? fallback : m;
  }

  /// 发送手机号登录验证码（Windows / 桌面端登录使用）。
  Future<void> sendLoginCaptcha(String phone) async {
    final p = phone.trim();
    if (!_phonePattern.hasMatch(p)) {
      throw const ApiException('请输入正确的 11 位手机号');
    }
    final j = await weapiRequest('/weapi/sms/captcha/sent', {
      'cellphone': p,
      'ctcode': '86',
    });
    final code = (j['code'] as num?)?.toInt();
    if (code != 200) {
      throw ApiException(_errorMessage(j, '验证码发送失败，请稍后重试'));
    }
  }

  /// 手机号 + 短信验证码登录（Windows 端没有内置网页登录，改用官方登录接口）。
  Future<void> loginWithCellphone(String phone, String captcha) async {
    final p = phone.trim();
    final c = captcha.trim();
    if (!_phonePattern.hasMatch(p)) {
      throw const ApiException('请输入正确的 11 位手机号');
    }
    if (c.length < 4) throw const ApiException('请输入短信验证码');
    final backupCookie = Map<String, String>.from(_cookie);
    final backupProfile = _profile;
    void restore() {
      _cookie
        ..clear()
        ..addAll(backupCookie);
      _profile = backupProfile;
      _saveSession();
    }

    final j = await weapiRequest('/weapi/login/cellphone', {
      'phone': p,
      'countrycode': '86',
      'captcha': c,
      'rememberLogin': 'true',
    });
    final code = (j['code'] as num?)?.toInt();
    if (code != 200 || !isLoggedIn) {
      restore();
      throw ApiException(_errorMessage(j, '登录失败，请检查手机号与验证码'));
    }
    final prof = await refreshProfile(notify: false);
    if (prof == null) {
      restore();
      throw const ApiException('登录状态校验失败，请重试');
    }
    _saveSession();
    clearCaches();
    notifyListeners();
  }

  /// 网页登录读取到官方 Cookie 后调用：校验并保存登录态。
  /// 普通用户无需手动粘贴 Cookie。
  Future<void> loginWithCookie(String cookieStr) async {
    final clean = cookieStr.trim();
    if (clean.isEmpty) throw const ApiException('未获取到登录信息，请重试');
    final jar = <String, String>{};
    for (final part in clean.split(RegExp(r';\s*'))) {
      final idx = part.indexOf('=');
      if (idx <= 0) continue;
      jar[part.substring(0, idx).trim()] = part.substring(idx + 1).trim();
    }
    if ((jar['MUSIC_U'] ?? '').isEmpty) {
      throw const ApiException('未获取到有效的登录信息，请重新登录');
    }
    final backupCookie = Map<String, String>.from(_cookie);
    final backupProfile = _profile;
    _cookie
      ..clear()
      ..addAll(jar);
    _profile = null;
    final p = await refreshProfile(notify: false);
    if (p == null) {
      _cookie
        ..clear()
        ..addAll(backupCookie);
      _profile = backupProfile;
      _saveSession();
      throw const ApiException('登录状态校验失败，请重新登录');
    }
    _saveSession();
    clearCaches();
    notifyListeners();
  }

  Future<void> logout() async {
    if (isLoggedIn) {
      try {
        await weapiRequest('/weapi/logout', {});
      } catch (_) {}
    }
    _cookie.clear();
    _profile = null;
    _prefs.remove('cookie_jar');
    _prefs.remove('profile');
    clearCaches();
    notifyListeners();
  }

  /* ============================ 业务接口 ============================ */

  /// 首页聚合数据（客户端并行发起，单项失败不影响整体）
  Future<HomeData> loadHome() async {
    final errors = <String>[];
    Future<T> guard<T>(Future<T> Function() run, T fallback) async {
      try {
        return await run();
      } catch (e) {
        errors.add(e is ApiException ? e.message : e.toString());
        return fallback;
      }
    }

    // 先把所有请求挂到内部串行队列上（并行等待），避免逐项等待拖慢首屏。
    final userId = isLoggedIn;
    final recF = guard(() => recommendPlaylists(limit: 12), <Playlist>[]);
    final nsF = guard(() => newSongs(limit: 20), <Song>[]);
    final topF = guard(() => toplist(), <Playlist>[]);
    final dailyF = userId
        ? guard(() => recommendSongs(), <Song>[])
        : Future<List<Song>>.value(const <Song>[]);
    final albumsF = guard(() => newAlbums(limit: 12), <Album>[]);
    final artistsF = guard(() => topArtists(limit: 12), <ArtistSummary>[]);
    final programsF = guard(() => recommendPrograms(limit: 12), <DjProgram>[]);
    final dailyPlF = userId
        ? guard(() => recommendDailyPlaylists(), <Playlist>[])
        : Future<List<Playlist>>.value(const <Playlist>[]);

    final rec = await recF;
    final ns = await nsF;
    final top = await topF;
    final daily = await dailyF;
    final albums = await albumsF;
    final artists = await artistsF;
    final programs = await programsF;
    final dailyPl = await dailyPlF;
    if (rec.isEmpty && ns.isEmpty && top.isEmpty) {
      throw ApiException(errors.isNotEmpty ? errors.first : '加载失败，请稍后重试');
    }
    return HomeData(
      recommend: rec,
      newSongs: ns,
      toplist: top.take(8).toList(),
      daily: daily,
      albums: albums,
      artists: artists,
      programs: programs,
      dailyPlaylists: dailyPl,
    );
  }

  /// 发现页推荐流：分类为「全部」时返回混合推荐，其余分类返回该风格热门歌单。
  Future<DiscoverFeed> loadDiscover({String category = '全部'}) async {
    if (category != '全部') {
      final playlists = await categoryPlaylists(category, limit: 18);
      return DiscoverFeed(playlists: playlists);
    }
    final errors = <String>[];
    Future<T> guard<T>(Future<T> Function() run, T fallback) async {
      try {
        return await run();
      } catch (e) {
        errors.add(e is ApiException ? e.message : e.toString());
        return fallback;
      }
    }

    final recF = guard(() => recommendPlaylists(limit: 12), <Playlist>[]);
    final songsF = guard(() => recommendNewSongs(limit: 12), <Song>[]);
    final albumsF = guard(() => newAlbums(limit: 12), <Album>[]);
    final artistsF = guard(() => topArtists(limit: 12), <ArtistSummary>[]);
    final programsF = guard(() => recommendPrograms(limit: 12), <DjProgram>[]);
    final chartsF = guard(() => toplist(), <Playlist>[]);

    final feed = DiscoverFeed(
      playlists: await recF,
      songs: await songsF,
      albums: await albumsF,
      artists: await artistsF,
      programs: await programsF,
      charts: (await chartsF).take(6).toList(),
    );
    if (feed.isEmpty) {
      throw ApiException(errors.isNotEmpty ? errors.first : '加载失败，请稍后重试');
    }
    return feed;
  }

  /// 立即让首页 / 发现页相关的内存缓存失效（下拉刷新时使用）。
  void clearDiscoveryCache() {
    const prefixes = [
      'rec:',
      'new:',
      'toplist',
      'album:',
      'artists:',
      'artist:',
      'programs:',
      'cat:',
      'dailypl',
    ];
    _mem.removeWhere((k, _) => prefixes.any((p) => k.startsWith(p)));
  }

  /// 新碟上架（`area`：ALL / ZH / EA / KR / JP）。
  Future<List<Album>> newAlbums({
    int limit = 12,
    int offset = 0,
    String area = 'ALL',
  }) {
    return _memo(
      'album:new:$area:$offset:$limit',
      const Duration(minutes: 10),
      () async {
        final j = await smartGet('/api/discovery/newAlbum', {
          'limit': limit,
          'offset': offset,
          'area': area,
        }, (x) => x['albums'] is List);
        final raw = j['albums'];
        if (raw is! List) return <Album>[];
        return raw
            .whereType<Map>()
            .map((e) => Album.fromJson(Map<String, dynamic>.from(e)))
            .where((a) => a.id > 0)
            .take(limit)
            .toList();
      },
    );
  }

  /// 热门歌手（歌手列表按热度返回）。
  Future<List<ArtistSummary>> topArtists({int limit = 12}) {
    return _memo('artists:top:$limit', const Duration(minutes: 30), () async {
      final j = await smartGet('/api/artist/list', {
        'limit': limit,
        'type': 1,
        'area': -1,
        'initial': -1,
        'offset': 0,
      }, (x) => x['artists'] is List);
      final raw = j['artists'];
      if (raw is! List) return <ArtistSummary>[];
      return raw
          .whereType<Map>()
          .map((e) => ArtistSummary.fromJson(Map<String, dynamic>.from(e)))
          .where((a) => a.id > 0)
          .take(limit)
          .toList();
    });
  }

  /// 歌手详情 + 热门歌曲（50 首）。
  Future<ArtistDetail> artistDetail(int id) {
    return _memo('artist:$id', const Duration(minutes: 30), () async {
      final j = await smartGet(
        '/api/v1/artist/$id',
        {},
        (x) => x['artist'] is Map,
      );
      if (j['artist'] is! Map) {
        throw ApiException((j['message'] ?? '歌手不存在').toString());
      }
      final artist = ArtistSummary.fromJson(
        Map<String, dynamic>.from(j['artist'] as Map),
      );
      final songs = <Song>[
        if (j['hotSongs'] is List)
          ...(j['hotSongs'] as List)
              .whereType<Map>()
              .map((e) => Song.fromJson(Map<String, dynamic>.from(e)))
              .where((s) => s.id > 0),
      ];
      return ArtistDetail(artist: artist, hotSongs: songs);
    });
  }

  /// 歌手专辑（热门专辑）。
  Future<List<Album>> artistAlbums(int id, {int limit = 12}) {
    return _memo(
      'artist:albums:$id:$limit',
      const Duration(minutes: 30),
      () async {
        final j = await smartGet('/api/artist/albums/$id', {
          'limit': limit,
          'offset': 0,
        }, (x) => x['hotAlbums'] is List);
        final raw = j['hotAlbums'];
        if (raw is! List) return <Album>[];
        return raw
            .whereType<Map>()
            .map((e) => Album.fromJson(Map<String, dynamic>.from(e)))
            .where((a) => a.id > 0)
            .take(limit)
            .toList();
      },
    );
  }

  /// 推荐新音乐（`/api/personalized/newsong`）。
  Future<List<Song>> recommendNewSongs({int limit = 12}) {
    return _memo('rec:newsong:$limit', const Duration(minutes: 5), () async {
      final j = await smartGet('/api/personalized/newsong', {
        'limit': limit,
        'areaId': 0,
      }, (x) => x['result'] is List);
      final raw = j['result'];
      if (raw is! List) return <Song>[];
      final songs = <Song>[];
      for (final item in raw.whereType<Map>()) {
        final songRaw = item['song'];
        if (songRaw is! Map) continue;
        var song = Song.fromJson(Map<String, dynamic>.from(songRaw));
        if (song.id <= 0) continue;
        if (song.cover.isEmpty) {
          final cover = fixPic((item['picUrl'] ?? '').toString());
          if (cover.isNotEmpty) {
            song = song.withAlbum(
              AlbumRef(id: song.album.id, name: song.album.name, picUrl: cover),
            );
          }
        }
        songs.add(song);
        if (songs.length >= limit) break;
      }
      return songs;
    });
  }

  /// 推荐播客 / 电台节目（`/api/personalized/djprogram`）。
  Future<List<DjProgram>> recommendPrograms({int limit = 12}) {
    return _memo('programs:$limit', const Duration(minutes: 5), () async {
      final j = await smartGet('/api/personalized/djprogram', {
        'limit': limit,
      }, (x) => x['result'] is List);
      final raw = j['result'];
      if (raw is! List) return <DjProgram>[];
      return raw
          .whereType<Map>()
          .map((e) => DjProgram.fromJson(Map<String, dynamic>.from(e)))
          .where((p) => p.id > 0 && p.song.id > 0)
          .take(limit)
          .toList();
    });
  }

  /// 每日推荐歌单（需登录；未登录或接口受限时返回空列表）。
  Future<List<Playlist>> recommendDailyPlaylists() {
    if (!isLoggedIn) return Future.value(const <Playlist>[]);
    return _memo('dailypl', const Duration(minutes: 10), () async {
      final j = await weapiRequest('/api/v1/discovery/recommend/resource', {
        'timestamp': DateTime.now().millisecondsSinceEpoch,
      });
      final raw = j['recommend'];
      if (raw is! List) return <Playlist>[];
      return raw
          .whereType<Map>()
          .map((e) => Playlist.fromJson(Map<String, dynamic>.from(e)))
          .where((p) => p.id > 0)
          .toList();
    });
  }

  /// 按风格分类获取热门歌单（`/api/playlist/list`，明文受限时自动回退 eapi）。
  Future<List<Playlist>> categoryPlaylists(String category, {int limit = 18}) {
    return _memo('cat:$category:$limit', const Duration(minutes: 5), () async {
      final j = await smartGet('/api/playlist/list', {
        'cat': category,
        'limit': limit,
        'offset': 0,
        'total': true,
        'order': 'hot',
      }, (x) => x['playlists'] is List && (x['playlists'] as List).isNotEmpty);
      final raw = j['playlists'];
      if (raw is! List) return <Playlist>[];
      return raw
          .whereType<Map>()
          .map((e) => Playlist.fromJson(Map<String, dynamic>.from(e)))
          .where((p) => p.id > 0)
          .take(limit)
          .toList();
    });
  }

  Future<SearchSongsResult> searchSongs(
    String keyword, {
    int limit = 30,
    int offset = 0,
  }) async {
    final kw = keyword.trim();
    if (kw.isEmpty) return const SearchSongsResult(count: 0, songs: []);
    bool hasSongs(Map<String, dynamic> j) =>
        j['result'] is Map && (j['result'] as Map)['songs'] is List;
    final j = await smartGet(
      '/api/search/get',
      {'s': kw, 'type': 1, 'limit': limit, 'offset': offset},
      hasSongs,
      eapiPath: '/api/cloudsearch/pc',
    );
    var r = j['result'] is Map
        ? Map<String, dynamic>.from(j['result'] as Map)
        : <String, dynamic>{};
    if (!hasSongs(j)) {
      try {
        final w = await weapiRequest('/weapi/cloudsearch/get/web', {
          's': kw,
          'type': 1,
          'limit': limit,
          'offset': offset,
          'total': true,
        });
        if (w['result'] is Map)
          r = Map<String, dynamic>.from(w['result'] as Map);
      } catch (_) {}
    }
    final rawList = r['songs'];
    final songs = <Song>[
      if (rawList is List)
        ...rawList
            .whereType<Map>()
            .map((e) => Song.fromJson(Map<String, dynamic>.from(e)))
            .where((s) => s.id > 0),
    ];
    if (songs.isEmpty &&
        !hasSongs(j) &&
        j['result'] == null &&
        rawList == null) {
      throw const ApiException('搜索服务暂时受限，请稍后重试');
    }
    // 明文搜索接口返回的旧结构不带封面，用歌曲详情接口批量补齐
    if (songs.any((s) => s.album.picUrl.isEmpty)) {
      try {
        final det = await songDetail(songs.map((s) => s.id).toList());
        final map = {for (final d in det) d.id: d};
        for (var i = 0; i < songs.length; i++) {
          final d = map[songs[i].id];
          if (d != null &&
              d.album.picUrl.isNotEmpty &&
              songs[i].album.picUrl.isEmpty) {
            songs[i] = songs[i].withAlbum(
              AlbumRef(
                id: d.album.id != 0 ? d.album.id : songs[i].album.id,
                name: d.album.name.isNotEmpty
                    ? d.album.name
                    : songs[i].album.name,
                picUrl: d.album.picUrl,
              ),
            );
          }
        }
      } catch (_) {}
    }
    return SearchSongsResult(
      count: (r['songCount'] as num?)?.toInt() ?? songs.length,
      songs: songs,
    );
  }

  Future<SearchPlaylistsResult> searchPlaylists(
    String keyword, {
    int limit = 12,
    int offset = 0,
  }) async {
    final kw = keyword.trim();
    if (kw.isEmpty) return const SearchPlaylistsResult(count: 0, playlists: []);
    bool hasPlaylists(Map<String, dynamic> j) =>
        j['result'] is Map && (j['result'] as Map)['playlists'] is List;
    final j = await smartGet(
      '/api/search/get',
      {'s': kw, 'type': 1000, 'limit': limit, 'offset': offset},
      hasPlaylists,
      eapiPath: '/api/cloudsearch/pc',
    );
    var r = j['result'] is Map
        ? Map<String, dynamic>.from(j['result'] as Map)
        : <String, dynamic>{};
    if (!hasPlaylists(j)) {
      try {
        final w = await weapiRequest('/weapi/cloudsearch/get/web', {
          's': kw,
          'type': 1000,
          'limit': limit,
          'offset': offset,
          'total': true,
        });
        if (w['result'] is Map)
          r = Map<String, dynamic>.from(w['result'] as Map);
      } catch (_) {}
    }
    final rawList = r['playlists'];
    final playlists = <Playlist>[
      if (rawList is List)
        ...rawList
            .whereType<Map>()
            .map((e) => Playlist.fromJson(Map<String, dynamic>.from(e)))
            .where((p) => p.id > 0),
    ];
    if (playlists.isEmpty &&
        !hasPlaylists(j) &&
        j['result'] == null &&
        rawList == null) {
      throw const ApiException('歌单搜索暂时受限，请稍后重试');
    }
    return SearchPlaylistsResult(
      count: (r['playlistCount'] as num?)?.toInt() ?? playlists.length,
      playlists: playlists,
    );
  }

  Future<PlaylistDetail> playlistDetail(int id) {
    return _memo('playlist:$id', const Duration(minutes: 15), () async {
      final params = {'id': id, 'n': 1000, 's': 8};
      Map<String, dynamic>? j;
      try {
        j = await publicGet('/api/v6/playlist/detail', params);
      } catch (_) {}
      if (j == null || j['playlist'] is! Map) {
        try {
          final e = await eapiRequest('/api/v6/playlist/detail', params);
          if (e['playlist'] is Map) j = e;
        } catch (_) {}
      }
      if (j == null || j['playlist'] is! Map) {
        try {
          final w = await weapiRequest('/weapi/v6/playlist/detail', params);
          if (w['playlist'] is Map) j = w;
        } catch (_) {}
      }
      final plRaw = j?['playlist'];
      if (plRaw is! Map)
        throw ApiException((j?['message'] ?? '歌单不存在或已被删除').toString());
      final p = Map<String, dynamic>.from(plRaw);
      final tracks = <Song>[
        if (p['tracks'] is List)
          ...(p['tracks'] as List)
              .whereType<Map>()
              .map((e) => Song.fromJson(Map<String, dynamic>.from(e)))
              .where((s) => s.id > 0),
      ];
      var pl = Playlist.fromJson(p);
      final c = p['creator'];
      pl = pl.copyWith(
        trackCount: (p['trackCount'] as num?)?.toInt() ?? tracks.length,
        tags: p['tags'] is List
            ? (p['tags'] as List).map((e) => e.toString()).toList()
            : pl.tags,
        creatorId: c is Map
            ? (c['userId'] as num?)?.toInt() ?? pl.creatorId
            : pl.creatorId,
        creatorName: c is Map
            ? (c['nickname'] ?? pl.creatorName).toString()
            : pl.creatorName,
        creatorAvatar: c is Map
            ? fixPic((c['avatarUrl'] ?? '').toString())
            : pl.creatorAvatar,
      );
      return PlaylistDetail(playlist: pl, tracks: tracks);
    });
  }

  Future<List<Playlist>> toplist() {
    return _memo('toplist', const Duration(minutes: 10), () async {
      final j = await smartGet(
        '/api/toplist',
        {},
        (x) => x['list'] is List && (x['list'] as List).isNotEmpty,
      );
      final raw = j['list'];
      if (raw is! List) throw const ApiException('获取排行榜失败');
      final list = <Playlist>[];
      for (final item in raw.whereType<Map>()) {
        final p = Map<String, dynamic>.from(item);
        final base = Playlist.fromJson(p, isChart: true);
        final tc =
            (p['trackCount'] as num?)?.toInt() ??
            (p['tracks'] is List ? (p['tracks'] as List).length : 0);
        list.add(
          base.copyWith(
            trackCount: tc,
            updateFrequency: (p['updateFrequency'] ?? p['description'] ?? '')
                .toString(),
          ),
        );
      }
      return list.where((p) => p.id > 0).toList();
    });
  }

  Future<List<Playlist>> recommendPlaylists({int limit = 12}) {
    return _memo('rec:pl:$limit', const Duration(minutes: 5), () async {
      final j = await smartGet('/api/personalized/playlist', {
        'limit': limit,
      }, (x) => x['result'] is List);
      final raw = j['result'];
      if (raw is! List) return <Playlist>[];
      return raw
          .whereType<Map>()
          .map((e) => Playlist.fromJson(Map<String, dynamic>.from(e)))
          .where((p) => p.id > 0)
          .toList();
    });
  }

  Future<List<Song>> recommendSongs() async {
    if (!isLoggedIn) return [];
    final j = await smartGet(
      '/api/v1/discovery/recommend/songs',
      {'timestamp': DateTime.now().millisecondsSinceEpoch},
      (x) =>
          (x['data'] is Map && (x['data'] as Map)['dailySongs'] is List) ||
          x['recommend'] is List,
    );
    List raw = const [];
    if (j['data'] is Map && (j['data'] as Map)['dailySongs'] is List) {
      raw = (j['data'] as Map)['dailySongs'] as List;
    } else if (j['recommend'] is List) {
      raw = j['recommend'] as List;
    }
    return raw
        .whereType<Map>()
        .map((e) => Song.fromJson(Map<String, dynamic>.from(e)))
        .where((s) => s.id > 0)
        .toList();
  }

  Future<List<Song>> newSongs({int limit = 30}) {
    return _memo('new:$limit', const Duration(minutes: 10), () async {
      final j = await smartGet('/api/v1/discovery/new/songs', {
        'areaId': 0,
        'limit': limit,
      }, (x) => x['data'] is List);
      final raw = j['data'];
      if (raw is! List) return <Song>[];
      return raw
          .whereType<Map>()
          .map((e) => Song.fromJson(Map<String, dynamic>.from(e)))
          .where((s) => s.id > 0)
          .take(limit)
          .toList();
    });
  }

  Future<AlbumDetail> albumDetail(int id) {
    return _memo('album:$id', const Duration(minutes: 30), () async {
      final j = await smartGet(
        '/api/v1/album/$id',
        {},
        (x) => x['album'] is Map,
      );
      if (j['album'] is! Map)
        throw ApiException((j['message'] ?? '专辑不存在').toString());
      final a = Map<String, dynamic>.from(j['album'] as Map);
      return AlbumDetail(
        id: (a['id'] as num?)?.toInt() ?? id,
        name: (a['name'] ?? '').toString(),
        cover: fixPic((a['picUrl'] ?? a['blurPicUrl'] ?? '').toString()),
        publishTime: (a['publishTime'] as num?)?.toInt() ?? 0,
        description: (a['description'] ?? '').toString(),
        artistName: a['artist'] is Map
            ? (a['artist']['name'] ?? '').toString()
            : '',
        artistId: a['artist'] is Map
            ? (a['artist']['id'] as num?)?.toInt() ?? 0
            : 0,
        songs: <Song>[
          if (j['songs'] is List)
            ...(j['songs'] as List)
                .whereType<Map>()
                .map((e) => Song.fromJson(Map<String, dynamic>.from(e)))
                .where((s) => s.id > 0),
        ],
      );
    });
  }

  Future<List<Song>> songDetail(List<int> ids) async {
    if (ids.isEmpty) return [];
    final j = await smartGet('/api/v3/song/detail', {
      'c': jsonEncode(ids.map((id) => {'id': id}).toList()),
    }, (x) => x['songs'] is List);
    final raw = j['songs'];
    if (raw is! List) return [];
    return raw
        .whereType<Map>()
        .map((e) => Song.fromJson(Map<String, dynamic>.from(e)))
        .where((s) => s.id > 0)
        .toList();
  }

  Future<LyricData> lyric(int id) {
    return _memo('lyric:$id', const Duration(hours: 2), () async {
      final j = await smartGet('/api/song/lyric', {
        'id': id,
        'lv': -1,
        'kv': -1,
        'tv': -1,
      }, (x) => x.containsKey('lrc'));
      final lrc = j['lrc'] is Map ? (j['lrc']['lyric'] ?? '').toString() : '';
      final tlrc = j['tlyric'] is Map
          ? (j['tlyric']['lyric'] ?? '').toString()
          : '';
      return LyricData(lrc: lrc, tlyric: tlrc);
    });
  }

  Future<List<Playlist>> userPlaylist(int uid) {
    return _memo('userpl:$uid', const Duration(minutes: 2), () async {
      final j = await smartGet('/api/user/playlist', {
        'uid': uid,
        'limit': 100,
        'offset': 0,
      }, (x) => x['playlist'] is List);
      final raw = j['playlist'];
      if (raw is! List)
        throw ApiException((j['message'] ?? '获取歌单失败').toString());
      return raw
          .whereType<Map>()
          .map((e) => Playlist.fromJson(Map<String, dynamic>.from(e)))
          .where((p) => p.id > 0)
          .toList();
    });
  }

  /// 用户详细资料：昵称、头像、等级、累计听歌数、关注 / 粉丝数、加入天数等。
  Future<UserDetail> userDetail(int uid) {
    return _memo('userdetail:$uid', const Duration(minutes: 2), () async {
      final j = await smartGet(
        '/api/v1/user/detail/$uid',
        <String, dynamic>{},
        (x) => x['profile'] is Map,
      );
      if (j['profile'] is! Map) {
        throw ApiException(
          (j['message'] ?? j['msg'] ?? '获取用户资料失败').toString(),
        );
      }
      return UserDetail.fromJson(j);
    });
  }

  /// 听歌排行：`type = 1` 最近一周，`type = 0` 所有时间。
  ///
  /// 网页端使用 weapi 的 `/weapi/v1/play/record`，未公开或未登录时返回错误；
  /// 失败后再尝试 eapi 通道。
  Future<List<UserRecordItem>> userRecord(int uid, {int type = 1}) {
    return _memo('userrecord:$uid:$type', const Duration(minutes: 2), () async {
      bool ok(Map<String, dynamic>? m) =>
          m != null && (m['weekData'] is List || m['allData'] is List);
      Map<String, dynamic>? j;
      try {
        j = await weapiRequest('/weapi/v1/play/record', {
          'uid': uid,
          'type': type,
        });
      } catch (_) {}
      if (!ok(j)) {
        try {
          final e = await eapiRequest('/api/v1/play/record', {
            'uid': uid,
            'type': type,
          });
          if (ok(e)) j = e;
        } catch (_) {}
      }
      if (!ok(j)) {
        final msg = (j?['message'] ?? j?['msg'] ?? '').toString();
        throw ApiException(msg.isEmpty ? '获取听歌排行失败' : msg);
      }
      final m = j!;
      final raw = type == 1
          ? (m['weekData'] ?? m['allData'])
          : (m['allData'] ?? m['weekData']);
      if (raw is! List) return <UserRecordItem>[];
      return raw
          .whereType<Map>()
          .map((e) => UserRecordItem.fromJson(Map<String, dynamic>.from(e)))
          .where((e) => e.song.id > 0)
          .toList();
    });
  }

  /// 网易云总收听时长（秒）。
  ///
  /// 对应社区维护版 NeteaseCloudMusicApi 的「听歌足迹 - 总收听时长」：
  /// `weapi` 通道 `/weapi/content/activity/listen/data/total`，返回
  /// `data.totalDuration`（毫秒）。需要登录，部分账号 / 非黑胶会员可能返回空数据，
  /// 此时返回 `null`；请求失败时抛出 [ApiException]。
  Future<int?> listenTotalSeconds() {
    return _memo('listentotal', const Duration(minutes: 2), () async {
      bool ok(Map<String, dynamic>? m) {
        final d = m?['data'];
        return m != null &&
            m['code'] == 200 &&
            d is Map &&
            d['totalDuration'] is num;
      }

      Map<String, dynamic>? j;
      try {
        j = await weapiRequest('/api/content/activity/listen/data/total', {});
      } catch (_) {}
      if (!ok(j)) {
        try {
          final e = await eapiRequest(
            '/api/content/activity/listen/data/total',
            {},
          );
          if (ok(e)) j = e;
        } catch (_) {}
      }
      if (ok(j)) {
        final d = j!['data'] as Map;
        final ms = (d['totalDuration'] as num).toInt();
        return ms <= 0 ? null : ms ~/ 1000;
      }
      // code 200 但 data / totalDuration 为空：账号未公开或需要黑胶会员。
      if (j != null && j['code'] == 200) return null;
      final msg = (j?['message'] ?? j?['msg'] ?? '').toString();
      throw ApiException(msg.isEmpty ? '获取听歌时长失败' : msg);
    });
  }

  /// 清掉某个用户的资料 / 听歌排行 / 听歌时长缓存（个人资料页下拉刷新时使用）。
  void invalidateUserCaches(int uid) {
    _mem.removeWhere(
      (k, _) =>
          k == 'userdetail:$uid' ||
          k.startsWith('userrecord:$uid:') ||
          k == 'listentotal',
    );
  }

  /// 红心 / 取消红心歌曲。
  ///
  /// 网页端正确接口是 `/api/radio/like`（weapi，参数 `alg` / `trackId` /
  /// `like` / `time`），此前误用了明文 `/api/song/like` 且参数为 `id`，
  /// 服务端会返回「请求参数错误」。这里改为 weapi 为主，失败再走 eapi 的
  /// `/api/song/like`（参数 `trackId` / `userid` / `like`）。
  Future<void> likeSong(int id, bool like) async {
    if (!isLoggedIn) throw const ApiException('请先登录');
    String? errMsg;
    try {
      final w = await weapiRequest('/api/radio/like', {
        'alg': 'itembased',
        'trackId': id,
        'like': like,
        'time': '3',
      });
      if (w['code'] == 200) return;
      errMsg = (w['message'] ?? w['msg'])?.toString();
    } catch (_) {}
    final uid = _profile?.userId ?? 0;
    if (uid > 0) {
      try {
        final e = await eapiRequest('/api/song/like', {
          'trackId': id,
          'userid': uid,
          'like': like,
        });
        if (e['code'] == 200) return;
        errMsg ??= (e['message'] ?? e['msg'])?.toString();
      } catch (_) {}
    }
    throw ApiException(errMsg ?? '操作失败，请稍后重试');
  }

  /// 把一首歌添加到「我创建的歌单」。
  ///
  /// 网页端接口为 `/weapi/playlist/manipulate/tracks`（`op=add`，`pid` 歌单 ID，
  /// `trackIds` 为 JSON 数组字符串）。
  Future<void> addSongToPlaylist(int playlistId, int songId) async {
    if (!isLoggedIn) throw const ApiException('请先登录');
    if (playlistId <= 0) throw const ApiException('歌单不存在');
    String? errMsg;
    try {
      final w = await weapiRequest('/weapi/playlist/manipulate/tracks', {
        'op': 'add',
        'pid': playlistId,
        'trackIds': '[$songId]',
        'immediate': 'true',
      });
      final body = w['body'] is Map ? w['body'] as Map : w;
      if (w['status'] == 200 || body['code'] == 200 || w['code'] == 200) {
        // 歌单详情与用户歌单缓存里的曲目列表已过期，清掉让下次进入重新拉取。
        _mem.removeWhere(
          (k, _) =>
              k == 'playlist:$playlistId' ||
              k.startsWith('userpl:') ||
              k == 'pl:created' ||
              k == 'pl:collected',
        );
        notifyListeners();
        return;
      }
      errMsg = (body['message'] ?? body['msg'] ?? w['message'])?.toString();
    } catch (e) {
      errMsg = e is ApiException ? e.message : null;
    }
    throw ApiException(errMsg ?? '添加到歌单失败，请稍后重试');
  }

  /* ============================ 播放地址 ============================ */

  Future<SongUrlInfo> songUrl(int id, {String level = 'standard'}) async {
    Map<String, dynamic>? j;
    try {
      j = await eapiRequest('/api/song/enhance/player/url/v1', {
        'ids': jsonEncode([id]),
        'level': level,
        'encodeType': 'mp3',
      });
    } catch (_) {}
    Map? item = _firstData(j);
    if (item == null || item['url'] == null) {
      try {
        final w = await weapiRequest('/weapi/song/enhance/player/url', {
          'ids': jsonEncode([id]),
          'br': 320000,
        });
        final wi = _firstData(w);
        if (wi != null && wi['url'] != null) item = wi;
      } catch (_) {}
    }
    if (item == null) return const SongUrlInfo(detailCode: -1);
    final url = (item['url'] ?? '').toString();
    final trialInfo = item['freeTrialInfo'];
    return SongUrlInfo(
      url: url.isEmpty ? null : url,
      level: (item['level'] ?? '').toString(),
      br: (item['br'] as num?)?.toInt() ?? 0,
      detailCode: (item['code'] as num?)?.toInt() ?? 0,
      trial: trialInfo is Map && trialInfo.isNotEmpty,
    );
  }

  Map? _firstData(Map<String, dynamic>? j) {
    if (j == null) return null;
    final data = j['data'];
    if (data is List && data.isNotEmpty && data.first is Map)
      return data.first as Map;
    return null;
  }

  /* ---- 备用解析器（Meting 兼容协议） ---- */

  bool _isPrivateHost(String hostname) {
    final h = hostname.toLowerCase();
    if (h.isEmpty || h == 'localhost' || h.endsWith('.localhost') || h == '::1')
      return true;
    if (RegExp(r'^(127\.|10\.|192\.168\.|169\.254\.|0\.)').hasMatch(h))
      return true;
    final m = RegExp(r'^172\.(\d+)\.').firstMatch(h);
    if (m != null) {
      final n = int.tryParse(m.group(1)!) ?? 0;
      if (n >= 16 && n <= 31) return true;
    }
    return false;
  }

  Future<String?> resolveFallback(int id) async {
    if (!_fallback || _resolverUrl.trim().isEmpty) return null;
    var target = _resolverUrl.replaceAll('{id}', '$id');
    for (var hop = 0; hop < 3; hop++) {
      final uri = Uri.tryParse(target);
      if (uri == null ||
          !(uri.scheme == 'http' || uri.scheme == 'https') ||
          _isPrivateHost(uri.host))
        return null;
      try {
        final req = http.Request('GET', uri)
          ..followRedirects = false
          ..headers.addAll({
            'User-Agent': kUserAgent,
            'Accept': '*/*',
            'Range': 'bytes=0-1',
          });
        final resp = await _http.send(req).timeout(const Duration(seconds: 12));
        final status = resp.statusCode;
        if (status >= 300 && status < 400 && resp.headers['location'] != null) {
          final next = uri.resolve(resp.headers['location']!);
          await resp.stream.drain<void>();
          if (_isPrivateHost(next.host)) return null;
          target = next.toString();
          if (next.host.endsWith('.music.126.net') ||
              next.host.endsWith('.126.net'))
            return target;
          continue;
        }
        final ct = (resp.headers['content-type'] ?? '').toLowerCase();
        if (status == 200 && ct.contains('json')) {
          final body = await resp.stream.bytesToString();
          dynamic decoded;
          try {
            decoded = jsonDecode(body);
          } catch (_) {
            return null;
          }
          final first = decoded is List
              ? (decoded.isNotEmpty ? decoded.first : null)
              : decoded;
          dynamic u = first is Map ? first['url'] : null;
          if (u is List) u = u.isEmpty ? null : u.first;
          if (u is! String || u.isEmpty) return null;
          final resolved = uri.resolve(u);
          if (_isPrivateHost(resolved.host)) return null;
          return resolved.toString();
        }
        await resp.stream.drain<void>();
        if ((status == 200 || status == 206) && ct.startsWith('audio/'))
          return target;
        return null;
      } catch (_) {
        return null;
      }
    }
    return null;
  }

  Future<bool> _isWifiNetwork() async {
    final now = DateTime.now();
    final checked = _networkCheckedAt;
    if (checked != null && now.difference(checked) < const Duration(seconds: 6))
      return _onWifi;
    try {
      final type = await _networkChannel.invokeMethod<String>('getNetworkType');
      _onWifi = type != 'cellular';
    } catch (_) {
      _onWifi = true;
    }
    _networkCheckedAt = now;
    return _onWifi;
  }

  /// 按「WiFi / 流量」各自设置的默认音质，决定本次请求的 level。
  Future<String> _preferredLevel() async {
    if (!isLoggedIn) return 'standard';
    return (await _isWifiNetwork()) ? _wifiQuality : _cellularQuality;
  }

  /// 解析一首歌的可播放地址：官方接口优先，失败后逐档降级，最后用备用解析器。
  ///
  /// [level] 指定音质（例如下载时由用户选择）；为空时按 WiFi / 流量默认音质。
  Future<TrackSource?> resolveTrack(int id, {String? level}) async {
    final now = DateTime.now();
    if (level == null) {
      final cached = _urlCache[id];
      if (cached != null && cached.expires.isAfter(now)) return cached.source;
    }

    TrackSource? res;
    final preferred = level ?? await _preferredLevel();
    final start = kQualityLevels.indexOf(preferred);
    // 从用户选择的音质开始，逐档向下尝试（会员过期 / 歌曲没有该音质时自动降级）。
    final candidates = start >= 0
        ? kQualityLevels.sublist(0, start + 1).reversed.toList()
        : <String>['standard'];
    for (final level in candidates) {
      try {
        final r = await songUrl(id, level: level);
        if (r.url != null) {
          res = TrackSource(
            url: r.url!,
            source: 'netease',
            trial: r.trial,
            level: r.level.isEmpty ? level : r.level,
          );
          break;
        }
      } catch (_) {}
    }

    if (res == null && _fallback && _resolverUrl.trim().isNotEmpty) {
      try {
        final u = await resolveFallback(id);
        if (u != null) res = TrackSource(url: u, source: 'fallback');
      } catch (_) {}
    }

    final ttl = res == null ? 5 : (res.source == 'fallback' ? 45 : 300);
    if (level == null) {
      _urlCache[id] = _CachedTrack(res, now.add(Duration(seconds: ttl)));
      if (_urlCache.length > 300) _urlCache.remove(_urlCache.keys.first);
    }
    return res;
  }

  /* ============================ 设置 ============================ */

  Future<void> updateSettings({
    bool? fallback,
    String? resolverUrl,
    bool? smartTransition,
    bool? fadeEnabled,
    bool? mixWithOtherApps,
    String? wifiQuality,
    String? cellularQuality,
    bool? eqEnabled,
    String? eqPreset,
    List<double>? eqGains,
  }) async {
    if (fallback != null) {
      _fallback = fallback;
      await _prefs.setBool('fallback_enabled', fallback);
    }
    if (smartTransition != null) {
      _smartTransition = smartTransition;
      await _prefs.setBool('smart_transition', smartTransition);
    }
    if (fadeEnabled != null) {
      _fadeEnabled = fadeEnabled;
      await _prefs.setBool('fade_in_out', fadeEnabled);
    }
    if (mixWithOtherApps != null) {
      _mixWithOtherApps = mixWithOtherApps;
      await _prefs.setBool('mix_other_apps', mixWithOtherApps);
    }
    if (wifiQuality != null) {
      if (!kQualityLevels.contains(wifiQuality))
        throw const ApiException('不支持的音质选项');
      _wifiQuality = wifiQuality;
      await _prefs.setString('quality_wifi', wifiQuality);
    }
    if (cellularQuality != null) {
      if (!kQualityLevels.contains(cellularQuality))
        throw const ApiException('不支持的音质选项');
      _cellularQuality = cellularQuality;
      await _prefs.setString('quality_cellular', cellularQuality);
    }
    if (eqEnabled != null) {
      _eqEnabled = eqEnabled;
      await _prefs.setBool('eq_enabled', eqEnabled);
    }
    if (eqPreset != null) {
      final isCustom = eqPreset == 'custom';
      if (!isCustom && !kEqPresets.any((p) => p.id == eqPreset)) {
        throw const ApiException('不支持的均衡器预设');
      }
      _eqPreset = eqPreset;
      await _prefs.setString('eq_preset', eqPreset);
      // 只选预设没传增益时，直接套用预设的 5 段增益。
      if (eqGains == null && !isCustom) {
        _eqGains = List<double>.of(eqPresetById(eqPreset).gains);
        await _prefs.setStringList(
          'eq_gains',
          _eqGains.map((e) => e.toString()).toList(),
        );
      }
    }
    if (eqGains != null) {
      if (eqGains.length != kEqBandFreqs.length) {
        throw const ApiException('均衡器频段数量不正确');
      }
      _eqGains = eqGains
          .map((e) => e.clamp(-kEqGainBound, kEqGainBound).toDouble())
          .toList();
      await _prefs.setStringList(
        'eq_gains',
        _eqGains.map((e) => e.toString()).toList(),
      );
    }
    if (resolverUrl != null) {
      final v = resolverUrl.trim();
      if (v.isEmpty) {
        _resolverUrl = '';
        await _prefs.setString('resolver_url', '');
      } else {
        final u = Uri.tryParse(v.replaceAll('{id}', '1'));
        if (u == null ||
            !(u.scheme == 'http' || u.scheme == 'https') ||
            u.host.isEmpty) {
          throw const ApiException('解析服务地址格式不正确');
        }
        if (_isPrivateHost(u.host)) {
          throw const ApiException('解析服务地址无效');
        }
        _resolverUrl = v;
        await _prefs.setString('resolver_url', v);
      }
    }
    _urlCache.clear();
    notifyListeners();
  }

  @override
  void dispose() {
    _http.close();
    super.dispose();
  }
}

class _MemEntry {
  final dynamic value;
  final DateTime expires;
  _MemEntry(this.value, this.expires);
}

class _CachedTrack {
  final TrackSource? source;
  final DateTime expires;
  _CachedTrack(this.source, this.expires);
}
