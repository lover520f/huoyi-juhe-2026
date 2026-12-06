import 'dart:async';
import 'dart:io';

import 'package:path_provider/path_provider.dart';
import 'package:sqflite/sqflite.dart';

import 'crawl_site.dart';
import 'import_job_service.dart';
import 'whos_crawl.dart';
import 'whos_crawl_service.dart';

/// 苹果CMS 资源站的一键爬取跑批器（2026-12-03 23:22 用户
/// 令：一键爬取不写死 whos、可选站点）。与 whos 跑批器共
/// 用同一台后台任务机（ImportJobService）、同一本状态
/// （whosCrawlStatus）、同一个日志总线、同一个累积库文
/// 件——但数据落**站点分区表**（site_*，带站点归属），绝
/// 不混进女优库的作品/演员表。
///
/// 阶段：探活（对所选条目自带地址判定标准接口，探不到
/// 不许硬爬）→ 分类清单 → 列表（整站或按分类，页数设置
/// 同 whos 口径）→ 详情（逐条取播放线路）→ 并入分区。
/// 断点账与 whos 同制式：JSONL 逐页/逐条追加、取到才记，
/// 作用域由设置（含站点维度）决定。
///
/// 并发与暂停与 whos 同一套成法（2026-12-05 补齐，此前
/// 写死 2 路、无暂停闸）：工人路数吃同一个设置的
/// threadCount（[WhosCrawlSettings.effectiveThreadCount]，
/// 任务发起处传入），暂停走 Completer 闸（手头页处理完
/// 停住、取消先放行闸防挂死），窗口把手共用
/// [WhosCrawlPauseControl]。

/// 站点分区表（与女优库主表、whos 扩展表并列在同一个累
/// 积库文件里；导出器通用导表，.sql 同步包含）。
const siteCrawlDdl = <String>[
  'CREATE TABLE IF NOT EXISTS site_categories(site_id TEXT NOT NULL, type_id INTEGER NOT NULL, type_name TEXT, PRIMARY KEY(site_id, type_id))',
  'CREATE TABLE IF NOT EXISTS site_videos(site_id TEXT NOT NULL, vod_id INTEGER NOT NULL, title TEXT, pic_url TEXT, category TEXT, type_id INTEGER, remarks TEXT, year TEXT, area TEXT, blurb TEXT, actor TEXT, director TEXT, PRIMARY KEY(site_id, vod_id))',
  'CREATE INDEX IF NOT EXISTS idx_site_videos_site ON site_videos(site_id)',
  'CREATE TABLE IF NOT EXISTS site_play_urls(site_id TEXT NOT NULL, vod_id INTEGER NOT NULL, play_from TEXT NOT NULL, ep_name TEXT, play_url TEXT NOT NULL, PRIMARY KEY(site_id, vod_id, play_from, play_url))',
];

Future<Database> _defaultDbOpener(String path, {bool readOnly = false}) =>
    openDatabase(path, readOnly: readOnly, singleInstance: false);

class MaccmsCrawlRunner implements PausableCrawlRunner {
  MaccmsCrawlRunner({
    required this.entry,
    required this.settings,
    required this.saveDir,
    required this.store,
    MaccmsFetcher? fetcher,
    WhosDbOpener? dbOpener,
    void Function(String line)? logger,
    this.workerCount = 2,
    this.probeCandidateTimeout = const Duration(seconds: 25),
    this.probeBudget = const Duration(seconds: 60),
  }) : dbOpener = dbOpener ?? _defaultDbOpener,
       _logger = logger {
    if (fetcher != null) {
      this.fetcher = fetcher;
    } else {
      // 生产取页器：逐次尝试经 _log 如实进日志框（对齐
      // whos 跑批器接线）——取不到不许静默重试；探活走
      // 它的单次尝试探活口（见 _probeFetcher）。
      final http = HttpMaccmsFetcher();
      http.onAttemptLog = _log;
      _httpFetcher = http;
      this.fetcher = http.call;
    }
  }

  final CrawlSiteEntry entry;
  final WhosCrawlSettings settings;
  final String saveDir;
  final WhosCrawlStore store;
  late final MaccmsFetcher fetcher;

  /// 默认取页器本体（注入假取页器时为 null）：探活要走
  /// 它的单次尝试口、失败原因也从它身上读。
  HttpMaccmsFetcher? _httpFetcher;

  /// 探活单候选限时与总预算：坏网络下取页器假死时，探
  /// 活必在预算内收口给中文结论（生产口径 25 秒/60 秒；
  /// 测试可调小）。
  final Duration probeCandidateTimeout;
  final Duration probeBudget;

  /// 探活取页：默认取页器走单次尝试的探活口（不叠重
  /// 试），注入的取页器走原口；单候选限时与总预算由
  /// [probeMaccmsApiDetailed] 在未来层封顶，哪边假死都
  /// 收得住。
  MaccmsFetcher get _probeFetcher => _httpFetcher?.probeCall ?? fetcher;
  final WhosDbOpener dbOpener;
  final void Function(String line)? _logger;

  /// 同时取页的工人路数（并发线程数）：任务发起处
  /// （[startSiteCrawlJob]）以设置里的 effectiveThreadCount
  /// 传入为准——与 whos 吃同一个设置；这里的构造默认 2
  /// 只是直接构造（测试/兜底）时的旧口径。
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
  String _apiBase = '';

  bool get _cancelled => _isCancelled?.call() ?? false;

  // ---------- 暂停闸（与 whos 跑批器同一套成法） ----------
  // 暂停＝手头这一页处理完停在闸口、不取新页；任务本体
  // 与进度都在，点「继续」原地接着爬。与「取消」的区别：
  // 暂停不收工、不落终局。闸靠 Completer 放行，不用定时
  // 器；取消必须先放行闸（见 [releasePauseGate] 与
  // ImportJobService.cancelListener 的接线），不然工人停
  // 在闸上、看不见取消标志挂死。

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
      jobLabel: entry.name,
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
        kind: 'site',
        phaseLabel: _stageLabel,
        statements: _pagesDone,
        fraction: fraction,
      ),
    );
  }

  void _beginStage(String label, int total) {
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

  /// 并发取页（[workerCount] 路）：取消后不再发新页；暂
  /// 停时手头页处理完停在闸口、不取新页（见
  /// _waitWhilePaused）。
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
      '开始爬取（站点：${entry.name}，模式：${_modeLabel()}，'
      '并发 $workerCount 线程，作用域 ${settings.scopeId}）',
    );
    try {
      // ---- 探活：对条目自带地址判定标准接口 ----
      // 预算收口（2026-12-05 假死修复）：逐候选打日志、
      // 单候选限时、总预算到点必给中文结论——取页器在手
      // 机网络下假死时，不再对着静止的「正在探活」干等。
      _stageLabel = '正在探活';
      _report();
      final probe = await probeMaccmsApiDetailed(
        _probeFetcher,
        entry.baseUrl,
        candidateTimeout: probeCandidateTimeout,
        budget: probeBudget,
        log: _log,
      );
      if (probe.apiBase == null) {
        if (probe.sawBody) {
          return ImportJobOutcome(
            ok: false,
            error:
                '暂不支持这个站的爬法：${entry.name} 没探到标准苹果CMS接口。'
                '清单里的站都是已有爬法的站，这个站的接口形态不一样，先不爬它。',
          );
        }
        _log('[探活] ${entry.name} 没连上');
        return ImportJobOutcome(
          ok: false,
          error:
              '没连上 ${entry.name}（网络问题或站点暂时不可用）。'
              '请确认网络正常后重新开始；已爬的部分都记着账，下次会接着爬。',
        );
      }
      _apiBase = probe.apiBase!;
      _log('[探活] ${entry.name} ✓ 标准苹果CMS接口（$_apiBase）');

      final cats = await _stageCategories();
      if (cats == null) {
        return const ImportJobOutcome(
          ok: false,
          error: '分类清单没取到（网络问题），下次开始会自动补爬。',
        );
      }
      await _stageLists(cats);
      await _mergeMidRun(cats);
      await _stageDetails();
      await _mergeMidRun(cats);
      if (_fetchedPages == 0 && !_cancelled && !await _storeHasRecords()) {
        return ImportJobOutcome(
          ok: false,
          error:
              '${entry.name} 一页都没取到（网络问题）。'
              '请确认网络正常后重新开始；已爬的部分都记着账。',
        );
      }
      _beginStage('正在并入库', 1);
      final merged = await _buildAndMerge(cats);
      _pageDone(ok: true);
      final tail = _cancelled
          ? '已取消：爬到的已先并入库，下次可接着爬。'
          : (_failedPages > 0
                ? '有 $_failedPages 页没取到（网络问题），下次开始会自动补爬。'
                : '全部完成。');
      _log(
        '并入完成：${entry.name} 在库里现有作品 ${merged.videos} 部、'
        '播放地址 ${merged.urls} 条。$tail',
      );
      return ImportJobOutcome(
        ok: true,
        message: _cancelled
            ? '${entry.name} 爬取已取消：已爬到的先并入库了'
                  '（作品 ${merged.videos} 部），下次开始会接着爬'
            : '${entry.name} 爬取完成：作品 ${merged.videos} 部、'
                  '播放地址 ${merged.urls} 条'
                  '（库在 $saveDir/$whosLibraryBaseName.db 与 .sql）',
        needsRefresh: false,
      );
    } catch (e) {
      _log('爬取出错：$e');
      return ImportJobOutcome(ok: false, error: '爬取失败：$e');
    }
  }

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
    WhosCrawlMode.actress => '按分类',
  };

  /// 目标分类：整站全量 = 全部类别逐个爬（分类账更细、
  /// 断点更稳）；按分类 = 勾选的类别（空集 = 全部）。
  List<MaccmsCategory> _targetCats(List<MaccmsCategory> all) {
    if (settings.mode == WhosCrawlMode.category &&
        settings.siteCats.isNotEmpty) {
      return [
        for (final cat in all)
          if (settings.siteCats.contains('${cat.typeId}')) cat,
      ];
    }
    return all;
  }

  // ---------- 阶段：分类清单 ----------

  Future<List<MaccmsCategory>?> _stageCategories() async {
    final stored = await store.readAll('site_cats.jsonl');
    if (stored.isNotEmpty) {
      return [for (final r in stored) MaccmsCategory.fromJson(r)];
    }
    final body = await fetcher('$_apiBase?ac=list&pg=1');
    final reply = decodeMaccmsReply(body);
    if (reply == null) {
      _log('[分类] 清单没取到');
      return null;
    }
    final cats = parseMaccmsCategories(reply);
    for (final cat in cats) {
      await store.append('site_cats.jsonl', cat.toJson());
    }
    _log('[分类] ${entry.name} 共 ${cats.length} 个类别');
    return cats;
  }

  // ---------- 阶段：列表 ----------

  Future<void> _stageLists(List<MaccmsCategory> allCats) async {
    final cats = _targetCats(allCats);
    final records = await store.readAll('site_list.jsonl');
    final donePages = {
      for (final r in records)
        '${(r['cat'] as num?)?.toInt()}|${(r['page'] as num?)?.toInt()}',
    };
    // 每类的总页数：账里记过的发现值优先，否则先取第 1
    // 页发现（发现取页就是爬取，顺手入账、不重取）。
    final catPages = {
      for (final r in await store.readAll('site_cat_pages.jsonl'))
        (r['cat'] as num?)?.toInt(): (r['pages'] as num?)?.toInt(),
    };
    final tasks = <({MaccmsCategory cat, int page})>[];
    var totalPages = 0;
    for (final cat in cats) {
      var pages = catPages[cat.typeId];
      if (pages == null) {
        final body = await fetcher('$_apiBase?ac=list&t=${cat.typeId}&pg=1');
        final reply = decodeMaccmsReply(body);
        if (reply == null) {
          _log('[列表] ${cat.typeName} 第 1 页 ✗ 取页失败（整类下轮补）');
          _failedPages++;
          continue;
        }
        final parsed = parseMaccmsListPage(reply);
        pages = parsed.pageCount;
        await store.append('site_cat_pages.jsonl', {
          'cat': cat.typeId,
          'pages': pages,
        });
        await _appendListPage(cat, 1, parsed.items);
        donePages.add('${cat.typeId}|1');
        _fetchedPages++;
      }
      final range = pageRange(
        start: settings.videoStartPage,
        limit: settings.videoPageLimit,
        total: pages,
      );
      totalPages += range.length;
      for (final page in range) {
        if (!donePages.contains('${cat.typeId}|$page')) {
          tasks.add((cat: cat, page: page));
        }
      }
    }
    _pagesTotal = totalPages;
    _beginStage('列表（${entry.name}）', totalPages);
    _stageDone = totalPages - tasks.length;
    _pagesDone += _stageDone;
    _report();
    await _runPages(tasks, (task) async {
      final body = await fetcher(
        '$_apiBase?ac=list&t=${task.cat.typeId}&pg=${task.page}',
      );
      final reply = decodeMaccmsReply(body);
      if (reply == null) {
        _log('[列表] ${task.cat.typeName} 第 ${task.page} 页 ✗ 取页失败（不记完成，下轮补）');
        _pageDone(ok: false);
        return;
      }
      final parsed = parseMaccmsListPage(reply);
      await _appendListPage(task.cat, task.page, parsed.items);
      _log(
        '[列表] ${task.cat.typeName} 第 ${task.page} 页 ✓ ${parsed.items.length} 条',
      );
      _pageDone(ok: true);
    });
  }

  Future<void> _appendListPage(
    MaccmsCategory cat,
    int page,
    List<MaccmsListItem> items,
  ) async {
    for (final item in items) {
      await store.append('site_list.jsonl', {
        ...item.toJson(),
        'cat': cat.typeId,
        'page': page,
      });
    }
  }

  // ---------- 阶段：详情（播放线路） ----------

  Future<void> _stageDetails() async {
    final byId = <int, MaccmsListItem>{};
    for (final r in await store.readAll('site_list.jsonl')) {
      final item = MaccmsListItem.fromJson(r);
      if (item.vodId > 0) byId.putIfAbsent(item.vodId, () => item);
    }
    final done = {
      for (final r in await store.readAll('site_detail.jsonl'))
        (r['vod_id'] as num?)?.toInt(),
    };
    final todo = [
      for (final id in byId.keys)
        if (!done.contains(id)) id,
    ];
    if (byId.isEmpty) return;
    _pagesTotal += byId.length;
    _beginStage('详情（播放线路）', byId.length);
    _stageDone = byId.length - todo.length;
    _pagesDone += _stageDone;
    _report();
    await _runPages(todo, (id) async {
      final body = await fetcher('$_apiBase?ac=detail&ids=$id');
      final reply = decodeMaccmsReply(body);
      final details = reply == null
          ? const <MaccmsDetail>[]
          : parseMaccmsDetails(reply);
      final detail = details.where((d) => d.item.vodId == id).firstOrNull;
      if (detail == null) {
        _log('[详情] ${byId[id]?.name ?? id} ✗ 没取到（不记完成，下轮补）');
        _pageDone(ok: false);
        return;
      }
      await store.append('site_detail.jsonl', detail.toJson());
      final eps = detail.lines.fold(0, (a, l) => a + l.episodes.length);
      _log('[详情] 《${detail.item.name}》 ✓ ${detail.lines.length} 条线路 $eps 集');
      // 磁力逐条打进日志（2026-12-05 用户令：日志显示磁力
      // 就可以了）——线路里带 magnet: 的集一条一行，用户在
      // 爬取日志里直接能看见、能复制。
      for (final line in detail.lines) {
        for (final ep in line.episodes) {
          final url = ep.url.trim();
          if (url.toLowerCase().startsWith('magnet:')) {
            _log('[磁力] 《${detail.item.name}》 $url');
          }
        }
      }
      _pageDone(ok: true);
    });
  }

  /// 阶段边界的增量并入（2026-12-05 用户令：爬到数据自动
  /// 实时后台保存）：列表阶段、详情阶段各并一笔进累积库
  /// .db（中途笔不重导 .sql，收尾那笔照旧全导），爬着就
  /// 能在库里看到。并入失败只记日志、不杀爬取——收尾会再
  /// 并一次（并入按同步规则幂等）。已取消时不在这里并
  /// （收尾笔统一处理）。
  Future<void> _mergeMidRun(List<MaccmsCategory> cats) async {
    if (_cancelled) return;
    // 本轮一页都没取到时不许抢先建库（与 whos 跑批器同口
    // 径）：零取回有专门的中文失败口径，空库文件不许先落盘。
    if (_fetchedPages == 0) return;
    try {
      final merged = await _buildAndMerge(cats, exportSql: false);
      _log(
        '已实时写入库：${entry.name} 在库里现有作品 ${merged.videos} 部'
        '（现在就能看）',
      );
    } catch (e) {
      _log('这次实时写入没成（不影响继续爬，收尾会再并一次）：$e');
    }
  }

  // ---------- 阶段：并入分区 ----------

  Future<({int videos, int urls})> _buildAndMerge(
    List<MaccmsCategory> cats, {
    bool exportSql = true,
  }) async {
    final stagingPath = '$saveDir/$crawlLibraryStagingName';
    final targetPath = '$saveDir/$whosLibraryBaseName.db';
    final staging = File(stagingPath);
    if (await staging.exists()) await staging.delete();
    final target = File(targetPath);
    if (await target.exists()) {
      await target.copy(stagingPath);
    }
    final db = await dbOpener(stagingPath);
    try {
      // whos 区与站点区两套表都建齐：不管先爬哪家站，累
      // 积库文件永远是完整 slim 形态（主表空着也算在位）。
      for (final ddl in whosCrawlDdl) {
        await db.execute(ddl);
      }
      for (final ddl in siteCrawlDdl) {
        await db.execute(ddl);
      }
      final now = DateTime.now();
      final version =
          'whos${now.year}${now.month.toString().padLeft(2, '0')}${now.day.toString().padLeft(2, '0')}';
      await db.execute(
        'INSERT OR IGNORE INTO schema_meta(key, value) VALUES(?, ?)',
        ['format', 'actress_library_slim'],
      );
      await db.execute(
        'INSERT OR REPLACE INTO schema_meta(key, value) VALUES(?, ?)',
        ['library_version', version],
      );

      await db.transaction((txn) async {
        final batch = txn.batch();
        for (final cat in cats) {
          batch.insert('site_categories', {
            'site_id': entry.id,
            'type_id': cat.typeId,
            'type_name': cat.typeName,
          }, conflictAlgorithm: ConflictAlgorithm.replace);
        }
        await batch.commit(noResult: true);
      });

      // 作品：列表行打底、详情行补全（线路/简介/演员）。
      final items = <int, MaccmsListItem>{};
      for (final r in await store.readAll('site_list.jsonl')) {
        final item = MaccmsListItem.fromJson(r);
        if (item.vodId > 0) items.putIfAbsent(item.vodId, () => item);
      }
      final details = <int, MaccmsDetail>{};
      for (final r in await store.readAll('site_detail.jsonl')) {
        final detail = MaccmsDetail.fromJson(r);
        details[detail.item.vodId] = detail;
        items.putIfAbsent(detail.item.vodId, () => detail.item);
      }
      await db.transaction((txn) async {
        final batch = txn.batch();
        for (final item in items.values) {
          final detail = details[item.vodId];
          final title = (detail != null && detail.item.name.isNotEmpty)
              ? detail.item.name
              : item.name;
          final pic = (detail != null && detail.item.pic.isNotEmpty)
              ? detail.item.pic
              : item.pic;
          final category = (detail != null && detail.item.typeName.isNotEmpty)
              ? detail.item.typeName
              : item.typeName;
          final typeId = (detail != null && detail.item.typeId > 0)
              ? detail.item.typeId
              : item.typeId;
          final remarks = (detail != null && detail.item.remarks.isNotEmpty)
              ? detail.item.remarks
              : item.remarks;
          final year = (detail != null && detail.item.year.isNotEmpty)
              ? detail.item.year
              : item.year;
          final area = (detail != null && detail.item.area.isNotEmpty)
              ? detail.item.area
              : item.area;
          final existing = await txn.query(
            'site_videos',
            where: 'site_id = ? AND vod_id = ?',
            whereArgs: [entry.id, item.vodId],
          );
          if (existing.isEmpty) {
            batch.insert('site_videos', {
              'site_id': entry.id,
              'vod_id': item.vodId,
              'title': title,
              'pic_url': pic,
              'category': category,
              'type_id': typeId,
              'remarks': remarks,
              'year': year,
              'area': area,
              'blurb': detail?.blurb ?? '',
              'actor': detail?.actor ?? '',
              'director': detail?.director ?? '',
            });
          } else {
            // 同步规则（与 whos 同口径）：字段全同才跳过，
            // 任一不同更新替换那一条。
            final row = existing.first;
            final same =
                row['title'] == title &&
                row['pic_url'] == pic &&
                row['category'] == category &&
                row['remarks'] == remarks &&
                row['year'] == year &&
                row['area'] == area &&
                (detail == null ||
                    (row['blurb'] == detail.blurb &&
                        row['actor'] == detail.actor &&
                        row['director'] == detail.director));
            if (!same) {
              batch.update(
                'site_videos',
                {
                  'title': title,
                  'pic_url': pic,
                  'category': category,
                  'type_id': typeId,
                  'remarks': remarks,
                  'year': year,
                  'area': area,
                  if (detail != null) 'blurb': detail.blurb,
                  if (detail != null) 'actor': detail.actor,
                  if (detail != null) 'director': detail.director,
                },
                where: 'site_id = ? AND vod_id = ?',
                whereArgs: [entry.id, item.vodId],
              );
            }
          }
          // 播放线路：有详情才动这一部的线路（整部替换，
          // 线路集变了才真写）。
          if (detail != null) {
            final wanted = <String>{
              for (final line in detail.lines)
                for (final ep in line.episodes) '${line.from}\u0000${ep.url}',
            };
            final current = await txn.query(
              'site_play_urls',
              columns: ['play_from', 'play_url'],
              where: 'site_id = ? AND vod_id = ?',
              whereArgs: [entry.id, item.vodId],
            );
            final have = <String>{
              for (final row in current)
                '${row['play_from']}\u0000${row['play_url']}',
            };
            if (wanted != have) {
              batch.delete(
                'site_play_urls',
                where: 'site_id = ? AND vod_id = ?',
                whereArgs: [entry.id, item.vodId],
              );
              for (final line in detail.lines) {
                for (final ep in line.episodes) {
                  batch.insert('site_play_urls', {
                    'site_id': entry.id,
                    'vod_id': item.vodId,
                    'play_from': line.from,
                    'ep_name': ep.name,
                    'play_url': ep.url,
                  }, conflictAlgorithm: ConflictAlgorithm.ignore);
                }
              }
            }
          }
        }
        await batch.commit(noResult: true);
      });

      final counts = await db.rawQuery(
        'SELECT (SELECT COUNT(*) FROM site_videos WHERE site_id = ?) AS v, '
        '(SELECT COUNT(*) FROM site_play_urls WHERE site_id = ?) AS u',
        [entry.id, entry.id],
      );
      final result = (
        videos: (counts.first['v'] as num).toInt(),
        urls: (counts.first['u'] as num).toInt(),
      );
      await db.close();
      await finalizeCrawlLibraryFile(
        saveDir: saveDir,
        dbOpener: dbOpener,
        exportSql: exportSql,
      );
      _log('已并入累积库：$targetPath（站点分区：${entry.name}）');
      return result;
    } catch (e) {
      try {
        await db.close();
      } catch (_) {}
      rethrow;
    }
  }
}

/// 一键爬取任务发起（站点分发版）：whos 走原
/// [WhosCrawlJob.start]，苹果CMS 站在本文件组装跑批器。
/// 窗口统一调这个入口。
Future<bool> startSiteCrawlJob({
  required WhosCrawlSettings settings,
  ImportJobService? jobService,
  WhosPageFetcher? whosFetcher,
  MaccmsFetcher? maccmsFetcher,
  WhosDbOpener? dbOpener,
  Future<Directory> Function()? supportDirectoryProvider,
}) async {
  final entry = crawlSiteById(settings.siteId);
  if (entry == null || entry.kind == CrawlSiteKind.whos) {
    return WhosCrawlJob.start(
      settings: settings,
      jobService: jobService,
      fetcher: whosFetcher,
      dbOpener: dbOpener,
      supportDirectoryProvider: supportDirectoryProvider,
    );
  }
  final service = jobService ?? ImportJobService.instance;
  final saveDir = await WhosCrawlSettingsStore.effectiveSaveDir(settings);
  final support =
      await (supportDirectoryProvider ?? getApplicationSupportDirectory)();
  final store = WhosCrawlStore(
    Directory('${support.path}/whos_crawl/${settings.scopeId}'),
  );
  final runner = MaccmsCrawlRunner(
    entry: entry,
    settings: settings,
    saveDir: saveDir,
    store: store,
    fetcher: maccmsFetcher,
    dbOpener: dbOpener,
    // 并发线程数以设置为准（与 whos 同一个设置、钳制在
    // 设置层 effectiveThreadCount）。
    workerCount: settings.effectiveThreadCount,
  );
  // 暂停把手与取消放行接线（与 WhosCrawlJob.start 同款，
  // 任务在跑期间有效、跑完摘除）：窗口按钮行经
  // WhosCrawlPauseControl 暂停/继续；取消的入口不止窗口
  // （管理页也能取消同一个任务），统一经
  // ImportJobService.cancel()——它置完标志会同步调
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
