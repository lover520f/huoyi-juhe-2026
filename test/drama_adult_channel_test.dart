import 'dart:io';
import 'dart:math';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive_ce/hive.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:fqapp/models/media_item.dart';
import 'package:fqapp/pages/drama_page.dart';
import 'package:fqapp/pages/home_provider.dart';
import 'package:fqapp/services/api_client.dart';
import 'package:fqapp/services/digg_store.dart';
import 'package:fqapp/services/drama_adult_channel.dart';
import 'package:fqapp/services/drama_channel_preferences.dart';
import 'package:fqapp/services/drama_playback.dart';
import 'package:fqapp/services/drama_site_content.dart';
import 'package:fqapp/services/drama_sites.dart';
import 'package:fqapp/services/player_style_config.dart';
import 'package:fqapp/services/shelf_store.dart';
import 'package:fqapp/services/swipe_guide_store.dart';

import 'support/controlled_player.dart';

AdultDramaEntry _entry(String siteId, String itemId, String title) =>
    AdultDramaEntry(
      item: MediaItem(
        id: 'adultdrama:$siteId:$itemId',
        title: title,
        cover: '',
        author: '',
        badge: '',
        ep: '',
        kind: 'video',
        categories: const [],
      ),
      siteId: siteId,
      siteItem: DramaSiteItem(id: itemId, title: title, cover: ''),
    );

/// Bounded flushing: never `pumpAndSettle` on a loading indicator.
Future<void> _flush(WidgetTester tester) async {
  await tester.pump();
  await tester.runAsync(() => Future<void>.delayed(Duration.zero));
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 16));
}

HomeNotifier _notifier({int initialTabIndex = 0}) => HomeNotifier(
  initialTabIndex: initialTabIndex,
  homepageLoader: ({int tabType = 2, int offset = 0, String? sessionId}) async {
    return HomepagePage(
      items: [
        MediaItem(
          id: '$tabType-0',
          title: '官方剧',
          cover: '',
          author: '',
          badge: '',
          ep: '',
          kind: 'video',
        ),
      ],
      nextOffset: null,
      sessionId: null,
    );
  },
  searchLoader: (query, {int page = 1}) async => const [],
);

late Directory _hiveDir;

void main() {
  setUp(() async {
    DramaChannelPreferences.reset();
    _hiveDir = await Directory.systemTemp.createTemp('fqapp-adult-drama-');
    Hive.init(_hiveDir.path);
    PlayerStyleConfig.instance = const PlayerStyleConfig(
      useNewPlayerBottomStyle: true,
    );
    await ShelfStore.instance.init();
    await DiggStore.instance.init();
    await SwipeGuideStore.instance.init();
    await SwipeGuideStore.instance.markShown();
  });

  tearDown(() async {
    PlayerStyleConfig.instance = PlayerStyleConfig.defaults;
    await Hive.close().timeout(
      const Duration(seconds: 10),
      onTimeout: () => const <void>[],
    );
    if (await _hiveDir.exists()) {
      await _hiveDir.delete(recursive: true);
    }
  });

  group('isAdultDramaSite', () {
    test('name with 🔞 prefix is adult, plain names are not', () {
      expect(isAdultDramaSite(const DramaSite('hgdj', '🔞黄果短剧')), isTrue);
      expect(isAdultDramaSite(const DramaSite('original', '番茄短剧')), isFalse);
      expect(isAdultDramaSite(const DramaSite('hongguo', '红果')), isFalse);
    });
  });

  group('adultDramaPool', () {
    const sites = [
      DramaSite('original', '番茄短剧'),
      DramaSite('hgdjv', '🔞黄果短剧'),
      DramaSite('hongluo', '🔞红裸短剧（成人）'),
      DramaSite('aihi', '🔞AIHI短剧'),
    ];

    test('keeps only adult sites, no tier filtering in this shell', () {
      // 凡人无境界分档（修仙体系已整套摘除）：源壳按分档表过滤的那
      // 一层在这里不存在，🔞 站全量进池——与混入池 adultMixPool
      // 的既有口径一致。源壳出厂总开关本就关着分档锁，两边现行
      // 行为相同。
      final pool = adultDramaPool(sites: sites);
      expect([for (final s in pool) s.id], ['hgdjv', 'hongluo', 'aihi']);
    });

    test('a site outside the adult registry is kept too (name is the '
        'only test)', () {
      final pool = adultDramaPool(
        sites: const [DramaSite('user_drama_x', '🔞自导短剧')],
      );
      expect([for (final s in pool) s.id], ['user_drama_x']);
    });

    test('duplicate bare ids collapse to one row', () {
      final pool = adultDramaPool(
        sites: const [
          DramaSite('hgdjv', '🔞黄果短剧'),
          DramaSite('hgdjv', '🔞黄果短剧·别名'),
        ],
      );
      expect(pool, hasLength(1));
    });

    test('empty input stays empty', () {
      expect(adultDramaPool(sites: const []), isEmpty);
    });
  });

  group('interleaveAdultDramaSites', () {
    test('round-robins across sites', () {
      final merged = interleaveAdultDramaSites([
        [_entry('a', 'a1', '甲一'), _entry('a', 'a2', '甲二')],
        [_entry('b', 'b1', '乙一')],
        [_entry('c', 'c1', '丙一'), _entry('c', 'c2', '丙二')],
      ]);
      expect(
        [for (final e in merged) e.item.id],
        [
          'adultdrama:a:a1',
          'adultdrama:b:b1',
          'adultdrama:c:c1',
          'adultdrama:a:a2',
          'adultdrama:c:c2',
        ],
      );
    });

    test('empty input stays empty', () {
      expect(interleaveAdultDramaSites(const []), isEmpty);
      expect(interleaveAdultDramaSites(const [[], []]), isEmpty);
    });
  });

  group('adultGatedChannels', () {
    test('local strip keeps the adult channel when the pool has sites', () {
      final gated = adultGatedChannels(dramaChannels, true);
      expect(identical(gated, dramaChannels), isTrue);
      expect(dramaChannels.map((c) => c.label), [
        '推荐',
        '看剧',
        '漫剧',
        '成人',
        '最近',
        '收藏',
      ]);
    });

    test('empty pool removes the channel entirely', () {
      final gated = adultGatedChannels(dramaChannels, false);
      expect(gated.map((c) => c.label), ['推荐', '看剧', '漫剧', '最近', '收藏']);
    });

    test('server-style strip gets the channel inserted after 漫剧', () {
      final serverStyle = [
        for (final c in dramaChannels)
          if (c.source != DramaChannelSource.adult) c,
      ];
      final gated = adultGatedChannels(serverStyle, true);
      expect(gated.map((c) => c.label), ['推荐', '看剧', '漫剧', '成人', '最近', '收藏']);
      // 无成人档可插时（池子空）原样返回，不动服务端表。
      expect(
        identical(adultGatedChannels(serverStyle, false), serverStyle),
        isTrue,
      );
    });
  });

  group('fetchAdultDramaMix', () {
    const sites = [
      DramaSite('hgdjv', '🔞黄果短剧'),
      DramaSite('aisxpc', '🔞Ai小视频┃短剧'),
    ];

    test('dead sites are skipped, live items are capped per site', () async {
      final entries = await fetchAdultDramaMix(
        sites: sites,
        clientForSite: (id) async {
          if (id == 'hgdjv') return _FakeDramaClient(throwCatalog: true);
          return _FakeDramaClient(
            items: [
              for (var i = 0; i < 6; i++)
                DramaSiteItem(id: 'v$i', title: '活片$i', cover: ''),
            ],
          );
        },
        random: Random(3),
      );
      expect(entries, hasLength(adultDramaItemsPerSite));
      expect(entries.every((e) => e.siteId == 'aisxpc'), isTrue);
      expect(entries.first.item.id, 'adultdrama:aisxpc:v0');
      expect(entries.first.item.kind, 'video');
      expect(entries.first.item.categories, ['🔞Ai小视频┃短剧']);
    });

    test('two live sites interleave instead of stacking', () async {
      final entries = await fetchAdultDramaMix(
        sites: sites,
        clientForSite: (id) async => _FakeDramaClient(
          items: [
            for (var i = 0; i < 4; i++)
              DramaSiteItem(id: '$id-v$i', title: '$id 片$i', cover: ''),
          ],
        ),
        random: Random(5),
      );
      expect(entries, hasLength(8));
      // 交错：相邻两条永不来自同一站（两站条数相等时轮转的必然结果）。
      for (var i = 1; i < entries.length; i++) {
        expect(entries[i].siteId, isNot(entries[i - 1].siteId));
      }
      // 两站的第一条都排在最前两位（轮转从各站第一条开始）。
      expect(entries.take(2).map((e) => e.siteItem.id).toSet(), {
        'hgdjv-v0',
        'aisxpc-v0',
      });
    });

    test(
      'first real category wins; categories failure falls back to all',
      () async {
        final used = <String>[];
        final entries = await fetchAdultDramaMix(
          sites: const [DramaSite('hgdjv', '🔞黄果短剧')],
          clientForSite: (id) async => _FakeDramaClient(
            categoryList: const [
              DramaSiteCategory('all', '全部'),
              DramaSiteCategory('new', '最新'),
            ],
            items: const [DramaSiteItem(id: 'v0', title: '片', cover: '')],
            onCatalog: used.add,
          ),
          random: Random(1),
        );
        expect(entries, hasLength(1));
        expect(used, ['new']);

        used.clear();
        final fallback = await fetchAdultDramaMix(
          sites: const [DramaSite('hgdjv', '🔞黄果短剧')],
          clientForSite: (id) async => _FakeDramaClient(
            throwCategories: true,
            items: const [DramaSiteItem(id: 'v0', title: '片', cover: '')],
            onCatalog: used.add,
          ),
          random: Random(1),
        );
        expect(fallback, hasLength(1));
        expect(used, ['all']);
      },
    );

    test('all sites dead or unreachable returns empty, never throws', () async {
      final entries = await fetchAdultDramaMix(
        sites: sites,
        clientForSite: (id) async => null,
        random: Random(2),
      );
      expect(entries, isEmpty);
    });

    test('no adult sites in the pool means no client is ever asked', () async {
      var asked = 0;
      final entries = await fetchAdultDramaMix(
        sites: const [DramaSite('original', '番茄短剧')],
        clientForSite: (id) async {
          asked++;
          return _FakeDramaClient();
        },
        random: Random(2),
      );
      expect(entries, isEmpty);
      expect(asked, 0);
    });
  });

  testWidgets('成人档在频道条里，点开是跨站混合格', (tester) async {
    SharedPreferences.setMockInitialValues({});
    await tester.binding.setSurfaceSize(const Size(360, 800));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final entries = [
      _entry('site-a', 'a1', '成人假剧甲'),
      _entry('site-b', 'b1', '成人假剧乙'),
    ];
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          homeProvider.overrideWith(() => _notifier()),
          dramaProvider.overrideWith(
            () => _notifier(initialTabIndex: dramaTabIndex),
          ),
        ],
        child: MaterialApp(
          home: DramaPage(
            channelLoader: () async => throw StateError('测试无服务端表'),
            adultDramaLoader: () async => entries,
            contentLoader: (itemId, tab) async =>
                throw const ApiException('内联取址不可用'),
            playerFactory: () => ControlledNativePlayer(),
            historyStore: ControlledReaderStore(),
          ),
        ),
      ),
    );
    await _flush(tester);
    // 频道条里有「成人」，且在漫剧之后、最近之前。
    expect(find.text('成人'), findsOneWidget);
    final labels = ['推荐', '看剧', '漫剧', '成人', '最近', '收藏'];
    final xs = [
      for (final label in labels) tester.getCenter(find.text(label)).dx,
    ];
    for (var i = 1; i < xs.length; i++) {
      expect(xs[i], greaterThan(xs[i - 1]), reason: '$labels 顺序');
    }

    await tester.tap(find.text('成人'));
    await _flush(tester);
    await tester.pump(const Duration(milliseconds: 300));
    await _flush(tester);
    expect(find.byKey(const Key('drama_adult_grid')), findsOneWidget);
    expect(find.text('成人假剧甲'), findsOneWidget);
    expect(find.text('成人假剧乙'), findsOneWidget);
  });
}

class _FakeDramaClient extends DramaSiteContentClient {
  _FakeDramaClient({
    this.categoryList = const [DramaSiteCategory('all', '全部')],
    this.items = const [],
    this.throwCatalog = false,
    this.throwCategories = false,
    this.onCatalog,
  });

  final List<DramaSiteCategory> categoryList;
  final List<DramaSiteItem> items;
  final bool throwCatalog;
  final bool throwCategories;
  final void Function(String categoryId)? onCatalog;

  @override
  Future<List<DramaSiteCategory>> categories() async {
    if (throwCategories) throw StateError('模拟分类失败');
    return categoryList;
  }

  @override
  Future<DramaSiteCatalogPage> catalog(String categoryId, int page) async {
    onCatalog?.call(categoryId);
    if (throwCatalog) throw StateError('模拟取数失败');
    return DramaSiteCatalogPage(items: items, hasMore: false);
  }

  @override
  Future<DramaSiteDetail> detail(String seriesId) async =>
      const DramaSiteDetail(id: '', title: '', cover: '', episodes: []);

  @override
  Future<DramaPlaySource> playSource(DramaSiteEpisode episode) async =>
      const DramaPlaySource(url: '');
}
