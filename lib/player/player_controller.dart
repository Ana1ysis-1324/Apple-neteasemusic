/// 播放器：队列、音源解析、播放模式、歌词同步
library;

import 'dart:async';
import 'dart:math';

import 'package:audio_session/audio_session.dart';
import 'package:flutter/foundation.dart';
import 'package:just_audio/just_audio.dart';

import '../api/netease_client.dart';
import '../models.dart';
import 'lyric.dart';

enum RepeatMode { off, all, one }

class PlayerController extends ChangeNotifier {
  PlayerController(this.api) {
    _lastMixWithOtherApps = api.mixWithOtherApps;
    api.addListener(_onApiChanged);
    _subs.add(_player.playerStateStream.listen(_onPlayerState));
    _subs.add(_player.positionStream.listen(_onPosition));
    _subs.add(_player.durationStream.listen((d) {
      duration = d ?? Duration.zero;
      notifyListeners();
    }));
    unawaited(_initAudioSession());
  }

  final NetEaseClient api;

  /// 关闭 just_audio 自带的「被其他应用打断就暂停」，改为在应用内按设置处理：
  /// 允许与其他应用同时播放时忽略焦点变化，否则被电话/其他媒体打断时暂停、
  /// 结束后恢复播放；耳机拔出始终暂停。
  final AudioPlayer _player = AudioPlayer(handleInterruptions: false);
  final List<StreamSubscription> _subs = [];

  AudioSession? _session;
  bool _lastMixWithOtherApps = false;
  bool _ducked = false;
  bool _resumeAfterInterruption = false;

  // 音量淡入淡出 / 智能过渡
  Timer? _fadeTimer;
  int _fadeToken = 0;
  double _volume = 1;
  bool _outroStarted = false;

  List<Song> queue = [];
  int index = -1;
  RepeatMode repeatMode = RepeatMode.all;
  bool shuffle = false;
  bool loadingTrack = false;
  bool buffering = false;
  bool playing = false;
  Duration position = Duration.zero;

  /// 播放位置的高频通知（约 5 次/秒，只随进度变化）。
  ///
  /// 与 [PlayerController] 本身的低频通知拆开：歌曲列表、主界面、迷你播放器等
  /// 只监听 `addListener` 的界面不会再因进度刷新每 200ms 重建一次，播放更流畅；
  /// 只有播放页的进度条 / 时间 / 歌词跟随监听这个 [ValueNotifier]。
  final ValueNotifier<Duration> positionListenable = ValueNotifier(Duration.zero);

  /// 当前歌曲的低频通知：只在切歌时变化。
  ///
  /// 迷你播放器、歌曲列表、歌单页、搜索页只需要知道「当前是哪一首」，
  /// 监听这个 notifier 后，播放/暂停、进度推进、歌词切换等通知都不会让它们重建。
  final ValueNotifier<Song?> currentListenable = ValueNotifier<Song?>(null);
  Duration duration = Duration.zero;
  List<LyricLine> lyrics = [];
  int lyricIndex = -1;
  bool lyricLoading = false;
  String qualityLevel = '';
  final Set<int> liked = {};
  void Function(String message)? onToast;

  int _loadToken = 0;
  int _consecutiveFailures = 0;

  Song? get current => (index >= 0 && index < queue.length) ? queue[index] : null;

  void _syncCurrent() {
    final s = current;
    if (!identical(currentListenable.value, s)) {
      currentListenable.value = s;
    }
  }

  bool isLiked(int id) => liked.contains(id);

  /* ============================ 音频焦点 / 淡入淡出 ============================ */

  AudioSessionConfiguration _sessionConfig() {
    return AudioSessionConfiguration.music().copyWith(
      // 允许与其他应用同时播放：请求「可被压低音量」的短暂焦点，不抢独占，
      // 其他应用发声时本应用也不会被暂停。
      androidAudioFocusGainType: api.mixWithOtherApps
          ? AndroidAudioFocusGainType.gainTransientMayDuck
          : AndroidAudioFocusGainType.gain,
      androidWillPauseWhenDucked: false,
    );
  }

  Future<void> _initAudioSession() async {
    try {
      final session = await AudioSession.instance;
      _session = session;
      await session.configure(_sessionConfig());
      _subs.add(session.interruptionEventStream.listen(_onInterruption));
      _subs.add(session.becomingNoisyEventStream.listen((_) {
        if (playing) unawaited(pause());
      }));
    } catch (_) {}
  }

  void _onApiChanged() {
    if (api.mixWithOtherApps == _lastMixWithOtherApps) return;
    _lastMixWithOtherApps = api.mixWithOtherApps;
    final session = _session;
    if (session == null) return;
    unawaited(() async {
      try {
        final cfg = _sessionConfig();
        await session.configure(cfg);
        // 播放中切换时立刻按新的焦点类型重新申请音频焦点。
        if (playing) {
          await session.setActive(true, androidAudioFocusGainType: cfg.androidAudioFocusGainType);
        }
      } catch (_) {}
    }());
  }

  void _onInterruption(AudioInterruptionEvent event) {
    // 允许与其他应用同时播放：直接忽略焦点变化，不暂停也不压低音量。
    if (api.mixWithOtherApps) return;
    if (event.begin) {
      if (event.type == AudioInterruptionType.duck) {
        _ducked = true;
        _fadeTo(0.35, ms: 180);
        return;
      }
      if (playing) {
        _resumeAfterInterruption = true;
        unawaited(pause());
      }
      return;
    }
    if (_ducked) {
      _ducked = false;
      _fadeTo(1, ms: 240);
    }
    if (_resumeAfterInterruption) {
      _resumeAfterInterruption = false;
      unawaited(play());
    }
  }

  void _cancelFade() {
    _fadeTimer?.cancel();
    _fadeTimer = null;
    _fadeToken++;
  }

  /// 在 [ms] 毫秒内把音量从当前值平滑过渡到 [target]，完成后回调 [onDone]。
  void _fadeTo(double target, {int ms = 320, VoidCallback? onDone}) {
    _fadeTimer?.cancel();
    final token = ++_fadeToken;
    final start = _volume;
    if (ms <= 0 || (start - target).abs() < 0.01) {
      _volume = target;
      unawaited(_player.setVolume(target));
      onDone?.call();
      return;
    }
    final sw = Stopwatch()..start();
    _fadeTimer = Timer.periodic(const Duration(milliseconds: 20), (t) {
      if (token != _fadeToken) {
        t.cancel();
        return;
      }
      final p = (sw.elapsedMilliseconds / ms).clamp(0.0, 1.0);
      final eased = p * p * (3 - 2 * p);
      final v = start + (target - start) * eased;
      _volume = v;
      unawaited(_player.setVolume(v));
      if (p >= 1.0) {
        t.cancel();
        if (_fadeTimer == t) _fadeTimer = null;
        onDone?.call();
      }
    });
  }

  bool _hasNextTrack() {
    if (queue.length <= 1) return false;
    if (repeatMode == RepeatMode.one) return false;
    return shuffle || repeatMode == RepeatMode.all || index < queue.length - 1;
  }

  /// 当前歌曲音质标签（用于进度条下方的音质胶囊）
  String get qualityLabel {
    switch (qualityLevel) {
      case 'standard':
        return '标准';
      case 'higher':
        return '较高';
      case 'exhigh':
        return '高品质';
      case 'lossless':
        return '无损';
      case 'hires':
        return 'Hi-Res';
      case 'jyeffect':
        return '高清环绕声';
      case 'sky':
        return '沉浸环绕声';
      case 'jymaster':
        return '超清母带';
      default:
        return '高品质';
    }
  }

  /* ============================ 播放控制 ============================ */

  Future<void> playQueue(List<Song> songs, {int start = 0}) async {
    if (songs.isEmpty) return;
    queue = List<Song>.of(songs);
    index = start.clamp(0, queue.length - 1);
    _consecutiveFailures = 0;
    _syncCurrent();
    notifyListeners();
    await _loadCurrent();
  }

  Future<void> _loadCurrent() async {
    final song = current;
    if (song == null) return;
    _cancelFade();
    _outroStarted = false;
    final token = ++_loadToken;
    loadingTrack = true;
    playing = false;
    buffering = false;
    position = Duration.zero;
    positionListenable.value = Duration.zero;
    duration = Duration.zero;
    lyrics = [];
    lyricIndex = -1;
    lyricLoading = true;
    qualityLevel = '';
    notifyListeners();

    unawaited(_loadLyrics(song.id, token));

    TrackSource? src;
    try {
      src = await api.resolveTrack(song.id);
    } catch (_) {}
    if (token != _loadToken) return;

    if (src == null) {
      loadingTrack = false;
      notifyListeners();
      _onPlaybackFailure(song, '《${song.name}》暂无可用音源');
      return;
    }

    try {
      await _player.stop();
      await _player.setAudioSource(AudioSource.uri(
        Uri.parse(src.url),
        headers: {
          if (src.source == 'netease') 'Referer': 'https://music.163.com/',
          'User-Agent': kUserAgent,
        },
      ));
      if (token != _loadToken) return;
      qualityLevel = src.level;
      loadingTrack = false;
      _consecutiveFailures = 0;
      final useFade = api.fadeEnabled || api.smartTransition;
      if (useFade) {
        _volume = 0;
        await _player.setVolume(0);
      } else {
        _volume = 1;
        await _player.setVolume(1);
      }
      if (token != _loadToken) return;
      notifyListeners();
      unawaited(_player.play());
      if (useFade) _fadeTo(1, ms: api.smartTransition ? 900 : 380);
    } catch (_) {
      if (token != _loadToken) return;
      loadingTrack = false;
      notifyListeners();
      _onPlaybackFailure(song, '《${song.name}》播放失败');
    }
  }

  void _onPlaybackFailure(Song song, String message) {
    _consecutiveFailures++;
    onToast?.call(message);
    if (_consecutiveFailures >= 3 || queue.length <= 1) {
      loadingTrack = false;
      playing = false;
      notifyListeners();
      if (_consecutiveFailures >= 3) onToast?.call('连续多首无法播放，已停止');
      return;
    }
    Future.delayed(const Duration(milliseconds: 900), () {
      if (current?.id == song.id && !loadingTrack) {
        _advance(1, auto: true);
      }
    });
  }

  Future<void> _loadLyrics(int songId, int token) async {
    try {
      final d = await api.lyric(songId);
      if (token != _loadToken) return;
      lyrics = parseLyric(d.lrc, tlyric: d.tlyric);
      lyricIndex = _indexFor(position);
    } catch (_) {
      if (token != _loadToken) return;
      lyrics = const [];
      lyricIndex = -1;
    }
    lyricLoading = false;
    if (token == _loadToken) notifyListeners();
  }

  int _indexFor(Duration pos) {
    if (lyrics.isEmpty) return -1;
    final ms = pos.inMilliseconds;
    var lo = 0;
    var hi = lyrics.length - 1;
    var ans = -1;
    while (lo <= hi) {
      final mid = (lo + hi) >> 1;
      if (lyrics[mid].time.inMilliseconds <= ms) {
        ans = mid;
        lo = mid + 1;
      } else {
        hi = mid - 1;
      }
    }
    return ans;
  }

  void _onPlayerState(PlayerState s) {
    final wasPlaying = playing;
    final wasBuffering = buffering;
    playing = s.playing && s.processingState != ProcessingState.completed;
    buffering = s.processingState == ProcessingState.loading || s.processingState == ProcessingState.buffering;
    if (s.processingState == ProcessingState.completed) {
      _handleCompleted();
    }
    if (wasPlaying != playing || wasBuffering != buffering) notifyListeners();
  }

  void _handleCompleted() {
    if (queue.isEmpty) return;
    if (repeatMode == RepeatMode.one) {
      _player.seek(Duration.zero);
      unawaited(_player.play());
      return;
    }
    final hasNext = shuffle || repeatMode == RepeatMode.all || index < queue.length - 1;
    if (hasNext) {
      _advance(1, auto: true);
    } else {
      playing = false;
      position = duration;
      positionListenable.value = duration;
      notifyListeners();
    }
  }

  void _onPosition(Duration p) {
    position = p;
    positionListenable.value = p;
    // 智能过渡：歌曲接近结尾时提前把音量渐出，配合下一首的渐入实现平滑过渡。
    if (api.smartTransition &&
        playing &&
        !loadingTrack &&
        !_outroStarted &&
        !_ducked &&
        queue.isNotEmpty &&
        duration > const Duration(seconds: 4)) {
      final remain = duration - p;
      if (remain > const Duration(milliseconds: 120) &&
          remain <= const Duration(seconds: 3) &&
          _hasNextTrack()) {
        _outroStarted = true;
        _fadeTo(0, ms: remain.inMilliseconds.clamp(200, 3000));
      }
    }
    final idx = _indexFor(p);
    if (idx != lyricIndex) {
      // 仅歌词行切换时才做全量通知（低频），进度本身走 positionListenable。
      lyricIndex = idx;
      notifyListeners();
    }
  }

  Future<void> toggle() async {
    if (current == null || loadingTrack) return;
    if (_player.playing) {
      await pause();
    } else {
      await play();
    }
  }

  /// 继续播放（供系统媒体控制 / 通知栏 / 锁屏的播放键调用）。
  ///
  /// 与 [toggle] 不同：本来就处于播放状态时直接返回，不做暂停。
  Future<void> play() async {
    if (current == null || loadingTrack || _player.playing) return;
    final st = _player.processingState;
    // 音源尚未加载（idle）时交给正常的加载流程，不在这里强行 play。
    if (st == ProcessingState.idle) return;
    if (st == ProcessingState.completed) {
      await _player.seek(Duration.zero);
    }
    final useFade = api.fadeEnabled;
    if (useFade) {
      _cancelFade();
      _volume = 0;
      await _player.setVolume(0);
    }
    unawaited(_player.play());
    if (useFade) _fadeTo(1, ms: 300);
  }

  /// 暂停播放（供系统媒体控制调用）。开启音乐淡入淡出时先淡出再暂停。
  Future<void> pause() async {
    if (!_player.playing) return;
    if (api.fadeEnabled) {
      final done = Completer<void>();
      _fadeTo(0, ms: 160, onDone: () {
        if (!done.isCompleted) done.complete();
      });
      await done.future.timeout(const Duration(milliseconds: 450), onTimeout: () {});
      _cancelFade();
    }
    await _player.pause();
    if (api.fadeEnabled) {
      // 暂停后把音量复原，下次续播再从 0 淡入。
      _volume = 1;
      unawaited(_player.setVolume(1));
    }
  }

  /// 已缓冲位置，供系统媒体进度条显示。
  Duration get bufferedPosition => _player.bufferedPosition;

  Future<void> next() async {
    if (queue.isEmpty) return;
    _consecutiveFailures = 0;
    _advance(1, auto: false);
  }

  Future<void> previous() async {
    if (queue.isEmpty) return;
    if (position > const Duration(seconds: 3)) {
      await seek(Duration.zero);
      return;
    }
    _consecutiveFailures = 0;
    _advance(-1, auto: false);
  }

  void _advance(int delta, {required bool auto}) {
    if (queue.isEmpty) return;
    if (auto && _consecutiveFailures >= 3) {
      loadingTrack = false;
      playing = false;
      notifyListeners();
      return;
    }
    int nextIndex;
    if (shuffle && queue.length > 1) {
      final rnd = Random();
      do {
        nextIndex = rnd.nextInt(queue.length);
      } while (nextIndex == index);
    } else {
      nextIndex = (index + delta + queue.length) % queue.length;
    }
    index = nextIndex;
    _syncCurrent();
    notifyListeners();
    unawaited(_loadCurrent());
  }

  Future<void> seek(Duration d) async {
    if (_outroStarted) {
      // 手动拖动进度离开结尾区间时取消智能过渡的渐出，恢复音量。
      _outroStarted = false;
      _cancelFade();
      _volume = 1;
      unawaited(_player.setVolume(1));
    }
    position = d;
    positionListenable.value = d;
    lyricIndex = _indexFor(d);
    notifyListeners();
    try {
      await _player.seek(d);
    } catch (_) {}
  }

  void cycleRepeatMode() {
    repeatMode = RepeatMode.values[(repeatMode.index + 1) % RepeatMode.values.length];
    notifyListeners();
  }

  void toggleShuffle() {
    shuffle = !shuffle;
    notifyListeners();
  }

  Future<void> toggleLike() async {
    final s = current;
    if (s == null) return;
    final target = !liked.contains(s.id);
    try {
      await api.likeSong(s.id, target);
      if (target) {
        liked.add(s.id);
      } else {
        liked.remove(s.id);
      }
      notifyListeners();
      onToast?.call(target ? '已添加到「喜欢的音乐」' : '已取消喜欢');
    } catch (e) {
      onToast?.call(e is ApiException ? e.message : '操作失败，请先登录');
    }
  }

  @override
  void dispose() {
    _cancelFade();
    api.removeListener(_onApiChanged);
    for (final s in _subs) {
      s.cancel();
    }
    positionListenable.dispose();
    currentListenable.dispose();
    _player.dispose();
    super.dispose();
  }
}
