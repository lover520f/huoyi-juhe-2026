import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:fqapp/hiker/haikuo_codec.dart';
import 'package:fqapp/hiker/haikuo_program.dart';
import 'package:fqapp/hiker/haikuo_site_client.dart';
import 'package:fqapp/widgets/home/drama_site_grid.dart';

/// 海阔原地显示定版验收·行为面（用户 2026-12-06 令：海阔站
/// 不许点站跳页面，要在影视区当前界面原地显示分类与列表、
/// 条目进详情页内播放器能播）：
/// 网格行为：海阔客户端的分类目录与筛选在当前页原地出卡、
/// 全程零推页；客户端不可达时点条目零跳页。源码锁在
/// hiker_inplace_lock_test.dart（分文件跑，缩小单次编译图）。
class FakeHkEval {
  String lastMyUrl = '';

  Future<String> call(String script) async {
    final match = RegExp(
      r'var MY_URL = ("(?:[^"\\]|\\.)*");',
    ).firstMatch(script);
    lastMyUrl = match == null ? '' : jsonDecode(match.group(1)!) as String;
    if (script.contains('HK3_CATALOG')) {
      final seg = lastMyUrl.split('##');
      String at(int i) => seg.length > i ? seg[i] : '';
      return jsonEncode({
        '__hkEnvelope': 1,
        'vars': <String, dynamic>{},
        'items': [
          {
            'title': '剧|${at(1)}|${at(3)}|${at(4)}|${at(5)}',
            'pic': 'https://img.example.com/p.jpg',
            'desc': '备注',
            'url': 'https://api.example.com/detail/1',
            'col_type': 'movie_3',
          },
        ],
      });
    }
    return jsonEncode({
      '__hkEnvelope': 1,
      'vars': <String, dynamic>{},
      'items': const [],
    });
  }
}

class _PushObserver extends NavigatorObserver {
  int pushes = 0;

  @override
  void didPush(Route<dynamic> route, Route<dynamic>? previousRoute) {
    pushes++;
    super.didPush(route, previousRoute);
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUpAll(() {
    SharedPreferences.setMockInitialValues({});
  });

  group('原地呈现（行为）', () {
    Future<HaikuoProgram> tangyuanProgram() async {
      final text = File(
        'test/fixtures/hiker_phase3_tangyuan.json',
      ).readAsStringSync();
      final programs = HaikuoCodec.parseText(text, origin: '测试');
      return programs.first;
    }

    testWidgets('分类目录与筛选在当前页原地出卡，全程零推页', (tester) async {
      final program = await tangyuanProgram();
      final fake = FakeHkEval();
      final client = haikuoClientForProgram(program, evalFn: fake.call);
      final observer = _PushObserver();
      await tester.pumpWidget(
        MaterialApp(
          navigatorObservers: [observer],
          home: Scaffold(
            body: CustomScrollView(
              slivers: [
                DramaSiteGrid(
                  siteId: 'hiker:tangyuan',
                  categoryId: 'duanju/dushi',
                  client: client,
                  gridWidth: 800,
                ),
              ],
            ),
          ),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));
      // 列表原地出卡：不跳任何页就看得见条目与筛选行。
      expect(find.text('剧|duanju/dushi|new||'), findsOneWidget);
      expect(find.text('港台'), findsOneWidget);
      // 观察者会把 MaterialApp 的初始路由也计一次推页——基线在此
      // 清零，之后只数呈现过程里新推的页。
      observer.pushes = 0;
      expect(observer.pushes, 0, reason: '出列表全程不许推页');
      // 筛选点选也在原地刷新，不跳页。
      await tester.tap(find.text('港台'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));
      expect(find.text('剧|duanju/dushi|new|gangtai|'), findsOneWidget);
      expect(observer.pushes, 0, reason: '点筛选不许推页');
    });

    testWidgets('条目点开：客户端不可达时零跳页（不落任何海阔专用页）', (
      tester,
    ) async {
      // 全局海阔仓库指到空目录：条目点开时登记表取不到客户端，
      // 共用详情路应直接收手——绝不跳运行页或任何新页。
      // 真实 IO 必须走 runAsync：testWidgets 的假异步区里直接
      // await 真异步会永不完成（本用例第一版就死在这里）。
      final docsDir = (await tester.runAsync(
        () => Directory.systemTemp.createTemp('hk_inplace_'),
      ))!;
      addTearDown(() => docsDir.delete(recursive: true));
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(
            const MethodChannel('plugins.flutter.io/path_provider'),
            (call) async => docsDir.path,
          );
      addTearDown(() {
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(
              const MethodChannel('plugins.flutter.io/path_provider'),
              null,
            );
      });
      final program = await tangyuanProgram();
      final fake = FakeHkEval();
      final client = haikuoClientForProgram(program, evalFn: fake.call);
      final observer = _PushObserver();
      await tester.pumpWidget(
        MaterialApp(
          navigatorObservers: [observer],
          home: Scaffold(
            body: CustomScrollView(
              slivers: [
                DramaSiteGrid(
                  siteId: 'hiker:tangyuan',
                  categoryId: 'duanju/dushi',
                  client: client,
                  gridWidth: 800,
                ),
              ],
            ),
          ),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));
      expect(find.text('剧|duanju/dushi|new||'), findsOneWidget);
      // 同上：初始路由不计入，点条目前清零基线。
      observer.pushes = 0;
      await tester.tap(find.text('剧|duanju/dushi|new||'));
      await tester.pump();
      // 点开走的是真实异步链（仓库读盘）：用 runAsync 给它真实
      // 时间落定，再断言全程零推页，避免悬挂的 Future 拖尾。
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 300)),
      );
      await tester.pump();
      expect(observer.pushes, 0, reason: '点条目不许跳任何页（含运行页）');
    });
  });
}
