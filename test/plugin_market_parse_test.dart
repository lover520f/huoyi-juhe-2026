import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:fqapp/services/fxp/fxp_package.dart';
import 'package:fqapp/services/fxp/plugin_market_store.dart';

/// 用仓库真实索引与真实插件包做解析验证：市场能不能列出条目、包能不能
/// 解出站点与 py 载荷。不联网、不起 App，纯解析。
void main() {
  test('仓库索引能全部解析成市场条目', () {
    final text = File('test/fixtures/market_index.json').readAsStringSync();
    final decoded = jsonDecode(text) as Map<String, dynamic>;
    final rows = decoded['plugins'] as List;
    final entries = <MarketPluginEntry>[];
    for (final row in rows) {
      if (row is! Map) continue;
      final entry = MarketPluginEntry.fromJson(Map<String, dynamic>.from(row));
      if (entry != null) entries.add(entry);
    }
    expect(entries.length, greaterThan(150));
    expect(entries.where((e) => e.isFxp).isNotEmpty, isTrue);
    expect(entries.where((e) => e.installable).isNotEmpty, isTrue);
    // 分类与版本都要读出来，否则界面卡片是空壳。
    expect(entries.first.name.isNotEmpty, isTrue);
    expect(entries.any((e) => e.category == '影视'), isTrue);
  });

  test('DS 条目设备门：win32 独占与 32 位独占在判绿出口被拦', () {
    MarketPluginEntry entryOf(Map<String, dynamic> raw) =>
        MarketPluginEntry.fromJson(raw)!;
    // 形态判绿（apk/app）的 win32 独占条目：设备门拦下，给平台原因。
    final winOnly = entryOf(<String, dynamic>{
      'id': 'some-win-app',
      'name': 'Windows 应用',
      'type': 'apk',
      'category': 'app',
      'md5': 'abc',
      'url': 'packages/some-win-app.apk',
      'platforms': ['win32'],
    });
    expect(winOnly.installable, isFalse);
    expect(winOnly.unsupportedReason, contains('Windows'));
    // 形态判绿（apk/app）的 32 位独占条目：设备门拦下，给架构原因。
    final arm32Only = entryOf(<String, dynamic>{
      'id': 'some-arm32-app',
      'name': '32 位应用',
      'type': 'apk',
      'category': 'app',
      'md5': 'abc',
      'url': 'packages/some-arm32-app.apk',
      'platforms': ['android'],
      'abis': ['armeabi-v7a'],
    });
    expect(arm32Only.installable, isFalse);
    expect(arm32Only.unsupportedReason, contains('32 位'));
    // 安卓 + arm64 的 apk/app 条目照常判绿，设备门不误伤。
    final normal = entryOf(<String, dynamic>{
      'id': 'some-app',
      'name': '普通应用',
      'type': 'apk',
      'category': 'app',
      'md5': 'abc',
      'url': 'packages/some-app.apk',
      'platforms': ['android'],
      'abis': ['arm64-v8a', 'armeabi-v7a'],
    });
    expect(normal.installable, isTrue);
    // 形态判红的条目原因仍以形态判定为准（设备门不抢原因）。
    final svc = entryOf(<String, dynamic>{
      'id': 'some-arm32-svc',
      'name': '32 位服务',
      'type': 'import',
      'category': 'app',
      'md5': 'abc',
      'url': 'packages/some-arm32-svc.zip',
      'platforms': ['android'],
      'abis': ['armeabi-v7a'],
    });
    expect(svc.installable, isFalse);
    expect(svc.unsupportedReason, contains('服务宿主'));
  });

  test('真实 FXPK 包能解出站点行与 py 载荷', () {
    final bytes = File('test/fixtures/sample_plugin.fxp').readAsBytesSync();
    final parsed = parseFxpPackage(bytes);
    expect(parsed.manifest.pluginId.isNotEmpty, isTrue);
    expect(parsed.manifest.stations.isNotEmpty, isTrue);
    final row = parsed.manifest.stations.first;
    expect(row.kind, 'pyImport');
    final payload = parsed.files['$fxpPyDir/${row.file}'];
    expect(payload, isNotNull);
    final source = utf8.decode(payload!, allowMalformed: true);
    expect(source.contains('def '), isTrue, reason: 'py 载荷应是真正的蜘蛛源码');
  });
}
