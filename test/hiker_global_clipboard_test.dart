import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:fqapp/hiker/haikuo_clipboard.dart';
import 'package:fqapp/hiker/haikuo_clipboard_global.dart';
import 'package:fqapp/hiker/haikuo_codec.dart';
import 'package:fqapp/hiker/haikuo_store.dart';
import 'package:fqapp/hiker/hiker_sites.dart';

/// 剪贴板口令全局弹窗验收（用户 2026-12-05 定版）：不绑任何
/// 页面——任意普通页面（本文件用短剧区替身页）在前台时，
/// 剪贴板置入口令就弹导入确认，且只弹一次。三条护栏逐条验：
/// 同内容只弹一次（摘要集合）、App 自复制不回弹、已导入过的
/// 同一口令不重弹。多条口令弹批量名单窗、确认后一次全导。
String _realRuleJson() =>
    File('test/fixtures/hiker_real_rule.json').readAsStringSync();

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory rootDir;
  late HaikuoStore store;
  late InMemoryHaikuoClipboardSeenSetStore seenSet;

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    rootDir = Directory.systemTemp.createTempSync('hiker_global');
    store = HaikuoStore(rootOverride: rootDir);
    seenSet = InMemoryHaikuoClipboardSeenSetStore();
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

  String shareCode() =>
      HaikuoCodec.buildShareCode(HaikuoCodec.parseText(_realRuleJson()).single);

  /// 真文件 IO 与假时钟交替推进（本树既有口径）：等到条件成立
  /// 或次数耗尽。
  Future<void> pumpUntil(WidgetTester tester, bool Function() done) async {
    for (var i = 0; i < 80 && !done(); i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 50)),
      );
      await tester.pump(const Duration(milliseconds: 50));
    }
    await tester.pump();
  }

  /// 在一张普通页（短剧区替身）上跑全局检测，返回导入结果。
  Future<bool?> runGlobalOnPlainPage(WidgetTester tester) async {
    late BuildContext hostContext;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          appBar: AppBar(title: const Text('短剧')),
          body: Builder(
            builder: (context) {
              hostContext = context;
              return const Center(child: Text('短剧区替身页'));
            },
          ),
        ),
      ),
    );
    bool? result;
    var finished = false;
    maybePromptHaikuoClipboardImportGlobally(
      hostContext,
      store: store,
      seenSetStore: seenSet,
    ).then((value) {
      result = value;
      finished = true;
    });
    await pumpUntil(tester, () => finished);
    return result;
  }

  testWidgets('普通页面前台置入口令 → 弹窗出现、导入成功、再查不重弹', (tester) async {
    mockClipboard(shareCode());
    late BuildContext hostContext;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          appBar: AppBar(title: const Text('短剧')),
          body: Builder(
            builder: (context) {
              hostContext = context;
              return const Center(child: Text('短剧区替身页'));
            },
          ),
        ),
      ),
    );

    bool? imported;
    var finished = false;
    maybePromptHaikuoClipboardImportGlobally(
      hostContext,
      store: store,
      seenSetStore: seenSet,
    ).then((value) {
      imported = value;
      finished = true;
    });
    await pumpUntil(
      tester,
      () => tester.any(find.byKey(const ValueKey('hiker-clipboard-confirm'))),
    );
    expect(
      find.byKey(const ValueKey('hiker-clipboard-confirm')),
      findsOneWidget,
    );

    await tester.tap(find.byKey(const ValueKey('hiker-clipboard-confirm-ok')));
    await pumpUntil(tester, () => finished);
    expect(imported, isTrue);
    final stored = await tester.runAsync(() => store.list());
    expect(stored, hasLength(1));

    // 同一份剪贴板再查：只弹过一次，不重弹。
    finished = false;
    imported = null;
    maybePromptHaikuoClipboardImportGlobally(
      hostContext,
      store: store,
      seenSetStore: seenSet,
    ).then((value) {
      imported = value;
      finished = true;
    });
    await pumpUntil(tester, () => finished);
    expect(imported, isFalse);
    expect(find.byKey(const ValueKey('hiker-clipboard-confirm')), findsNothing);
  });

  testWidgets('护栏二：App 自复制的口令不回弹', (tester) async {
    final code = shareCode();
    mockClipboard(code);
    // 模拟分享动作：口令由 App 自己复制出去，已登记自复制摘要。
    await markHaikuoClipboardSelfCopy(code, seenSetStore: seenSet);
    final result = await runGlobalOnPlainPage(tester);
    expect(result, isFalse);
    expect(find.byKey(const ValueKey('hiker-clipboard-confirm')), findsNothing);
    expect(await tester.runAsync(() => store.list()), isEmpty);
  });

  testWidgets('护栏三：已导入过的同一口令不重弹（摘要没见过也拦）', (tester) async {
    // 先经正常导入链把规则导进仓库；剪贴板放它的分享口令；
    // 已处理摘要集合是全新的——拦它的是「已导入」判定本身。
    // （真文件 IO 须走 runAsync，裸 await 在假时钟区会死锁。）
    await tester.runAsync(
      () => store.importText(_realRuleJson(), origin: '测试'),
    );
    mockClipboard(shareCode());
    final result = await runGlobalOnPlainPage(tester);
    expect(result, isFalse);
    expect(find.byKey(const ValueKey('hiker-clipboard-confirm')), findsNothing);
  });

  testWidgets('多条口令弹批量名单窗：列全名单、确认后一次全导', (tester) async {
    final jsonA = _realRuleJson();
    final jsonB = _realRuleJson().replaceFirst('🔞草榴视频', '🔞别站');
    final codeA = HaikuoCodec.buildShareCode(
      HaikuoCodec.parseText(jsonA).single,
    );
    final codeB = HaikuoCodec.buildShareCode(
      HaikuoCodec.parseText(jsonB).single,
    );
    mockClipboard('$codeA\n$codeB');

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
    var finished = false;
    maybePromptHaikuoClipboardImportGlobally(
      hostContext,
      store: store,
      seenSetStore: seenSet,
    ).then((value) {
      imported = value;
      finished = true;
    });
    await pumpUntil(
      tester,
      () => tester.any(find.byKey(const ValueKey('hiker-clipboard-list'))),
    );
    expect(find.byKey(const ValueKey('hiker-clipboard-list')), findsOneWidget);
    expect(find.textContaining('草榴视频'), findsWidgets);
    expect(find.textContaining('别站'), findsWidgets);

    await tester.tap(find.byKey(const ValueKey('hiker-clipboard-list-all')));
    await pumpUntil(tester, () => finished);
    expect(imported, isTrue);
    final stored = await tester.runAsync(() => store.list());
    expect(stored, hasLength(2));
  });

  testWidgets('全局守望：任意页面回前台触发一次、再触发不重弹', (tester) async {
    mockClipboard(shareCode());
    final navigatorKey = GlobalKey<NavigatorState>();
    await tester.pumpWidget(
      MaterialApp(
        navigatorKey: navigatorKey,
        home: const Scaffold(body: Center(child: Text('任意普通页'))),
      ),
    );
    final watcher = HaikuoClipboardGlobalWatcher.instance;
    watcher.bind(navigatorKey, store: store, seenSetStore: seenSet);
    addTearDown(watcher.unbind);

    // 绑定时的首帧检查就应把弹窗带出来（冷启动口径）。
    await pumpUntil(
      tester,
      () => tester.any(find.byKey(const ValueKey('hiker-clipboard-confirm'))),
    );
    expect(
      find.byKey(const ValueKey('hiker-clipboard-confirm')),
      findsOneWidget,
    );
    await tester.tap(
      find.byKey(const ValueKey('hiker-clipboard-confirm-cancel')),
    );
    await pumpUntil(
      tester,
      () => !tester.any(find.byKey(const ValueKey('hiker-clipboard-confirm'))),
    );

    // 再次回前台检查：同一份内容不再弹（裸 await 平台通道在假
    // 时钟区会死锁，照例用 runAsync/pump 交替推进）。
    var secondDone = false;
    watcher.checkNow().then((_) => secondDone = true);
    await pumpUntil(tester, () => secondDone);
    expect(find.byKey(const ValueKey('hiker-clipboard-confirm')), findsNothing);
  });
}
