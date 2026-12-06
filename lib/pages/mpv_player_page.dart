import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:media_kit/media_kit.dart' as mk;
import 'package:media_kit_video/media_kit_video.dart' as mkv;

import '../models/media_item.dart';
import '../models/playlet_comment.dart';
import '../services/api_client.dart';
import '../services/app_log.dart';
import '../services/drama_download_store.dart';
import '../services/episode_source_cache.dart';
import '../services/library_store.dart';
import '../services/loopback_preheat.dart';
import '../services/mpv_engine.dart';
import '../services/mpv_subtitle_delivery.dart';
import '../services/playback_resume.dart';
import '../services/player_history.dart';
import '../services/player_display_preferences.dart';
import '../services/player_kernel.dart';
import '../services/player_panel_preferences.dart';
import '../services/player_preferences.dart';
import '../services/player_tracks.dart';
import '../widgets/player/binge_chrome_layer.dart';
import '../widgets/player/playlet_danmaku_layer.dart';
import '../widgets/player/playlet_danmaku_loader.dart';
import '../widgets/player/playlet_danmaku_settings.dart';
import '../widgets/player/unified_chrome_spec.dart';

import 'package:fqapp/widgets/xp/xp_dialog.dart';

/// MPV 画面模式 → media_kit Video 的 fit（镜像批铺满）：等比铺满
/// （zoom）放大裁边 cover、完整画面（fit）contain，与 EXO 面
/// 同一档位语义；默认档位由 [PlayerPanelPreferences.loadFillScreen]
/// 与存过的画面模式共同决定（未存恒铺满，见偏好文件头）。
BoxFit mpvVideoFitForMode(PlayerDisplayMode mode) =>
    mode == PlayerDisplayMode.zoom ? BoxFit.cover : BoxFit.contain;

/// MPV 内核的全屏播放页（多内核批）：经 [KernelPlayerPage] 在
/// 用户选了 MPV 内核时构建，与 EXO 的 PlayerPage 并列。
///
/// 与 PlayerPage 对齐的契约（逐项同口径，不另起一套）：
/// - 取源：同一个 EpisodeSourceCache loader（contentLoader 优先、
///   缺省 ApiClient.content）＋离线下载优先；只是不做 EXO 的
///   .sub→SRT 转换，字幕走 prepareMpvSubtitles 原样递交。
/// - 记忆播放：同一个 PlayerHistory 条目形状、同一套
///   PlaybackResume 位置判定；保存时机同为暂停／切集／完播／退出
///   ＋5 秒心跳。
/// - 回环预热：起播前同样过 LoopbackPreheat.ensureForUrl。
/// - 自动连播：完播后按 PlayerPreferences 的自动连播偏好进下一集。
///
/// 弹幕自运维三件批件二起与 EXO 页共用同一套取数／排程／渲染
/// （仅红果入口注入 [MpvPlayerPage.danmakuFetcher] 时启用）。
/// 本页仍不承载的 EXO 页能力（热评／跳片头片尾／画中画／
/// 悬浮窗／预热下一集等）见本批报告能力差表；遇到 MPV 播不了
/// 的内容（加密离线文件、内核起不来、开流失败）一律给中文原因
/// ＋「切回 EXO」入口，经 [onFallbackToExo] 由门面以全量参数
/// 重建 PlayerPage，不丢 contentLoader 等注入。
class MpvPlayerPage extends StatefulWidget {
  const MpvPlayerPage({
    super.key,
    required this.bookId,
    this.kind = 'video',
    required this.title,
    this.cover = '',
    required this.eps,
    required this.startIndex,
    this.startPosition,
    this.contentLoader,
    this.historyStore,
    this.store,
    this.shortSeries = false,
    this.startInBinge = false,
    required this.onFallbackToExo,
    this.onSwitchToMdk,
    this.onSourceFailed,
    this.danmakuFetcher,
  });

  final String bookId;
  final String kind;
  final String title;
  final String cover;
  final List<Chapter> eps;
  final int startIndex;
  final Duration? startPosition;
  final Future<Map<String, dynamic>> Function(Chapter)? contentLoader;
  final ReaderStore? historyStore;
  final DramaDownloadStore? store;
  final bool shortSeries;

  /// 进页即刷剧（档2 批）：门面透传，还要过总开关才生效（判据
  /// 与三核共用 [bingeStartActive]）；页内可经「更多」菜单进出。
  final bool startInBinge;

  /// 切回 EXO：参数为当前集下标与当前播放位置，门面据此以全量
  /// 原始参数重建 PlayerPage 替换本页。
  final void Function(int episodeIndex, Duration? position) onFallbackToExo;

  /// 改选 MDK（第三内核批）：调用方先把偏好落盘，本回调让门面
  /// 以全量原始参数、不带 forceExo 重建，路由按新偏好落 MDK 页。
  /// 为空时改选 MDK 退化为切回 EXO（不丢用户所在集与位置）。
  final void Function(int episodeIndex, Duration? position)? onSwitchToMdk;

  /// 本集地址播放失败时回调（见 PlayerPage.onSourceFailed）：
  /// 本页在失败点先逐出自己的 [_sources] 条目，再经此逐出页外
  /// 解析缓存，保证手动重试重新取址。
  final void Function(Chapter episode)? onSourceFailed;

  /// 弹幕取数（运维三件批件二）：与 EXO 页同一个接缝。仅红果
  /// 入口注入（官方时间轴评论、匿名只读）；为空时本页不画
  /// 弹幕层、菜单里也没有弹幕入口。
  final Future<PlayletCommentPage> Function(DanmakuFetchRequest request)?
  danmakuFetcher;

  @override
  State<MpvPlayerPage> createState() => _MpvPlayerPageState();
}

class _MpvPlayerPageState extends State<MpvPlayerPage>
    with WidgetsBindingObserver {
  late final EpisodeSourceCache _sources;
  late final PlayerHistory _history;
  DramaDownloadStore get _downloadStore =>
      widget.store ?? HiveDramaDownloadStore.instance;

  mk.Player? _player;
  mkv.VideoController? _controller;
  final List<StreamSubscription<dynamic>> _subscriptions = [];
  Timer? _progressTimer;
  Timer? _hideTimer;

  late int _index;
  bool _loading = true;
  bool _playing = false;
  bool _buffering = true;
  bool _started = false;
  bool _completed = false;
  Duration _position = Duration.zero;
  Duration _duration = Duration.zero;
  String? _errorText;
  bool _errorSuggestsExo = false;
  List<ExternalSubtitle> _externalSubs = const [];
  bool _defaultSubApplied = false;
  String _subtitleLabel = '关闭';

  /// 红果弹幕（运维三件批件二）：时间轴／调度／开关／设置与
  /// EXO 页同一套实现与同一份落盘偏好，两核表现一致。取数器
  /// 为空 = 本次入口不是红果内容，整套不启用。
  final DanmakuTimeline _danmaku = DanmakuTimeline();
  final ValueNotifier<Duration> _danmakuPosition = ValueNotifier(
    Duration.zero,
  );
  DanmakuLoader? _danmakuLoader;
  bool _danmakuEnabled = DanmakuPreference.defaultEnabled;
  DanmakuSettings _danmakuSettings = const DanmakuSettings();
  Timer? _danmakuProgressTimer;

  /// 画面模式（铺满批）：与 EXO 面同一份落盘状态（loadMode＋
  /// loadFillScreen 推导，见 _bootstrap），默认等比铺满。
  PlayerDisplayMode _displayMode = PlayerDisplayMode.zoom;
  double _rate = 1.0;
  bool _controlsVisible = true;

  /// 刷剧形态（档2 批）：进页由 [MpvPlayerPage.startInBinge]＋总
  /// 开关决定，页内经「更多」菜单进出；形态内控制层换共用刷剧
  /// 皮肤常显，竖滑切集走共用判定 [bingeSwipeDecision]。
  bool _bingeMode = false;
  double _bingeDragDistance = 0;
  Map<String, dynamic>? _saved;
  double _watchedSeconds = 0;
  DateTime? _lastProgressTick;
  int _loadGeneration = 0;
  bool _disposed = false;

  @override
  void initState() {
    super.initState();
    _index = widget.eps.isEmpty
        ? 0
        : widget.startIndex.clamp(0, widget.eps.length - 1);
    _bingeMode =
        widget.eps.length > 1 &&
        bingeStartActive(
          startInBinge: widget.startInBinge,
          switchOn: PlayerPreferences.bingeEnabled.value,
        );
    unawaited(PlayerPreferences.loadBingeEnabled());
    _sources = EpisodeSourceCache(
      loader: (episode) async => EpisodeSource.fromResponse(
        await (widget.contentLoader?.call(episode) ??
            ApiClient.instance.content(
              episode.itemId,
              tab: '短剧',
              mode: 'stream',
            )),
      ),
    );
    _history = PlayerHistory(widget.historyStore ?? LibraryStore.instance);
    WidgetsBinding.instance.addObserver(this);
    SystemChrome.setEnabledSystemUIMode(SystemUiMode.immersiveSticky);
    _progressTimer = Timer.periodic(const Duration(seconds: 5), (_) {
      _onProgressTick();
    });
    _setupDanmaku();
    unawaited(_bootstrap());
  }

  /// 弹幕装配（仅红果入口）：调度器与 EXO 页同构——回包并进
  /// 时间轴、超限裁剪回告调度器；1 秒心跳喂进度补数（与 EXO
  /// 页同节流，不挂高频位置流）；本集真实时长经调度器盖进
  /// 每页请求（与 EXO 页同一接缝口径）。
  void _setupDanmaku() {
    final fetcher = widget.danmakuFetcher;
    if (fetcher == null) return;
    _danmakuLoader = DanmakuLoader(
      fetch: fetcher,
      durationMsProvider: () => _duration.inMilliseconds,
      onLoad: (page) {
        if (_disposed || !mounted) return;
        setState(() {
          final retention = _danmaku.load(
            page,
            focusMs: _position.inMilliseconds,
          );
          if (retention.dropped) {
            _danmakuLoader?.noteRetainedRange(
              minOffsetMs: retention.minOffsetMs,
              maxOffsetMs: retention.maxOffsetMs,
              droppedBehind: retention.droppedBehind,
              droppedAhead: retention.droppedAhead,
              emptied: retention.emptied,
            );
          }
        });
      },
    );
    unawaited(_loadDanmakuPreferences());
    _danmakuProgressTimer = Timer.periodic(const Duration(seconds: 1), (_) {
      if (!_danmakuEnabled || !_playing || _buffering || _errorText != null) {
        return;
      }
      _danmakuLoader?.onProgress(_position.inMilliseconds);
    });
  }

  Future<void> _loadDanmakuPreferences() async {
    try {
      final enabled = await DanmakuPreference.load();
      final settings = await DanmakuSettings.load();
      if (_disposed || !mounted) return;
      setState(() {
        _danmakuEnabled = enabled;
        _danmakuSettings = settings;
      });
      _danmakuLoader?.setEnabled(enabled);
    } catch (_) {
      // 偏好读不到保持默认开启，不挡播放。
    }
  }

  void _toggleDanmaku() {
    final next = !_danmakuEnabled;
    setState(() => _danmakuEnabled = next);
    _danmakuLoader?.setEnabled(next);
    unawaited(DanmakuPreference.save(next));
  }

  void _showDanmakuSettings() {
    final landscape =
        MediaQuery.orientationOf(context) == Orientation.landscape;
    showModalBottomSheet<void>(
      context: context,
      backgroundColor: Colors.black87,
      builder: (_) => SafeArea(
        child: PlayletDanmakuSettingsPanel(
          settings: _danmakuSettings,
          landscape: landscape,
          onChanged: (settings) {
            if (!mounted) return;
            setState(() => _danmakuSettings = settings);
            unawaited(DanmakuSettings.save(settings));
          },
          onReset: () {
            if (!mounted) return;
            setState(() => _danmakuSettings = const DanmakuSettings());
            unawaited(DanmakuSettings.save(const DanmakuSettings()));
          },
        ),
      ),
    );
  }

  Future<void> _bootstrap() async {
    try {
      _saved = await _history.load(widget.bookId);
    } catch (_) {
      // 本机历史读不到不挡起播（与 PlayerPage 同口径）。
      _saved = null;
    }
    if (_disposed) return;
    // 画面模式与 EXO 面同推导（见 _loadDisplayMode）：并发加载、
    // 不挡起播，读完 setState 换 fit 即可。
    unawaited(_loadDisplayMode());
    if (widget.eps.isEmpty) {
      setState(() {
        _loading = false;
        _errorText = '没有可播放的集数';
      });
      return;
    }
    await _loadEpisode(_index);
  }

  /// 画面模式推导（PlayerPage._loadPanelPreferences 同口径）：
  /// 存过档位按档位、没存过按撑满开关（默认铺满）。偏好读不到
  /// 就保持默认等比铺满，不挡起播。
  Future<void> _loadDisplayMode() async {
    try {
      final portrait =
          MediaQuery.orientationOf(context) == Orientation.portrait;
      final fillScreen = await PlayerPanelPreferences.loadFillScreen(
        portrait: portrait,
      );
      final savedMode = await PlayerDisplayPreferences.loadMode();
      if (_disposed || !mounted) return;
      setState(() {
        _displayMode = savedMode != null && savedMode.appliableNow
            ? savedMode
            : fillScreen
            ? PlayerDisplayMode.zoom
            : PlayerDisplayMode.fit;
      });
    } catch (_) {
      // 偏好读不到：保持默认等比铺满。
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    // MPV 页本批不做后台播放：切后台即暂停（EXO 页的悬浮窗／
    // 后台播放能力不随内核切换带过来，见报告能力差表）。
    if (state == AppLifecycleState.paused ||
        state == AppLifecycleState.hidden) {
      unawaited(_player?.pause());
    }
  }

  @override
  void dispose() {
    _disposed = true;
    _loadGeneration++;
    unawaited(_persistProgress());
    _progressTimer?.cancel();
    _danmakuProgressTimer?.cancel();
    _danmakuLoader?.dispose();
    _danmakuPosition.dispose();
    _hideTimer?.cancel();
    for (final sub in _subscriptions) {
      unawaited(sub.cancel());
    }
    WidgetsBinding.instance.removeObserver(this);
    SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
    final player = _player;
    _player = null;
    if (player != null) unawaited(player.dispose());
    super.dispose();
  }

  // ── 取源与起播 ─────────────────────────────────────────────

  Future<EpisodeSource?> _offlineSource(Chapter episode) async {
    final store = _downloadStore;
    if (!store.isReady) return null;
    try {
      final cached = await store.episode(episode.itemId);
      if (cached == null) return null;
      if (!File(cached.filePath).existsSync()) return null;
      return cached.toSource();
    } catch (_) {
      return null;
    }
  }

  Future<void> _loadEpisode(int index) async {
    if (index < 0 || index >= widget.eps.length) return;
    final generation = ++_loadGeneration;
    await _persistProgress();
    if (_disposed || generation != _loadGeneration) return;
    setState(() {
      _index = index;
      _loading = true;
      _buffering = true;
      _started = false;
      _completed = false;
      _errorText = null;
      _errorSuggestsExo = false;
      _position = Duration.zero;
      _duration = Duration.zero;
      _externalSubs = const [];
      _defaultSubApplied = false;
      _subtitleLabel = '关闭';
    });
    // 弹幕切集：整池作废后按本集 vid 与续播起点重灌（与 EXO 页
    // 的 _startDanmakuForEpisode 同口径）。
    _danmaku.reset();
    _danmakuPosition.value = Duration.zero;
    final episode = widget.eps[index];
    _danmakuLoader?.reset(
      vid: episode.itemId,
      startMs: _resumeStartFor(index)?.inMilliseconds ?? 0,
    );
    try {
      final offline = await _offlineSource(episode);
      final source = offline ?? await _sources.request(episode).future;
      if (_disposed || generation != _loadGeneration) return;
      if (offline != null && source.keyHex.isNotEmpty) {
        // 离线缓存是加密字节，解密在 EXO 宿主里，libmpv 读不了。
        setState(() {
          _loading = false;
          _errorText = '这集是加密保存的离线文件，MPV 内核暂时解不了，请切回 EXO 播放';
          _errorSuggestsExo = true;
        });
        return;
      }
      await LoopbackPreheat.instance.ensureForUrl(source.url);
      final subs = await prepareMpvSubtitles(source);
      if (_disposed || generation != _loadGeneration) return;
      final player = await _ensurePlayer();
      if (player == null) return; // _ensurePlayer 已置错误态
      final start = _resumeStartFor(index);
      await player.open(
        mk.Media(source.url, httpHeaders: source.headers, start: start),
        play: true,
      );
      if (_disposed || generation != _loadGeneration) return;
      try {
        _rate = await PlayerPreferences.loadPlaybackRate();
        await player.setRate(_rate);
      } catch (_) {
        // 倍速套不上不挡播放。
      }
      setState(() {
        _externalSubs = subs;
        _loading = false;
      });
      _pokeControls();
      _prefetchNextSource(index);
    } catch (error, stack) {
      AppLog.w('mpv', 'MPV 起播失败', error: error, stack: stack);
      if (_disposed || generation != _loadGeneration) return;
      _evictFailedSource(episode);
      setState(() {
        _loading = false;
        _errorText = '视频加载失败，可能是网络不稳定或这条线路暂时不可用，可以重试或切回 EXO 播放';
        _errorSuggestsExo = true;
      });
    }
  }

  /// 下一集地址预取（档2 批，仅刷剧形态）：竖滑/连播切集时不等
  /// 现取地址。走 EpisodeSourceCache 既有 prefetch（与 EXO 页同
  /// 源机制），只预取紧挨着的下一集；普通形态不发，保持既有行为。
  void _prefetchNextSource(int index) {
    if (!_bingeMode) return;
    final next = index + 1;
    if (next < 0 || next >= widget.eps.length) return;
    unawaited(
      _sources.prefetch(
        widget.eps[next],
        stillWanted: () => !_disposed && _index == index,
      ),
    );
  }

  /// 失败逐出：页内取址缓存与页外解析缓存（站源）一起逐出本集，
  /// 否则手动重试会原样命中同一条死地址（本页没有 EXO 页的
  /// 静默回退阶梯，重试重新取址是唯一的自动备路）。
  void _evictFailedSource(Chapter episode) {
    _sources.invalidate(episode.itemId);
    widget.onSourceFailed?.call(episode);
  }

  /// 续播起点：显式入口位置只对入页那一集生效；其余按统一判定
  /// （集对上才套位置、看完不续）读本机历史——与内嵌播放同一套
  /// PlaybackResume.resumePositionForEpisode。
  Duration? _resumeStartFor(int index) {
    if (index == widget.startIndex && widget.startPosition != null) {
      return widget.startPosition;
    }
    return PlaybackResume.resumePositionForEpisode(
      saved: _saved,
      episodes: widget.eps,
      episodeIndex: index,
    );
  }

  Future<mk.Player?> _ensurePlayer() async {
    if (_player != null) return _player;
    try {
      // 引擎外置第 1 步：安卓上 libmpv 在独立引擎包里，先经
      // MpvEngine 对账＋跨包加载，再把库路径交给 media_kit；
      // 不可用直接亮八因文案（正常路径已被门面引擎门拦下，
      // 这里是直达本页时的第二道防线）。非安卓回内置形态，
      // 与此前无参初始化一致。
      final readiness = await MpvEngine.instance.ensureReady();
      if (!readiness.isReady) {
        if (!_disposed) {
          setState(() {
            _loading = false;
            _errorText = readiness.status!.message;
            _errorSuggestsExo = true;
          });
        }
        return null;
      }
      mk.MediaKit.ensureInitialized(libmpv: readiness.libmpvPath);
      final player = mk.Player(
        configuration: const mk.PlayerConfiguration(
          title: 'fanren-mpv',
          logLevel: mk.MPVLogLevel.error,
        ),
      );
      await player.setPlaylistMode(mk.PlaylistMode.none);
      _controller = mkv.VideoController(player);
      _player = player;
      _wirePlayer(player);
      return player;
    } catch (error, stack) {
      AppLog.w('mpv', 'MPV 内核启动失败', error: error, stack: stack);
      if (!_disposed) {
        setState(() {
          _loading = false;
          _errorText = 'MPV 内核启动失败，这台设备可能缺少所需组件，请切回 EXO 播放';
          _errorSuggestsExo = true;
        });
      }
      return null;
    }
  }

  void _wirePlayer(mk.Player player) {
    _subscriptions.addAll([
      player.stream.playing.listen((playing) {
        if (_disposed) return;
        setState(() => _playing = playing);
      }),
      player.stream.buffering.listen((buffering) {
        if (_disposed) return;
        setState(() => _buffering = buffering);
      }),
      player.stream.position.listen((position) {
        if (_disposed) return;
        // 弹幕层的位置校准走 ValueNotifier（不触发整页 setState），
        // 层内帧时钟在两次回报之间外推。
        _danmakuPosition.value = position;
        if (position.inSeconds != _position.inSeconds) {
          setState(() => _position = position);
        }
        if (!_started && position > Duration.zero) {
          setState(() => _started = true);
        }
      }),
      player.stream.duration.listen((duration) {
        if (_disposed) return;
        if (duration != _duration) setState(() => _duration = duration);
        if (!_started && duration > Duration.zero) {
          setState(() => _started = true);
        }
        _applyDefaultSubtitleOnce();
      }),
      player.stream.completed.listen((completed) {
        if (_disposed || !completed) return;
        unawaited(_onCompleted());
      }),
      player.stream.error.listen((error) {
        if (_disposed || error.isEmpty) return;
        AppLog.w('mpv', 'MPV 播放错误：$error');
        if (_errorText != null) return;
        if (_index >= 0 && _index < widget.eps.length) {
          _evictFailedSource(widget.eps[_index]);
        }
        setState(() {
          _errorText = '播放中断了，可能是网络不稳定或这条线路暂时不可用，可以重试或切回 EXO 播放';
          _errorSuggestsExo = true;
        });
      }),
    ]);
  }

  void _applyDefaultSubtitleOnce() {
    if (_defaultSubApplied || _externalSubs.isEmpty) return;
    _defaultSubApplied = true;
    final picked = pickDefaultExternalSubtitle(_externalSubs);
    if (picked != null) unawaited(_selectExternalSubtitle(picked));
  }

  Future<void> _selectExternalSubtitle(ExternalSubtitle sub) async {
    final player = _player;
    if (player == null) return;
    try {
      await player.setSubtitleTrack(
        mk.SubtitleTrack.uri(sub.url, title: sub.label, language: sub.lang),
      );
      if (!_disposed) setState(() => _subtitleLabel = sub.label);
    } catch (_) {
      // 字幕挂不上不挡播放。
    }
  }

  // ── 进度落盘（与 PlayerPage 同条目形状） ──────────────────

  void _onProgressTick() {
    final now = DateTime.now();
    final last = _lastProgressTick;
    _lastProgressTick = now;
    if (last != null && _playing && !_buffering && _started) {
      final elapsed = now.difference(last).inMilliseconds / 1000.0;
      if (elapsed > 0 && elapsed <= 6) _watchedSeconds += elapsed;
    }
    unawaited(_persistProgress());
  }

  Future<void> _persistProgress() async {
    if (!_started || _index < 0 || _index >= widget.eps.length) return;
    final durationMs = _duration > Duration.zero ? _duration.inMilliseconds : 0;
    final rawPositionMs = _position.inMilliseconds;
    final positionMs = durationMs > 0
        ? rawPositionMs.clamp(0, durationMs)
        : (rawPositionMs < 0 ? 0 : rawPositionMs);
    final entry = <String, dynamic>{
      'id': widget.bookId,
      'kind': widget.kind,
      'title': widget.title,
      'bookId': widget.bookId,
      'seriesId': widget.bookId,
      'episodeId': widget.eps[_index].itemId,
      'chapterId': widget.eps[_index].itemId,
      'episode': _index,
      'progress': durationMs > 0 ? positionMs / durationMs : 0.0,
      'position': positionMs / 1000,
      'duration': durationMs / 1000,
      'maxScroll': durationMs / 1000,
      'cover': widget.cover,
      'time': DateTime.now().millisecondsSinceEpoch,
    };
    _saved = entry;
    final seconds = _watchedSeconds;
    _watchedSeconds = 0;
    try {
      await _history.save(entry, watchedSeconds: seconds);
    } catch (_) {
      // 落盘失败不挡播放（与 PlayerHistory 调用方同口径）。
    }
  }

  Future<void> _onCompleted() async {
    // 先按完播落盘：位置＝时长，统一判定下次打开从头播。
    _position = _duration;
    await _persistProgress();
    if (_disposed) return;
    var autoAdvance = false;
    try {
      autoAdvance = await PlayerPreferences.loadAutoAdvance();
    } catch (_) {}
    if (_disposed) return;
    if (autoAdvance && _index + 1 < widget.eps.length) {
      await _loadEpisode(_index + 1);
    } else {
      setState(() => _completed = true);
    }
  }

  // ── 交互与界面 ─────────────────────────────────────────────

  void _pokeControls() {
    if (!_controlsVisible) setState(() => _controlsVisible = true);
    _hideTimer?.cancel();
    // 刷剧形态控制层常显（DS 口径）：不排自动隐藏。
    if (_bingeMode) return;
    _hideTimer = Timer(UnifiedChromeSpec.controlsHideDelay, () {
      if (!_disposed && _playing && _errorText == null) {
        setState(() => _controlsVisible = false);
      }
    });
  }

  void _toggleControls() {
    // 刷剧形态单击切播放（皮肤常显，没有「叫回控件」一说）。
    if (_bingeMode) {
      unawaited(_togglePlay());
      return;
    }
    setState(() => _controlsVisible = !_controlsVisible);
    if (_controlsVisible) _pokeControls();
  }

  /// 进出刷剧（档2 批）：进刷剧先把控制亮住（皮肤常显）；退刷剧
  /// 回普通形态并按原计时收起控制。
  void _setBingeMode(bool active) {
    if (_bingeMode == active) return;
    setState(() => _bingeMode = active);
    _pokeControls();
  }

  /// 刷剧竖滑切集（档2 批）：判定走三核共用 [bingeSwipeDecision]，
  /// 切集走本页既有 [_loadEpisode]（进度先落盘、续播判定同源）。
  void _onBingeDragEnd(DragEndDetails details) {
    final decision = bingeSwipeDecision(
      velocity: details.primaryVelocity ?? 0,
      totalDistance: _bingeDragDistance,
      index: _index,
      episodeCount: widget.eps.length,
    );
    _bingeDragDistance = 0;
    if (decision == BingeSwipe.next) {
      unawaited(_loadEpisode(_index + 1));
    } else if (decision == BingeSwipe.previous) {
      unawaited(_loadEpisode(_index - 1));
    }
  }

  Future<void> _togglePlay() async {
    final player = _player;
    if (player == null) return;
    if (_completed) {
      await player.seek(Duration.zero);
      setState(() => _completed = false);
      await player.play();
      return;
    }
    if (_playing) {
      await player.pause();
      unawaited(_persistProgress());
    } else {
      await player.play();
    }
    _pokeControls();
  }

  void _switchToExo() {
    unawaited(_persistProgress());
    widget.onFallbackToExo(_index, _started ? _position : null);
  }

  Future<void> _showKernelDialog() async {
    final selected = await showDialog<PlaybackKernel>(
      context: context,
      builder: (context) => XpAlertDialog(
        title: const Text('播放器内核'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            for (final kernel in PlaybackKernel.values)
              RadioListTile<PlaybackKernel>(
                value: kernel,
                groupValue: PlaybackKernel.mpv,
                title: Text(kernel.label),
                subtitle: Text(kernel.description),
                onChanged: (value) => Navigator.of(context).pop(value),
              ),
          ],
        ),
      ),
    );
    if (selected == null || selected == PlaybackKernel.mpv) return;
    await PlayerPreferences.setKernel(selected);
    if (!mounted) return;
    if (selected == PlaybackKernel.mdk && widget.onSwitchToMdk != null) {
      unawaited(_persistProgress());
      widget.onSwitchToMdk!(_index, _started ? _position : null);
      return;
    }
    _switchToExo();
  }

  Future<void> _showSubtitleSheet() async {
    final player = _player;
    if (player == null) return;
    final embedded = player.state.tracks.subtitle
        .where((track) => track.id != 'no' && track.id != 'auto')
        .toList();
    await showModalBottomSheet<void>(
      context: context,
      builder: (context) => SafeArea(
        child: ListView(
          shrinkWrap: true,
          children: [
            const ListTile(title: Text('字幕')),
            ListTile(
              leading: Icon(
                _subtitleLabel == '关闭'
                    ? Icons.check
                    : Icons.subtitles_off_outlined,
              ),
              title: const Text('关闭字幕'),
              onTap: () async {
                Navigator.of(context).pop();
                await player.setSubtitleTrack(mk.SubtitleTrack.no());
                if (!_disposed) setState(() => _subtitleLabel = '关闭');
              },
            ),
            for (final sub in _externalSubs)
              ListTile(
                leading: Icon(
                  _subtitleLabel == sub.label
                      ? Icons.check
                      : Icons.subtitles_outlined,
                ),
                title: Text('外挂字幕 · ${sub.label}'),
                onTap: () async {
                  Navigator.of(context).pop();
                  await _selectExternalSubtitle(sub);
                },
              ),
            for (final track in embedded)
              ListTile(
                leading: const Icon(Icons.subtitles_outlined),
                title: Text(
                  (track.title?.isNotEmpty ?? false)
                      ? track.title!
                      : (track.language?.isNotEmpty ?? false)
                      ? track.language!
                      : '内嵌字幕 ${track.id}',
                ),
                onTap: () async {
                  Navigator.of(context).pop();
                  try {
                    await player.setSubtitleTrack(track);
                    if (!_disposed) {
                      setState(
                        () => _subtitleLabel =
                            track.title ?? track.language ?? '内嵌字幕',
                      );
                    }
                  } catch (_) {}
                },
              ),
          ],
        ),
      ),
    );
  }

  Future<void> _showEpisodeSheet() async {
    await showModalBottomSheet<void>(
      context: context,
      builder: (context) => SafeArea(
        child: ListView.builder(
          shrinkWrap: true,
          itemCount: widget.eps.length,
          itemBuilder: (context, i) {
            final ep = widget.eps[i];
            return ListTile(
              leading: Icon(
                i == _index
                    ? Icons.play_circle_fill
                    : Icons.play_circle_outline,
              ),
              title: Text(
                ep.title.isNotEmpty ? ep.title : '第 ${i + 1} 集',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
              onTap: () {
                Navigator.of(context).pop();
                if (i != _index) unawaited(_loadEpisode(i));
              },
            );
          },
        ),
      ),
    );
  }

  /// 画面模式切换（铺满批）：与 EXO 面 PlayerPage._setDisplayMode
  /// 同两支落盘（saveMode＋saveFillScreen），两面互通；拉伸铺满
  /// 未接布局、不进循环（与 EXO 面 _cycleDisplayMode 同口径）。
  void _setDisplayMode(PlayerDisplayMode mode) {
    if (!mode.appliableNow) return;
    setState(() => _displayMode = mode);
    unawaited(PlayerDisplayPreferences.saveMode(mode));
    unawaited(
      PlayerPanelPreferences.saveFillScreen(mode == PlayerDisplayMode.zoom),
    );
    _pokeControls();
  }

  void _cycleDisplayMode() {
    final appliable = PlayerDisplayMode.values
        .where((mode) => mode.appliableNow)
        .toList();
    final next =
        appliable[(appliable.indexOf(_displayMode) + 1) % appliable.length];
    _setDisplayMode(next);
  }

  void _cycleRate() {
    final rates = PlayerPreferences.playbackRates;
    final current = rates.indexOf(_rate);
    final next = rates[(current + 1) % rates.length];
    setState(() => _rate = next);
    unawaited(() async {
      await _player?.setRate(next);
      await PlayerPreferences.savePlaybackRate(next);
    }());
    _pokeControls();
  }

  String _fmt(Duration d) {
    final total = d.inSeconds < 0 ? 0 : d.inSeconds;
    final h = total ~/ 3600;
    final m = (total % 3600) ~/ 60;
    final s = total % 60;
    final mm = m.toString().padLeft(2, '0');
    final ss = s.toString().padLeft(2, '0');
    return h > 0 ? '$h:$mm:$ss' : '$mm:$ss';
  }

  @override
  Widget build(BuildContext context) {
    final episodeLabel = widget.eps.length > 1 ? '第 ${_index + 1} 集' : '';
    return Scaffold(
      backgroundColor: Colors.black,
      body: GestureDetector(
        onTap: _toggleControls,
        // 刷剧形态才挂竖滑识别器（普通形态本页没有竖直手势，不动
        // 既有行为）；累积拖距＋收尾速度一起喂共用判定。
        onVerticalDragStart: _bingeMode
            ? (_) => _bingeDragDistance = 0
            : null,
        onVerticalDragUpdate: _bingeMode
            ? (details) => _bingeDragDistance += details.primaryDelta ?? 0
            : null,
        onVerticalDragEnd: _bingeMode ? _onBingeDragEnd : null,
        onVerticalDragCancel: _bingeMode
            ? () => _bingeDragDistance = 0
            : null,
        child: Stack(
          fit: StackFit.expand,
          children: [
            if (_controller != null)
              mkv.Video(
                controller: _controller!,
                controls: null,
                // 画面模式（铺满批）：默认等比铺满 cover，可在
                // 「更多」菜单切回完整画面 contain，与 EXO 互通。
                fit: mpvVideoFitForMode(_displayMode),
                // 统一规格写死黑填充，防默认漂移露出非黑留带。
                fill: UnifiedChromeSpec.stageFillColor,
              )
            else
              const ColoredBox(color: Colors.black),
            // 红果弹幕层（运维三件批件二）：与 EXO 页同一渲染层，
            // 只在红果入口（danmakuFetcher 非空）时叠；条目为空
            // 时层内自然不画。刷剧形态下同样在画布层之上、
            // 皮肤层之下。
            if (widget.danmakuFetcher != null)
              Positioned.fill(
                child: PlayletDanmakuLayer(
                  entries: _danmaku.entries,
                  position: _danmakuPosition,
                  rate: _rate,
                  playing: _playing && !_buffering,
                  enabled: _danmakuEnabled,
                  landscape:
                      MediaQuery.orientationOf(context) ==
                      Orientation.landscape,
                  settings: _danmakuSettings,
                ),
              ),
            if ((_loading || _buffering) && _errorText == null)
              const Center(
                child: CircularProgressIndicator(color: Colors.white),
              ),
            if (_errorText != null) _buildErrorSurface(),
            if (_errorText == null && _completed)
              Center(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    const Text(
                      '已播完',
                      style: TextStyle(color: Colors.white, fontSize: 16),
                    ),
                    const SizedBox(height: 12),
                    FilledButton.icon(
                      onPressed: () => unawaited(_togglePlay()),
                      icon: const Icon(Icons.replay),
                      label: const Text('重新播放'),
                    ),
                  ],
                ),
              ),
            if (_bingeMode && _errorText == null)
              BingeChromeLayer(
                title: widget.title,
                episodeLabel: episodeLabel,
                episodeCount: widget.eps.length,
                position: _position,
                duration: _duration,
                playing: _playing,
                onBack: () => Navigator.of(context).maybePop(),
                onTogglePlay: () => unawaited(_togglePlay()),
                onSeekChanged: (target) =>
                    setState(() => _position = target),
                onSeeked: (target) {
                  unawaited(_player?.seek(target));
                  _danmakuLoader?.onSeek(target.inMilliseconds);
                  _pokeControls();
                },
                onOpenEpisodes: () => unawaited(_showEpisodeSheet()),
                onExitBinge: () => _setBingeMode(false),
                rateLabel: '${_rate}x',
                onCycleRate: _cycleRate,
              )
            else if (_controlsVisible && _errorText == null) ...[
              _buildTopBar(episodeLabel),
              _buildBottomBar(),
            ],
          ],
        ),
      ),
    );
  }

  Widget _buildErrorSurface() {
    return Center(
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 32),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Icon(Icons.error_outline, color: Colors.white70, size: 44),
            const SizedBox(height: 14),
            Text(
              _errorText!,
              textAlign: TextAlign.center,
              style: const TextStyle(color: Colors.white, fontSize: 15),
            ),
            const SizedBox(height: 20),
            Wrap(
              spacing: 10,
              alignment: WrapAlignment.center,
              children: [
                OutlinedButton(
                  onPressed: () => Navigator.of(context).maybePop(),
                  child: const Text('返回'),
                ),
                OutlinedButton(
                  onPressed: () => unawaited(_loadEpisode(_index)),
                  child: const Text('重试'),
                ),
                if (_errorSuggestsExo)
                  FilledButton(
                    onPressed: _switchToExo,
                    child: const Text('切回 EXO 播放'),
                  ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildTopBar(String episodeLabel) {
    return Positioned(
      top: 0,
      left: 0,
      right: 0,
      child: Container(
        decoration: const BoxDecoration(
          gradient: LinearGradient(
            begin: Alignment.topCenter,
            end: Alignment.bottomCenter,
            colors: UnifiedChromeSpec.topGradientColors,
            stops: UnifiedChromeSpec.topGradientStops,
          ),
        ),
        child: SafeArea(
          bottom: false,
          child: Row(
            children: [
              IconButton(
                icon: const Icon(Icons.arrow_back, color: Colors.white),
                onPressed: () => Navigator.of(context).maybePop(),
              ),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      widget.title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        color: Colors.white,
                        fontSize: 15,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    if (episodeLabel.isNotEmpty)
                      Text(
                        episodeLabel,
                        style: const TextStyle(
                          color: Colors.white70,
                          fontSize: 12,
                        ),
                      ),
                  ],
                ),
              ),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                decoration: BoxDecoration(
                  color: Colors.white24,
                  borderRadius: BorderRadius.circular(10),
                ),
                child: const Text(
                  'MPV',
                  style: TextStyle(
                    color: Colors.white,
                    fontSize: 11,
                    fontWeight: FontWeight.bold,
                  ),
                ),
              ),
              const SizedBox(width: 12),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildBottomBar() {
    final maxMs = _duration.inMilliseconds > 0
        ? _duration.inMilliseconds.toDouble()
        : 1.0;
    final valueMs = _position.inMilliseconds
        .clamp(0, _duration.inMilliseconds)
        .toDouble();
    return Positioned(
      left: 0,
      right: 0,
      bottom: 0,
      child: Container(
        decoration: const BoxDecoration(
          gradient: LinearGradient(
            begin: Alignment.topCenter,
            end: Alignment.bottomCenter,
            colors: UnifiedChromeSpec.bottomGradientColors,
            stops: UnifiedChromeSpec.bottomGradientStops,
          ),
        ),
        child: SafeArea(
          top: false,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Row(
                children: [
                  const SizedBox(width: 12),
                  Text(
                    _fmt(_position),
                    style: const TextStyle(
                      color: UnifiedChromeSpec.timeCurrentColor,
                      fontSize: 12,
                    ),
                  ),
                  Expanded(
                    // 统一规格显式配色：不设色时 Slider 圆钮/已播轨会
                    // 按 Flutter 回退链吃主题 primary（真机截图紫钮
                    // 的同类漏网），必须写死规格值。
                    child: SliderTheme(
                      data: SliderTheme.of(context).copyWith(
                        activeTrackColor: UnifiedChromeSpec.seekProgressColor(
                          shortSeries: widget.shortSeries,
                        ),
                        inactiveTrackColor: UnifiedChromeSpec.seekTrackColor(
                          shortSeries: widget.shortSeries,
                        ),
                        thumbColor: UnifiedChromeSpec.seekThumbColor(
                          shortSeries: widget.shortSeries,
                        ),
                        trackHeight: UnifiedChromeSpec.seekTrackHeight,
                        thumbShape: const RoundSliderThumbShape(
                          enabledThumbRadius: UnifiedChromeSpec.seekThumbRadius,
                          disabledThumbRadius:
                              UnifiedChromeSpec.seekThumbRadius,
                        ),
                      ),
                      child: Slider(
                        value: valueMs,
                        max: maxMs,
                        onChanged: _duration > Duration.zero
                            ? (value) {
                                setState(
                                  () => _position = Duration(
                                    milliseconds: value.round(),
                                  ),
                                );
                              }
                            : null,
                        onChangeEnd: _duration > Duration.zero
                            ? (value) {
                                final target = Duration(
                                  milliseconds: value.round(),
                                );
                                unawaited(_player?.seek(target));
                                // seek 后弹幕按新位置补数（调度器
                                // 自己清游标重取，与 EXO 页同口径）。
                                _danmakuLoader?.onSeek(target.inMilliseconds);
                                _pokeControls();
                              }
                            : null,
                      ),
                    ),
                  ),
                  Text(
                    _fmt(_duration),
                    style: const TextStyle(
                      color: UnifiedChromeSpec.timeTotalColor,
                      fontSize: 12,
                    ),
                  ),
                  const SizedBox(width: 12),
                ],
              ),
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceEvenly,
                children: [
                  IconButton(
                    icon: const Icon(Icons.skip_previous, color: Colors.white),
                    onPressed: _index > 0
                        ? () => unawaited(_loadEpisode(_index - 1))
                        : null,
                  ),
                  IconButton(
                    iconSize: 38,
                    icon: Icon(
                      _playing ? Icons.pause_circle : Icons.play_circle,
                      color: Colors.white,
                    ),
                    onPressed: () => unawaited(_togglePlay()),
                  ),
                  IconButton(
                    icon: const Icon(Icons.skip_next, color: Colors.white),
                    onPressed: _index + 1 < widget.eps.length
                        ? () => unawaited(_loadEpisode(_index + 1))
                        : null,
                  ),
                  IconButton(
                    icon: const Icon(Icons.subtitles, color: Colors.white),
                    onPressed: () => unawaited(_showSubtitleSheet()),
                  ),
                  TextButton(
                    onPressed: _cycleRate,
                    child: Text(
                      '${_rate}x',
                      style: const TextStyle(color: Colors.white),
                    ),
                  ),
                  PopupMenuButton<String>(
                    icon: const Icon(Icons.more_vert, color: Colors.white),
                    onSelected: (value) {
                      if (value == 'kernel') {
                        unawaited(_showKernelDialog());
                      } else if (value == 'episodes') {
                        unawaited(_showEpisodeSheet());
                      } else if (value == 'display') {
                        _cycleDisplayMode();
                      } else if (value == 'binge') {
                        _setBingeMode(true);
                      } else if (value == 'danmaku') {
                        _toggleDanmaku();
                      } else if (value == 'danmakuSettings') {
                        _showDanmakuSettings();
                      } else if (value == 'bingeSwitch') {
                        unawaited(
                          PlayerPreferences.setBingeEnabled(
                            !PlayerPreferences.bingeEnabled.value,
                          ),
                        );
                        setState(() {});
                      }
                    },
                    itemBuilder: (context) => [
                      const PopupMenuItem(value: 'episodes', child: Text('选集')),
                      PopupMenuItem(
                        value: 'display',
                        child: Text('画面模式 · ${_displayMode.label}'),
                      ),
                      const PopupMenuItem(
                        value: 'kernel',
                        child: Text('播放器内核'),
                      ),
                      // 弹幕入口只在红果内容出现（与 EXO 页同口径：
                      // 其他站不显示弹幕入口）。
                      if (widget.danmakuFetcher != null) ...[
                        PopupMenuItem(
                          value: 'danmaku',
                          child: Text(_danmakuEnabled ? '弹幕 · 开' : '弹幕 · 关'),
                        ),
                        const PopupMenuItem(
                          value: 'danmakuSettings',
                          child: Text('弹幕设置'),
                        ),
                      ],
                      // 刷剧入口（档2 批）：总开关开着＋多集才摆行，
                      // 与三核同一显隐口径；总开关行恒摆（关着也要
                      // 有地方打开）。
                      if (PlayerPreferences.bingeEnabled.value &&
                          widget.eps.length > 1)
                        const PopupMenuItem(
                          value: 'binge',
                          child: Text('进入刷剧模式'),
                        ),
                      PopupMenuItem(
                        value: 'bingeSwitch',
                        child: Text(
                          '刷剧模式 · ${PlayerPreferences.bingeEnabled.value ? '开' : '关'}',
                        ),
                      ),
                    ],
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}
