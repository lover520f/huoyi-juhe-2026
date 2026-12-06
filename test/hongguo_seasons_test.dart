import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:fqapp/services/hgtv_content.dart';
import 'package:fqapp/services/hongguo_account_sync.dart';
import 'package:fqapp/services/hongguo_seasons.dart';
import 'package:fqapp/widgets/series_detail/hongguo_seasons_section.dart';

Map<String, dynamic> _row({
  required String id,
  required String title,
  int type = 1004,
  int episodes = 24,
  bool disablePlay = false,
  String tag = '',
  int seasonIndex = 0,
}) {
  return {
    'series_id': id,
    'title': title,
    'cover': 'https://pic.test/$id.jpg',
    'video_desc': '简介$id',
    'episode_cnt': episodes,
    'content_type': type,
    'disable_play': disablePlay,
    'tag_info': {'text': tag},
    'season_index': seasonIndex,
  };
}

HongguoRelatedWork _work({
  required String id,
  required String title,
  bool upcoming = false,
  String tag = '',
  int seasonIndex = 0,
}) {
  return HongguoRelatedWork(
    seriesId: id,
    title: title,
    cover: '',
    upcoming: upcoming,
    seasonLabel: tag,
    seasonIndex: seasonIndex,
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('季号与词干', () {
    test('中文/阿拉伯季号解析', () {
      expect(parseSeasonNumberText('3'), 3);
      expect(parseSeasonNumberText('三'), 3);
      expect(parseSeasonNumberText('十二'), 12);
      expect(parseSeasonNumberText('两'), 2);
      expect(parseSeasonNumberText('二十一'), 21);
      expect(parseSeasonNumberText(''), isNull);
      expect(parseSeasonNumberText('abc'), isNull);
      expect(parseSeasonNumberText('0'), isNull);
    });

    test('尾部季标记剥离（含完结篇），中段不剥', () {
      final a = hongguoSeasonMarker('灵葫仙缘第三季');
      expect(a?.head, '灵葫仙缘');
      expect(a?.number, 3);
      final b = hongguoSeasonMarker('灵葫仙缘第2季完结篇');
      expect(b?.head, '灵葫仙缘');
      expect(b?.number, 2);
      expect(hongguoSeasonMarker('第三季的我们'), isNull);
      expect(hongguoSeasonMarker('普通剧名'), isNull);
    });

    test('词干去标点空白，两版标题同干', () {
      expect(
        hongguoSeasonStem('灵葫仙缘：凡夫问道 第二季'),
        hongguoSeasonStem('灵葫仙缘·凡夫问道第一季'),
      );
      expect(hongguoSeasonStem('灵葫仙缘：凡夫问道 第二季'), '灵葫仙缘凡夫问道');
    });

    test('季号三级互校：标题 > 标签 > season_index', () {
      expect(
        hongguoSeasonNumberOf(title: '某剧第3季', seasonLabel: '第2季', seasonIndex: 1),
        3,
      );
      expect(
        hongguoSeasonNumberOf(title: '某剧', seasonLabel: '第2季', seasonIndex: 1),
        2,
      );
      expect(hongguoSeasonNumberOf(title: '某剧', seasonIndex: 4), 4);
      expect(hongguoSeasonNumberOf(title: '某剧'), isNull);
    });
  });

  group('相关作品解析', () {
    test('只取相关作品格的短剧行，禁播/零集剔除、去重、排除自己', () {
      final works = parseHongguoRelatedWorks({
        'code': 0,
        'data': [
          {
            'show_type': 547,
            'cell_name': '相关作品',
            'video_data': [
              _row(id: '2', title: '某剧第二季', tag: '第2季'),
              _row(id: '3', title: '某剧第三季', type: 1007, episodes: 0),
              _row(id: '4', title: '某剧第四季', disablePlay: true),
              _row(id: '5', title: '某剧第五季', episodes: 0),
              _row(id: '6', title: '别的形态', type: 999),
              _row(id: '2', title: '某剧第二季', tag: '第2季'),
              _row(id: '1', title: '某剧第一季'),
            ],
          },
          {
            'show_type': 100,
            'cell_name': '其他',
            'video_data': [_row(id: '9', title: '不该出现的')],
          },
        ],
      }, '1');
      expect(works.map((w) => w.seriesId).toList(), ['2', '3']);
      expect(works.first.upcoming, isFalse);
      expect(works.first.seasonLabel, '第2季');
      expect(works.last.upcoming, isTrue);
    });
  });

  group('全部季聚合', () {
    test('同词干各季升序、当前季标记、同季号优先已上线', () {
      final entries = aggregateHongguoSeasons(
        currentId: '1',
        currentTitle: '灵葫仙缘第一季',
        currentCover: 'c1',
        rows: [
          _work(id: '3', title: '灵葫仙缘第三季'),
          _work(id: '2u', title: '灵葫仙缘第二季', upcoming: true),
          _work(id: '2', title: '灵葫仙缘第二季'),
          _work(id: '4', title: '灵葫仙缘第四季', upcoming: true),
          _work(id: '9', title: '别剧第二季'),
        ],
      );
      expect(entries.map((e) => e.seriesId).toList(), ['1', '2', '3', '4']);
      expect(entries.first.isCurrent, isTrue);
      expect(entries.first.label, '当前季');
      expect(entries[1].upcoming, isFalse);
      expect(entries[1].label, '已上线 · 查看剧集');
      expect(entries.last.upcoming, isTrue);
      expect(entries.last.label, '待上线 · 预约');
    });

    test('只有一季时整区不出（返回空）', () {
      final entries = aggregateHongguoSeasons(
        currentId: '1',
        currentTitle: '孤季剧',
        currentCover: '',
        rows: [_work(id: '9', title: '别剧第二季')],
      );
      expect(entries, isEmpty);
    });
  });

  group('预约账本与编排', () {
    setUp(() => SharedPreferences.setMockInitialValues({}));

    test('账本增删查', () async {
      final ledger = HongguoReservationLedger();
      expect(await ledger.isReserved('42'), isFalse);
      await ledger.add('42');
      expect(await ledger.isReserved('42'), isTrue);
      await ledger.remove('42');
      expect(await ledger.isReserved('42'), isFalse);
    });

    test('未登录走本机账本并如实标注；非待上线不给预约', () async {
      final ledger = HongguoReservationLedger();
      final service = HongguoSeasonReserveService(
        account: HongguoAccountService(),
        ledger: ledger,
      );
      const upcoming = HongguoSeasonEntry(
        seriesId: '77',
        title: '某剧第四季',
        cover: '',
        seasonNumber: 4,
        upcoming: true,
        isCurrent: false,
      );
      final message = await service.reserve(upcoming);
      expect(message, contains('已在本机预约'));
      expect(await service.isReserved('77'), isTrue);
      final again = await service.reserve(upcoming);
      expect(again, contains('已在本机预约'));

      const playable = HongguoSeasonEntry(
        seriesId: '78',
        title: '某剧第一季',
        cover: '',
        seasonNumber: 1,
        upcoming: false,
        isCurrent: false,
      );
      expect(await service.reserve(playable), contains('只有待上线'));
    });

    test('取消与预约对称：本机预约可取消，取消后账本清空', () async {
      final ledger = HongguoReservationLedger();
      final service = HongguoSeasonReserveService(
        account: HongguoAccountService(),
        ledger: ledger,
      );
      const upcoming = HongguoSeasonEntry(
        seriesId: '79',
        title: '某剧第五季',
        cover: '',
        seasonNumber: 5,
        upcoming: true,
        isCurrent: false,
      );
      await service.reserve(upcoming);
      expect(await service.isReserved('79'), isTrue);
      final message = await service.cancel(upcoming);
      expect(message, '已取消本机预约');
      expect(await service.isReserved('79'), isFalse);
      expect(await ledger.isReserved('79'), isFalse);
      expect(await service.cancel(upcoming), contains('还没有预约'));
    });
  });

  group('客户端接线', () {
    test('relatedWorks 走 plan 接口并解析相关作品', () async {
      http.Request? captured;
      final client = HgtvContentClient(
        MockClient((request) async {
          captured = request;
          return http.Response.bytes(
            utf8.encode(
              jsonEncode({
                'code': 0,
                'data': [
                  {
                    'show_type': 547,
                    'cell_name': '相关作品',
                    'video_data': [_row(id: '2', title: '某剧第二季')],
                  },
                ],
              }),
            ),
            200,
            headers: {'content-type': 'application/json; charset=utf-8'},
          );
        }),
      );
      final works = await client.relatedWorks('1');
      expect(works.single.seriesId, '2');
      expect(captured!.url.path, '/reading/bookapi/plan/v:version/');
      expect(captured!.url.queryParameters['from'], 'detail_page_more_related');
      expect(captured!.url.queryParameters['book_id'], '1');
      expect(captured!.url.queryParameters['version_code'], '72232');
    });
  });

  group('全部季区块（widget）', () {
    testWidgets('渲染各季卡片，点待上线季走预约并翻已预约', (tester) async {
      SharedPreferences.setMockInitialValues({});
      final entries = aggregateHongguoSeasons(
        currentId: '1',
        currentTitle: '灵葫仙缘第一季',
        currentCover: '',
        rows: [
          _work(id: '2', title: '灵葫仙缘第二季'),
          _work(id: '3', title: '灵葫仙缘第三季', upcoming: true),
        ],
      );
      String? opened;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SingleChildScrollView(
              child: HongguoSeasonsSection(
                loader: () async => entries,
                onOpenSeason: (entry) => opened = entry.seriesId,
                reserveService: HongguoSeasonReserveService(
                  account: HongguoAccountService(),
                  ledger: HongguoReservationLedger(),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('全部季'), findsOneWidget);
      expect(find.text('灵葫仙缘第二季'), findsOneWidget);
      expect(find.text('待上线 · 预约'), findsOneWidget);

      await tester.tap(find.text('灵葫仙缘第二季'));
      expect(opened, '2');

      await tester.tap(find.text('灵葫仙缘第三季'));
      await tester.pumpAndSettle();
      expect(find.text('已预约'), findsOneWidget);

      // 已预约再点同一张卡 = 取消预约，副文案翻回「待上线 · 预约」。
      await tester.tap(find.text('灵葫仙缘第三季'));
      await tester.pumpAndSettle();
      expect(find.text('已预约'), findsNothing);
      expect(find.text('待上线 · 预约'), findsOneWidget);
    });

    testWidgets('不足两季整区不画', (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: HongguoSeasonsSection(
              loader: () async => const [],
              onOpenSeason: (_) {},
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('全部季'), findsNothing);
    });
  });
}
