// 详情页播放器钉顶契约（合并候选批④查实后落的锁定位）。
//
// 查实结论（2026-12-06，对凡人 @88ade119 与番茄 @892a64d 逐面对比）：
// 带页内播放器的详情面共三类——
// 1. 点播/影视区详情（SeriesDetailPage 影视分支）：播放器在滚动区外
//    钉顶，已有专测 series_detail_player_pinned_test.dart 钉死（与番茄
//    逐字相同），本文件不重复。
// 2. 演员库作品页（ActressWorkDetailPage，本地/在线/挂载三入口共用）：
//    海报区（起播后原地变播放器）在滚动区外钉顶——结构与番茄同式，
//    但此前没有任何用例断言「滚动时舞台不动、播放器不重建」，本文件补。
// 3. 短剧详情页（SeriesDetailPage 官方短剧分支）：本分支没有页内播放
//    器（播放走整页短剧播放器，番茄同分支同样没有、其钉顶专测文件头
//    明言不动）；本页的钉顶件是底部大播放条（在滚动区外），本文件钉
//    「内容滚动时播放条不动、且分支不混入影视区内联播放器」。
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive_ce/hive.dart';

import 'package:fqapp/actress/actress_adapter_http.dart';
import 'package:fqapp/actress/actress_adapter_models.dart';
import 'package:fqapp/actress/actress_adapter_repository.dart';
import 'package:fqapp/actress/actress_adapter_store.dart';
import 'package:fqapp/actress/actress_library_db.dart';
import 'package:fqapp/actress/actress_work_detail_page.dart';
import 'package:fqapp/pages/series_detail_page.dart';
import 'package:fqapp/services/shelf_store.dart';

import 'support/controlled_player.dart';
import 'support/fakes.dart';
import 'support/series_detail_fixtures.dart';

// ---------------------------------------------------------------------
// 演员库作品页假件（与 actress_work_detail_page_test 同口径：假库回
// SIGL-020 完整样本、假仓储、探活回真 m3u8 头、受控播放器）。
// ---------------------------------------------------------------------

class _FakeDb {
  final tables = {
    'videos',
    'video_play_urls',
    'video_actress',
    'actresses',
    'video_tag',
    'video_ranking',
    'index_categories',
  };

  Map<String, Object?> _row(String id, String title) => {
    'vodId': id,
    'title': title,
    'pic': 'https://img.test/poster.jpg',
    'play': 'https://v.hersav.me/abc/abc.m3u8',
    'playAlt': '',
    'date': '2024-05-06',
    'typeName': '剧情',
    'actress': '演员甲',
  };

  Future<List<Map<String, Object?>>> query(
    String sql, [
    List<Object?>? args,
  ]) async {
    if (sql.contains('sqlite_master')) {
      return [for (final t in tables) {'name': t}];
    }
    if (sql.contains('PRAGMA table_info(actresses)')) {
      return [
        {'name': 'name'},
        {'name': 'avatar'},
      ];
    }
    if (sql.contains('PRAGMA table_info(videos)')) {
      return [
        {'name': 'content'},
      ];
    }
    if (sql.contains('PRAGMA')) return [];
    if (sql.contains('a.avatar AS avatar')) {
      return [
        {'name': '演员甲', 'avatar': 'https://img.test/av-a.jpg'},
        {'name': '男演员乙', 'avatar': ''},
      ];
    }
    if (sql.contains('content AS content')) {
      return [
        {'content': '这是 SIGL-020 的简介内容。'},
      ];
    }
    if (sql.contains('FROM video_play_urls')) {
      return [
        {'play_url': 'https://v.hersav.me/abc/abc.m3u8'},
      ];
    }
    if (sql.contains('SELECT a.name AS name FROM video_actress')) {
      return [
        {'name': '演员甲'},
        {'name': '男演员乙'},
      ];
    }
    if (sql.contains('SELECT tag_name AS name FROM video_tag')) {
      return [
        {'name': '中文字幕'},
        {'name': '剧情'},
      ];
    }
    if (sql.contains('FROM videos v')) {
      if (sql.contains('WHERE v.vod_id = ?')) {
        return [_row('sigl-020', 'SIGL-020 样本标题')];
      }
      return [_row('mida-002', 'MIDA-002 相关作品')];
    }
    return [];
  }
}

ActressLibraryDbFallback _fallback(_FakeDb db) {
  return ActressLibraryDbFallback(
    pathResolver: () async => '/fake/女优库.db',
    opener: (path) async => db.query,
  );
}

class _FakeRepository extends AppRepository {
  @override
  Future<List<CatalogCategory>> categories(
    String source, {
    bool force = false,
  }) async => const [CatalogCategory('all', '全部')];

  @override
  Future<CatalogPage> catalog(
    String source, {
    int page = 1,
    String query = '',
    String category = '',
    bool force = false,
    Map<String, String> filters = const {},
  }) async => CatalogPage(const [], page: page);

  @override
  Future<CatalogPage> searchAcross(List<String> sources, String query) async =>
      CatalogPage(const []);

  @override
  Future<void> searchAcrossProgressive(
    List<String> sources,
    String query, {
    required void Function(String source, List<Drama> items) onSite,
    bool Function()? shouldStop,
  }) async {}

  @override
  Future<String> cover(Drama drama, {bool force = false}) async => drama.cover;

  @override
  Future<DramaDetail> detail(Drama drama) async => DramaDetail(drama, [
    Episode({'id': 'https://example.test/whos.m3u8', 'title': '正片'}, 1),
  ]);

  @override
  Future<PlaybackPlan> resolve(
    Drama drama,
    Episode episode, {
    int quality = 0,
    int route = 0,
    bool adBlock = true,
  }) async => const PlaybackPlan(url: 'https://example.test/whos.m3u8');
}

Future<FeedProbeResponse> _probeOk(
  String url,
  Map<String, String> headers,
  Duration timeout,
) async {
  return FeedProbeResponse(
    statusCode: 200,
    headers: const {},
    headBytes: utf8.encode('#EXTM3U\n#EXT-X-VERSION:3\n'),
  );
}

/// 等真异步（详情装配/竞速/起播都是普通 Future）：真时间轮询 + pump。
Future<void> _until(
  WidgetTester tester,
  bool Function() ready, {
  int rounds = 40,
}) async {
  for (var i = 0; i < rounds; i++) {
    if (ready()) return;
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 100)),
    );
    await tester.pump(const Duration(milliseconds: 50));
  }
}

/// 把目标滚动面往上拖一段并等惯性落地。
Future<void> _dragScroll(WidgetTester tester, Finder target, double dy) async {
  await tester.drag(target, Offset(0, dy));
  for (var i = 0; i < 12; i++) {
    await tester.pump(const Duration(milliseconds: 100));
  }
}

void main() {
  late Directory directory;
  setUpAll(() async {
    directory = await Directory.systemTemp.createTemp(
      'detail-player-pin-contract-',
    );
    Hive.init(directory.path);
    await ShelfStore.instance.init();
  });
  tearDownAll(() async {
    await Hive.close();
    await directory.delete(recursive: true);
  });
  setUp(() async => ShelfStore.instance.clear());

  group('演员库作品页钉顶', () {
    late LocalStore store;
    setUp(() {
      store = LocalStore();
    });
    tearDown(() => store.dispose());

    testWidgets('起播后滚动正文：舞台位置不动、播放器不重建、正文确实滚走', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(420, 844);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);
      final player = ControlledNativePlayer();
      await tester.pumpWidget(
        MaterialApp(
          home: ActressWorkDetailPage.local(
            vodId: 'sigl-020',
            fallback: _fallback(_FakeDb()),
            repository: _FakeRepository(),
            probeFetch: _probeOk,
            playerFactory: () => player,
            playUrlPrep: (url, headers) async => url,
          ),
        ),
      );
      // 页内起播：点海报播放键，海报区原地变播放器。
      await _until(
        tester,
        () => find
            .byKey(const ValueKey('work-detail-poster-play'))
            .evaluate()
            .isNotEmpty,
      );
      await tester.tap(find.byKey(const ValueKey('work-detail-poster-play')));
      await _until(
        tester,
        () => player.calls.any((c) => c.startsWith('create:')),
      );
      player.emitFirstFrame();
      await _until(
        tester,
        () => find
            .byKey(const ValueKey('inline-player-toggle'))
            .evaluate()
            .isNotEmpty,
      );

      final stage = find.byKey(const ValueKey('work-detail-stage'));
      expect(stage, findsOneWidget);
      // 结构断言：舞台不在滚动体内（钉在滚动区外）。
      expect(
        find.descendant(
          of: find.byKey(const ValueKey('work-detail-scroll')),
          matching: stage,
        ),
        findsNothing,
      );
      final stageTopBefore = tester.getTopLeft(stage);
      final createCountBefore = player.calls
          .where((c) => c.startsWith('create:'))
          .length;

      // 正文往上拖两段（详情内容滚走）。
      final scrollBody = find.byKey(const ValueKey('work-detail-scroll'));
      await _dragScroll(tester, scrollBody, -500);
      await _dragScroll(tester, scrollBody, -500);

      // 正文确实滚动了（滚动偏移 > 0；取滚动体子树里的第一个
      // Scrollable，即正文 ListView 本体，避开区内嵌套的横排滚动）。
      final scrollable = tester.state<ScrollableState>(
        find
            .descendant(of: scrollBody, matching: find.byType(Scrollable))
            .first,
      );
      expect(scrollable.position.pixels, greaterThan(0));
      // 舞台位置一动不动，播放器还是原来那一个（没有重建、不会重头播）。
      expect(tester.getTopLeft(stage), stageTopBefore);
      expect(
        player.calls.where((c) => c.startsWith('create:')).length,
        createCountBefore,
      );
      expect(
        find.byKey(const ValueKey('inline-player-toggle')),
        findsOneWidget,
      );
      expect(tester.takeException(), isNull);
    });
  });

  group('短剧详情页（官方短剧分支）', () {
    testWidgets('底部播放条钉住不动、内容在上方滚动、分支无页内播放器', (
      tester,
    ) async {
      tester.view.devicePixelRatio = 1.0;
      tester.view.physicalSize = const Size(390, 844);
      addTearDown(tester.view.reset);
      await tester.pumpWidget(
        hostPage(
          SeriesDetailPage(
            seriesId: 'series-1',
            historyStore: MemoryReaderStore(),
            title: '抽象三国第一季',
            cover: '',
            episodes: [for (var i = 0; i < 60; i++) chapterAt(i)],
            seriesLoader: (_) async => seriesDetailFixture(
              episodeCount: 60,
              episodeLabel: '全60集',
              intro: '这是一段足够长的剧集简介，用来把详情内容撑出可滚动高度。' * 6,
            ),
            commentLoader: (_) async => commentsFixture(),
          ),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 600));
      await tester.pump();

      // 分支契约：短剧分支没有影视区的页内播放器（播放走整页播放器）。
      expect(
        find.byKey(const ValueKey('film-inline-player')),
        findsNothing,
      );
      // 本页的钉顶件：底部大播放条（滚动区外）。
      final playBar = find.byKey(
        const ValueKey('series-detail-bottom-play-button'),
      );
      expect(playBar, findsOneWidget);
      final barTopBefore = tester.getTopLeft(playBar);
      final titleBefore = tester.getTopLeft(find.text('抽象三国第一季'));

      // 从标题处起拖（滚动区中心点落在选集网格的嵌套滚动件上会被
      // 它抢手势，照钉顶专测的口径从正文内容上起拖才稳）。
      await _dragScroll(tester, find.text('抽象三国第一季'), -500);

      // 标题随内容滚走，底部播放条位置一动不动。
      final titleAfter = tester.getTopLeft(find.text('抽象三国第一季'));
      expect(titleAfter.dy, lessThan(titleBefore.dy));
      expect(tester.getTopLeft(playBar), barTopBefore);
      expect(find.text('选集'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  });
}
