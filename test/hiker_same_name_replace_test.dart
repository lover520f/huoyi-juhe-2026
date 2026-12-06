import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

import 'package:fqapp/hiker/haikuo_program.dart';
import 'package:fqapp/hiker/haikuo_store.dart';
import 'package:fqapp/hiker/hiker_sites.dart';

/// 同名规则原位替换验收（用户 2026-12-05 口径）：同名不同内容
/// 的规则二次导入 → 新规则直接替换旧的——条目不重、id 不变
/// （插件区壳位与按 id 挂钩的启用状态天然保留）、列表位置
/// 不动、内容整体换新；结果带 replacedNames 供界面点名
/// 「已替换同名规则「X」」。
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('同名替换（仓库层）', () {
    late Directory rootDir;
    late HaikuoStore store;

    setUp(() {
      rootDir = Directory.systemTemp.createTempSync('hiker_replace');
      store = HaikuoStore(rootOverride: rootDir);
    });

    tearDown(() {
      if (rootDir.existsSync()) rootDir.deleteSync(recursive: true);
    });

    HaikuoProgram program(String name, String body, DateTime at) =>
        HaikuoProgram(
          id: HaikuoProgram.makeId(name, body),
          name: name,
          kind: HaikuoKind.rule,
          url: body,
          rawJson: body,
          importedAt: at,
        );

    test('同名二次导入：一条不重、id 不变、位置不动、内容换新', () async {
      final t1 = DateTime(2026, 12, 1, 10);
      final t2 = DateTime(2026, 12, 2, 10);
      final t3 = DateTime(2026, 12, 3, 10);
      final v1 = program('测试规则', 'body-v1', t2);
      await store.addAll([
        program('垫底规则', 'body-x', t1),
        v1,
        program('置顶规则', 'body-y', t3),
      ]);
      var stored = await store.list();
      expect(stored.map((p) => p.name), ['置顶规则', '测试规则', '垫底规则']);

      final v2 = program('测试规则', 'body-v2', DateTime(2026, 12, 5, 10));
      final result = await store.addAll([v2]);
      expect(result.replacedNames, ['测试规则']);
      expect(result.updated, hasLength(1));

      stored = await store.list();
      expect(stored, hasLength(3));
      // 位置原位：没有因为换了新版就跳到最前面。
      expect(stored.map((p) => p.name), ['置顶规则', '测试规则', '垫底规则']);
      final replaced = stored.singleWhere((p) => p.name == '测试规则');
      expect(replaced.id, v1.id);
      expect(replaced.url, 'body-v2');
      expect(replaced.rawJson, 'body-v2');
      expect(replaced.importedAt, t2);

      // 插件区条目：同名只出一条，条目 id 与替换前一致（壳位保留）。
      final entries = await hikerPluginZoneEntries(store: store);
      final mine = entries.where((e) => e.name == '测试规则').toList();
      expect(mine, hasLength(1));
      expect(mine.single.id, hikerSiteIdOf(v1));
    });

    test('同 id 重复导入不算替换、位置也不动', () async {
      final t1 = DateTime(2026, 12, 1, 10);
      final t2 = DateTime(2026, 12, 2, 10);
      final v1 = program('测试规则', 'body-v1', t1);
      await store.addAll([program('另一条', 'body-z', t2), v1]);
      final again = await store.addAll([
        program('测试规则', 'body-v1', DateTime(2026, 12, 5, 10)),
      ]);
      expect(again.replacedNames, isEmpty);
      expect(again.updated, hasLength(1));
      final stored = await store.list();
      expect(stored.map((p) => p.name), ['另一条', '测试规则']);
    });
  });

  group('同名替换（导入链：真规则 JSON 改一字）', () {
    late Directory rootDir;
    late HaikuoStore store;

    setUp(() {
      rootDir = Directory.systemTemp.createTempSync('hiker_replace_json');
      store = HaikuoStore(rootOverride: rootDir);
    });

    tearDown(() {
      if (rootDir.existsSync()) rootDir.deleteSync(recursive: true);
    });

    test('同名规则经 importText 二次导入只剩一条且是新版', () async {
      final jsonV1 = File(
        'test/fixtures/hiker_real_rule.json',
      ).readAsStringSync();
      final jsonV2 = jsonV1.replaceFirst('hot&recent', 'hot&recentX');
      expect(jsonV2, isNot(jsonV1));

      await store.importText(jsonV1, origin: '测试');
      final result = await store.importText(jsonV2, origin: '测试');
      expect(result.replacedNames, ['🔞草榴视频']);

      final stored = await store.list();
      expect(stored, hasLength(1));
      expect(stored.single.rawJson, contains('hot&recentX'));
    });
  });
}
