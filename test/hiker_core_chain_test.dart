import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:fqapp/hiker/haikuo_clipboard.dart';
import 'package:fqapp/hiker/haikuo_codec.dart';
import 'package:fqapp/hiker/haikuo_play_bridge.dart';
import 'package:fqapp/hiker/haikuo_program.dart';
import 'package:fqapp/hiker/haikuo_store.dart';
import 'package:fqapp/hiker/hiker_sites.dart';
import 'package:fqapp/widgets/site_grid_dialog.dart';

/// 海阔移植一期核心链验收（2026-12-05）：
/// 真规则 JSON（火蚁内置规则仓的真规则「草榴视频」，含 find_rule/
/// detail_find_rule/searchFind 全套）→ HaikuoCodec 解码 → HaikuoStore
/// 入存储 → 站点列表共用区出条目 → 分享口令往返 → 长按卸载真删 →
/// play 桥载荷映射 DramaPlaySource。运行页（WebView 真页取数）与
/// 播放器出画只能真机验，本文件不冒充。
String _realRuleJson() =>
    File('test/fixtures/hiker_real_rule.json').readAsStringSync();

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('核心链：解码 → 存储 → 共用区条目', () {
    late Directory rootDir;
    late HaikuoStore store;

    setUp(() {
      rootDir = Directory.systemTemp.createTempSync('hiker_chain');
      store = HaikuoStore(rootOverride: rootDir);
    });

    tearDown(() {
      if (rootDir.existsSync()) rootDir.deleteSync(recursive: true);
    });

    test('真规则 JSON 经 Codec 解码出可执行条目', () {
      final programs = HaikuoCodec.parseText(_realRuleJson());
      expect(programs, hasLength(1));
      final program = programs.single;
      expect(program.name, '🔞草榴视频');
      // 这条真规则是声明式规则（kind=rule，非 pages 小程序型），
      // 运行页对两类都走同一套运行时出首页。
      expect(program.kind, HaikuoKind.rule);
      expect(program.id, isNotEmpty);
    });

    test('入存储后共用区出条目（插件区、视频组、带 hiker 标记）', () async {
      final result = await store.importText(_realRuleJson(), origin: '测试');
      expect(result.total, 1);
      final stored = await store.list();
      expect(stored, hasLength(1));

      final entries = await hikerPluginZoneEntries(store: store);
      expect(entries, hasLength(1));
      final entry = entries.single;
      expect(entry.id, hikerSiteIdOf(stored.single));
      expect(entry.id, startsWith(hikerSiteIdPrefix));
      expect(entry.name, '🔞草榴视频');
      expect(entry.zone, SiteGridZone.plugin);
      expect(entry.group, SiteGridGroup.video);
    });

    test('分享口令往返：编口令 → 新仓库导入 → 同一条目回来', () async {
      await store.importText(_realRuleJson(), origin: '测试');
      final stored = (await store.list()).single;
      final siteId = hikerSiteIdOf(stored);

      final code = await hikerShareCodeForSite(siteId, store: store);
      expect(code, isNotNull);
      expect(code, contains('￥home_rule￥'));

      final otherDir = Directory.systemTemp.createTempSync('hiker_roundtrip');
      addTearDown(() {
        if (otherDir.existsSync()) otherDir.deleteSync(recursive: true);
      });
      final other = HaikuoStore(rootOverride: otherDir);
      final back = await other.importText(code!, origin: '口令');
      expect(back.total, 1);
      final restored = (await other.list()).single;
      expect(restored.id, stored.id);
      expect(restored.name, stored.name);
    });

    test('长按卸载真删：条目消失且换新仓库实例重读也不复活', () async {
      await store.importText(_realRuleJson(), origin: '测试');
      final stored = (await store.list()).single;
      final siteId = hikerSiteIdOf(stored);

      final done = await uninstallHikerSite(siteId, store: store);
      expect(done, isTrue);
      expect(await store.list(), isEmpty);
      expect(await hikerPluginZoneEntries(store: store), isEmpty);

      // 「重启」口径：同目录新建仓库实例重读落盘文件，仍为空。
      final reopened = HaikuoStore(rootOverride: rootDir);
      expect(await reopened.list(), isEmpty);
      // 再卸一次回 false（不存在）。
      expect(await uninstallHikerSite(siteId, store: store), isFalse);
    });
  });

  group('play 桥载荷 → DramaPlaySource 映射', () {
    Map<String, dynamic> payload() => {
      'url': 'https://cdn.example.com/v/ep1.m3u8',
      'title': '第1集',
      'series': '测试剧',
      'headers': {
        'Referer': 'https://site.example.com/',
        'User-Agent': 'UA-test',
      },
      'lines': [
        {
          'name': '线路A',
          'url': 'https://cdn.example.com/v/ep1.m3u8',
          'headers': {
            'Referer': 'https://site.example.com/',
            'User-Agent': 'UA-test',
          },
        },
        {
          'name': '线路B',
          'url': 'https://cdn2.example.com/v/ep1.m3u8',
          'headers': {
            'Referer': 'https://site.example.com/',
            'User-Agent': 'UA-test',
          },
        },
        {
          'name': '线路C',
          'url': 'https://cdn3.example.com/v/ep1.m3u8',
          'headers': {'Referer': 'https://other.example.com/'},
        },
      ],
      'episodes': ['第1集', '第2集'],
      'index': 0,
    };

    test('载荷解析：主地址/头/线路/分集齐全', () {
      final request = haikuoPlayRequestFromPayload(
        payload(),
        fallbackTitle: '规则名',
      );
      expect(request.url, 'https://cdn.example.com/v/ep1.m3u8');
      expect(request.headers['Referer'], 'https://site.example.com/');
      expect(request.lines, hasLength(3));
      expect(request.episodes, ['第1集', '第2集']);
      expect(request.index, 0);
      expect(request.series, '测试剧');
    });

    test('映射：主线路进 url/headers，同头线路进 variants、异头不塞', () {
      final request = haikuoPlayRequestFromPayload(
        payload(),
        fallbackTitle: '规则名',
      );
      final source = haikuoPlaySourceForLine(request, request.lines.first);
      expect(source.url, 'https://cdn.example.com/v/ep1.m3u8');
      expect(source.headers['User-Agent'], 'UA-test');
      // 线路B 同头 → variant；线路C 异头 → 不进（DramaPlayVariant 无头字段）。
      expect(source.variants, hasLength(1));
      expect(source.variants.single.name, '线路B');
      expect(source.variants.single.url, 'https://cdn2.example.com/v/ep1.m3u8');
      // toResponse 形状与播放页契约一致。
      final response = source.toResponse();
      expect(response['video_url'], source.url);
      expect(response['headers'], source.headers);
    });

    test('无线路表时兜底一条主线路', () {
      final request = haikuoPlayRequestFromPayload({
        'url': 'https://cdn.example.com/live.m3u8',
        'title': '直播',
      }, fallbackTitle: '规则名');
      expect(request.lines, hasLength(1));
      expect(request.lines.single.url, 'https://cdn.example.com/live.m3u8');
    });
  });

  group('剪切板口令弹窗（影视区触发点）', () {
    late Directory rootDir;
    late HaikuoStore store;
    late InMemoryHaikuoClipboardSeenStore seen;

    setUp(() {
      SharedPreferences.setMockInitialValues({});
      rootDir = Directory.systemTemp.createTempSync('hiker_clip');
      store = HaikuoStore(rootOverride: rootDir);
      seen = InMemoryHaikuoClipboardSeenStore();
    });

    tearDown(() {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(SystemChannels.platform, null);
      if (rootDir.existsSync()) rootDir.deleteSync(recursive: true);
    });

    void mockClipboard(String text) {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(SystemChannels.platform, (call) async {
            if (call.method == 'Clipboard.getData') return {'text': text};
            if (call.method == 'Clipboard.setData') return null;
            return null;
          });
    }

    testWidgets('复制口令 → 弹窗 → 立即导入 → 入存储；同口令不再弹', (
      tester,
    ) async {
      // 先把真规则编成口令放进「剪切板」。
      final programs = HaikuoCodec.parseText(_realRuleJson());
      final code = HaikuoCodec.buildShareCode(programs.single);
      mockClipboard(code);

      late BuildContext hostContext;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Builder(
              builder: (context) {
                hostContext = context;
                return const SizedBox.shrink();
              },
            ),
          ),
        ),
      );

      bool? imported;
      final future = maybePromptHaikuoClipboardImport(
        hostContext,
        store: store,
        seenStore: seen,
      ).then((value) => imported = value);
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('hiker-clipboard-confirm')), findsOneWidget);
      expect(find.textContaining('草榴视频'), findsWidgets);

      await tester.tap(
        find.byKey(const ValueKey('hiker-clipboard-confirm-ok')),
      );
      // 入存储是多步真文件 IO：runAsync（真事件循环推进 IO）与
      // pump（假区排空续延）必须交替，单靠一边会死锁——本树既有
      // 测试的 pumpUntilFound 同此口径。
      for (var i = 0; i < 60 && imported == null; i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 100)),
        );
        await tester.pump(const Duration(milliseconds: 50));
      }
      await tester.pumpAndSettle();
      await future;
      expect(imported, isTrue);
      final stored = await tester.runAsync(() => store.list());
      expect(stored, hasLength(1));
      expect(stored!.single.name, '🔞草榴视频');

      // 同一口令第二次查：摘要已落，不再弹窗、回 false。
      imported = null;
      final again = maybePromptHaikuoClipboardImport(
        hostContext,
        store: store,
        seenStore: seen,
      ).then((value) => imported = value);
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('hiker-clipboard-confirm')), findsNothing);
      await again;
      expect(imported, isFalse);
    });

    testWidgets('普通文本不弹窗', (tester) async {
      mockClipboard('今天天气不错，晚上吃火锅');
      late BuildContext hostContext;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Builder(
              builder: (context) {
                hostContext = context;
                return const SizedBox.shrink();
              },
            ),
          ),
        ),
      );
      final result = await maybePromptHaikuoClipboardImport(
        hostContext,
        store: store,
        seenStore: seen,
      );
      await tester.pumpAndSettle();
      expect(result, isFalse);
      expect(find.byKey(const ValueKey('hiker-clipboard-confirm')), findsNothing);
      expect(await tester.runAsync(() => store.list()), isEmpty);
    });
  });
}
