import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:fqapp/hiker/haikuo_codec.dart';
import 'package:fqapp/hiker/haikuo_program.dart';
import 'package:fqapp/hiker/haikuo_site_client.dart';
import 'package:fqapp/widgets/home/drama_site_grid.dart';

/// 壳网格筛选行验收（数据驱动呈现＋点选回灌）：海阔规则的
/// 筛选声明进壳网格的筛选行，点选后回灌规则请求、列表真变。
/// 假桥按 MY_URL 分段回放条目（与 hiker_native_test 同口径）。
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

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUpAll(() {
    SharedPreferences.setMockInitialValues({});
  });

  testWidgets('网格出规则的筛选选项，点选后列表按选择刷新', (tester) async {
    final text = File(
      'test/fixtures/hiker_phase3_tangyuan.json',
    ).readAsStringSync();
    final programs = HaikuoCodec.parseText(text, origin: '测试');
    final HaikuoProgram program = programs.first;
    final fake = FakeHkEval();
    final client = haikuoClientForProgram(program, evalFn: fake.call);
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          // 网格本体是 sliver 组，与页面里同口径包进滚动视图。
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
    // 筛选行由规则数据驱动：地区组选项「港台」在壳面出现。
    expect(find.text('港台'), findsOneWidget);
    expect(find.text('剧|duanju/dushi|new||'), findsOneWidget);
    await tester.tap(find.text('港台'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
    // 点选回灌规则请求：最新一次目录 MY_URL 带 gangtai 段。
    expect(fake.lastMyUrl, contains('gangtai'));
    expect(find.text('剧|duanju/dushi|new|gangtai|'), findsOneWidget);
  });
}
