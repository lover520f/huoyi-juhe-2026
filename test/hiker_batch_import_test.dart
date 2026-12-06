import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

import 'package:fqapp/hiker/haikuo_clipboard.dart';
import 'package:fqapp/hiker/haikuo_codec.dart';
import 'package:fqapp/hiker/haikuo_store.dart';

/// 口令批量导入验收（用户 2026-12-05 口径＋真实样本格式）：
/// 整段粘贴文本里「小程序：名称」一行＋「云5oooole/短码」一行
/// 反复出现，解析器逐条抽出（名称, 口令）；逐条导入、同名
/// 替换逐条生效、完事中文汇总（成功逐条列名、失败列名＋原因）。
///
/// 真实样本的 9 条全是云 5 口令：云 5 取回地址未公开（官方
/// 导入器闭源，编解码层明文口径），本机导不进来——批量层
/// 对这批样本的正确行为是「9 条全抽出、逐条试导、逐条以
/// 云 5 原因记失败账」，活体成功另用可离线解析的 ￥ 口令
/// 批量夹具验（含同名 PornTube 后者胜出）。
const _userBatchBlob = '''
小程序：🔞桃色书屋
云5oooole/gsab
小程序：🔞JavMenu
云5oooole/pbw7
小程序：🔞藏精阁
云5oooole/cysw
小程序：🔞HBook
云5oooole/af3g
小程序：🔞黄文阁
云5oooole/nhwu
小程序：🔞刘备文
云5oooole/ke3t
小程序：🔞PornTube
云5oooole/xyp5
小程序：🔞PornTube
云5oooole/ycm6
小程序：🔞涩涩小说
云5oooole/6h74
''';

const _userNames = [
  '🔞桃色书屋',
  '🔞JavMenu',
  '🔞藏精阁',
  '🔞HBook',
  '🔞黄文阁',
  '🔞刘备文',
  '🔞PornTube',
  '🔞PornTube',
  '🔞涩涩小说',
];

const _userCodes = [
  '云5oooole/gsab',
  '云5oooole/pbw7',
  '云5oooole/cysw',
  '云5oooole/af3g',
  '云5oooole/nhwu',
  '云5oooole/ke3t',
  '云5oooole/xyp5',
  '云5oooole/ycm6',
  '云5oooole/6h74',
];

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('解析层：用户真实样本（名牌＋云 5 短码 ×9）', () {
    test('逐条抽出 9 条（名称, 口令），顺序与原文一致', () {
      final entries = HaikuoCodec.extractShareEntries(_userBatchBlob);
      expect(entries, hasLength(9));
      expect(entries.map((e) => e.code), _userCodes);
      expect(entries.map((e) => e.nameHint), _userNames);
      // 两条同名 PornTube：名牌相同、口令不同，各占一条。
      expect(entries[6].nameHint, '🔞PornTube');
      expect(entries[7].nameHint, '🔞PornTube');
      expect(entries[6].code, isNot(entries[7].code));
    });

    test('剪贴板扫描同样认出 9 个候选，名单带名牌', () {
      final candidates = HaikuoClipboardScan.extract(_userBatchBlob);
      expect(candidates, hasLength(9));
      expect(candidates.map((c) => c.label), _userNames);
      expect(candidates.map((c) => c.text), _userCodes);
    });

    test('单条老格式不回归：单个云短码、无名牌、普通文本', () {
      final single = HaikuoCodec.extractShareEntries('云6oooole/abc123');
      expect(single, hasLength(1));
      expect(single.single.nameHint, isNull);
      expect(HaikuoCodec.extractShareEntries('今天天气不错'), isEmpty);
      final named = HaikuoCodec.extractShareEntries(
        '小程序：🔞只有一条\n云5oooole/zz99',
      );
      expect(named, hasLength(1));
      expect(named.single.nameHint, '🔞只有一条');
    });
  });

  group('批量导入：用户样本 9 条（云 5 取回未公开，逐条记失败账）', () {
    late Directory rootDir;
    late HaikuoStore store;

    setUp(() {
      rootDir = Directory.systemTemp.createTempSync('hiker_batch');
      store = HaikuoStore(rootOverride: rootDir);
    });

    tearDown(() {
      if (rootDir.existsSync()) rootDir.deleteSync(recursive: true);
    });

    test('9 条逐条试导、全数以云 5 原因失败、汇总逐条列名＋原因', () async {
      final batch = await store.importTextBatch(_userBatchBlob, origin: '测试');
      expect(batch.entries, hasLength(9));
      expect(batch.successCount, 0);
      expect(batch.failureCount, 9);
      for (var i = 0; i < 9; i++) {
        expect(batch.entries[i].label, _userNames[i]);
        expect(batch.entries[i].code, _userCodes[i]);
        expect(batch.entries[i].error, contains('云剪贴板5'));
        expect(batch.entries[i].error, contains('取回地址未公开'));
      }
      // 两条 PornTube 各占一条失败账（xyp5 在前、ycm6 在后）。
      expect(batch.entries[6].label, '🔞PornTube');
      expect(batch.entries[7].label, '🔞PornTube');
      expect(batch.summary, contains('失败 9 条'));
      for (final name in _userNames.toSet()) {
        expect(batch.summary, contains(name));
      }
      expect(await store.list(), isEmpty);
    });
  });

  group('批量导入：可解析口令（同名后者胜出）', () {
    late Directory rootDir;
    late HaikuoStore store;

    setUp(() {
      rootDir = Directory.systemTemp.createTempSync('hiker_batch_ok');
      store = HaikuoStore(rootOverride: rootDir);
    });

    tearDown(() {
      if (rootDir.existsSync()) rootDir.deleteSync(recursive: true);
    });

    String fixtureJson(String title, {bool tweaked = false}) {
      var json = File('test/fixtures/hiker_real_rule.json').readAsStringSync();
      json = json.replaceFirst('🔞草榴视频', title);
      if (tweaked) json = json.replaceFirst('hot&recent', 'hot&recentX');
      return json;
    }

    String codeOf(String json) =>
        HaikuoCodec.buildShareCode(HaikuoCodec.parseText(json).single);

    test('三条 ￥ 口令一次全导：同名 PornTube 后者胜出、汇总列名', () async {
      final codeV1 = codeOf(fixtureJson('🔞PornTube'));
      final codeV2 = codeOf(fixtureJson('🔞PornTube', tweaked: true));
      final codeOther = codeOf(fixtureJson('🔞别站'));
      final blob =
          '小程序：🔞PornTube\n$codeV1\n'
          '小程序：🔞PornTube\n$codeV2\n'
          '小程序：🔞别站\n$codeOther';

      final batch = await store.importTextBatch(blob, origin: '测试');
      expect(batch.entries, hasLength(3));
      expect(batch.successCount, 3);
      expect(batch.failureCount, 0);
      expect(batch.replacedNames, ['🔞PornTube']);
      expect(batch.summary, contains('成功 3 条'));

      final stored = await store.list();
      // 同名只剩一条、内容是后到的新版；另一站并存。
      expect(stored, hasLength(2));
      final porn = stored.singleWhere((p) => p.name == '🔞PornTube');
      expect(porn.rawJson, contains('hot&recentX'));
      expect(stored.map((p) => p.name), contains('🔞别站'));
    });

    test('单条口令走批量入口只包成一条账（老格式不回归）', () async {
      final code = codeOf(fixtureJson('🔞草榴视频'));
      final batch = await store.importTextBatch(code, origin: '测试');
      expect(batch.entries, hasLength(1));
      expect(batch.successCount, 1);
      expect(await store.list(), hasLength(1));
    });
  });
}
