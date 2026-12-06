import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite/sqflite.dart';

import '../services/public_folder.dart';
import 'actress_db_export.dart';
import 'import_job_service.dart';
import 'whos_crawl.dart';

/// whos 一键爬取的服务层（2026-12-03）：断点账（按设置作
/// 用域分账的 JSONL）、分阶段跑批、累积库并入、设置持久化。
///
/// 任务本体走 [ImportJobService] 进程级单例（与数据库导入
/// 同一台后台任务机：关窗、切页、退后台都不中断，完成有前
/// 台服务提示）——与「数据库市场导入」批共用同一套任务框
/// 架，不另起第二套。进度面（XP 窗口/最小化小条）订阅本
/// 文件的 [WhosCrawlStatus] 与 [WhosCrawlLogBus]。
///
/// 累积库口径（用户 22:29 定版）：保存文件夹里只有一个库
/// 文件 whos_library.db（+.sql 同库异形态），每轮爬完按同
/// 步规则并入——番号＋播放链接都同跳过、任一字段不同更新
/// 替换、新条追加；完成标记是爬取账、与库里已有数据分开
/// 记，不许拿库里已有冒充本轮爬过。红线：只写这个累积库
/// 文件，绝不写 App 已装的库。

/// 累积库文件名（.db 与 .sql 同名异后缀）。
const whosLibraryBaseName = 'whos_library';

/// 设置持久化键（XP 窗口与导入数据库设置处同账共用）。
const whosCrawlSettingsKey = 'whos_crawl_settings_v1';

/// 任务在 ImportJobService 里的来源名（进度面据此认领）。
const whosCrawlJobName = 'whos 一键爬取';

/// 默认保存文件夹：外置库惯例位置 MYTV/db。
Future<String> defaultWhosSaveDir() async =>
    '${await PublicFolder.publicRoot()}/MYTV/db';

/// 设置存取（SharedPreferences 一个 JSON）。
class WhosCrawlSettingsStore {
  WhosCrawlSettingsStore._();

  static Future<WhosCrawlSettings> load() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final raw = prefs.getString(whosCrawlSettingsKey);
      if (raw == null || raw.isEmpty) return const WhosCrawlSettings();
      final decoded = jsonDecode(raw);
      if (decoded is Map) {
        return WhosCrawlSettings.fromJson(
          decoded.map((k, v) => MapEntry('$k', v)),
        );
      }
    } catch (_) {}
    return const WhosCrawlSettings();
  }

  static Future<void> save(WhosCrawlSettings settings) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(whosCrawlSettingsKey, jsonEncode(settings.toJson()));
  }

  /// 实际保存目录（设置值为空时回默认位置）。
  static Future<String> effectiveSaveDir(WhosCrawlSettings settings) async {
    final dir = settings.saveDir.trim();
    return dir.isNotEmpty ? dir : await defaultWhosSaveDir();
  }
}

/// 开爬前验保存路径可写：建目录 + 写探针文件。回 null 表示
/// 可写；否则回中文原因（摆在窗口里，不许静默失败、更不
/// 许偷偷换地方存）。
Future<String?> validateWhosSaveDir(String dir) async {
  if (dir.trim().isEmpty) return '保存路径是空的，请先选一个文件夹';
  final probe = File('$dir/.whos_write_probe');
  try {
    await Directory(dir).create(recursive: true);
    await probe.writeAsString('ok', flush: true);
    await probe.delete();
    return null;
  } catch (_) {
    return '保存路径不可写：$dir'
        '（文件夹不存在或软件没有写入权限，请换一个文件夹，'
        '或先在系统设置里给软件开「全部文件访问」）';
  }
}

/// 跑批状态（进度面订阅）：阶段、阶段内页账、全程页账与
/// 分数。页数百分比口径（用户 22:32）：已爬页/总页数。
class WhosCrawlRunStatus {
  const WhosCrawlRunStatus({
    this.jobLabel = 'whos',
    this.stageLabel = '',
    this.stageDone = 0,
    this.stageTotal = 0,
    this.pagesDone = 0,
    this.pagesTotal = 0,
    this.fraction = 0,
    this.failedPages = 0,
    this.paused = false,
  });

  /// 当前任务的站点显示名（进度面/小条据此称呼，站点维度
  /// 通用化后不再写死 whos）。
  final String jobLabel;
  final String stageLabel;
  final int stageDone;
  final int stageTotal;
  final int pagesDone;
  final int pagesTotal;
  final double fraction;
  final int failedPages;

  /// 暂停中（工人停在闸口、不取新页）：进度面状态行据此
  /// 显「已暂停」、按钮行据此把「暂停」翻成「继续」。
  final bool paused;
}

/// 爬取日志总线：窗口日志框与落盘 crawl.log 共用。内存里只
/// 留最近 600 行（全量在落盘文件里）。
class WhosCrawlLogBus {
  WhosCrawlLogBus._();

  static final ValueNotifier<List<String>> lines = ValueNotifier<List<String>>(
    const [],
  );
  static const _cap = 600;

  static void add(String line) {
    final next = [...lines.value, line];
    if (next.length > _cap) next.removeRange(0, next.length - _cap);
    lines.value = next;
  }

  static void clear() => lines.value = const [];
}

/// 当前跑批状态（没有 whos 任务时保持上一轮的终值，窗口
/// 据 ImportJobService 的 phase 判断是否在跑）。
final whosCrawlStatus = ValueNotifier<WhosCrawlRunStatus>(
  const WhosCrawlRunStatus(),
);

/// 打开数据库的注入点（生产走 sqflite；测试注入 FFI 件）。
typedef WhosDbOpener = Future<Database> Function(String path, {bool readOnly});

Future<Database> _defaultDbOpener(String path, {bool readOnly = false}) =>
    openDatabase(path, readOnly: readOnly, singleInstance: false);

/// 断点账：一个设置作用域一本账（目录 whos_crawl/<scope>），
/// JSONL 逐页追加、取到才记。完成标记只认本作用域的账。
class WhosCrawlStore {
  WhosCrawlStore(this.dir);

  final Directory dir;

  /// append 串行链：取页是多路并发，多个 worker 同时往同
  /// 一个 JSONL 追加会互相踩掉记录（宿主实测丢过页）——所
  /// 有追加排成一条链逐个落盘。
  Future<void> _appendTail = Future.value();

  File _file(String name) => File('${dir.path}/$name');

  Future<void> append(String name, Map<String, Object?> record) {
    final task = _appendTail.then((_) async {
      await dir.create(recursive: true);
      await _file(name).writeAsString(
        '${jsonEncode(record)}\n',
        mode: FileMode.append,
        flush: true,
      );
    });
    _appendTail = task.catchError((_) {});
    return task;
  }

  Future<List<Map<String, Object?>>> readAll(String name) async {
    final file = _file(name);
    if (!await file.exists()) return const [];
    final out = <Map<String, Object?>>[];
    for (final line in await file.readAsLines()) {
      if (line.trim().isEmpty) continue;
      try {
        final decoded = jsonDecode(line);
        if (decoded is Map) {
          out.add(decoded.map((k, v) => MapEntry('$k', v)));
        }
      } catch (_) {
        // 半行（进程被杀在写一半）跳过：该页没记成完成，下
        // 轮重取，不丢页。
      }
    }
    return out;
  }
}

/// 累积库的 whos 区表结构（女优库主表 + whos 扩展表）。
/// 站点跑批器并入时也整套建齐：不管先爬哪家站，累积库
/// 文件永远是完整 slim 形态。
const whosCrawlDdl = <String>[
  'CREATE TABLE IF NOT EXISTS schema_meta(key TEXT PRIMARY KEY, value TEXT NOT NULL)',
  'CREATE TABLE IF NOT EXISTS actresses(cate_id TEXT PRIMARY KEY, name TEXT, avatar TEXT, sex TEXT)',
  'CREATE TABLE IF NOT EXISTS videos(vod_id TEXT PRIMARY KEY, title TEXT, pic_url TEXT, category TEXT, tags TEXT, stills TEXT)',
  'CREATE INDEX IF NOT EXISTS idx_videos_category ON videos(category)',
  'CREATE TABLE IF NOT EXISTS video_play_urls(vod_id TEXT NOT NULL, play_url TEXT NOT NULL, play_from TEXT NOT NULL DEFAULT \'\', PRIMARY KEY(vod_id, play_url))',
  'CREATE TABLE IF NOT EXISTS video_actress(vod_id TEXT NOT NULL, cate_id TEXT NOT NULL, PRIMARY KEY(vod_id, cate_id))',
  'CREATE INDEX IF NOT EXISTS idx_va_cate ON video_actress(cate_id)',
  'CREATE TABLE IF NOT EXISTS tags(tag_name TEXT PRIMARY KEY)',
  // whos 扩展表（现行库表原样不动，六面里排行/帧/专题/
  // 详情细项按性质另表存，读库层不认的表不影响主表）。
  'CREATE TABLE IF NOT EXISTS whos_video_detail(vod_id TEXT PRIMARY KEY, code TEXT, pubdate TEXT, year TEXT, rating TEXT, duration TEXT)',
  'CREATE TABLE IF NOT EXISTS whos_actress_extra(name TEXT PRIMARY KEY, works INTEGER, rating TEXT)',
  'CREATE TABLE IF NOT EXISTS whos_ranking(sub TEXT, period TEXT, rank_no INTEGER, kind TEXT, code TEXT, name TEXT, pic TEXT, frame_id TEXT, PRIMARY KEY(sub, period, rank_no))',
  'CREATE TABLE IF NOT EXISTS whos_frames(frame_id TEXT, dim_slug TEXT, dim TEXT, img TEXT, time_sec INTEGER, caption TEXT, code TEXT, PRIMARY KEY(frame_id, dim_slug))',
  'CREATE TABLE IF NOT EXISTS whos_frame_tags(dim_slug TEXT, tag_name TEXT, PRIMARY KEY(dim_slug, tag_name))',
  'CREATE TABLE IF NOT EXISTS whos_topics(topic_id TEXT PRIMARY KEY, category TEXT, title TEXT, pic TEXT)',
  'CREATE TABLE IF NOT EXISTS whos_topic_videos(topic_id TEXT, code TEXT, PRIMARY KEY(topic_id, code))',
];

/// 可暂停的爬取跑批器（窗口暂停把手的统一面）：whos 与
/// 苹果CMS 两台跑批器同实现同一套闸口语义——暂停＝手头
/// 页处理完停在 Completer 闸口、不取新页；继续＝原地放
/// 行；取消＝先放行闸、工人醒来查取消标志收尾。同一时刻
/// ImportJobService 只跑一个爬取任务，把手指向谁就是谁。
abstract class PausableCrawlRunner {
  bool get isPaused;
  void pause();
  void resume();

  /// 放行闸口（继续/取消/收工共用）。
  void releasePauseGate();
}

/// 一键爬取跑批器。由 [WhosCrawlJob.start] 挂到
/// ImportJobService 上执行；直接构造供测试。
class WhosCrawlRunner implements PausableCrawlRunner {
  WhosCrawlRunner({
    required this.settings,
    required this.saveDir,
    required this.store,
    WhosPageFetcher? fetcher,
    WhosDbOpener? dbOpener,
    void Function(String line)? logger,
    this.workerCount = 2,
  }) : dbOpener = dbOpener ?? _defaultDbOpener,
       _logger = logger {
    if (fetcher != null) {
      this.fetcher = fetcher;
    } else {
      // 生产取页器：多通道兜底（whos_crawl.dart 的
      // ValidatorWhosFetcher），重试过程经 _log 如实进日
      // 志框——取不到不许静默重试。
      final multiChannel = ValidatorWhosFetcher();
      multiChannel.onAttemptLog = _log;
      this.fetcher = multiChannel.call;
    }
  }

  final WhosCrawlSettings settings;
  final String saveDir;
  final WhosCrawlStore store;
  late final WhosPageFetcher fetcher;
  final WhosDbOpener dbOpener;
  final void Function(String line)? _logger;

  /// 同时取页的工人路数（并发线程数）：[WhosCrawlJob.start]
  /// 以设置里的 effectiveThreadCount 传入为准；这里的构造
  /// 默认 2 只是直接构造（测试/兜底）时的旧口径。
  final int workerCount;

  void Function(ImportJobProgress)? _onProgress;
  bool Function()? _isCancelled;
  var _pagesDone = 0;
  var _pagesTotal = 0;
  var _failedPages = 0;
  var _fetchedPages = 0;
  var _stageLabel = '';
  var _stageDone = 0;
  var _stageTotal = 0;

  bool get _cancelled => _isCancelled?.call() ?? false;

  // ---------- 暂停闸（鸿蒙影视线已验同款成法） ----------
  // 暂停＝手头这一页处理完停在闸口、不取新页；任务本体与
  // 进度都在，点「继续」原地接着爬。与「取消」的区别：暂
  // 停不收工、不落终局。闸靠 Completer 放行，不用定时器
  // （窗口假时钟单测不怕悬挂）；取消必须先放行闸（见
  // [releasePauseGate] 与 ImportJobService.cancelListener
  // 的接线），不然工人停在闸上、看见不到取消标志挂死。

  var _inRun = false;
  var _pauseRequested = false;
  Completer<void>? _pauseGate;

  @override
  bool get isPaused => _pauseRequested;

  @override
  void pause() {
    if (!_inRun || _pauseRequested) return;
    _pauseRequested = true;
    _pauseGate = Completer<void>();
    _report();
    _log('已暂停（手头这一页处理完就停住，点「继续」接着爬）。');
  }

  @override
  void resume() {
    if (!_pauseRequested) return;
    _pauseRequested = false;
    _report();
    _log('继续爬取。');
    releasePauseGate();
  }

  /// 放行闸口（继续/取消/收工共用）：停在闸上的工人先醒
  /// 过来——继续就接着取页，取消就看见取消标志退出。
  @override
  void releasePauseGate() {
    final gate = _pauseGate;
    _pauseGate = null;
    if (gate != null && !gate.isCompleted) gate.complete();
  }

  /// 闸口：暂停期间工人在取下一页之前在此等放行。
  Future<void> _waitWhilePaused() async {
    while (_pauseRequested && !_cancelled) {
      final gate = _pauseGate;
      if (gate == null) break;
      await gate.future;
    }
  }

  void _log(String line) {
    WhosCrawlLogBus.add(line);
    _logger?.call(line);
    unawaited(
      store
          .append('crawl.log.jsonl', {
            't': DateTime.now().toIso8601String(),
            'line': line,
          })
          .catchError((_) {}),
    );
  }

  void _report() {
    final fraction = _pagesTotal > 0
        ? (_pagesDone / _pagesTotal).clamp(0, 1).toDouble()
        : 0.0;
    whosCrawlStatus.value = WhosCrawlRunStatus(
      jobLabel: 'whos',
      stageLabel: _stageLabel,
      stageDone: _stageDone,
      stageTotal: _stageTotal,
      pagesDone: _pagesDone,
      pagesTotal: _pagesTotal,
      fraction: fraction,
      failedPages: _failedPages,
      paused: _pauseRequested,
    );
    _onProgress?.call(
      ImportJobProgress(
        kind: 'whos',
        phaseLabel: _stageLabel,
        statements: _pagesDone,
        fraction: fraction,
      ),
    );
  }

  Map<String, int> _plan = const {};

  /// 阶段开始：[planKey] 在计划里有预估值时按实际总数校正
  /// 全程总页数；没预估（运行时才发现总数的阶段）按实际总
  /// 数并入。
  void _beginStage(String label, int total, {String? planKey}) {
    final planned = planKey == null ? null : _plan[planKey];
    _pagesTotal += planned == null ? total : total - planned;
    _stageLabel = label;
    _stageDone = 0;
    _stageTotal = total;
    _report();
    _log('—— $label（共 $total 页）——');
  }

  void _pageDone({required bool ok}) {
    _stageDone++;
    _pagesDone++;
    if (ok) {
      _fetchedPages++;
    } else {
      _failedPages++;
    }
    _report();
  }

  /// 并发取页（[workerCount] 路）：任务是页码列表，逐页
  /// 跑 [task]；取消后不再发新页；暂停时手头页处理完停
  /// 在闸口、不取新页（见 _waitWhilePaused）。
  Future<void> _runPages<T>(
    List<T> tasks,
    Future<void> Function(T task) task,
  ) async {
    var index = 0;
    Future<void> worker() async {
      while (!_cancelled) {
        await _waitWhilePaused();
        if (_cancelled || index >= tasks.length) break;
        final current = tasks[index++];
        await task(current);
      }
    }

    await Future.wait([for (var i = 0; i < workerCount; i++) worker()]);
  }

  Future<ImportJobOutcome> run(
    void Function(ImportJobProgress) onProgress,
    bool Function() isCancelled,
  ) async {
    _inRun = true;
    _pauseRequested = false;
    _pauseGate = null;
    try {
      return await _runBody(onProgress, isCancelled);
    } finally {
      _inRun = false;
      // 收工时闸必放行（防任何残留等待），暂停标志留给状
      // 态面看终值、不在这里清。
      releasePauseGate();
    }
  }

  Future<ImportJobOutcome> _runBody(
    void Function(ImportJobProgress) onProgress,
    bool Function() isCancelled,
  ) async {
    _onProgress = onProgress;
    _isCancelled = isCancelled;
    _pagesDone = 0;
    _failedPages = 0;
    _fetchedPages = 0;
    WhosCrawlLogBus.clear();
    _log(
      '开始爬取（模式：${_modeLabel()}，并发 $workerCount 线程，'
      '作用域 ${settings.scopeId}）',
    );
    // 状态面从本轮第一帧起就归本轮：先发一帧清零状态，
    // 不许上一轮的终值（阶段名/页账）在本轮计划还没算完
    // 时继续摆在进度区（鸿蒙影视线「旧轮文案不清」同病
    // 在本树的等效落点；日志总线已在上面清空）。
    _stageLabel = '正在准备';
    _report();
    try {
      _plan = await _buildPlan();
      _pagesTotal = _plan.values.fold(0, (a, b) => a + b);
      _report();
      if (settings.mode == WhosCrawlMode.actress) {
        await _stageActressPages(singleActress: true);
        await _mergeMidRun();
      } else {
        if (_wantsVideos) {
          await _stageVideos();
          await _mergeMidRun();
        }
        if (_wantsRanking) {
          await _stageRanking();
          await _mergeMidRun();
        }
        if (_wantsFrames) {
          await _stageFrames();
          await _mergeMidRun();
        }
        if (_wantsTopics) {
          await _stageTopics();
          await _mergeMidRun();
        }
        if (settings.mode == WhosCrawlMode.full) {
          // 演员线：索引第一页取不到整轮放弃（规格 5.4），
          // 演员页跟着跳过，不拿兜底页数硬爬。
          if (await _stageActressIndex()) {
            await _stageActressPages(singleActress: false);
            await _mergeMidRun();
          }
          await _stageDetails();
          await _mergeMidRun();
        }
      }
      // 一页都没取到才算翻墙线失败——但断点账里已有记录
      // （上轮爬过、本轮全是已完成页）不算失败：照常并入
      // 并报完成，不许拿「需要梯子」误导用户。
      if (_fetchedPages == 0 && !_cancelled && !await _storeHasRecords()) {
        _log('一页都没取到：whos 是翻墙线，请确认网络/梯子可用');
        return const ImportJobOutcome(
          ok: false,
          error:
              'whos 的页面一页都没取到（whos 是翻墙线，需要梯子）。'
              '请确认手机已开梯子、网络正常后重新开始；'
              '已爬的部分都记着账，下次会接着爬。',
        );
      }
      _beginStage('正在并入库', 1);
      final merged = await _buildAndMerge();
      _pageDone(ok: true);
      final tail = _cancelled
          ? '已取消：爬到的已先并入库，下次可接着爬。'
          : (_failedPages > 0
                ? '有 $_failedPages 页没取到（网络问题），下次开始会自动补爬。'
                : '全部完成。');
      _log(
        '并入完成：库里现有作品 ${merged.videos} 部、演员 ${merged.actresses} 位、'
        '关联 ${merged.links} 条。$tail',
      );
      return ImportJobOutcome(
        ok: true,
        message: _cancelled
            ? 'whos 爬取已取消：已爬到的先并入库了'
                  '（作品 ${merged.videos} 部、演员 ${merged.actresses} 位），'
                  '下次开始会接着爬'
            : 'whos 爬取完成：作品 ${merged.videos} 部、演员 ${merged.actresses} 位'
                  '（库在 $saveDir/$whosLibraryBaseName.db 与 .sql）',
        needsRefresh: false,
      );
    } catch (e) {
      _log('爬取出错：$e');
      return ImportJobOutcome(ok: false, error: '爬取失败：$e');
    }
  }

  /// 断点账里有没有任何已爬记录（任一 JSONL 非空）。
  Future<bool> _storeHasRecords() async {
    try {
      if (!await store.dir.exists()) return false;
      await for (final entity in store.dir.list()) {
        if (entity is File &&
            entity.path.endsWith('.jsonl') &&
            await entity.length() > 0) {
          return true;
        }
      }
    } catch (_) {}
    return false;
  }

  String _modeLabel() => switch (settings.mode) {
    WhosCrawlMode.full => '整站全量',
    WhosCrawlMode.category => '按分类',
    WhosCrawlMode.actress => '按女优：${settings.actressName}',
  };

  bool get _wantsVideos =>
      settings.mode == WhosCrawlMode.full || settings.includeVideos;
  bool get _wantsRanking =>
      settings.mode == WhosCrawlMode.full || settings.rankingSubs.isNotEmpty;
  bool get _wantsFrames =>
      settings.mode == WhosCrawlMode.full || settings.frameDims.isNotEmpty;
  bool get _wantsTopics =>
      settings.mode == WhosCrawlMode.full || settings.topicCats.isNotEmpty;

  /// 各阶段页数计划（能预知的先算：影片库/演员索引按设
  /// 置范围；排行固定 子榜×4 周期；帧/专题/演员页/详情的
  /// 总数要发现后才知道，计划里先记 0，阶段开始时以实测
  /// 总数校正 _pagesTotal）。
  Future<Map<String, int>> _buildPlan() async {
    final plan = <String, int>{};
    if (settings.mode == WhosCrawlMode.actress) {
      plan['actressPages'] = 0;
      return plan;
    }
    if (_wantsVideos) {
      plan['videos'] = pageRange(
        start: settings.videoStartPage,
        limit: settings.videoPageLimit,
        total: whosVideosTotalPages,
      ).length;
    }
    if (_wantsRanking) {
      final subs = settings.mode == WhosCrawlMode.full
          ? whosRankingSubs.length
          : settings.rankingSubs.length;
      plan['ranking'] = subs * whosRankingPeriods.length;
    }
    if (settings.mode == WhosCrawlMode.full) {
      plan['actressIndex'] = pageRange(
        start: settings.actressIndexStartPage,
        limit: settings.actressIndexPageLimit,
        total: whosActressIndexFallbackPages,
      ).length;
    }
    return plan;
  }

  // ---------- 阶段 1：影片库列表 ----------

  Future<void> _stageVideos() async {
    final pages = pageRange(
      start: settings.videoStartPage,
      limit: settings.videoPageLimit,
      total: whosVideosTotalPages,
    );
    final records = await store.readAll('videos.jsonl');
    final donePages = {for (final r in records) (r['page'] as num?)?.toInt()};
    final todo = [
      for (final p in pages)
        if (!donePages.contains(p)) p,
    ];
    _beginStage('影片库列表', pages.length, planKey: 'videos');
    _stageDone = pages.length - todo.length;
    _pagesDone += _stageDone;
    _report();
    await _runPages(todo, (page) async {
      final url = page == 1
          ? 'https://whos.tv/videos'
          : 'https://whos.tv/videos/page-$page';
      final html = await fetcher(url, minLength: 10000);
      if (html.isEmpty) {
        _log('[影片库] 第 $page 页 ✗ 取页失败（不记完成，下轮补）');
        _pageDone(ok: false);
        return;
      }
      final cards = parseWhosVideoCards(html);
      for (final card in cards) {
        await store.append('videos.jsonl', {...card.toJson(), 'page': page});
      }
      _log('[影片库] 第 $page 页 ✓ ${cards.length} 条');
      _pageDone(ok: true);
    });
  }

  // ---------- 阶段 2：排行榜 ----------

  Future<void> _stageRanking() async {
    final subs = [
      for (final sub in whosRankingSubs)
        if (settings.mode == WhosCrawlMode.full ||
            settings.rankingSubs.contains(sub.slug))
          sub,
    ];
    final done = {
      for (final r in await store.readAll('ranking_done.jsonl'))
        '${r['sub']}|${r['period']}',
    };
    final tasks = [
      for (final sub in subs)
        for (final period in whosRankingPeriods)
          if (!done.contains('${sub.slug}|${period.slug}')) (sub, period),
    ];
    _beginStage(
      '排行榜',
      subs.length * whosRankingPeriods.length,
      planKey: 'ranking',
    );
    _stageDone = subs.length * whosRankingPeriods.length - tasks.length;
    _pagesDone += _stageDone;
    _report();
    await _runPages(tasks, (task) async {
      final (sub, period) = task;
      final url = 'https://whos.tv/ranking/${sub.slug}?period=${period.slug}';
      final html = await fetcher(url, minLength: 5000);
      if (html.isEmpty) {
        _log('[排行榜] ${sub.name}/${period.name} ✗ 取页失败');
        _pageDone(ok: false);
        return;
      }
      var rank = 0;
      if (sub.slug == 'frame') {
        for (final frame in parseWhosFrames(html)) {
          await store.append('ranking.jsonl', {
            'sub': sub.slug,
            'period': period.slug,
            'rank_no': ++rank,
            'kind': 'frame',
            'code': frame.code,
            'name': '',
            'pic': frame.img,
            'frame_id': frame.frameId,
          });
        }
      } else if (sub.slug == 'actress') {
        for (final card in parseWhosActressCards(html)) {
          await store.append('ranking.jsonl', {
            'sub': sub.slug,
            'period': period.slug,
            'rank_no': ++rank,
            'kind': 'actress',
            'code': '',
            'name': card.name,
            'pic': card.pic,
            'frame_id': '',
            'rating': card.rating,
            'works': card.works,
          });
        }
      } else {
        for (final card in parseWhosVideoCards(html)) {
          await store.append('ranking.jsonl', {
            'sub': sub.slug,
            'period': period.slug,
            'rank_no': ++rank,
            'kind': 'video',
            'code': card.code,
            'name': card.title,
            'pic': card.pic,
            'frame_id': '',
          });
        }
      }
      await store.append('ranking_done.jsonl', {
        'sub': sub.slug,
        'period': period.slug,
        'n': rank,
      });
      _log('[排行榜] ${sub.name}/${period.name} ✓ $rank 条');
      _pageDone(ok: true);
    });
  }

  // ---------- 阶段 3：帧探索 ----------

  Future<void> _stageFrames() async {
    final dims = [
      for (final dim in whosFrameDims)
        if (settings.mode == WhosCrawlMode.full ||
            settings.frameDims.contains(dim.slug))
          dim,
    ];
    final dimInfos = {
      for (final r in await store.readAll('frames_dims.jsonl'))
        '${r['slug']}': r,
    };
    final records = await store.readAll('frames.jsonl');
    final donePages = {
      for (final r in records)
        '${r['dim_slug']}|${(r['page'] as num?)?.toInt()}',
    };
    var totalPages = 0;
    final tasks = <({String id, String slug, String name, int page})>[];
    for (final dim in dims) {
      var maxPage = (dimInfos[dim.slug]?['max_page'] as num?)?.toInt();
      if (maxPage == null) {
        final firstUrl = dim.slug.isEmpty
            ? 'https://whos.tv/frames'
            : 'https://whos.tv/frames/type-${dim.slug}?dim=${dim.id}';
        final html = await fetcher(firstUrl, minLength: 5000);
        if (html.isEmpty) {
          _log('[帧探索] ${dim.name} 第 1 页 ✗ 取页失败（整维下轮补）');
          _failedPages++;
          continue;
        }
        maxPage = maxPageOf(html, r'/frames[^"]*?/page-(\d+)');
        final tags = parseWhosFrameDimTags(html);
        await store.append('frames_dims.jsonl', {
          'dim': dim.name,
          'slug': dim.slug,
          'max_page': maxPage,
          'tags': tags,
        });
        // 第 1 页顺手入账（发现取页就是爬取，不重取）。
        var n = 0;
        for (final frame in parseWhosFrames(html)) {
          await store.append('frames.jsonl', {
            ...frame.toJson(),
            'dim': dim.name,
            'dim_slug': dim.slug,
            'page': 1,
          });
          n++;
        }
        donePages.add('${dim.slug}|1');
        _fetchedPages++;
        _log('[帧探索] ${dim.name} 第 1 页 ✓ $n 帧（共 $maxPage 页）');
      }
      final pages = pageRange(
        start: 1,
        limit: settings.framePageLimit,
        total: maxPage,
      );
      totalPages += pages.length;
      for (final page in pages) {
        if (!donePages.contains('${dim.slug}|$page')) {
          tasks.add((id: dim.id, slug: dim.slug, name: dim.name, page: page));
        }
      }
    }
    _beginStage('帧探索', totalPages);
    _stageDone = totalPages - tasks.length;
    _pagesDone += _stageDone;
    _report();
    await _runPages(tasks, (task) async {
      final url = task.slug.isEmpty
          ? 'https://whos.tv/frames/page-${task.page}'
          : 'https://whos.tv/frames/type-${task.slug}/page-${task.page}?dim=${task.id}';
      final html = await fetcher(url, minLength: 5000);
      if (html.isEmpty) {
        _log('[帧探索] ${task.name} 第 ${task.page} 页 ✗ 取页失败');
        _pageDone(ok: false);
        return;
      }
      var n = 0;
      for (final frame in parseWhosFrames(html)) {
        await store.append('frames.jsonl', {
          ...frame.toJson(),
          'dim': task.name,
          'dim_slug': task.slug,
          'page': task.page,
        });
        n++;
      }
      _log('[帧探索] ${task.name} 第 ${task.page} 页 ✓ $n 帧');
      _pageDone(ok: true);
    });
  }

  // ---------- 阶段 4：专题 ----------

  Future<void> _stageTopics() async {
    final cats = [
      for (final cat in whosTopicCats)
        if (settings.mode == WhosCrawlMode.full ||
            settings.topicCats.contains(cat.slug))
          cat,
    ];
    final catInfos = {
      for (final r in await store.readAll('topics_cats.jsonl'))
        '${r['slug']}': r,
    };
    final topicRecords = await store.readAll('topics.jsonl');
    final donePages = {
      for (final r in topicRecords)
        '${r['cat']}|${(r['page'] as num?)?.toInt()}',
    };
    var totalPages = 0;
    final pageTasks = <({String slug, String name, int page})>[];
    for (final cat in cats) {
      var maxPage = (catInfos[cat.slug]?['max_page'] as num?)?.toInt();
      if (maxPage == null) {
        final firstUrl = cat.slug.isEmpty
            ? 'https://whos.tv/topics'
            : 'https://whos.tv/topics/category/${cat.slug}';
        final html = await fetcher(firstUrl, minLength: 5000);
        if (html.isEmpty) {
          _log('[专题] ${cat.name} 第 1 页 ✗ 取页失败（整类下轮补）');
          _failedPages++;
          continue;
        }
        maxPage = maxPageOf(html, r'/topics[^"]*?/page-(\d+)');
        await store.append('topics_cats.jsonl', {
          'cat': cat.name,
          'slug': cat.slug,
          'max_page': maxPage,
        });
        var n = 0;
        for (final topic in parseWhosTopics(html)) {
          await store.append('topics.jsonl', {
            ...topic.toJson(),
            'cat': cat.name,
            'page': 1,
          });
          n++;
        }
        donePages.add('${cat.name}|1');
        _fetchedPages++;
        _log('[专题] ${cat.name} 第 1 页 ✓ $n 个专题（共 $maxPage 页）');
      }
      final pages = pageRange(
        start: 1,
        limit: settings.topicPageLimit,
        total: maxPage,
      );
      totalPages += pages.length;
      for (final page in pages) {
        if (!donePages.contains('${cat.name}|$page')) {
          pageTasks.add((slug: cat.slug, name: cat.name, page: page));
        }
      }
    }
    _beginStage('专题列表', totalPages);
    _stageDone = totalPages - pageTasks.length;
    _pagesDone += _stageDone;
    _report();
    await _runPages(pageTasks, (task) async {
      final base = task.slug.isEmpty
          ? 'https://whos.tv/topics'
          : 'https://whos.tv/topics/category/${task.slug}';
      final html = await fetcher('$base/page-${task.page}', minLength: 5000);
      if (html.isEmpty) {
        _log('[专题] ${task.name} 第 ${task.page} 页 ✗ 取页失败');
        _pageDone(ok: false);
        return;
      }
      var n = 0;
      for (final topic in parseWhosTopics(html)) {
        await store.append('topics.jsonl', {
          ...topic.toJson(),
          'cat': task.name,
          'page': task.page,
        });
        n++;
      }
      _log('[专题] ${task.name} 第 ${task.page} 页 ✓ $n 个专题');
      _pageDone(ok: true);
    });
    // 专题详情（视频清单）：已爬专题里还没取过详情的逐个
    // 补——旧脚本把详情塞在列表任务里、失败即丢，本实现分
    // 开记账，失败下轮补（报告注明）。
    if (_cancelled) return;
    final allTopics = await store.readAll('topics.jsonl');
    final topicDone = {
      for (final r in await store.readAll('topic_done.jsonl'))
        '${r['topic_id']}',
    };
    final detailTasks = [
      for (final t in allTopics)
        if (!topicDone.contains('${t['topic_id']}')) t,
    ];
    if (detailTasks.isNotEmpty) {
      _beginStage('专题详情', detailTasks.length + topicDone.length);
      _stageDone = topicDone.length;
      _pagesDone += _stageDone;
      _report();
      await _runPages(detailTasks, (topic) async {
        final id = '${topic['topic_id']}';
        final html = await fetcher(
          'https://whos.tv/topics/details/$id',
          minLength: 5000,
        );
        if (html.isEmpty) {
          _log('[专题详情] $id ✗ 取页失败');
          _pageDone(ok: false);
          return;
        }
        final codes = parseWhosTopicVideoCodes(html);
        for (final code in codes) {
          await store.append('topic_videos.jsonl', {
            'topic_id': id,
            'code': code,
          });
        }
        await store.append('topic_done.jsonl', {'topic_id': id});
        _log('[专题详情] 《${topic['title']}》 ✓ ${codes.length} 部');
        _pageDone(ok: true);
      });
    }
  }

  // ---------- 阶段 5：演员索引 ----------

  /// 演员索引总页数：取第一页发现（规格 5.4）；第一页取
  /// 不到回 null——整轮演员线放弃，不拿兜底页数硬爬。
  Future<int?> _actressIndexTotal() async {
    final html = await fetcher('https://whos.tv/actresses', minLength: 5000);
    if (html.isEmpty) return null;
    return maxPageOf(html, r'href="/actresses/page-(\d+)"');
  }

  Future<bool> _stageActressIndex() async {
    final total = await _actressIndexTotal();
    if (total == null) {
      _log('[演员索引] 第 1 页 ✗ 取页失败——本轮演员线放弃（下轮再来）');
      _failedPages++;
      return false;
    }
    final pages = pageRange(
      start: settings.actressIndexStartPage,
      limit: settings.actressIndexPageLimit,
      total: total,
    );
    final records = await store.readAll('actress_index.jsonl');
    final donePages = {for (final r in records) (r['page'] as num?)?.toInt()};
    final todo = [
      for (final p in pages)
        if (!donePages.contains(p)) p,
    ];
    _beginStage('演员索引', pages.length, planKey: 'actressIndex');
    _stageDone = pages.length - todo.length;
    _pagesDone += _stageDone;
    _report();
    await _runPages(todo, (page) async {
      final url = page == 1
          ? 'https://whos.tv/actresses'
          : 'https://whos.tv/actresses/page-$page';
      final html = await fetcher(url, minLength: 5000);
      if (html.isEmpty) {
        _log('[演员索引] 第 $page 页 ✗ 取页失败');
        _pageDone(ok: false);
        return;
      }
      final entries = parseWhosActressIndexPage(html);
      for (final entry in entries) {
        await store.append('actress_index.jsonl', {
          ...entry.toJson(),
          'page': page,
        });
      }
      _log('[演员索引] 第 $page 页 ✓ ${entries.length} 人');
      _pageDone(ok: true);
    });
    return true;
  }

  // ---------- 阶段 6：演员页（映射；按女优模式兼采卡片） ----------

  Future<void> _stageActressPages({required bool singleActress}) async {
    final List<WhosActressEntry> entries;
    if (singleActress) {
      final name = settings.actressName.trim();
      if (name.isEmpty) {
        _log('[演员页] 没填女优名，跳过');
        return;
      }
      entries = [WhosActressEntry(name: name, count: 0, pic: '')];
    } else {
      final records = await store.readAll('actress_index.jsonl');
      final byName = <String, WhosActressEntry>{};
      for (final r in records) {
        final entry = WhosActressEntry.fromJson(r);
        byName.putIfAbsent(entry.name, () => entry);
      }
      entries = byName.values.toList();
    }
    // 素人排队尾（规格 11.3）。
    entries.sort((a, b) {
      if (a.name == '素人') return 1;
      if (b.name == '素人') return -1;
      return 0;
    });
    final done = {
      for (final r in await store.readAll('actress_done.jsonl'))
        '${r['actress']}|${(r['page'] as num?)?.toInt()}',
    };
    final tasks = <({WhosActressEntry entry, int page, int pages})>[];
    var totalPages = 0;
    for (final entry in entries) {
      var pages = entry.pageCount;
      if (settings.actressPageLimit > 0 && pages > settings.actressPageLimit) {
        pages = settings.actressPageLimit;
      }
      totalPages += pages;
      for (var page = 1; page <= pages; page++) {
        if (!done.contains('${entry.name}|$page')) {
          tasks.add((entry: entry, page: page, pages: pages));
        }
      }
    }
    _beginStage(
      singleActress ? '演员页（${settings.actressName}）' : '演员页',
      totalPages,
    );
    _stageDone = totalPages - tasks.length;
    _pagesDone += _stageDone;
    _report();
    await _runPages(tasks, (task) async {
      final enc = Uri.encodeComponent(task.entry.name);
      final url = task.page == 1
          ? 'https://whos.tv/actresses/$enc'
          : 'https://whos.tv/actresses/$enc/page-${task.page}';
      final html = await fetcher(url, minLength: 5000);
      if (html.isEmpty) {
        _log('[演员页] ${task.entry.name} 第 ${task.page} 页 ✗ 取页失败');
        _pageDone(ok: false);
        return;
      }
      if (RegExp(r'男优|男演员|/actors/').hasMatch(html)) {
        // 男优扫描（规格 5.4）：命中只记账，演员页基本没有
        // 男优数据，不进库。
        await store.append('actress_male_hits.jsonl', {
          'actress': task.entry.name,
          'page': task.page,
        });
      }
      final codes = parseWhosActressPageCodes(html);
      for (final code in codes) {
        await store.append('actress_pairs.jsonl', {
          'actress': task.entry.name,
          'code': code,
        });
      }
      await store.append('actress_done.jsonl', {
        'actress': task.entry.name,
        'page': task.page,
        'n': codes.length,
      });
      if (singleActress) {
        // 按女优模式：演员页卡片就是她的作品来源。
        for (final card in parseWhosVideoCards(html)) {
          await store.append('actress_videos.jsonl', {
            ...card.toJson(),
            'actress': task.entry.name,
            'page': task.page,
          });
        }
      }
      _log(
        '[演员页] ${task.entry.name} 第 ${task.page}/${task.pages} 页 '
        '✓ ${codes.length} 个番号',
      );
      _pageDone(ok: true);
    });
  }

  // ---------- 阶段 7：详情补全 ----------

  Future<void> _stageDetails() async {
    final codes = <String>{};
    for (final r in await store.readAll('videos.jsonl')) {
      codes.add('${r['code']}');
    }
    for (final r in await store.readAll('frames.jsonl')) {
      final code = '${r['code'] ?? ''}';
      if (code.isNotEmpty) codes.add(code);
    }
    for (final r in await store.readAll('topic_videos.jsonl')) {
      codes.add('${r['code']}');
    }
    for (final r in await store.readAll('ranking.jsonl')) {
      final code = '${r['code'] ?? ''}';
      if (code.isNotEmpty) codes.add(code);
    }
    final detailRecords = await store.readAll('details.jsonl');
    final done = {for (final r in detailRecords) '${r['code']}'};
    final cardByCode = <String, WhosVideoCard>{};
    for (final r in await store.readAll('videos.jsonl')) {
      final card = WhosVideoCard.fromJson(r);
      cardByCode.putIfAbsent(card.code, () => card);
    }
    final todo = [
      for (final code in codes)
        if (!done.contains(code)) code,
    ];
    _beginStage('详情补全', codes.length);
    _stageDone = codes.length - todo.length;
    _pagesDone += _stageDone;
    _report();
    await _runPages(todo, (code) async {
      final html = await fetcher(
        'https://whos.tv/videos/$code',
        minLength: 5000,
      );
      if (html.isEmpty) {
        _log('[详情] $code ✗ 取页失败');
        _pageDone(ok: false);
        return;
      }
      final card = cardByCode[code];
      final detail = parseWhosVideoDetail(
        html,
        code: code,
        fallbackTitle: card?.title ?? '',
        fallbackPic: card?.pic ?? '',
      );
      if (detail.play.isEmpty) {
        // 旧口径：详情页没找到播放地址算没取成，不记完成。
        _log('[详情] $code ✗ 页面里没找到播放地址（不记完成）');
        _pageDone(ok: false);
        return;
      }
      await store.append('details.jsonl', detail.toJson());
      _log(
        '[详情] $code ✓ ${detail.date.isEmpty ? '无日期' : detail.date}'
        ' 标签 ${detail.tags.length} 个',
      );
      _pageDone(ok: true);
    });
  }

  /// 阶段边界的增量并入（2026-12-05 用户令：爬到数据自动
  /// 实时后台保存）：一个阶段爬完就把已暂存的记录并进累积
  /// 库 .db（中途笔不重导 .sql，收尾那笔照旧全导），用户
  /// 中途去演员库就能看到这一阶段的成果。并入失败只记日
  /// 志、不杀爬取——收尾会再并一次（并入按同步规则幂等，
  /// 重并无副作用）。已取消时不在这里并（收尾笔统一处理）。
  Future<void> _mergeMidRun() async {
    if (_cancelled) return;
    // 本轮一页都没取到时不许抢先建库：零取回有专门的中文
    // 失败口径（翻墙线提示），且「不建库」是断点账的既有约
    // 定——空库文件先落了盘会把这两件都破坏。断点账里有旧
    // 记录时收尾并入自会处理，中途笔只管本轮新取到的数据。
    if (_fetchedPages == 0) return;
    try {
      final merged = await _buildAndMerge(exportSql: false);
      _log(
        '已实时写入库：库里现有作品 ${merged.videos} 部、'
        '演员 ${merged.actresses} 位（现在去演员库就能看到）',
      );
    } catch (e) {
      _log('这次实时写入没成（不影响继续爬，收尾会再并一次）：$e');
    }
  }

  // ---------- 阶段 8：并入累积库 ----------

  // 注：主表不带 WITHOUT ROWID——现行 .sql 导出器按 rowid
  // 分页读表，WITHOUT ROWID 表会让导出断链；瘦身格式门只
  // 查表与列、不查 rowid 形态，去掉不影响当外置库用。
  static const _ddl = whosCrawlDdl;

  String _cateIdFor(String actressName) =>
      'whos_${md5.convert(utf8.encode(actressName)).toString().substring(0, 24)}';

  Future<({int videos, int actresses, int links})> _buildAndMerge({
    bool exportSql = true,
  }) async {
    final stagingPath = '$saveDir/.whos_library_building.db';
    final targetPath = '$saveDir/$whosLibraryBaseName.db';
    final staging = File(stagingPath);
    if (await staging.exists()) await staging.delete();
    final target = File(targetPath);
    if (await target.exists()) {
      await target.copy(stagingPath);
    }
    final db = await dbOpener(stagingPath);
    try {
      for (final ddl in _ddl) {
        await db.execute(ddl);
      }
      final now = DateTime.now();
      final version =
          'whos${now.year}${now.month.toString().padLeft(2, '0')}${now.day.toString().padLeft(2, '0')}';
      await db.execute(
        'INSERT OR REPLACE INTO schema_meta(key, value) VALUES(?, ?)',
        ['format', 'actress_library_slim'],
      );
      await db.execute(
        'INSERT OR REPLACE INTO schema_meta(key, value) VALUES(?, ?)',
        ['library_version', version],
      );

      // ---- 作品（列表 + 按女优卡片） ----
      final cards = <String, WhosVideoCard>{};
      for (final r in await store.readAll('videos.jsonl')) {
        final card = WhosVideoCard.fromJson(r);
        cards.putIfAbsent(card.code, () => card);
      }
      for (final r in await store.readAll('actress_videos.jsonl')) {
        final card = WhosVideoCard.fromJson(r);
        cards.putIfAbsent(card.code, () => card);
      }
      final details = <String, WhosVideoDetail>{};
      for (final r in await store.readAll('details.jsonl')) {
        final detail = WhosVideoDetail.fromJson(r);
        details[detail.code] = detail;
        cards.putIfAbsent(
          detail.code,
          () => WhosVideoCard(
            code: detail.code,
            title: detail.title,
            pic: detail.pic,
            hash: '',
          ),
        );
      }
      var mergedVideos = 0;
      await db.transaction((txn) async {
        final batch = txn.batch();
        for (final card in cards.values) {
          final vodId = whosVodId(card.code);
          final detail = details[card.code];
          final m3u8 = card.hash.isNotEmpty
              ? whosPlayUrl(card.hash)
              : (detail?.play ?? '');
          if (m3u8.isEmpty) continue;
          final title = (detail != null && detail.title.isNotEmpty)
              ? detail.title
              : card.title;
          final pic = (detail != null && detail.pic.isNotEmpty)
              ? detail.pic
              : card.pic;
          final tags = detail == null ? '' : detail.tags.join('|');
          final existing = await txn.query(
            'videos',
            where: 'vod_id = ?',
            whereArgs: [vodId],
          );
          if (existing.isEmpty) {
            batch.insert('videos', {
              'vod_id': vodId,
              'title': title,
              'pic_url': pic,
              'category': '日本AV',
              'tags': tags,
              'stills': null,
            });
            batch.insert('video_play_urls', {
              'vod_id': vodId,
              'play_url': m3u8,
              'play_from': 'whos',
            });
            mergedVideos++;
          } else {
            // 同步规则：番号+播放链接都同才跳过；任一字段
            // 不同更新替换那一条。
            final urls = await txn.query(
              'video_play_urls',
              where: 'vod_id = ?',
              whereArgs: [vodId],
            );
            final sameUrl = urls.any((u) => u['play_url'] == m3u8);
            final row = existing.first;
            final sameFields =
                row['title'] == title &&
                row['pic_url'] == pic &&
                (row['tags'] ?? '') == tags;
            if (!sameUrl || !sameFields) {
              batch.update(
                'videos',
                {'title': title, 'pic_url': pic, 'tags': tags},
                where: 'vod_id = ?',
                whereArgs: [vodId],
              );
              batch.delete(
                'video_play_urls',
                where: 'vod_id = ? AND play_from = ?',
                whereArgs: [vodId, 'whos'],
              );
              batch.insert('video_play_urls', {
                'vod_id': vodId,
                'play_url': m3u8,
                'play_from': 'whos',
              });
              mergedVideos++;
            }
          }
          if (detail != null) {
            batch.insert('whos_video_detail', {
              'vod_id': vodId,
              'code': detail.code,
              'pubdate': detail.date,
              'year': detail.year,
              'rating': detail.rating.isNotEmpty ? detail.rating : card.rating,
              'duration': detail.duration,
            }, conflictAlgorithm: ConflictAlgorithm.replace);
            for (final tag in detail.tags) {
              batch.insert('tags', {
                'tag_name': tag,
              }, conflictAlgorithm: ConflictAlgorithm.ignore);
            }
          } else if (card.rating.isNotEmpty) {
            // 评分在列表卡上（规格 5.3）：没爬到详情页时先
            // 把卡上的评分落进详情表，详情爬到再整行替换。
            batch.insert('whos_video_detail', {
              'vod_id': vodId,
              'code': card.code,
              'pubdate': '',
              'year': '',
              'rating': card.rating,
              'duration': '',
            }, conflictAlgorithm: ConflictAlgorithm.replace);
          }
        }
        await batch.commit(noResult: true);
      });

      // ---- 演员与关联 ----
      final actressNames = <String, String>{}; // name -> pic
      for (final r in await store.readAll('actress_index.jsonl')) {
        final entry = WhosActressEntry.fromJson(r);
        if (entry.pic.isNotEmpty) actressNames[entry.name] = entry.pic;
        actressNames.putIfAbsent(entry.name, () => entry.pic);
      }
      for (final r in await store.readAll('ranking.jsonl')) {
        if (r['kind'] == 'actress') {
          final name = '${r['name']}';
          if (name.isNotEmpty) {
            actressNames.putIfAbsent(name, () => '${r['pic'] ?? ''}');
          }
        }
      }
      await db.transaction((txn) async {
        final batch = txn.batch();
        for (final entry in actressNames.entries) {
          batch.insert('actresses', {
            'cate_id': _cateIdFor(entry.key),
            'name': entry.key,
            'avatar': entry.value,
            'sex': null,
          }, conflictAlgorithm: ConflictAlgorithm.ignore);
          if (entry.value.isNotEmpty) {
            batch.update(
              'actresses',
              {'avatar': entry.value},
              where: 'cate_id = ? AND (avatar IS NULL OR avatar = \'\')',
              whereArgs: [_cateIdFor(entry.key)],
            );
          }
        }
        for (final r in await store.readAll('actress_index.jsonl')) {
          final entry = WhosActressEntry.fromJson(r);
          batch.insert('whos_actress_extra', {
            'name': entry.name,
            'works': entry.count,
            'rating': '',
          }, conflictAlgorithm: ConflictAlgorithm.replace);
        }
        // 演员榜卡片带评分/作品数：补进 extra（索引那行已
        // 先落，评分只在非空时覆盖）。
        for (final r in await store.readAll('ranking.jsonl')) {
          if (r['kind'] != 'actress') continue;
          final name = '${r['name']}';
          if (name.isEmpty) continue;
          batch.insert('whos_actress_extra', {
            'name': name,
            'works': (r['works'] as num?)?.toInt() ?? 0,
            'rating': '${r['rating'] ?? ''}',
          }, conflictAlgorithm: ConflictAlgorithm.ignore);
          final rating = '${r['rating'] ?? ''}';
          if (rating.isNotEmpty) {
            batch.update(
              'whos_actress_extra',
              {'rating': rating},
              where: 'name = ?',
              whereArgs: [name],
            );
          }
        }
        await batch.commit(noResult: true);
      });
      // 番号↔演员关联。
      await db.transaction((txn) async {
        final batch = txn.batch();
        for (final r in await store.readAll('actress_pairs.jsonl')) {
          final code = '${r['code']}';
          final actress = '${r['actress']}';
          if (code.isEmpty || actress.isEmpty) continue;
          batch.insert('actresses', {
            'cate_id': _cateIdFor(actress),
            'name': actress,
            'avatar': actressNames[actress] ?? '',
            'sex': null,
          }, conflictAlgorithm: ConflictAlgorithm.ignore);
          batch.insert('video_actress', {
            'vod_id': whosVodId(code),
            'cate_id': _cateIdFor(actress),
          }, conflictAlgorithm: ConflictAlgorithm.ignore);
        }
        await batch.commit(noResult: true);
      });

      // ---- 排行榜（本轮爬到的子榜/周期整段替换快照） ----
      final rankingRecords = await store.readAll('ranking.jsonl');
      final rankingKeys = {
        for (final r in rankingRecords) '${r['sub']}|${r['period']}',
      };
      await db.transaction((txn) async {
        final batch = txn.batch();
        for (final key in rankingKeys) {
          final parts = key.split('|');
          batch.delete(
            'whos_ranking',
            where: 'sub = ? AND period = ?',
            whereArgs: parts,
          );
        }
        for (final r in rankingRecords) {
          batch.insert('whos_ranking', {
            'sub': r['sub'],
            'period': r['period'],
            'rank_no': r['rank_no'],
            'kind': r['kind'],
            'code': r['code'],
            'name': r['name'],
            'pic': r['pic'],
            'frame_id': r['frame_id'],
          }, conflictAlgorithm: ConflictAlgorithm.replace);
        }
        await batch.commit(noResult: true);
      });

      // ---- 帧与维度标签 ----
      await db.transaction((txn) async {
        final batch = txn.batch();
        for (final r in await store.readAll('frames.jsonl')) {
          final frame = WhosFrame.fromJson(r);
          batch.insert('whos_frames', {
            'frame_id': frame.frameId,
            'dim_slug': r['dim_slug'],
            'dim': r['dim'],
            'img': frame.img,
            'time_sec': frame.timeSec,
            'caption': frame.caption,
            'code': frame.code,
          }, conflictAlgorithm: ConflictAlgorithm.replace);
        }
        for (final r in await store.readAll('frames_dims.jsonl')) {
          final slug = '${r['slug']}';
          batch.delete(
            'whos_frame_tags',
            where: 'dim_slug = ?',
            whereArgs: [slug],
          );
          for (final tag in (r['tags'] as List? ?? const [])) {
            batch.insert('whos_frame_tags', {
              'dim_slug': slug,
              'tag_name': '$tag',
            }, conflictAlgorithm: ConflictAlgorithm.ignore);
          }
        }
        await batch.commit(noResult: true);
      });

      // ---- 专题 ----
      await db.transaction((txn) async {
        final batch = txn.batch();
        for (final r in await store.readAll('topics.jsonl')) {
          final topic = WhosTopic.fromJson(r);
          batch.insert('whos_topics', {
            'topic_id': topic.topicId,
            'category': r['cat'],
            'title': topic.title,
            'pic': topic.pic,
          }, conflictAlgorithm: ConflictAlgorithm.replace);
        }
        for (final r in await store.readAll('topic_videos.jsonl')) {
          batch.insert('whos_topic_videos', {
            'topic_id': r['topic_id'],
            'code': r['code'],
          }, conflictAlgorithm: ConflictAlgorithm.ignore);
        }
        await batch.commit(noResult: true);
      });

      final counts = await db.rawQuery(
        'SELECT (SELECT COUNT(*) FROM videos) AS v, '
        '(SELECT COUNT(*) FROM actresses) AS a, '
        '(SELECT COUNT(*) FROM video_actress) AS l',
      );
      final result = (
        videos: (counts.first['v'] as num).toInt(),
        actresses: (counts.first['a'] as num).toInt(),
        links: (counts.first['l'] as num).toInt(),
      );
      await db.close();

      await finalizeCrawlLibraryFile(
        saveDir: saveDir,
        dbOpener: dbOpener,
        exportSql: exportSql,
      );
      _log('已并入累积库：$targetPath（本轮处理作品 $mergedVideos 部）');
      return result;
    } catch (e) {
      try {
        await db.close();
      } catch (_) {}
      rethrow;
    }
  }
}

/// 并入中的 staging 库文件名（各站跑批器共用同一个：同一
/// 时刻 ImportJobService 只跑一个任务，不会相撞）。
const crawlLibraryStagingName = '.whos_library_building.db';

/// 累积库收尾（whos 与苹果CMS 跑批器共用）：staging 换名
/// 落位成正式库（旧文件先改 .bak、新文件顶上、再删 .bak，
/// 中途被杀也至少留一份完整的），再把 .sql 按同库重导同
/// 一个文件（先写 .tmp 再换名）。导出器是通用导表，库里
/// 全部表（女优库主表/whos 扩展表/站点分区表）都进 .sql。
///
/// [exportSql] 关掉时只落 .db、不重导 .sql：爬取中途的增
/// 量并入笔用（2026-12-05 实时入庫令）——.sql 是整库重导、
/// 中途反复导纯属白耗，收尾那一笔照旧导全。
Future<void> finalizeCrawlLibraryFile({
  required String saveDir,
  required WhosDbOpener dbOpener,
  bool exportSql = true,
}) async {
  final stagingPath = '$saveDir/$crawlLibraryStagingName';
  final targetPath = '$saveDir/$whosLibraryBaseName.db';
  final staging = File(stagingPath);
  final target = File(targetPath);
  final bak = File('$targetPath.bak');
  if (await bak.exists()) await bak.delete();
  if (await target.exists()) await target.rename(bak.path);
  await staging.rename(targetPath);
  if (await bak.exists()) await bak.delete();

  if (!exportSql) return;
  final sqlTmp = File('$saveDir/$whosLibraryBaseName.sql.tmp');
  if (await sqlTmp.exists()) await sqlTmp.delete();
  final readDb = await dbOpener(targetPath, readOnly: true);
  try {
    final exporter = ActressDbExporter();
    final exported = await exporter.exportSql(
      store: SqfliteActressExportStore(readDb),
      outPath: sqlTmp.path,
      compressed: false,
    );
    if (!exported.ok) {
      throw StateError(exported.error ?? '.sql 导出失败');
    }
  } finally {
    await readDb.close();
  }
  final sqlTarget = File('$saveDir/$whosLibraryBaseName.sql');
  if (await sqlTarget.exists()) await sqlTarget.delete();
  await sqlTmp.rename(sqlTarget.path);
}

/// 窗口侧的暂停把手：指向当前正在跑的爬取跑批器（whos
/// 或苹果CMS，两台同实现 [PausableCrawlRunner]；各自的
/// 任务发起处在任务在跑期间登记、跑完摘除）。窗口按钮行
/// 经此暂停/继续；没有爬取任务在跑时调用空转。同一时刻
/// ImportJobService 只跑一个任务，不会登记错位。
class WhosCrawlPauseControl {
  WhosCrawlPauseControl._();

  static PausableCrawlRunner? _runner;

  static void attach(PausableCrawlRunner runner) => _runner = runner;

  static void detach(PausableCrawlRunner runner) {
    if (identical(_runner, runner)) _runner = null;
  }

  static bool get isPaused => _runner?.isPaused ?? false;

  static void pause() => _runner?.pause();

  static void resume() => _runner?.resume();

  /// 取消时放行闸口（与 ImportJobService 的 cancelListener
  /// 接线双保险：窗口取消钮走服务取消、闸在那边放行）。
  static void releaseGate() => _runner?.releasePauseGate();
}

/// 一键爬取任务发起（挂 ImportJobService，与数据库导入共
/// 用同一台后台任务机：已有任务在跑时 start 回 false）。
/// 按设置里的站点分发：whos 走专用跑批器，苹果CMS 站走
/// 通用跑批器——同一个任务名、同一本状态与日志。
class WhosCrawlJob {
  WhosCrawlJob._();

  static Future<bool> start({
    required WhosCrawlSettings settings,
    ImportJobService? jobService,
    WhosPageFetcher? fetcher,
    WhosDbOpener? dbOpener,
    Future<Directory> Function()? supportDirectoryProvider,
  }) async {
    final service = jobService ?? ImportJobService.instance;
    final saveDir = await WhosCrawlSettingsStore.effectiveSaveDir(settings);
    final support =
        await (supportDirectoryProvider ?? getApplicationSupportDirectory)();
    final store = WhosCrawlStore(
      Directory('${support.path}/whos_crawl/${settings.scopeId}'),
    );
    final runner = WhosCrawlRunner(
      settings: settings,
      saveDir: saveDir,
      store: store,
      fetcher: fetcher,
      dbOpener: dbOpener,
      // 并发线程数以设置为准（钳制在设置层 effectiveThreadCount）。
      workerCount: settings.effectiveThreadCount,
    );
    // 暂停把手与取消放行接线（任务在跑期间有效、跑完摘
    // 除）：窗口按钮行经 WhosCrawlPauseControl 暂停/继续；
    // 取消的入口不止窗口（管理页也能取消同一个任务），统
    // 一经 ImportJobService.cancel()——它置完标志会同步调
    // cancelListener，闸先放行、工人醒过来才看得见取消标
    // 志退得出，不会停在闸口挂死。
    WhosCrawlPauseControl.attach(runner);
    service.cancelListener = runner.releasePauseGate;
    try {
      return await service.start(
        sourceName: whosCrawlJobName,
        runner: runner.run,
        // 前台服务文案随承载方走：爬取不顶导入的名义。
        foregroundStartText: '正在爬取：$whosCrawlJobName',
        foregroundDoneText: '爬取完成',
        foregroundFailText: '爬取失败',
      );
    } finally {
      WhosCrawlPauseControl.detach(runner);
      if (service.cancelListener == runner.releasePauseGate) {
        service.cancelListener = null;
      }
    }
  }
}
