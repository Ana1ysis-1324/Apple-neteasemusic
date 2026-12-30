/// 歌曲本地缓存与离线下载管理。
///
/// - 播放歌曲时自动把音频流缓存到本地文件，再次播放优先使用本地文件；
/// - 缓存数量超过设置的上限时自动清理：先从只听过一次（`playCount <= 1`）的
///   歌曲里按最近播放时间从早到晚删除，不够再删听过多次的旧缓存；
/// - 上限可设为 0（不缓存）、正整数或无限（不自动清理）；
/// - 「下载」是用户主动保存的离线歌曲，不受缓存数量上限影响，只能手动删除。
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../api/netease_client.dart';
import '../models.dart';

/// 本地存储相关的错误（下载失败、无法创建目录等）。
class AudioStoreException implements Exception {
  const AudioStoreException(this.message);

  final String message;

  @override
  String toString() => message;
}

/// 一首本地音频（缓存或下载）的元数据。
class AudioEntry {
  AudioEntry({
    required this.songId,
    required this.name,
    required this.artists,
    required this.cover,
    required this.album,
    required this.durationMs,
    required this.file,
    required this.quality,
    required this.sizeBytes,
    required this.createdAt,
    required this.lastPlayedAt,
    required this.playCount,
  });

  final int songId;
  final String name;
  final String artists;
  final String cover;
  final String album;
  final int durationMs;

  /// 相对目录的文件名（例如 `12345.mp3`），不保存绝对路径，
  /// 避免应用沙盒目录变化后记录失效。
  final String file;
  final String quality;
  final int sizeBytes;
  final DateTime createdAt;

  /// 最近一次播放时间；缓存清理按它从早到晚排序。
  DateTime lastPlayedAt;

  /// 累计播放次数；清理时优先删除只听过一次的歌曲。
  int playCount;

  Map<String, dynamic> toJson() => <String, dynamic>{
    'songId': songId,
    'name': name,
    'artists': artists,
    'cover': cover,
    'album': album,
    'durationMs': durationMs,
    'file': file,
    'quality': quality,
    'sizeBytes': sizeBytes,
    'createdAt': createdAt.millisecondsSinceEpoch,
    'lastPlayedAt': lastPlayedAt.millisecondsSinceEpoch,
    'playCount': playCount,
  };

  factory AudioEntry.fromJson(Map<String, dynamic> j) {
    DateTime time(Object? raw) =>
        DateTime.fromMillisecondsSinceEpoch((raw as num?)?.toInt() ?? 0);
    return AudioEntry(
      songId: (j['songId'] as num?)?.toInt() ?? 0,
      name: (j['name'] ?? '').toString(),
      artists: (j['artists'] ?? '').toString(),
      cover: (j['cover'] ?? '').toString(),
      album: (j['album'] ?? '').toString(),
      durationMs: (j['durationMs'] as num?)?.toInt() ?? 0,
      file: (j['file'] ?? '').toString(),
      quality: (j['quality'] ?? '').toString(),
      sizeBytes: (j['sizeBytes'] as num?)?.toInt() ?? 0,
      createdAt: time(j['createdAt']),
      lastPlayedAt: time(j['lastPlayedAt']),
      playCount: (j['playCount'] as num?)?.toInt() ?? 0,
    );
  }
}

/// 音频缓存 / 下载管理器（全局单例，由 `main()` 创建后注入 `AppScope`）。
class AudioStore extends ChangeNotifier {
  AudioStore(this._prefs, this._api);

  final SharedPreferences _prefs;
  final NetEaseClient _api;
  final http.Client _http = http.Client();

  /// 全局 toast 回调（下载开始 / 完成 / 失败时提示），由 `main()` 注入。
  void Function(String message)? onToast;

  static const int defaultMaxCachedSongs = 50;

  /// 缓存上限取值：`0` 表示不缓存，[maxCacheUnlimited] 表示无限制，正整数为最多保留的首数。
  static const int maxCacheUnlimited = -1;

  /// 自定义上限允许的范围。
  static const int minCustomCacheSongs = 1;
  static const int maxCustomCacheSongs = 99999;

  /// 设置页提供的固定选项：0 = 不缓存，50 / 200 = 常用上限，-1 = 无限制；
  /// 其余正整数由「自定义」输入。
  static const List<int> maxCacheOptions = <int>[
    0,
    50,
    200,
    maxCacheUnlimited,
  ];

  Directory? _cacheDir;
  Directory? _downloadDir;
  bool _ready = false;
  int _maxCachedSongs = defaultMaxCachedSongs;

  final Map<int, AudioEntry> _cache = <int, AudioEntry>{};
  final Map<int, AudioEntry> _downloads = <int, AudioEntry>{};
  final Set<int> _cachingIds = <int>{};
  final Set<int> _downloadingIds = <int>{};
  final Map<int, double> _cacheProgress = <int, double>{};
  final Map<int, double> _downloadProgress = <int, double>{};

  /// 缓存尚未落盘期间又播放了同一首歌时，补记播放次数。
  final Map<int, int> _pendingPlays = <int, int>{};
  final Map<int, DateTime> _lastProgressNotify = <int, DateTime>{};

  bool get ready => _ready;
  int get maxCachedSongs => _maxCachedSongs;

  /// 上限设为 0 首：播放时不再自动缓存歌曲。
  bool get cacheDisabled => _maxCachedSongs == 0;

  /// 上限设为无限制：不自动清理旧缓存。
  bool get cacheUnlimited => _maxCachedSongs < 0;

  /// 设置页展示用的上限文案。
  String get maxCachedSongsLabel {
    if (cacheUnlimited) return '无限制';
    if (cacheDisabled) return '不缓存';
    return '$_maxCachedSongs 首';
  }

  int get cacheCount => _cache.length;
  int get cacheBytes =>
      _cache.values.fold<int>(0, (sum, e) => sum + e.sizeBytes);
  int get downloadCount => _downloads.length;
  int get downloadBytes =>
      _downloads.values.fold<int>(0, (sum, e) => sum + e.sizeBytes);

  List<AudioEntry> get cacheEntries => _cache.values.toList(growable: false);
  List<AudioEntry> get downloadEntries =>
      _downloads.values.toList(growable: false);

  /// 初始化目录与索引；失败时 [ready] 保持 false，播放器自动退回纯在线播放。
  Future<void> init() async {
    try {
      final support = await getApplicationSupportDirectory();
      final sep = Platform.pathSeparator;
      _cacheDir = Directory('${support.path}${sep}audio_cache');
      _downloadDir = Directory('${support.path}${sep}downloads');
      await _cacheDir!.create(recursive: true);
      await _downloadDir!.create(recursive: true);
      final saved = _prefs.getInt('audio_cache_max');
      // 旧版本只会保存 >= 1 的值；现在 0（不缓存）与 -1（无限制）也是合法取值。
      _maxCachedSongs =
          (saved != null &&
              saved >= maxCacheUnlimited &&
              saved <= maxCustomCacheSongs)
          ? saved
          : defaultMaxCachedSongs;
      await _loadIndex(_cacheDir!, _cache);
      await _loadIndex(_downloadDir!, _downloads);
      _ready = true;
      await _cleanupPartFiles();
      await _trimCache(notify: false);
      notifyListeners();
    } catch (e) {
      debugPrint('AudioStore init failed: $e');
      _ready = false;
    }
  }

  /* ============================ 查询 ============================ */

  bool isDownloaded(int songId) {
    final e = _downloads[songId];
    return e != null && _exists(_downloadDir, e);
  }

  bool isCached(int songId) {
    final e = _cache[songId];
    return e != null && _exists(_cacheDir, e);
  }

  bool isDownloading(int songId) => _downloadingIds.contains(songId);

  double? downloadProgress(int songId) => _downloadProgress[songId];

  double? cacheProgress(int songId) => _cacheProgress[songId];

  /// 本地文件（下载优先于缓存）；不存在返回 null。
  AudioEntry? findLocal(int songId) {
    final d = _downloads[songId];
    if (d != null && _exists(_downloadDir, d)) return d;
    final c = _cache[songId];
    if (c != null && _exists(_cacheDir, c)) return c;
    return null;
  }

  /// 交给播放器的本地音源；没有本地文件返回 null。
  TrackSource? localSource(int songId) {
    final e = findLocal(songId);
    if (e == null || _cacheDir == null || _downloadDir == null) return null;
    final dir = _downloads.containsKey(songId) ? _downloadDir! : _cacheDir!;
    final path = _join(dir.path, e.file);
    return TrackSource(
      url: Uri.file(path).toString(),
      source: 'local',
      level: e.quality,
    );
  }

  /* ============================ 播放记录 / 自动缓存 ============================ */

  /// 播放的是本地文件时调用：累计播放次数并刷新最近播放时间。
  Future<void> recordPlay(Song song) async {
    final isDownload = _downloads.containsKey(song.id);
    final entry = isDownload ? _downloads[song.id] : _cache[song.id];
    if (entry == null) return;
    entry.playCount += 1;
    entry.lastPlayedAt = DateTime.now();
    final dir = isDownload ? _downloadDir : _cacheDir;
    if (dir != null) {
      await _saveIndex(dir, isDownload ? _downloads : _cache, 'index.json');
    }
    notifyListeners();
  }

  /// 播放的是在线音源时调用：把音频流缓存到本地（后台进行）。
  Future<void> cacheAfterPlay(Song song, TrackSource src) async {
    if (!_ready || _cacheDir == null || src.source == 'local') return;
    if (_downloads.containsKey(song.id) || _cache.containsKey(song.id)) {
      await recordPlay(song);
      return;
    }
    // 上限设为 0 首（不缓存）时不再写入新的缓存文件。
    if (cacheDisabled) return;
    if (_cachingIds.contains(song.id)) {
      _pendingPlays[song.id] = (_pendingPlays[song.id] ?? 0) + 1;
      return;
    }
    _cachingIds.add(song.id);
    _setProgress(_cacheProgress, song.id, 0);
    try {
      final res = await _fetchToFile(
        url: src.url,
        headers: _headersFor(src),
        dir: _cacheDir!,
        songId: song.id,
        onProgress: (p) => _setProgress(_cacheProgress, song.id, p),
      );
      final now = DateTime.now();
      _cache[song.id] = AudioEntry(
        songId: song.id,
        name: song.name,
        artists: song.artistsText,
        cover: song.cover,
        album: song.album.name,
        durationMs: song.duration,
        file: res.file,
        quality: src.level,
        sizeBytes: res.size,
        createdAt: now,
        lastPlayedAt: now,
        playCount: 1 + (_pendingPlays.remove(song.id) ?? 0),
      );
      await _saveIndex(_cacheDir!, _cache, 'index.json');
      await _trimCache();
    } catch (e) {
      debugPrint('cache song ${song.id} failed: $e');
    } finally {
      _cachingIds.remove(song.id);
      _cacheProgress.remove(song.id);
      _pendingPlays.remove(song.id);
      notifyListeners();
    }
  }

  /* ============================ 手动下载 ============================ */

  /// 下载歌曲到离线目录。返回是否成功（失败时已通过 [onToast] 提示）。
  Future<bool> downloadSong(Song song, {String? quality}) async {
    if (!_ready || _downloadDir == null || _cacheDir == null) {
      onToast?.call('当前设备不支持本地保存');
      return false;
    }
    if (isDownloaded(song.id)) return true;
    if (_downloadingIds.contains(song.id)) return false;
    _downloadingIds.add(song.id);
    _setProgress(_downloadProgress, song.id, 0);
    onToast?.call('开始下载《${song.name}》');
    try {
      final src = await _api.resolveTrack(song.id, level: quality);
      if (src == null) throw const AudioStoreException('暂无可下载的音源');
      final res = await _fetchToFile(
        url: src.url,
        headers: _headersFor(src),
        dir: _downloadDir!,
        songId: song.id,
        onProgress: (p) => _setProgress(_downloadProgress, song.id, p),
      );
      final now = DateTime.now();
      _downloads[song.id] = AudioEntry(
        songId: song.id,
        name: song.name,
        artists: song.artistsText,
        cover: song.cover,
        album: song.album.name,
        durationMs: song.duration,
        file: res.file,
        quality: src.level,
        sizeBytes: res.size,
        createdAt: now,
        lastPlayedAt: now,
        playCount: 1,
      );
      // 下载完成后删除同歌曲的缓存副本，避免重复占用空间。
      await _deleteEntry(_cache, song.id, _cacheDir!);
      await _saveIndex(_cacheDir!, _cache, 'index.json');
      await _saveIndex(_downloadDir!, _downloads, 'index.json');
      onToast?.call('《${song.name}》下载完成');
      notifyListeners();
      return true;
    } catch (e) {
      final msg = e is AudioStoreException ? e.message : '网络异常，请稍后重试';
      onToast?.call('《${song.name}》下载失败：$msg');
      return false;
    } finally {
      _downloadingIds.remove(song.id);
      _downloadProgress.remove(song.id);
      notifyListeners();
    }
  }

  /// 删除某首歌的离线下载。
  Future<void> deleteDownload(int songId) async {
    if (_downloadDir == null) return;
    await _deleteEntry(_downloads, songId, _downloadDir!);
    await _saveIndex(_downloadDir!, _downloads, 'index.json');
    notifyListeners();
  }

  /// 删除某首歌的本地文件（下载与缓存都删）。
  Future<bool> deleteLocal(int songId) async {
    var removed = false;
    if (_downloadDir != null && _downloads.containsKey(songId)) {
      await _deleteEntry(_downloads, songId, _downloadDir!);
      await _saveIndex(_downloadDir!, _downloads, 'index.json');
      removed = true;
    }
    if (_cacheDir != null && _cache.containsKey(songId)) {
      await _deleteEntry(_cache, songId, _cacheDir!);
      await _saveIndex(_cacheDir!, _cache, 'index.json');
      removed = true;
    }
    if (removed) notifyListeners();
    return removed;
  }

  /* ============================ 设置 / 清理 ============================ */

  Future<void> setMaxCachedSongs(int value) async {
    if (value < maxCacheUnlimited || value > maxCustomCacheSongs) return;
    _maxCachedSongs = value;
    await _prefs.setInt('audio_cache_max', value);
    await _trimCache(notify: false);
    notifyListeners();
  }

  Future<void> clearCache() async {
    if (!_ready || _cacheDir == null) return;
    for (final id in _cache.keys.toList()) {
      await _deleteEntry(_cache, id, _cacheDir!);
    }
    await _saveIndex(_cacheDir!, _cache, 'index.json');
    notifyListeners();
  }

  Future<void> clearDownloads() async {
    if (!_ready || _downloadDir == null) return;
    for (final id in _downloads.keys.toList()) {
      await _deleteEntry(_downloads, id, _downloadDir!);
    }
    await _saveIndex(_downloadDir!, _downloads, 'index.json');
    notifyListeners();
  }

  /// 超出上限时清理旧缓存：
  /// 1. 先删只听过一次（`playCount <= 1`）的歌曲，按最近播放时间从早到晚；
  /// 2. 再删听过多次的旧缓存，同样按最近播放时间从早到晚。
  Future<void> _trimCache({bool notify = true}) async {
    if (!_ready || _cacheDir == null) return;
    var changed = false;
    // 文件已经不在的条目直接移除记录。
    final missing = _cache.values
        .where((e) => !_exists(_cacheDir, e))
        .map((e) => e.songId)
        .toList();
    for (final id in missing) {
      _cache.remove(id);
      changed = true;
    }
    // 无限制：不按数量清理（仍会移除文件已丢失的失效记录）。
    // 0 首：上限为 0，下面会把全部缓存条目清空。
    if (!cacheUnlimited && _cache.length > _maxCachedSongs) {
      final list = _cache.values.toList();
      list.sort((a, b) {
        final aOnce = a.playCount <= 1 ? 0 : 1;
        final bOnce = b.playCount <= 1 ? 0 : 1;
        if (aOnce != bOnce) return aOnce - bOnce;
        return a.lastPlayedAt.compareTo(b.lastPlayedAt);
      });
      final excess = _cache.length - _maxCachedSongs;
      for (final e in list.take(excess)) {
        await _deleteEntry(_cache, e.songId, _cacheDir!);
        changed = true;
      }
    }
    if (changed) await _saveIndex(_cacheDir!, _cache, 'index.json');
    if (notify) notifyListeners();
  }

  /* ============================ 索引 / 文件 ============================ */

  String _join(String dir, String name) => '$dir${Platform.pathSeparator}$name';

  bool _exists(Directory? dir, AudioEntry entry) {
    if (dir == null) return false;
    return File(_join(dir.path, entry.file)).existsSync();
  }

  Future<void> _loadIndex(Directory dir, Map<int, AudioEntry> map) async {
    final file = File(_join(dir.path, 'index.json'));
    if (!file.existsSync()) return;
    try {
      final raw = jsonDecode(file.readAsStringSync());
      if (raw is! List) return;
      for (final item in raw.whereType<Map>()) {
        final e = AudioEntry.fromJson(Map<String, dynamic>.from(item));
        if (e.songId <= 0 || e.file.isEmpty) continue;
        if (!File(_join(dir.path, e.file)).existsSync()) continue;
        map[e.songId] = e;
      }
    } catch (e) {
      debugPrint('load audio index failed: $e');
    }
  }

  Future<void> _saveIndex(
    Directory dir,
    Map<int, AudioEntry> map,
    String fileName,
  ) async {
    try {
      final file = File(_join(dir.path, fileName));
      final tmp = File('${file.path}.tmp');
      await tmp.writeAsString(
        jsonEncode(map.values.map((e) => e.toJson()).toList()),
        flush: true,
      );
      await tmp.rename(file.path);
    } catch (e) {
      debugPrint('save audio index failed: $e');
    }
  }

  Future<void> _deleteEntry(
    Map<int, AudioEntry> map,
    int songId,
    Directory dir,
  ) async {
    map.remove(songId);
    try {
      if (!dir.existsSync()) return;
      final prefix = '$songId.';
      for (final f in dir.listSync()) {
        if (f is! File) continue;
        final name = f.path.split(Platform.pathSeparator).last;
        if (name.startsWith(prefix) && !name.endsWith('.json')) {
          try {
            await f.delete();
          } catch (_) {}
        }
      }
    } catch (_) {}
  }

  Future<void> _cleanupPartFiles() async {
    for (final dir in [_cacheDir, _downloadDir]) {
      if (dir == null || !dir.existsSync()) continue;
      try {
        for (final f in dir.listSync()) {
          if (f is File && f.path.endsWith('.part')) {
            try {
              await f.delete();
            } catch (_) {}
          }
        }
      } catch (_) {}
    }
  }

  Map<String, String> _headersFor(TrackSource src) => <String, String>{
    if (src.source == 'netease') 'Referer': 'https://music.163.com/',
    'User-Agent': kUserAgent,
  };

  /// 按扩展名猜测本地文件后缀，便于系统播放器 / media_kit 识别格式。
  String _guessExt(String? contentType, String url) {
    final ct = (contentType ?? '').toLowerCase();
    if (ct.contains('flac')) return 'flac';
    if (ct.contains('mpeg') || ct.contains('mp3')) return 'mp3';
    if (ct.contains('mp4') || ct.contains('m4a') || ct.contains('aac')) {
      return 'm4a';
    }
    if (ct.contains('ogg')) return 'ogg';
    if (ct.contains('wav')) return 'wav';
    final path = Uri.tryParse(url)?.path.toLowerCase() ?? '';
    for (final ext in const ['flac', 'mp3', 'm4a', 'aac', 'ogg', 'wav']) {
      if (path.endsWith('.$ext')) return ext;
    }
    return 'mp3';
  }

  /// 把音频流边下边写到 `dir/<songId>.<ext>`，先写 `.part` 再原子重命名。
  Future<({String file, int size})> _fetchToFile({
    required String url,
    required Map<String, String> headers,
    required Directory dir,
    required int songId,
    required void Function(double) onProgress,
  }) async {
    final req = http.Request('GET', Uri.parse(url));
    req.headers.addAll(headers);
    final resp = await _http.send(req).timeout(const Duration(seconds: 30));
    if (resp.statusCode < 200 || resp.statusCode >= 300) {
      throw AudioStoreException('服务器返回 ${resp.statusCode}');
    }
    final ext = _guessExt(resp.headers['content-type'], url);
    final name = '$songId.$ext';
    final tmp = File(_join(dir.path, '$name.part'));
    final target = File(_join(dir.path, name));
    // 同歌曲旧格式文件（例如之前缓存过 .mp3，这次下载到 .flac）先清掉。
    try {
      for (final f in dir.listSync()) {
        if (f is! File) continue;
        final n = f.path.split(Platform.pathSeparator).last;
        if (n == name || !n.startsWith('$songId.')) continue;
        if (n.endsWith('.json') || n == '$name.part') continue;
        try {
          await f.delete();
        } catch (_) {}
      }
    } catch (_) {}

    final total = resp.contentLength ?? 0;
    var received = 0;
    final sink = tmp.openWrite();
    try {
      await for (final chunk in resp.stream) {
        sink.add(chunk);
        received += chunk.length;
        if (total > 0) {
          onProgress((received / total).clamp(0.0, 1.0));
        } else if (received == chunk.length) {
          // 未知总长度时给一个不确定进度标记。
          onProgress(-1);
        }
      }
      await sink.flush();
      await sink.close();
    } catch (e) {
      try {
        await sink.close();
      } catch (_) {}
      if (tmp.existsSync()) {
        try {
          tmp.deleteSync();
        } catch (_) {}
      }
      rethrow;
    }
    if (target.existsSync()) {
      try {
        target.deleteSync();
      } catch (_) {}
    }
    await tmp.rename(target.path);
    return (file: name, size: received);
  }

  void _setProgress(Map<int, double> map, int songId, double value) {
    map[songId] = value;
    final now = DateTime.now();
    final last = _lastProgressNotify[songId];
    if (value <= 0 ||
        value >= 1 ||
        last == null ||
        now.difference(last).inMilliseconds >= 160) {
      _lastProgressNotify[songId] = now;
      notifyListeners();
    }
  }

  @override
  void dispose() {
    _http.close();
    super.dispose();
  }
}
