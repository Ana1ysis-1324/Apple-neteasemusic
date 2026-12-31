/// 本地历史听歌记录。
///
/// 网易云接口没有「历史听歌记录」的公开接口（听歌排行只保留近 7 天 / 历史 Top 榜），
/// 因此由本应用在每首歌开始播放时记一条记录（同一首歌 30 秒内不重复记）。
///
/// 数据保存在 `SharedPreferences` 的 `listen_stats_v1` 键中（JSON），
/// 写入做了 4 秒防抖，读取与记录不涉及网络。
/// （旧版本曾在该键里写入 total / daily 字段，现在只读取 history，其余忽略。）
library;

import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../models.dart';

/// 一条历史听歌记录。
class ListenRecord {
  const ListenRecord({
    required this.songId,
    required this.name,
    required this.artists,
    required this.cover,
    required this.playedAt,
    this.album = '',
    this.durationMs = 0,
  });

  final int songId;
  final String name;
  final String artists;
  final String cover;
  final String album;
  final int durationMs;
  final DateTime playedAt;

  /// 本地导入的音乐（歌曲 ID 为负数）。
  bool get isLocal => songId <= 0;

  Map<String, dynamic> toJson() => <String, dynamic>{
    'id': songId,
    'name': name,
    'artists': artists,
    'cover': cover,
    'album': album,
    'dur': durationMs,
    'at': playedAt.millisecondsSinceEpoch,
  };

  factory ListenRecord.fromJson(Map<String, dynamic> j) => ListenRecord(
    songId: (j['id'] as num?)?.toInt() ?? 0,
    name: (j['name'] ?? '').toString(),
    artists: (j['artists'] ?? '').toString(),
    cover: (j['cover'] ?? '').toString(),
    album: (j['album'] ?? '').toString(),
    durationMs: (j['dur'] as num?)?.toInt() ?? 0,
    playedAt: DateTime.fromMillisecondsSinceEpoch(
      (j['at'] as num?)?.toInt() ?? 0,
    ),
  );

  /// 还原成播放器可用的 [Song]。
  Song toSong() => Song(
    id: songId,
    name: name,
    subtitle: '',
    artists: artists.isEmpty
        ? const [Artist(id: 0, name: '未知歌手')]
        : artists
              .split(' / ')
              .map((e) => Artist(id: 0, name: e.trim()))
              .toList(),
    artistsText: artists.isEmpty ? '未知歌手' : artists,
    album: AlbumRef(id: 0, name: album, picUrl: cover),
    duration: durationMs,
    fee: 0,
    mv: 0,
  );
}

class ListenStore extends ChangeNotifier {
  ListenStore(this._prefs);

  final SharedPreferences _prefs;

  static const String _prefsKey = 'listen_stats_v1';
  static const int _maxHistory = 500;

  final List<ListenRecord> _history = <ListenRecord>[];

  Timer? _flushTimer;
  bool _dirty = false;

  /* ============================ 读取 / 保存 ============================ */

  Future<void> init() async {
    try {
      final raw = _prefs.getString(_prefsKey);
      if (raw == null || raw.isEmpty) return;
      final j = jsonDecode(raw);
      if (j is! Map) return;
      final h = j['history'];
      if (h is List) {
        for (final item in h.whereType<Map>()) {
          final r = ListenRecord.fromJson(Map<String, dynamic>.from(item));
          if (r.songId == 0 || r.playedAt.millisecondsSinceEpoch == 0) {
            continue;
          }
          _history.add(r);
          if (_history.length >= _maxHistory) break;
        }
      }
    } catch (e) {
      debugPrint('ListenStore init failed: $e');
    }
  }

  void _scheduleFlush() {
    _dirty = true;
    _flushTimer ??= Timer(const Duration(seconds: 4), () {
      _flushTimer = null;
      unawaited(flush());
    });
  }

  /// 立即把历史记录写入本地存储。
  Future<void> flush() async {
    if (!_dirty) return;
    _dirty = false;
    try {
      final payload = jsonEncode(<String, dynamic>{
        'history': _history.map((e) => e.toJson()).toList(growable: false),
      });
      await _prefs.setString(_prefsKey, payload);
    } catch (e) {
      debugPrint('ListenStore flush failed: $e');
    }
  }

  /* ============================ 记录 ============================ */

  static String dayKey(DateTime d) =>
      '${d.year.toString().padLeft(4, '0')}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';

  /// 播放器开始播放某首歌时调用，写一条历史听歌记录。
  void recordListen(Song song) {
    final now = DateTime.now();
    final last = _history.isEmpty ? null : _history.first;
    if (last != null &&
        last.songId == song.id &&
        now.difference(last.playedAt).inSeconds < 30) {
      return;
    }
    _history.insert(
      0,
      ListenRecord(
        songId: song.id,
        name: song.name,
        artists: song.artistsText,
        cover: song.cover,
        album: song.album.name,
        durationMs: song.duration,
        playedAt: now,
      ),
    );
    if (_history.length > _maxHistory) {
      _history.removeRange(_maxHistory, _history.length);
    }
    _scheduleFlush();
    notifyListeners();
  }

  /// 清空历史听歌记录。
  Future<void> clearHistory() async {
    if (_history.isEmpty) return;
    _history.clear();
    _scheduleFlush();
    notifyListeners();
  }

  /* ============================ 读取 ============================ */

  List<ListenRecord> get history => List<ListenRecord>.unmodifiable(_history);

  int get historyCount => _history.length;

  @override
  void dispose() {
    _flushTimer?.cancel();
    _flushTimer = null;
    unawaited(flush());
    super.dispose();
  }
}
