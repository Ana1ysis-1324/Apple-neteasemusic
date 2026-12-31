/// 播放器：队列、音源解析、播放模式、歌词同步
library;

import 'dart:async';
import 'dart:math';

import 'package:audio_session/audio_session.dart';
import 'package:flutter/foundation.dart';
import 'package:just_audio/just_audio.dart';

import '../api/netease_client.dart';
import '../audio/audio_store.dart';
import '../audio/listen_store.dart';
import '../models.dart';
import 'app_volume.dart';
import 'lyric.dart';
import 'usb_audio.dart';

enum RepeatMode { off, all, one }

/// 底部工具栏展示的播放模式：按钮每点一次按列表循环 → 单曲循环 → 随机播放 →
/// 顺序播放循环切换（与网易云 / 常见播放器的模式按钮一致）。
enum PlaybackMode { loop, one, shuffle, order }

class PlayerController extends ChangeNotifier {
  PlayerController(this.api, this.store, {this.listenStore}) {
    _lastMixWithOtherApps = api.mixWithOtherApps;
    final p = _newPlayer();
    _player = p.player;
    _equalizer = p.equalizer;
    api.addListener(_onApiChanged);
    _attachPlayer();
    _usbActiveSignature = _usbSignature;
    usbAudio.addListener(_onUsbServiceChanged);
    usbAudio.positionListenable.addListener(_onUsbPosition);
    _usbErrSub = usbAudio.errorStream.listen(_onUsbError);
    _usbDoneSub = usbAudio.completedStream.listen((_) => _onUsbCompleted());
    unawaited(_initAudioSession());
    _scheduleEqSync();
    if (appVolumeSupported) {
      // 每 600ms 与系统音量合成器对齐一次：在 Windows 设置里调整本应用音量时
      // 同步回应用内滑条；播放前设定过音量时，等音频会话创建后补写。
      _appVolumeTimer = Timer.periodic(
        const Duration(milliseconds: 600),
        (_) => unawaited(_pollAppVolume()),
      );
      unawaited(_pollAppVolume());
    }
  }

  final NetEaseClient api;

  /// 本地缓存 / 下载管理：播放前优先查本地文件，播放后记录次数并缓存。
  final AudioStore store;

  /// 本地听歌统计：累计听歌时长、每日足迹与历史听歌记录（可为空）。
  final ListenStore? listenStore;

  /// 同一首歌短时间内重复触发加载（例如均衡器降级重试）时不重复记播放次数。
  int _lastRecordedSongId = -1;
  DateTime? _lastRecordedAt;

  /// 当前主播放器。智能过渡（交叉淡化）结束时会与备用播放器交换，
  /// 因此不是 final。
  ///
  /// 关闭 just_audio 自带的「被其他应用打断就暂停」，改为在应用内按设置处理：
  /// 允许与其他应用同时播放时忽略焦点变化，否则被电话/其他媒体打断时暂停、
  /// 结束后恢复播放；耳机拔出始终暂停。
  late AudioPlayer _player;

  /// 主播放器的系统均衡器（AndroidEqualizer 由设备提供频段，随播放器一起创建）。
  AndroidEqualizer? _equalizer;

  /// 智能过渡时播放下一首的备用播放器（懒创建，平时不占资源）。
  AudioPlayer? _sparePlayer;

  /// 备用播放器的均衡器；主备交换时一起交换，保证两首交叉淡化时 EQ 一致。
  AndroidEqualizer? _spareEqualizer;

  /// 均衡器同步代数：每次设置变化递增，旧任务在异步等待后发现过期就放弃。
  int _eqToken = 0;

  /// 是否已因均衡器加载失败而降级为普通播放器（只降级一次）。
  bool _eqFallbackTried = false;

  /// 系统均衡器（AndroidEqualizer）仅在 Android 可用；Windows / 桌面端的
  /// media_kit 后端不支持该音效管道，直接创建普通播放器。
  static bool get eqSupported =>
      !kIsWeb && defaultTargetPlatform == TargetPlatform.android;

  /// 创建一个带均衡器管道的播放器（just_audio 的 AudioEffect 不能跨播放器共用）。
  ({AudioPlayer player, AndroidEqualizer? equalizer}) _newPlayer() {
    if (!eqSupported) {
      return (player: AudioPlayer(handleInterruptions: false), equalizer: null);
    }
    final eq = AndroidEqualizer();
    final player = AudioPlayer(
      handleInterruptions: false,
      audioPipeline: AudioPipeline(androidAudioEffects: [eq]),
    );
    return (player: player, equalizer: eq);
  }

  final List<StreamSubscription> _subs = [];

  /// 主播放器的状态 / 进度 / 时长订阅；交换主备播放器时整体迁移。
  final List<StreamSubscription> _playerSubs = [];

  AudioSession? _session;
  bool _lastMixWithOtherApps = false;
  bool _ducked = false;
  bool _resumeAfterInterruption = false;

  // 音量淡入淡出
  Timer? _fadeTimer;
  int _fadeToken = 0;
  double _volume = 1;

  // Windows 应用单独音量（系统「音量合成器」里的应用音量）
  /// 当前应用音量（0..1）。只影响 Windows 下本应用的系统音量，
  /// 与淡入淡出用的播放器音量 `_volume` 相互独立（两者相乘）。
  final ValueNotifier<double> volumeListenable = ValueNotifier<double>(1.0);
  double _appVolume = 1.0;

  /// 用户刚设定、尚未成功写入系统的音量（还没有音频会话时暂存，稍后补写）。
  double? _pendingAppVolume;
  bool _appVolumePushing = false;
  bool _appVolumePolling = false;
  Timer? _appVolumeTimer;

  /// 是否支持应用单独音量调节（Windows 原生通道）。
  bool get appVolumeSupported => AppVolumeBridge.instance.isSupported;

  /// 当前应用音量（0..1）。
  double get appVolume => _appVolume;

  /// 等播放器真正开始出声（`ready`）后再开始淡入，避免网络缓冲把淡入吃掉。
  int? _pendingFadeInMs;

  /// 等待 `ready` 的轮询兜底：个别机型状态流时序异常时也能启动淡入。
  Timer? _fadeArmTimer;

  /// 淡入 / 淡出时长（毫秒）。淡入给足 1 秒以上才能明显听到渐强。
  static const int _fadeInTrackMs = 1200;
  static const int _fadeInResumeMs = 700;
  static const int _fadeOutPauseMs = 420;
  static const int _fadeOutSwitchMs = 240;

  // 智能过渡：双播放器交叉淡化
  AudioPlayer? _xfadePlayer;
  int _xfadeNextIndex = -1;
  TrackSource? _xfadeSource;
  int _xfadeToken = 0;
  bool _xfadePreparing = false;
  bool _crossfading = false;
  Timer? _xfadeTimer;

  /// 交叉淡化开始前多久触发（同时作为交叉淡化窗口上限）。
  static const Duration _crossfadeWindow = Duration(seconds: 5);
  static const Duration _crossfadeMaxDuration = Duration(milliseconds: 4000);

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
  final ValueNotifier<Duration> positionListenable = ValueNotifier(
    Duration.zero,
  );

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

  // ==== USB 独占输出（Android 小尾巴直连） ====
  /// 当前这首是否由 USB 独占引擎播放。
  bool _usbActive = false;

  /// USB 打开失败 / 传输中断后，下一次加载直接走系统输出，避免连续失败循环。
  bool _suppressUsbOnce = false;

  /// 上一次已处理的 USB 输出配置签名（off 或 "deviceId|bitPerfect"）。
  String _usbActiveSignature = 'off';

  /// 因切换输出后端而重载时的保护，避免重入。
  bool _reloadingOutput = false;

  StreamSubscription<Object?>? _usbErrSub;
  StreamSubscription<Object?>? _usbDoneSub;

  String get _usbSignature {
    if (!usbAudio.supported) return 'off';
    if (usbAudio.isIosPlatform) {
      if (!usbAudio.enabled) return 'off';
      final dev = usbAudio.selectedDevice;
      if (dev == null) return 'off';
      return 'ios|${dev.id}|${usbAudio.bitPerfect ? 1 : 0}';
    }
    if (!usbAudio.ready) return 'off';
    return '${usbAudio.selectedDeviceId}|${usbAudio.bitPerfect ? 1 : 0}';
  }

  /// 是否走原生独占引擎（Android / Windows）。
  bool get _usbWanted =>
      !_suppressUsbOnce && usbAudio.ready && usbAudio.usesNativeEngine;

  /// iOS：USB 外接输出优化（系统路由 + 会话采样率匹配，仍由 just_audio 播放）。
  bool get _iosUsbOptimize =>
      !_suppressUsbOnce &&
      usbAudio.ready &&
      !usbAudio.usesNativeEngine &&
      usbAudio.isIosPlatform;

  void _toastUsb(String msg) {
    onToast?.call(msg);
  }

  String _usbErrText(String code) {
    if (code.contains('no_permission')) return '未获得 USB 设备授权';
    if (code.contains('device_not_found')) return 'USB 设备已断开';
    if (code.contains('device_removed')) return 'USB 设备已拔出';
    if (code.contains('no_compatible_output_format')) return '小尾巴不支持可用的 PCM 格式';
    if (code.contains('decoder_unavailable')) return '解码器不可用';
    if (code.contains('no_audio_track')) return '音源中没有音频轨';
    if (code.contains('not_audio_device')) return '所选设备不是 USB 音频设备';
    if (code.contains('native_unavailable')) return '原生 USB 驱动不可用';
    if (code.contains('transport_failed')) return 'USB 传输失败';
    if (code.contains('decode_failed')) return '音频解码失败';
    if (code.contains('device_start_failed')) return '输出设备启动失败';
    if (code.contains('open_timeout')) return '打开输出设备超时';
    if (code.contains('open_failed')) return '打开输出设备失败';
    if (code.contains('stopped')) return '已停止';
    return code.isEmpty ? '未知错误' : code;
  }

  void _onUsbServiceChanged() {
    final sig = _usbSignature;
    if (sig == _usbActiveSignature) return;
    _usbActiveSignature = sig;
    _suppressUsbOnce = false;
    if (current == null || loadingTrack || _reloadingOutput) return;
    // 播放 / 暂停中切换了 USB 开关、设备或比特完美模式：保持进度与播放状态重载当前曲目。
    final wasPlaying = _usbActive ? (playing || usbAudio.isPlaying) : _player.playing;
    final pos = position;
    _reloadingOutput = true;
    unawaited(() async {
      try {
        await _loadCurrent(startAt: pos, autoplay: wasPlaying);
      } finally {
        _reloadingOutput = false;
      }
    }());
  }

  void _onUsbPosition() {
    if (!_usbActive) return;
    final p = usbAudio.positionListenable.value;
    if (p != position) _onPosition(p);
  }

  void _onUsbError(String code) {
    if (!_usbActive) return;
    unawaited(_fallbackFromUsb('USB 输出中断（${_usbErrText(code)}），已切换为系统输出'));
  }

  void _onUsbCompleted() {
    if (!_usbActive) return;
    _handleCompleted();
  }

  Future<void> _fallbackFromUsb(String msg) async {
    if (!_usbActive) return;
    final pos = position;
    final wasPlaying = playing || usbAudio.isPlaying;
    _usbActive = false;
    _suppressUsbOnce = true;
    _usbActiveSignature = _usbSignature;
    if (msg.isNotEmpty) _toastUsb(msg);
    unawaited(usbAudio.stop().catchError((Object _) {}));
    if (current == null) {
      playing = false;
      notifyListeners();
      return;
    }
    await _loadCurrent(startAt: pos, autoplay: wasPlaying);
  }

  Song? get current =>
      (index >= 0 && index < queue.length) ? queue[index] : null;

  void _syncCurrent() {
    final s = current;
    if (!identical(currentListenable.value, s)) {
      currentListenable.value = s;
    }
  }

  bool isLiked(int id) => liked.contains(id);

  /* ============================ 主播放器订阅 ============================ */

  void _attachPlayer() {
    for (final s in _playerSubs) {
      s.cancel();
    }
    _playerSubs.clear();
    _playerSubs.add(_player.playerStateStream.listen(_onPlayerState));
    _playerSubs.add(_player.positionStream.listen(_onPosition));
    _playerSubs.add(
      _player.durationStream.listen((d) {
        duration = d ?? Duration.zero;
        notifyListeners();
      }),
    );
  }

  /* ============================ Windows 应用单独音量 ============================ */

  /// 调整应用音量：立刻更新界面，并写入 Windows「音量合成器」中本应用的音量。
  void setAppVolume(double value) {
    final v = value.clamp(0.0, 1.0).toDouble();
    _appVolume = v;
    if (_usbActive && usbAudio.isWindowsPlatform) {
      unawaited(usbAudio.setVolume(v).catchError((Object _) {}));
    }
    if (volumeListenable.value != v) volumeListenable.value = v;
    if (!appVolumeSupported) return;
    _pendingAppVolume = v;
    unawaited(_pushAppVolume());
  }

  /// 把挂起的音量写入系统。进程还没发出声音时系统还没有本应用的音频会话，
  /// 写入会失败，挂起值保留到会话出现后再写；连续拖动时只写最新值。
  Future<void> _pushAppVolume() async {
    if (_appVolumePushing) return;
    _appVolumePushing = true;
    try {
      while (_pendingAppVolume != null) {
        final target = _pendingAppVolume!;
        final ok = await AppVolumeBridge.instance.setVolume(target);
        if (!ok) break;
        if (_pendingAppVolume == target) _pendingAppVolume = null;
      }
    } finally {
      _appVolumePushing = false;
    }
  }

  /// 与系统音量合成器对齐：读取系统里本应用的音量。
  /// - 读取为空：还没有音频会话，有挂起值就尝试补写；
  /// - 有挂起值：先写入，本轮不用旧值覆盖界面；
  /// - 否则与本地不同（用户在 Windows 设置里拖动了本应用的滑条），同步回来。
  Future<void> _pollAppVolume() async {
    if (_appVolumePolling) return;
    _appVolumePolling = true;
    try {
      final sys = await AppVolumeBridge.instance.getVolume();
      if (sys == null) {
        if (_pendingAppVolume != null) await _pushAppVolume();
        return;
      }
      if (_pendingAppVolume != null) {
        await _pushAppVolume();
        return;
      }
      if ((sys - _appVolume).abs() > 0.005) {
        _appVolume = sys;
        volumeListenable.value = sys;
      }
    } finally {
      _appVolumePolling = false;
    }
  }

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
      _subs.add(
        session.becomingNoisyEventStream.listen((_) {
          if (playing) unawaited(pause());
        }),
      );
    } catch (_) {}
  }

  /// 把当前均衡器设置应用到主播放器与备用播放器。
  ///
  /// `AndroidEqualizer.parameters` 要等播放器首次激活（加载音源）后才完成，
  /// 所以这里异步等待；等待期间若设置又变了，旧任务会在拿到参数后发现
  /// token 过期直接放弃，由新任务应用最新增益。
  void _scheduleEqSync() {
    final token = ++_eqToken;
    _applyEqTo(_equalizer, token);
    final spare = _spareEqualizer;
    if (spare != null) _applyEqTo(spare, token);
  }

  void _applyEqTo(AndroidEqualizer? eq, int token) {
    if (eq == null) return;
    unawaited(() async {
      try {
        await eq.setEnabled(api.eqEnabled);
        final params = await eq.parameters;
        if (token != _eqToken || params.bands.isEmpty) return;
        final gains = _gainsForBands(
          api.eqGains,
          params.bands.map((b) => b.centerFrequency).toList(),
        );
        for (var i = 0; i < params.bands.length; i++) {
          if (token != _eqToken) return;
          final band = params.bands[i];
          final g = gains[i]
              .clamp(params.minDecibels, params.maxDecibels)
              .toDouble();
          await band.setGain(g);
        }
      } catch (_) {
        // 设备不支持均衡器或平台调用失败时静默忽略，不影响播放。
      }
    }());
  }

  /// 把 5 个参考频段（[kEqBandFreqs]）的增益按对数频率插值到设备实际频段。
  List<double> _gainsForBands(List<double> refGains, List<double> freqs) {
    final out = <double>[];
    for (final f in freqs) {
      if (f <= kEqBandFreqs.first) {
        out.add(refGains.first);
      } else if (f >= kEqBandFreqs.last) {
        out.add(refGains.last);
      } else {
        var i = 0;
        while (i < kEqBandFreqs.length - 2 && f > kEqBandFreqs[i + 1]) {
          i++;
        }
        final f0 = kEqBandFreqs[i];
        final f1 = kEqBandFreqs[i + 1];
        final t = (log(f / f0) / log(f1 / f0)).clamp(0.0, 1.0).toDouble();
        out.add(refGains[i] + (refGains[i + 1] - refGains[i]) * t);
      }
    }
    return out;
  }

  void _onApiChanged() {
    _scheduleEqSync();
    if (!api.smartTransition && (_crossfading || _xfadePreparing)) {
      _abortCrossfade();
    }
    // 关闭淡入淡出时立刻取消进行中的淡入 / 淡出并恢复音量。
    if (!api.fadeEnabled && (_pendingFadeInMs != null || _volume < 0.99)) {
      _pendingFadeInMs = null;
      _cancelFade();
      _volume = 1;
      _setVol(_player, 1);
    }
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
          await session.setActive(
            true,
            androidAudioFocusGainType: cfg.androidAudioFocusGainType,
          );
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
    _fadeArmTimer?.cancel();
    _fadeArmTimer = null;
    _fadeToken++;
  }

  void _setVol(AudioPlayer p, double v) {
    final clamped = v.clamp(0.0, 1.0);
    unawaited(p.setVolume(clamped).catchError((Object _) {}));
  }

  /// 感知音量曲线：把 0..1 的进度映射成 0..1 的振幅系数。
  ///
  /// 人耳对响度的感知近似与分贝（dB）成正比，直接线性改振幅会让前半段
  /// 听起来「一下子就有声」而不像淡入。这里按 dB 线性（-40dB → 0dB）
  /// 再换算回振幅，听感上音量随时间均匀变化，淡入淡出明显且自然。
  static double _perceptual(double t) {
    const floorDb = -40.0;
    final floor = pow(10, floorDb / 20).toDouble(); // ≈ 0.01
    final amp = pow(10, floorDb * (1 - t) / 20).toDouble();
    return ((amp - floor) / (1 - floor)).clamp(0.0, 1.0).toDouble();
  }

  /// 在 [ms] 毫秒内把主播放器音量从当前值平滑过渡到 [target]，完成后回调 [onDone]。
  void _fadeTo(double target, {int ms = 320, VoidCallback? onDone}) {
    _fadeTimer?.cancel();
    final token = ++_fadeToken;
    final start = _volume;
    if (ms <= 0 || (start - target).abs() < 0.01) {
      _volume = target;
      _setVol(_player, target);
      onDone?.call();
      return;
    }
    final sw = Stopwatch()..start();
    _fadeTimer = Timer.periodic(const Duration(milliseconds: 16), (t) {
      if (token != _fadeToken) {
        t.cancel();
        return;
      }
      final p = (sw.elapsedMilliseconds / ms).clamp(0.0, 1.0);
      final eased = _perceptual(p);
      final v = start + (target - start) * eased;
      _volume = v;
      _setVol(_player, v);
      if (p >= 1.0) {
        t.cancel();
        if (_fadeTimer == t) _fadeTimer = null;
        onDone?.call();
      }
    });
  }

  /// 播放器真正出声后启动挂起的淡入（由状态流和轮询兜底共同调用，幂等）。
  void _startPendingFadeIn() {
    final ms = _pendingFadeInMs;
    if (ms == null) return;
    _pendingFadeInMs = null;
    _fadeArmTimer?.cancel();
    _fadeArmTimer = null;
    _fadeTo(1, ms: ms);
  }

  /// 等待主播放器进入 `playing && ready` 再开始淡入。
  ///
  /// `_onPlayerState` 里的状态流是主触发；这里额外每 30ms 轮询一次作兜底，
  /// 防止状态事件丢失 / 时序异常时淡入永远不启动。超过 15 秒仍未 ready
  /// 则放弃淡入并直接恢复音量，避免一直无声。
  void _armFadeIn(int token) {
    _fadeArmTimer?.cancel();
    final sw = Stopwatch()..start();
    _fadeArmTimer = Timer.periodic(const Duration(milliseconds: 30), (t) {
      if (token != _loadToken || _pendingFadeInMs == null) {
        t.cancel();
        if (_fadeArmTimer == t) _fadeArmTimer = null;
        return;
      }
      final p = _player;
      if (p.playing && p.processingState == ProcessingState.ready) {
        t.cancel();
        if (_fadeArmTimer == t) _fadeArmTimer = null;
        _startPendingFadeIn();
        return;
      }
      if (sw.elapsedMilliseconds > 15000) {
        t.cancel();
        if (_fadeArmTimer == t) _fadeArmTimer = null;
        _pendingFadeInMs = null;
        _volume = 1;
        _setVol(p, 1);
      }
    });
  }

  /* ============================ 智能过渡（双播放器交叉淡化） ============================ */

  /// 自动切歌时的下一首下标；单曲循环 / 列表播放到末尾且未开启循环时返回 null。
  int? _nextIndexForAuto() {
    if (queue.length <= 1) return null;
    if (repeatMode == RepeatMode.one) return null;
    if (shuffle) {
      final rnd = Random();
      int next;
      do {
        next = rnd.nextInt(queue.length);
      } while (next == index);
      return next;
    }
    if (repeatMode == RepeatMode.all) return (index + 1) % queue.length;
    if (index < queue.length - 1) return index + 1;
    return null;
  }

  /// 歌曲进入结尾窗口时提前解析并加载下一首，启动双播放器交叉淡化。
  void _maybeStartCrossfade(Duration p) {
    if (!api.smartTransition || _usbActive) return;
    if (!playing || loadingTrack || _ducked) return;
    if (_crossfading || _xfadePreparing) return;
    if (queue.isEmpty || duration <= const Duration(seconds: 6)) return;
    final remain = duration - p;
    if (remain <= const Duration(milliseconds: 500) ||
        remain > _crossfadeWindow)
      return;
    final nextIdx = _nextIndexForAuto();
    if (nextIdx == null) return;
    unawaited(_prepareCrossfade(nextIdx));
  }

  Future<void> _prepareCrossfade(int nextIdx) async {
    if (_xfadePreparing || _crossfading) return;
    _xfadePreparing = true;
    final token = ++_xfadeToken;
    final loadToken = _loadToken;
    bool stale() =>
        token != _xfadeToken ||
        loadToken != _loadToken ||
        !playing ||
        !api.smartTransition ||
        _usbActive ||
        queue.isEmpty ||
        nextIdx >= queue.length;

    final nextSong = queue[nextIdx];
    try {
      TrackSource? src;
      try {
        src =
            store.localSource(nextSong.id) ??
            await api.resolveTrack(nextSong.id);
      } catch (_) {}
      if (stale() || src == null) {
        if (token == _xfadeToken) _xfadePreparing = false;
        return;
      }
      // 解析期间可能已经播到结尾，按最新剩余时间决定交叉时长。
      final remain = duration - _player.position;
      if (remain <= const Duration(milliseconds: 400)) {
        if (token == _xfadeToken) _xfadePreparing = false;
        return;
      }
      final crossMs = remain.inMilliseconds.clamp(
        600,
        _crossfadeMaxDuration.inMilliseconds,
      );
      if (_sparePlayer == null) {
        final sp = _newPlayer();
        _sparePlayer = sp.player;
        _spareEqualizer = sp.equalizer;
        _scheduleEqSync();
      }
      final xp = _sparePlayer!;
      final isLocal = src.source == 'local';
      await xp.stop();
      await xp.setAudioSource(
        AudioSource.uri(
          Uri.parse(src.url),
          headers: isLocal
              ? null
              : {
                  if (src.source == 'netease')
                    'Referer': 'https://music.163.com/',
                  'User-Agent': kUserAgent,
                },
        ),
      );
      if (stale()) {
        if (token == _xfadeToken) {
          _xfadePreparing = false;
          unawaited(xp.stop().catchError((Object _) {}));
        }
        return;
      }
      _xfadePlayer = xp;
      _xfadeNextIndex = nextIdx;
      _xfadeSource = src;
      _xfadePreparing = false;
      _crossfading = true;
      await xp.setVolume(0);
      if (!_crossfading || token != _xfadeToken) return;
      unawaited(xp.play());
      _runCrossfadeRamp(crossMs, token);
    } catch (_) {
      if (token == _xfadeToken) {
        _xfadePreparing = false;
        _abortCrossfade();
      }
    }
  }

  /// 等功率交叉曲线：当前曲目 1→0，下一首 0→1，中段总响度不塌陷。
  void _runCrossfadeRamp(int ms, int token) {
    _xfadeTimer?.cancel();
    final xp = _xfadePlayer;
    if (xp == null) return;
    final sw = Stopwatch()..start();
    final startVol = _volume <= 0.01 ? 1.0 : _volume;
    _xfadeTimer = Timer.periodic(const Duration(milliseconds: 20), (t) {
      if (token != _xfadeToken || !_crossfading) {
        t.cancel();
        return;
      }
      final prog = (sw.elapsedMilliseconds / ms).clamp(0.0, 1.0);
      final out = cos(prog * pi / 2) * startVol;
      final incoming = sin(prog * pi / 2);
      _volume = out;
      _setVol(_player, out);
      _setVol(xp, incoming);
      if (prog >= 1.0) {
        t.cancel();
        if (_xfadeTimer == t) _xfadeTimer = null;
        _finishCrossfade();
      }
    });
  }

  /// 交叉淡化完成（或当前曲目提前播完）：把已经淡入的下一首切换为主播放器。
  void _finishCrossfade() {
    if (!_crossfading) return;
    final xp = _xfadePlayer;
    final nextIdx = _xfadeNextIndex;
    final src = _xfadeSource;
    _xfadeTimer?.cancel();
    _xfadeTimer = null;
    _xfadeToken++;
    _crossfading = false;
    _xfadePreparing = false;
    _xfadePlayer = null;
    _xfadeNextIndex = -1;
    _xfadeSource = null;
    if (xp == null || nextIdx < 0 || nextIdx >= queue.length) {
      _setVol(_player, 1);
      _volume = 1;
      return;
    }
    // 旧播放器断流并退回备用位；它的完成事件不会再触发自动切歌。
    for (final s in _playerSubs) {
      s.cancel();
    }
    _playerSubs.clear();
    final old = _player;
    final oldEq = _equalizer;
    final newEq = _spareEqualizer;
    _cancelFade();
    _setVol(old, 1);
    unawaited(old.stop().catchError((Object _) {}));

    _player = xp;
    _sparePlayer = old;
    _equalizer = newEq;
    _spareEqualizer = oldEq;
    _attachPlayer();

    _volume = 1;
    _pendingFadeInMs = null;
    _setVol(_player, 1);

    index = nextIdx;
    _consecutiveFailures = 0;
    loadingTrack = false;
    playing = true;
    buffering = false;
    if (src != null) qualityLevel = src.level;
    position = _player.position;
    positionListenable.value = position;
    duration = _player.duration ?? Duration.zero;
    lyrics = [];
    lyricIndex = -1;
    lyricLoading = true;
    final song = current;
    _syncCurrent();
    notifyListeners();
    final token = ++_loadToken;
    if (song != null) {
      _recordPlay(song, src);
      // 本地导入的音乐（负数 ID）没有在线歌词。
      if (song.id > 0) {
        unawaited(_loadLyrics(song.id, token));
      } else {
        lyricLoading = false;
      }
    }
  }

  /// 记录一次播放：本地文件累计次数与最近播放时间，在线音源则在后台写入缓存。
  void _recordPlay(Song song, TrackSource? src) {
    if (src == null) return;
    final now = DateTime.now();
    if (_lastRecordedSongId == song.id &&
        _lastRecordedAt != null &&
        now.difference(_lastRecordedAt!).inSeconds < 3) {
      return;
    }
    _lastRecordedSongId = song.id;
    _lastRecordedAt = now;
    listenStore?.recordListen(song);
    if (src.source == 'local') {
      unawaited(store.recordPlay(song));
    } else {
      unawaited(store.cacheAfterPlay(song, src));
    }
  }

  /// 取消进行中的交叉淡化（用户切歌 / 拖动进度 / 暂停 / 关闭开关时），
  /// 主播放器音量恢复为 1，备用播放器停止。
  void _abortCrossfade() {
    _xfadeToken++;
    _xfadeTimer?.cancel();
    _xfadeTimer = null;
    final xp = _xfadePlayer;
    final changed = _crossfading || _xfadePreparing || xp != null;
    _crossfading = false;
    _xfadePreparing = false;
    _xfadePlayer = null;
    _xfadeNextIndex = -1;
    _xfadeSource = null;
    if (xp != null) {
      unawaited(xp.stop().catchError((Object _) {}));
    }
    if (changed) {
      _cancelFade();
      _volume = 1;
      _setVol(_player, 1);
    }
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
    _abortCrossfade();
    _suppressUsbOnce = false;
    queue = List<Song>.of(songs);
    index = start.clamp(0, queue.length - 1);
    _consecutiveFailures = 0;
    _syncCurrent();
    notifyListeners();
    await _loadCurrent();
  }

  Future<void> _loadCurrent({Duration? startAt, bool? autoplay}) async {
    final song = current;
    if (song == null) return;
    final startPos = startAt ?? Duration.zero;
    final shouldPlay = autoplay ?? true;
    final hadUsb = _usbActive;
    _usbActive = false;
    _abortCrossfade();
    _cancelFade();
    _pendingFadeInMs = null;
    final token = ++_loadToken;
    // 正在出声时切歌（手动下一首 / 列表点歌）：先快速淡出，避免声音被硬切。
    if (!hadUsb &&
        api.fadeEnabled &&
        _player.playing &&
        !_crossfading &&
        _player.processingState == ProcessingState.ready) {
      final done = Completer<void>();
      _fadeTo(
        0,
        ms: _fadeOutSwitchMs,
        onDone: () {
          if (!done.isCompleted) done.complete();
        },
      );
      await done.future.timeout(
        const Duration(milliseconds: 600),
        onTimeout: () {},
      );
      if (token != _loadToken) return;
      _cancelFade();
    }
    loadingTrack = true;
    playing = false;
    buffering = false;
    position = startPos;
    positionListenable.value = startPos;
    duration = Duration.zero;
    lyrics = [];
    lyricIndex = -1;
    lyricLoading = true;
    qualityLevel = '';
    notifyListeners();

    if (song.id > 0) {
      unawaited(_loadLyrics(song.id, token));
    } else {
      lyricLoading = false;
    }

    TrackSource? src;
    try {
      // 已下载 / 已缓存的歌曲直接读本地文件，断网也能播放。
      src = store.localSource(song.id);
      src ??= await api.resolveTrack(song.id);
    } catch (_) {}
    if (token != _loadToken) return;

    if (src == null) {
      loadingTrack = false;
      notifyListeners();
      _onPlaybackFailure(song, '《${song.name}》暂无可用音源');
      return;
    }

    // 优先尝试 USB 独占输出（小尾巴直连）；不可用时回退系统播放器。
    if (_usbWanted) {
      final usbOk = await _startUsbPlayback(song, src, token, startPos, shouldPlay);
      if (token != _loadToken) return;
      if (usbOk) return;
    }
    if (hadUsb || usbAudio.runtimeState == 'playing' || usbAudio.runtimeState == 'paused' || usbAudio.runtimeState == 'opening') {
      try {
        await usbAudio.stop();
      } catch (_) {}
    }

    // iOS：开启 USB 外接输出优化且检测到 USB DAC 时，播放前把系统会话切到源采样率。
    if (_iosUsbOptimize) {
      final isLocalSrc = src.source == 'local';
      await usbAudio.optimizeIosForUrl(
        src.url,
        src.source,
        headers: isLocalSrc
            ? null
            : {
                if (src.source == 'netease') 'Referer': 'https://music.163.com/',
                'User-Agent': kUserAgent,
              },
      );
      if (token != _loadToken) return;
    }

    try {
      final isLocal = src.source == 'local';
      await _player.stop();
      await _player.setAudioSource(
        AudioSource.uri(
          Uri.parse(src.url),
          headers: isLocal
              ? null
              : {
                  if (src.source == 'netease')
                    'Referer': 'https://music.163.com/',
                  'User-Agent': kUserAgent,
                },
        ),
      );
      if (token != _loadToken) return;
      qualityLevel = src.level;
      loadingTrack = false;
      _consecutiveFailures = 0;
      // 淡入等播放器真正开始出声（ProcessingState.ready）后再启动，
      // 避免网络缓冲耗掉淡入时间导致听不到效果。
      final fadeMs = api.fadeEnabled ? _fadeInTrackMs : 0;
      if (fadeMs > 0) {
        _volume = 0;
        _pendingFadeInMs = fadeMs;
        await _player.setVolume(0);
      } else {
        _volume = 1;
        _pendingFadeInMs = null;
        await _player.setVolume(1);
      }
      if (token != _loadToken) {
        _pendingFadeInMs = null;
        return;
      }
      if (startPos > Duration.zero) {
        try {
          await _player.seek(startPos);
        } catch (_) {}
        if (token != _loadToken) return;
      }
      if (!shouldPlay) {
        _pendingFadeInMs = null;
        _cancelFade();
        _volume = 1;
        _setVol(_player, 1);
        loadingTrack = false;
        playing = false;
        notifyListeners();
        _recordPlay(song, src);
        return;
      }
      if (fadeMs > 0) _armFadeIn(token);
      notifyListeners();
      _recordPlay(song, src);
      unawaited(_player.play());
    } catch (_) {
      if (token != _loadToken) return;
      // 部分机型 / 老系统对系统均衡器（AndroidEqualizer）支持不完整，
      // 带音效管道的播放器加载会直接失败。此时自动退回不带音效的普通
      // 播放器重试一次，保证歌曲至少能正常播放（均衡器则不再生效）。
      if (!_eqFallbackTried && _equalizer != null) {
        _eqFallbackTried = true;
        _switchToPlainPlayer();
        return _loadCurrent();
      }
      _pendingFadeInMs = null;
      loadingTrack = false;
      notifyListeners();
      _onPlaybackFailure(song, '《${song.name}》播放失败');
    }
  }

  /// 用 USB 独占引擎打开当前曲目。成功返回 true；失败时提示并回退系统输出。
  Future<bool> _startUsbPlayback(
    Song song,
    TrackSource src,
    int token,
    Duration startPos,
    bool shouldPlay,
  ) async {
    final dev = usbAudio.selectedDevice;
    if (dev == null) return false;
    if (!dev.hasPermission) {
      var granted = false;
      try {
        granted = await usbAudio.requestPermission(dev.id);
      } catch (_) {}
      if (token != _loadToken) return false;
      if (!granted) {
        _suppressUsbOnce = true;
        _toastUsb('未获得 USB 设备授权，已回退系统输出');
        return false;
      }
    }
    final isLocal = src.source == 'local';
    final headers = isLocal
        ? null
        : <String, String>{
            if (src.source == 'netease') 'Referer': 'https://music.163.com/',
            'User-Agent': kUserAgent,
          };
    Map<String, dynamic> res;
    try {
      res = await usbAudio.open(
        deviceId: dev.id,
        url: src.url,
        headers: headers,
        startMs: startPos.inMilliseconds,
        bitPerfect: usbAudio.bitPerfect,
        autoplay: shouldPlay,
      );
    } catch (e) {
      res = {'ok': false, 'error': e.toString()};
    }
    if (token != _loadToken) {
      unawaited(usbAudio.stop().catchError((Object _) {}));
      return false;
    }
    if (res['ok'] != true) {
      final err = (res['error'] ?? '').toString();
      _suppressUsbOnce = true;
      _toastUsb('USB 独占输出不可用（${_usbErrText(err)}），已回退系统输出');
      return false;
    }
    _usbActive = true;
    qualityLevel = src.level;
    loadingTrack = false;
    _consecutiveFailures = 0;
    playing = shouldPlay;
    buffering = false;
    final ms = (res['durationMs'] as num?)?.toInt() ?? 0;
    duration = Duration(milliseconds: ms > 0 ? ms : 0);
    position = startPos;
    positionListenable.value = startPos;
    notifyListeners();
    _recordPlay(song, src);
    // Windows 独占模式不使用系统混音器的会话音量，用「应用单独音量」作为软件增益。
    if (usbAudio.isWindowsPlatform) {
      unawaited(usbAudio.setVolume(_appVolume).catchError((Object _) {}));
    }
    if (!shouldPlay) {
      unawaited(usbAudio.pause().catchError((Object _) {}));
    }
    return true;
  }

  /// 均衡器导致加载失败时的降级：改用不带 [AudioPipeline] 的普通播放器。
  void _switchToPlainPlayer() {
    for (final s in _playerSubs) {
      s.cancel();
    }
    _playerSubs.clear();
    final old = _player;
    unawaited(old.stop().catchError((Object _) {}));
    unawaited(old.dispose().catchError((Object _) {}));
    _player = AudioPlayer(handleInterruptions: false);
    _equalizer = null;
    _eqToken++;
    final spare = _sparePlayer;
    if (spare != null) {
      unawaited(spare.dispose().catchError((Object _) {}));
      _sparePlayer = null;
      _spareEqualizer = null;
    }
    _attachPlayer();
    _volume = 1;
    _setVol(_player, 1);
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
    // 交叉淡化期间当前曲目自然播完：直接切换到已经淡入的下一首。
    if (_crossfading && s.processingState == ProcessingState.completed) {
      _finishCrossfade();
      return;
    }
    final wasPlaying = playing;
    final wasBuffering = buffering;
    playing = s.playing && s.processingState != ProcessingState.completed;
    buffering =
        s.processingState == ProcessingState.loading ||
        s.processingState == ProcessingState.buffering;
    // 真正开始出声后再淡入，保证淡入效果可听见。
    if (_pendingFadeInMs != null &&
        s.playing &&
        s.processingState == ProcessingState.ready) {
      _startPendingFadeIn();
    }
    if (s.processingState == ProcessingState.completed) {
      _handleCompleted();
    }
    if (wasPlaying != playing || wasBuffering != buffering) notifyListeners();
  }

  void _handleCompleted() {
    if (queue.isEmpty) return;
    if (_crossfading) {
      _finishCrossfade();
      return;
    }
    if (repeatMode == RepeatMode.one) {
      if (_usbActive) {
        unawaited(() async {
          await usbAudio.seek(Duration.zero);
          if (playing) await usbAudio.play();
        }());
      } else {
        _player.seek(Duration.zero);
        unawaited(_player.play());
      }
      return;
    }
    final hasNext =
        shuffle || repeatMode == RepeatMode.all || index < queue.length - 1;
    if (hasNext) {
      _advance(1, auto: true);
    } else {
      playing = false;
      position = duration;
      positionListenable.value = duration;
      if (_usbActive) unawaited(usbAudio.pause().catchError((Object _) {}));
      notifyListeners();
    }
  }

  void _onPosition(Duration p) {
    final prev = position;
    position = p;
    positionListenable.value = p;
    // 播放进度实际前进时累计听歌时长（暂停 / 拖动进度不计入）。
    if (playing && !_crossfading) {
      final delta = p - prev;
      if (delta > Duration.zero && delta <= const Duration(seconds: 3)) {
        listenStore?.addSeconds(delta.inMilliseconds / 1000);
      }
    }
    // 智能过渡：进入结尾窗口时准备下一首并交叉淡化。
    if (!_crossfading) _maybeStartCrossfade(p);
    final idx = _indexFor(p);
    if (idx != lyricIndex) {
      // 仅歌词行切换时才做全量通知（低频），进度本身走 positionListenable。
      lyricIndex = idx;
      notifyListeners();
    }
  }

  Future<void> toggle() async {
    if (current == null || loadingTrack) return;
    final isPlaying = _usbActive ? (playing || usbAudio.isPlaying) : _player.playing;
    if (isPlaying) {
      await pause();
    } else {
      await play();
    }
  }

  /// 继续播放（供系统媒体控制 / 通知栏 / 锁屏的播放键调用）。
  ///
  /// 与 [toggle] 不同：本来就处于播放状态时直接返回，不做暂停。
  Future<void> play() async {
    if (_usbActive) {
      if (current == null || loadingTrack || playing) return;
      if (usbAudio.runtimeState == 'completed') {
        await usbAudio.seek(Duration.zero);
        position = Duration.zero;
        positionListenable.value = Duration.zero;
        lyricIndex = _indexFor(Duration.zero);
      }
      playing = true;
      notifyListeners();
      await usbAudio.play();
      return;
    }
    if (current == null || loadingTrack || _player.playing) return;
    final st = _player.processingState;
    // 音源尚未加载（idle）时交给正常的加载流程，不在这里强行 play。
    if (st == ProcessingState.idle) return;
    if (st == ProcessingState.completed) {
      await _player.seek(Duration.zero);
    }
    final fadeMs = api.fadeEnabled ? _fadeInResumeMs : 0;
    _cancelFade();
    if (fadeMs > 0) {
      _volume = 0;
      _pendingFadeInMs = fadeMs;
      await _player.setVolume(0);
    } else {
      _volume = 1;
      _pendingFadeInMs = null;
      await _player.setVolume(1);
    }
    // 若播放器已经处于 ready（只是暂停），状态流不会再发一次变化，这里直接开始淡入。
    if (_player.processingState == ProcessingState.ready) {
      unawaited(_player.play());
      _startPendingFadeIn();
      return;
    }
    // 还在缓冲 / 加载：等真正出声后再淡入（状态流 + 轮询兜底）。
    final token = _loadToken;
    if (_pendingFadeInMs != null) _armFadeIn(token);
    unawaited(_player.play());
  }

  /// 暂停播放（供系统媒体控制调用）。开启音乐淡入淡出时先淡出再暂停。
  Future<void> pause() async {
    if (_usbActive) {
      if (!playing && !usbAudio.isPlaying) return;
      _pendingFadeInMs = null;
      playing = false;
      notifyListeners();
      await usbAudio.pause();
      return;
    }
    if (!_player.playing) return;
    // 交叉淡化过程中暂停：先完成切换再暂停下一首，避免停在两首混音状态。
    if (_crossfading) _finishCrossfade();
    if (api.fadeEnabled) {
      _pendingFadeInMs = null;
      final done = Completer<void>();
      _fadeTo(
        0,
        ms: _fadeOutPauseMs,
        onDone: () {
          if (!done.isCompleted) done.complete();
        },
      );
      await done.future.timeout(
        const Duration(milliseconds: 800),
        onTimeout: () {},
      );
      _cancelFade();
    }
    await _player.pause();
    if (api.fadeEnabled) {
      // 暂停后把音量复原，下次续播再从 0 淡入。
      _volume = 1;
      _setVol(_player, 1);
    }
  }

  /// 已缓冲位置，供系统媒体进度条显示。
  Duration get bufferedPosition =>
      _usbActive ? position : _player.bufferedPosition;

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
    _abortCrossfade();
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
    if (_crossfading || _xfadePreparing) _abortCrossfade();
    if (_pendingFadeInMs != null) {
      _pendingFadeInMs = null;
      _cancelFade();
      _volume = 1;
      _setVol(_player, 1);
    }
    if (_volume < 0.99) {
      // 手动拖动进度时把淡出中的音量恢复。
      _cancelFade();
      _volume = 1;
      _setVol(_player, 1);
    }
    position = d;
    positionListenable.value = d;
    lyricIndex = _indexFor(d);
    notifyListeners();
    if (_usbActive) {
      await usbAudio.seek(d);
      return;
    }
    try {
      await _player.seek(d);
    } catch (_) {}
  }

  void cycleRepeatMode() {
    repeatMode =
        RepeatMode.values[(repeatMode.index + 1) % RepeatMode.values.length];
    notifyListeners();
  }

  void toggleShuffle() {
    shuffle = !shuffle;
    notifyListeners();
  }

  /// 当前播放模式（由 [shuffle] 与 [repeatMode] 组合推导）。
  PlaybackMode get playbackMode {
    if (shuffle) return PlaybackMode.shuffle;
    switch (repeatMode) {
      case RepeatMode.one:
        return PlaybackMode.one;
      case RepeatMode.off:
        return PlaybackMode.order;
      case RepeatMode.all:
        return PlaybackMode.loop;
    }
  }

  /// 播放模式中文名，用于提示与无障碍文案。
  String get playbackModeLabel {
    switch (playbackMode) {
      case PlaybackMode.loop:
        return '列表循环';
      case PlaybackMode.one:
        return '单曲循环';
      case PlaybackMode.shuffle:
        return '随机播放';
      case PlaybackMode.order:
        return '顺序播放';
    }
  }

  /// 切换播放模式并给出提示。
  ///
  /// 顺序播放：按列表顺序播完最后一首后停止（`repeatMode = off`）；
  /// 列表循环：播完最后一首回到第一首；单曲循环：自动播完重复当前曲；
  /// 随机播放：随机选下一首（且不会连续重复同一首）。
  void cyclePlaybackMode() {
    final next = PlaybackMode
        .values[(playbackMode.index + 1) % PlaybackMode.values.length];
    switch (next) {
      case PlaybackMode.loop:
        shuffle = false;
        repeatMode = RepeatMode.all;
      case PlaybackMode.one:
        shuffle = false;
        repeatMode = RepeatMode.one;
      case PlaybackMode.shuffle:
        shuffle = true;
        repeatMode = RepeatMode.all;
      case PlaybackMode.order:
        shuffle = false;
        repeatMode = RepeatMode.off;
    }
    notifyListeners();
  }

  Future<void> toggleLike() async {
    final s = current;
    if (s == null) return;
    if (s.id <= 0) {
      onToast?.call('本地音乐暂不支持收藏到「喜欢的音乐」');
      return;
    }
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
    _appVolumeTimer?.cancel();
    _appVolumeTimer = null;
    _cancelFade();
    _abortCrossfade();
    api.removeListener(_onApiChanged);
    usbAudio.removeListener(_onUsbServiceChanged);
    usbAudio.positionListenable.removeListener(_onUsbPosition);
    _usbErrSub?.cancel();
    _usbDoneSub?.cancel();
    if (_usbActive) unawaited(usbAudio.stop().catchError((Object _) {}));
    for (final s in _subs) {
      s.cancel();
    }
    for (final s in _playerSubs) {
      s.cancel();
    }
    positionListenable.dispose();
    currentListenable.dispose();
    volumeListenable.dispose();
    _player.dispose();
    _sparePlayer?.dispose();
    super.dispose();
  }
}
