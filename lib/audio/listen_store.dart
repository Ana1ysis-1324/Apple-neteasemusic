/// 本地听歌统计：听歌时长、每日听歌分布（听歌足迹）与历史听歌记录。
///
/// 网易云接口不提供「听歌时长」等数据，因此由本应用在播放时自行累计：
/// - 每首歌开始播放时记一条历史记录（同一首歌 30 秒内不重复记）；
/// - 播放进度每前进 1 秒累计 1 秒听歌时长，并按自然日汇总（用于足迹热力图）。
///
/// 数据保存在 `SharedPreferences` 的 `listen_stats_v1` 键中（JSON），
/// 写入做了 4 秒防抖，读取与统计不涉及网络。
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
  static const int _maxDailyDays = 420;

  int _totalSeconds = 0;
  final Map<String, int> _daily = <String, int>{};
  final List<ListenRecord> _history = <ListenRecord>[];

  /// 不足 1 秒的累计余量。
  double _subSecond = 0;
  Timer? _flushTimer;
  bool _dirty = false;
  DateTime _lastNotify = DateTime.fromMillisecondsSinceEpoch(0);

  /* ============================ 读取 / 保存 ============================ */

  Future<void> init() async {
    try {
      final raw = _prefs.getString(_prefsKey);
      if (raw == null || raw.isEmpty) return;
      final j = jsonDecode(raw);
      if (j is! Map) return;
      _totalSeconds = (j['total'] as num?)?.toInt() ?? 0;
      final d = j['daily'];
      if (d is Map) {
        d.forEach((k, v) {
          final sec = (v as num?)?.toInt() ?? 0;
          if (sec > 0) _daily[k.toString()] = sec;
        });
      }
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
      _pruneDaily();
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

  /// 立即把统计数据写入本地存储。
  Future<void> flush() async {
    if (!_dirty) return;
    _dirty = false;
    try {
      final payload = jsonEncode(<String, dynamic>{
        'total': _totalSeconds,
        'daily': _daily,
        'history': _history.map((e) => e.toJson()).toList(growable: false),
      });
      await _prefs.setString(_prefsKey, payload);
    } catch (e) {
      debugPrint('ListenStore flush failed: $e');
    }
  }

  void _pruneDaily() {
    if (_daily.length <= _maxDailyDays) return;
    final keys = _daily.keys.toList()..sort();
    final drop = keys.length - _maxDailyDays;
    for (var i = 0; i < drop; i++) {
      _daily.remove(keys[i]);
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

  /// 播放进度前进时累计听歌时长（单位：秒，可带小数）。
  void addSeconds(double seconds) {
    if (seconds <= 0) return;
    _subSecond += seconds;
    final whole = _subSecond.floor();
    if (whole <= 0) return;
    _subSecond -= whole;
    _totalSeconds += whole;
    final key = dayKey(DateTime.now());
    _daily[key] = (_daily[key] ?? 0) + whole;
    _pruneDaily();
    _scheduleFlush();
    final now = DateTime.now();
    if (now.difference(_lastNotify).inMilliseconds >= 3000) {
      _lastNotify = now;
      notifyListeners();
    }
  }

  /// 清空历史听歌记录（不影响累计时长与足迹）。
  Future<void> clearHistory() async {
    if (_history.isEmpty) return;
    _history.clear();
    _scheduleFlush();
    notifyListeners();
  }

  /* ============================ 统计 ============================ */

  int get totalSeconds => _totalSeconds;

  List<ListenRecord> get history =>
      List<ListenRecord>.unmodifiable(_history);

  int get historyCount => _history.length;

  /// 某一天的听歌秒数。
  int secondsOn(DateTime day) => _daily[dayKey(day)] ?? 0;

  int get todaySeconds => secondsOn(DateTime.now());

  /// 本周（周一至今天）的听歌秒数。
  int get weekSeconds {
    final now = DateTime.now();
    final today = DateTime(now.year, now.month, now.day);
    final monday = today.subtract(Duration(days: today.weekday - 1));
    var sum = 0;
    for (var d = monday; !d.isAfter(today); d = d.add(const Duration(days: 1))) {
      sum += secondsOn(d);
    }
    return sum;
  }

  /// 本月的听歌秒数。
  int get monthSeconds {
    final now = DateTime.now();
    final today = DateTime(now.year, now.month, now.day);
    var sum = 0;
    for (var d = DateTime(now.year, now.month, 1);
        !d.isAfter(today);
        d = d.add(const Duration(days: 1))) {
      sum += secondsOn(d);
    }
    return sum;
  }

  /// 最近 [days] 天里听过歌的天数。
  int activeDaysIn(int days) {
    final now = DateTime.now();
    final today = DateTime(now.year, now.month, now.day);
    var count = 0;
    for (var i = 0; i < days; i++) {
      if (secondsOn(today.subtract(Duration(days: i))) > 0) count++;
    }
    return count;
  }

  /// 连续听歌天数（从今天往前数；今天还没听时从昨天开始算，避免早上刚打开就断签）。
  int get streakDays {
    final now = DateTime.now();
    var d = DateTime(now.year, now.month, now.day);
    if (secondsOn(d) <= 0) d = d.subtract(const Duration(days: 1));
    var count = 0;
    while (secondsOn(d) > 0 && count < 3660) {
      count++;
      d = d.subtract(const Duration(days: 1));
    }
    return count;
  }

  /// 历史记录里出现最多的歌手（只统计有歌手名的记录）。
  List<MapEntry<String, int>> topArtists({int limit = 3}) {
    final counts = <String, int>{};
    for (final r in _history) {
      for (final name in r.artists.split(' / ')) {
        final n = name.trim();
        if (n.isEmpty || n == '未知歌手') continue;
        counts[n] = (counts[n] ?? 0) + 1;
      }
    }
    final list = counts.entries.toList()
      ..sort((a, b) => b.value.compareTo(a.value));
    return list.take(limit).toList(growable: false);
  }

  /// 最常在哪个小时段听歌（0~23），没有记录时返回 -1。
  int get peakHour {
    if (_history.isEmpty) return -1;
    final buckets = List<int>.filled(24, 0);
    for (final r in _history) {
      buckets[r.playedAt.hour]++;
    }
    var best = 0;
    for (var i = 1; i < 24; i++) {
      if (buckets[i] > buckets[best]) best = i;
    }
    return best;
  }

  @override
  void dispose() {
    _flushTimer?.cancel();
    _flushTimer = null;
    unawaited(flush());
    super.dispose();
  }
}
