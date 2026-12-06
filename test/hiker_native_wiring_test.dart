import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:fqapp/hiker/haikuo_codec.dart';
import 'package:fqapp/hiker/haikuo_program.dart';
import 'package:fqapp/hiker/haikuo_store.dart';
import 'package:fqapp/hiker/hiker_sites.dart';

/// 海阔原生化接线验收：站点 id 路（SourceRegistry 的 `hiker:`
/// 分支的被调方）建得出客户端、选站路径源码级零回落锁定。
/// 与 hiker_native_test（五面普查＋筛选）分文件跑，缩小单次
/// 编译图（本机内存紧时整图编译易被 OOM 杀）。
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUpAll(() {
    SharedPreferences.setMockInitialValues({});
  });

  HaikuoProgram programFromFixture(String file) {
    final text = File('test/fixtures/$file').readAsStringSync();
    final programs = HaikuoCodec.parseText(text, origin: '测试');
    if (programs.isEmpty) throw StateError('夹具 $file 没解出条目');
    return programs.first;
  }

  test('站点 id 路：在库海阔站建得出原生客户端', () async {
    final rootDir = await Directory.systemTemp.createTemp('hk_wiring_');
    addTearDown(() => rootDir.delete(recursive: true));
    final store = HaikuoStore(rootOverride: rootDir);
    final programs = [
      programFromFixture('hiker_phase3_tangyuan.json'),
      programFromFixture('hiker_phase3_pages.json'),
      programFromFixture('hiker_phase3_selector.json'),
      programFromFixture('hiker_phase3_link.json'),
      programFromFixture('hiker_hghubx_sample.json'),
    ];
    await store.addAll(programs, origin: '测试');
    for (final program in programs) {
      final client = await haikuoClientForSiteId(
        'hiker:${program.id}',
        store: store,
      );
      expect(client, isNotNull, reason: '${program.name} 站点 id 路应建得出客户端');
    }
    expect(await haikuoClientForSiteId('other:1', store: store), isNull);
    expect(
      await haikuoClientForSiteId('hiker:not-exist', store: store),
      isNull,
    );
  });

  test('站名缓存：条目装载焐热后同步可取', () async {
    final rootDir = await Directory.systemTemp.createTemp('hk_names_');
    addTearDown(() => rootDir.delete(recursive: true));
    final store = HaikuoStore(rootOverride: rootDir);
    final program = programFromFixture('hiker_phase3_tangyuan.json');
    await store.addAll([program], origin: '测试');
    final entries = await hikerPluginZoneEntries(store: store);
    expect(entries, hasLength(1));
    expect(hikerSiteNameSync('hiker:${program.id}'), program.name);
    expect(await hikerShellSiteIds(store: store), ['hiker:${program.id}']);
  });

  group('选站路径零回落（源码级锁定）', () {
    test('两页选站路径不再调用运行页入口', () {
      for (final path in [
        'lib/pages/video_page.dart',
        'lib/pages/home_page.dart',
      ]) {
        final source = File(path).readAsStringSync();
        expect(
          source.contains('openHikerSite('),
          isFalse,
          reason: '$path 不许再把海阔站直达运行页',
        );
      }
    });

    test('站点客户端出口认 hiker: 前缀走原生客户端', () {
      final source = File(
        'lib/services/source_registry.dart',
      ).readAsStringSync();
      expect(source, contains('haikuoClientForSiteId(siteId)'));
      // 信封形状自检：codec 的 HGhubX 合成段在位。
      final codec = File('lib/hiker/haikuo_codec.dart').readAsStringSync();
      expect(codec, contains("ruleType: 'hghubX'"));
      expect(jsonEncode, isNotNull);
    });
  });
}
