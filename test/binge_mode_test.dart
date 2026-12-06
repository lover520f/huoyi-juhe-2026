// 刷剧模式补齐批（档2，2026-12-05）验收套件：
// - 总开关偏好默认开、落盘往返、测试复位；
// - 竖滑判定纯函数（速度/距离触发、边界不切、单集不切）；
// - 进页刷剧判据 bingeStartActive（入口开＋总开关开才生效）；
// - 共用刷剧皮肤在位（集数标签/选集胶囊/退出钮），回调接线；
// - EXO chrome 刷剧形态：皮肤接管、标准运输条隐藏、竖拖分页器
//   推进选集、退出回调；
// - 内嵌菜单刷剧两行受总开关控制（进入行显隐、开关行翻转）；
// - MPV/MDK 页退化环境（无 libmpv / fvp 起不来）落中文错误面，
//   startInBinge 不崩；
// - 详情页刷剧胶囊显隐（总开关关→无胶囊；多集可播→有胶囊）。
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive_ce/hive.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:fqapp/models/media_item.dart';
import 'package:fqapp/models/playlet_comment.dart';
import 'package:fqapp/pages/mdk_player_page.dart';
import 'package:fqapp/pages/mpv_player_page.dart';
import 'package:fqapp/pages/series_detail_page.dart';
import 'package:fqapp/services/episode_source_cache.dart';
import 'package:fqapp/services/native_player.dart';
import 'package:fqapp/services/playback_fallback.dart';
import 'package:fqapp/services/player_layout_preferences.dart';
import 'package:fqapp/services/player_preferences.dart';
import 'package:fqapp/services/player_sleep_timer.dart';
import 'package:fqapp/services/shelf_store.dart';
import 'package:fqapp/widgets/player/binge_chrome_layer.dart';
import 'package:fqapp/widgets/player/player_embed_menu.dart';
import 'package:fqapp/widgets/video_player_chrome.dart';

import 'support/fakes.dart';
import 'support/series_detail_fixtures.dart';

List<Chapter> _eps(int count) => [
  for (var i = 0; i < count; i++)
    Chapter(itemId: 'ep${i + 1}', title: '第${i + 1}集', volumeName: ''),
];

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    PlayerPreferences.resetBingeEnabledForTest();
  });
  tearDown(PlayerPreferences.resetBingeEnabledForTest);

  group('刷剧总开关偏好', () {
    test('默认开（照 DS 口径），落盘往返，复位回默认', () async {
      expect(PlayerPreferences.bingeEnabled.value, isTrue);
      await PlayerPreferences.loadBingeEnabled();
      expect(PlayerPreferences.bingeEnabled.value, isTrue);
      await PlayerPreferences.setBingeEnabled(false);
      expect(PlayerPreferences.bingeEnabled.value, isFalse);
      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getBool('player_binge_enabled'), isFalse);
      PlayerPreferences.resetBingeEnabledForTest();
      expect(PlayerPreferences.bingeEnabled.value, isTrue);
      await PlayerPreferences.loadBingeEnabled();
      expect(PlayerPreferences.bingeEnabled.value, isFalse);
    });
  });

  group('竖滑判定 bingeSwipeDecision', () {
    test('上滑快甩切下一集，上滑拖够距离也切', () {
      expect(
        bingeSwipeDecision(
          velocity: -600,
          totalDistance: -10,
          index: 0,
          episodeCount: 5,
        ),
        BingeSwipe.next,
      );
      expect(
        bingeSwipeDecision(
          velocity: -50,
          totalDistance: -120,
          index: 0,
          episodeCount: 5,
        ),
        BingeSwipe.next,
      );
    });

    test('下滑切上一集', () {
      expect(
        bingeSwipeDecision(
          velocity: 600,
          totalDistance: 10,
          index: 2,
          episodeCount: 5,
        ),
        BingeSwipe.previous,
      );
      expect(
        bingeSwipeDecision(
          velocity: 50,
          totalDistance: 120,
          index: 2,
          episodeCount: 5,
        ),
        BingeSwipe.previous,
      );
    });

    test('轻滑不动；首集不往前、末集不往后；单集不切', () {
      expect(
        bingeSwipeDecision(
          velocity: -100,
          totalDistance: -30,
          index: 1,
          episodeCount: 5,
        ),
        BingeSwipe.none,
      );
      expect(
        bingeSwipeDecision(
          velocity: 800,
          totalDistance: 200,
          index: 0,
          episodeCount: 5,
        ),
        BingeSwipe.none,
      );
      expect(
        bingeSwipeDecision(
          velocity: -800,
          totalDistance: -200,
          index: 4,
          episodeCount: 5,
        ),
        BingeSwipe.none,
      );
      expect(
        bingeSwipeDecision(
          velocity: -800,
          totalDistance: -200,
          index: 0,
          episodeCount: 1,
        ),
        BingeSwipe.none,
      );
    });
  });

  group('进页刷剧判据 bingeStartActive', () {
    test('入口与总开关都开才生效', () {
      expect(bingeStartActive(startInBinge: true, switchOn: true), isTrue);
      expect(bingeStartActive(startInBinge: true, switchOn: false), isFalse);
      expect(bingeStartActive(startInBinge: false, switchOn: true), isFalse);
      expect(bingeStartActive(startInBinge: false, switchOn: false), isFalse);
    });
  });

  group('共用刷剧皮肤 BingeChromeLayer', () {
    testWidgets('集数/胶囊/动作列在位，退出与选集回调触发', (tester) async {
      var exited = 0;
      var episodesOpened = 0;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            backgroundColor: Colors.black,
            body: BingeChromeLayer(
              title: '测试剧',
              episodeLabel: '第 2 集',
              episodeCount: 8,
              position: const Duration(seconds: 30),
              duration: const Duration(seconds: 90),
              playing: true,
              onBack: () {},
              onTogglePlay: () {},
              onSeekChanged: (_) {},
              onSeeked: (_) {},
              onOpenEpisodes: () => episodesOpened++,
              onExitBinge: () => exited++,
              rateLabel: '1.0x',
              onCycleRate: () {},
            ),
          ),
        ),
      );
      expect(find.byKey(const ValueKey('binge-chrome-layer')), findsOneWidget);
      expect(find.text('第 2 集'), findsOneWidget);
      expect(find.text('第 2 集 · 全 8 集'), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('binge-exit')));
      expect(exited, 1);
      await tester.tap(find.byKey(const ValueKey('binge-episode-capsule')));
      expect(episodesOpened, 1);
    });
  });

  group('EXO chrome 刷剧形态', () {
    testWidgets('皮肤接管＋标准运输条隐藏＋竖拖切集＋退出回调', (tester) async {
      final view = tester.view;
      view.physicalSize = const Size(400, 888);
      view.devicePixelRatio = 1;
      addTearDown(view.resetPhysicalSize);
      addTearDown(view.resetDevicePixelRatio);
      final player = FakeNativePlayer();
      var selected = -1;
      var exited = 0;
      final eps = _eps(3);
      await tester.pumpWidget(
        MaterialApp(
          home: StreamBuilder<bool>(
            stream: player.playingStream,
            initialData: player.playing,
            builder: (context, playing) => VideoPlayerChrome(
              player: player,
              title: '刷剧测试',
              episodes: eps,
              currentIndex: 0,
              duration: player.duration,
              playing: playing.data ?? false,
              onSelectEpisode: (index) async {
                selected = index;
              },
              onError: (error) => throw error,
              bingeMode: true,
              onExitBinge: () => exited++,
              child: const ColoredBox(color: Colors.black),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      // 刷剧皮肤在位，集数与全集胶囊齐。
      expect(find.byKey(const ValueKey('binge-chrome-layer')), findsOneWidget);
      expect(find.text('第 1 集 · 全 3 集'), findsOneWidget);
      // 标准竖屏运输条（快进钮）被刷剧形态摘掉。
      expect(find.byTooltip('快进10秒'), findsNothing);
      // 竖拖分页器推进选集（EXO 现行分页器收进刷剧形态）。
      await tester.fling(
        find.byKey(const ValueKey('episode-pager')),
        const Offset(0, -400),
        1200,
      );
      await tester.pumpAndSettle();
      expect(selected, 1);
      // 退出刷剧回调。
      await tester.tap(find.byKey(const ValueKey('binge-exit')));
      expect(exited, 1);
    });
  });

  group('内嵌菜单刷剧两行', () {
    PlayerEmbedPageActions actions({
      required bool switchOn,
      required bool active,
      void Function(bool)? onSwitch,
      VoidCallback? onToggle,
    }) => PlayerEmbedPageActions(
      seriesTitle: '测试剧',
      episodeLabel: '第1集',
      sourceLabel: '站点A',
      source: const EpisodeSource(
        'https://cdn.test/play.m3u8',
        '',
        [],
        null,
        [],
        {},
        '',
      ),
      sleepTimer: PlayerSleepTimer(),
      introSkipSeconds: 0,
      outroSkipSeconds: 0,
      onSkipSettingsChanged: (_, _) {},
      onReload: () {},
      decoder: VideoDecoderPreference.hardware,
      onDecoderChanged: (_) async {},
      backgroundPlay: false,
      onBackgroundPlayChanged: (_) {},
      mutedDefault: false,
      onMutedDefaultChanged: (_) {},
      adBlockEnabled: true,
      onAdBlockChanged: (_) {},
      fallbackMode: PlaybackFallbackMode.all,
      onFallbackModeChanged: (_) {},
      layoutMode: PlayerLayoutMode.immersive,
      onLayoutModeChanged: (_) {},
      episodeIndex: 0,
      episodeCount: 3,
      bingeSwitchOn: switchOn,
      onBingeSwitchChanged: onSwitch ?? (_) {},
      bingeActive: active,
      onToggleBinge: onToggle ?? () {},
    );

    PlayerInfoData info() => const PlayerInfoData(
      seriesTitle: '测试剧',
      episodeLabel: '第1集',
      sourceLabel: '站点A',
      sourceUrl: 'https://cdn.test/play.m3u8',
      decoderPrefLabel: '硬解',
      position: Duration.zero,
      duration: Duration(minutes: 2),
      rate: 1,
      episodeIndex: 0,
      episodeCount: 3,
      native: PlayerPlaybackInfo(),
    );

    /// 手动拖菜单列表直到目标行出现（与 player_embed_menu_test 同
    /// 做法：懒加载回收下 scrollUntilVisible 不稳）。
    Future<void> scrollMenuToRow(WidgetTester tester, String key) async {
      final row = find.byKey(ValueKey(key));
      final list = find.descendant(
        of: find.byKey(const ValueKey('player-embed-menu')),
        matching: find.byType(Scrollable),
      );
      for (var i = 0; i < 30 && row.evaluate().isEmpty; i++) {
        await tester.drag(list, const Offset(0, -300));
        await tester.pumpAndSettle();
      }
      if (row.evaluate().isNotEmpty) {
        final viewHeight =
            tester.view.physicalSize.height / tester.view.devicePixelRatio;
        for (var i = 0; i < 4; i++) {
          final rect = tester.getRect(row);
          if (rect.center.dy < viewHeight * 0.7) break;
          await tester.drag(list, const Offset(0, -200));
          await tester.pumpAndSettle();
          if (row.evaluate().isEmpty) break;
        }
      }
    }

    Future<void> openMenu(
      WidgetTester tester,
      PlayerEmbedPageActions pageActions,
    ) async {      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Builder(
              builder: (context) => Center(
                child: ElevatedButton(
                  onPressed: () => showPlayerEmbedMenu(
                    context: context,
                    landscape: false,
                    player: FakeNativePlayer(),
                    rate: 1,
                    onOpenRatePanel: () {},
                    pageActions: pageActions,
                    loadInfo: () async => info(),
                  ),
                  child: const Text('open'),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();
    }

    testWidgets('总开关关着：无进入行、有开关行，点开关行翻转', (tester) async {
      bool? flipped;
      await openMenu(
        tester,
        actions(
          switchOn: false,
          active: false,
          onSwitch: (value) => flipped = value,
        ),
      );
      expect(
        find.byKey(const ValueKey('embed-menu-binge-toggle')),
        findsNothing,
      );
      await scrollMenuToRow(tester, 'embed-menu-binge-switch');
      final switchRow = find.byKey(
        const ValueKey('embed-menu-binge-switch'),
      );
      expect(switchRow, findsOneWidget);
      // 开关行只有 Switch 本体可点（行身无点击区，与既有开关行同）。
      await tester.tap(
        find.descendant(of: switchRow, matching: find.byType(Switch)),
      );
      await tester.pumpAndSettle();
      expect(flipped, isTrue);
    });

    testWidgets('总开关开着未进刷剧：进入行在位，点它触发进刷剧', (tester) async {
      var toggled = 0;
      await openMenu(
        tester,
        actions(switchOn: true, active: false, onToggle: () => toggled++),
      );
      final row = find.byKey(const ValueKey('embed-menu-binge-toggle'));
      expect(row, findsOneWidget);
      expect(find.text('进入刷剧模式'), findsOneWidget);
      await tester.ensureVisible(row);
      await tester.tap(row);
      await tester.pumpAndSettle();
      expect(toggled, 1);
    });
  });

  group('MPV/MDK 页退化环境', () {
    testWidgets('MPV 页无 libmpv 落中文错误面，startInBinge 不崩', (
      tester,
    ) async {
      await PlayerPreferences.setBingeEnabled(true);
      await tester.pumpWidget(
        MaterialApp(
          home: MpvPlayerPage(
            bookId: 'binge-mpv',
            title: '刷剧测试',
            eps: _eps(3),
            startIndex: 0,
            startInBinge: true,
            contentLoader: (_) async => {
              'video_url': 'https://example.invalid/v.mp4',
            },
            historyStore: MemoryReaderStore(),
            onFallbackToExo: (_, _) {},
          ),
        ),
      );
      // media_kit 在测试机上初始化失败是既定退化路径：多泵几帧让
      // 起播链走到失败落点，错误面带「切回 EXO」即是落定标志（与
      // player_chrome_alignment_test 同口径）。
      for (var i = 0; i < 30; i++) {
        await tester.pump(const Duration(milliseconds: 100));
      }
      expect(find.byType(MpvPlayerPage), findsOneWidget);
      expect(find.textContaining('切回 EXO'), findsWidgets);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(seconds: 10));
    });

    testWidgets('MDK 页 fvp 起不来落中文错误面，startInBinge 不崩', (
      tester,
    ) async {
      await PlayerPreferences.setBingeEnabled(true);
      await tester.pumpWidget(
        MaterialApp(
          home: MdkPlayerPage(
            bookId: 'binge-mdk',
            title: '刷剧测试',
            eps: _eps(3),
            startIndex: 0,
            startInBinge: true,
            contentLoader: (_) async => {
              'video_url': 'https://example.invalid/v.mp4',
            },
            historyStore: MemoryReaderStore(),
            onFallbackToExo: (_, _) {},
            onSwitchKernel: (_, _) {},
          ),
        ),
      );
      for (var i = 0; i < 30; i++) {
        await tester.pump(const Duration(milliseconds: 100));
      }
      expect(find.byType(MdkPlayerPage), findsOneWidget);
      expect(find.textContaining('切回 EXO'), findsWidgets);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(seconds: 10));
    });
  });

  group('详情页刷剧胶囊', () {
    late Directory directory;
    setUpAll(() async {
      directory = await Directory.systemTemp.createTemp('binge-detail-test-');
      Hive.init(directory.path);
      await ShelfStore.instance.init();
    });
    tearDownAll(() async {
      await Hive.close();
      await directory.delete(recursive: true);
    });
    setUp(() async => ShelfStore.instance.clear());

    testWidgets('多集可播＋总开关开：胶囊在位；关掉总开关胶囊消失', (
      tester,
    ) async {
      tester.view.devicePixelRatio = 1.0;
      tester.view.physicalSize = const Size(390, 844);
      addTearDown(tester.view.reset);
      await PlayerPreferences.setBingeEnabled(true);
      final chapters = <Chapter>[for (var i = 0; i < 3; i++) chapterAt(i)];
      await tester.pumpWidget(
        hostPage(
          KeyedSubtree(
            key: UniqueKey(),
            child: SeriesDetailPage(
              seriesId: 'film-1',
              historyStore: MemoryReaderStore(),
              title: '抽象三国第一季',
              cover: '',
              episodes: chapters,
              seriesLoader: (_) async => seriesDetailFixture(
                episodeCount: chapters.length,
                episodeLabel: '共${chapters.length}集',
              ),
              siteDetailLoader: (_) async => const FilmSiteDetail(
                synopsis: '东汉末年分三国，烽火连天不休。',
                extra: {'play_from': 'MissAV'},
                stills: [],
              ),
              commentLoader: (_) async => const PlayletCommentPage(),
              // 取流注入抛错：胶囊显隐不依赖取流成败（与现有影视区
              // 测试同一做法）。
              contentLoader: (_, _) async =>
                  throw Exception('test-no-stream'),
            ),
          ),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 600));
      await tester.pump();
      expect(
        find.byKey(const ValueKey('series-detail-binge-capsule')),
        findsOneWidget,
      );
      await PlayerPreferences.setBingeEnabled(false);
      await tester.pump();
      expect(
        find.byKey(const ValueKey('series-detail-binge-capsule')),
        findsNothing,
      );
    });
  });
}
