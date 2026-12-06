/// 大奶子资源（danaizizy）整链回放 + 坏网络假死用例：
/// 回放样本是 2026-12-05 本批活体实拉的真回包（列表页
/// test/fixtures/dnz_list_p1.json：code=1、38 分类、20
/// 条、pagecount=7368；详情 test/fixtures/
/// dnz_detail_159407.json：1 条线路 1 集），喂假取页器
/// 跑「探活→分类→列表→详情→并入计数非零」整链；假死
/// 用例断言探活在预算内收口并给中文结论。
library;

import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as path;
import 'package:sqflite/sqflite.dart';

import 'package:fqapp/actress/crawl_site.dart';
import 'package:fqapp/actress/maccms_crawl_service.dart';
import 'package:fqapp/actress/whos_crawl.dart';
import 'package:fqapp/actress/whos_crawl_service.dart';

import 'actress_magnet_library_test.dart' show FfiDatabase;

Future<Database> _ffiOpener(String p, {bool readOnly = false}) =>
    FfiDatabase.open(p);

/// 回放取页器：列表类 URL 一律回实拉列表页；详情只认
/// 159407（实拉详情页），其余详情回空（模拟取不到、记
/// 失败不记完成）。
class _ReplayFetcher {
  _ReplayFetcher(this.listBody, this.detailBody);

  final String listBody;
  final String detailBody;
  final List<String> calls = [];

  Future<String> call(String url) async {
    calls.add(url);
    if (url.contains('ac=detail')) {
      return url.contains('ids=159407') ? detailBody : '';
    }
    return listBody;
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory root;
  late Directory saveDir;
  late String listBody;
  late String detailBody;

  setUp(() async {
    listBody = await File('test/fixtures/dnz_list_p1.json').readAsString();
    detailBody = await File(
      'test/fixtures/dnz_detail_159407.json',
    ).readAsString();
    root = await Directory(
      '${Platform.environment['HOME']}/workspace/'
      'xiuxian_crawl_fix_20261205/tmp_tests/'
      'run_${DateTime.now().microsecondsSinceEpoch}',
    ).create(recursive: true);
    saveDir = Directory(path.join(root.path, 'save'));
    await saveDir.create(recursive: true);
  });

  Future<int> dbCount(String sql, [List<Object?> args = const []]) async {
    final db = await FfiDatabase.open(
      path.join(saveDir.path, 'whos_library.db'),
    );
    try {
      final rows = await db.rawQuery(sql, args);
      return (rows.first['c'] as num).toInt();
    } finally {
      await db.close();
    }
  }

  test('大奶子回放整链：探活→分类38→列表20条→详情线路→并入计数非零', () async {
    final entry = crawlSiteById('danaizizy')!;
    const settings = WhosCrawlSettings(
      siteId: 'danaizizy',
      mode: WhosCrawlMode.category,
      siteCats: {'1'},
      videoPageLimit: 1,
    );
    final fetcher = _ReplayFetcher(listBody, detailBody);
    final runner = MaccmsCrawlRunner(
      entry: entry,
      settings: settings,
      saveDir: saveDir.path,
      store: WhosCrawlStore(
        Directory(path.join(root.path, '账', settings.scopeId)),
      ),
      fetcher: fetcher.call,
      dbOpener: _ffiOpener,
    );
    final outcome = await runner.run((_) {}, () => false);
    expect(outcome.ok, isTrue, reason: outcome.error ?? '');
    expect(outcome.message, contains('作品 20 部'));

    // 并入计数：作品 20（列表全量）、播放地址 1（详情 1
    // 线路 1 集）、分类 38（回包 class 全量）。
    expect(
      await dbCount('SELECT COUNT(*) AS c FROM site_videos WHERE site_id = ?', [
        'danaizizy',
      ]),
      20,
    );
    expect(
      await dbCount(
        'SELECT COUNT(*) AS c FROM site_play_urls WHERE site_id = ?',
        ['danaizizy'],
      ),
      1,
    );
    expect(
      await dbCount(
        'SELECT COUNT(*) AS c FROM site_categories WHERE site_id = ?',
        ['danaizizy'],
      ),
      38,
    );
    // 分区不串账：女优库主表恒空。
    expect(await dbCount('SELECT COUNT(*) AS c FROM videos'), 0);

    final logs = WhosCrawlLogBus.lines.value;
    expect(logs.any((l) => l.contains('[探活] 大奶子资源 ✓')), isTrue);
    expect(logs.any((l) => l.contains('[分类] 大奶子资源 共 38 个类别')), isTrue);
    expect(logs.any((l) => l.contains('[详情] 《外卖小哥沦陷记》 ✓ 1 条线路 1 集')), isTrue);
  });

  test('坏网络假死：取页永不返回 → 探活预算内收口、给中文结论', () async {
    final entry = crawlSiteById('danaizizy')!;
    const settings = WhosCrawlSettings(siteId: 'danaizizy');
    final runner = MaccmsCrawlRunner(
      entry: entry,
      settings: settings,
      saveDir: saveDir.path,
      store: WhosCrawlStore(
        Directory(path.join(root.path, '账', settings.scopeId)),
      ),
      // 永不返回的取页：旧口径下探活会无限挂住。
      fetcher: (_) => Completer<String>().future,
      dbOpener: _ffiOpener,
      probeCandidateTimeout: const Duration(milliseconds: 200),
      probeBudget: const Duration(milliseconds: 500),
    );
    final watch = Stopwatch()..start();
    final outcome = await runner.run((_) {}, () => false);
    watch.stop();
    expect(watch.elapsed, lessThan(const Duration(seconds: 10)));
    expect(outcome.ok, isFalse);
    expect(outcome.error, contains('没连上'));
    final logs = WhosCrawlLogBus.lines.value;
    expect(logs.any((l) => l.contains('[探活]') && l.contains('迟迟没回音')), isTrue);
  });
}
