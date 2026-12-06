import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fqapp/services/fxp/fxp_package.dart';
import 'package:fqapp/services/fxp/plugin_market_store.dart';
import 'package:fqapp/services/jar_bridge.dart';
import 'package:fqapp/services/source_registry.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// 市场 jar 站分发补齐验收（2026-12-06）：诊断定案 jar 站装不上
/// 是分发层没接线（_installFxpPackage 整行跳过 jarImport），本组
/// 用真 FXP 组包走点装全链：装 → 站行出现 → jar 真落盘（按 md5
/// 去重）→ 客户端能开详情 → 卸载摘净；另钉判定改真（非安卓条目
/// 级判红、安卓真绿）与 md5 不符跳过、误导文案消除。
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const pathProviderChannel = MethodChannel('plugins.flutter.io/path_provider');
  const jarChannel = MethodChannel('juhe/jarbridge');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;

  late Directory support;

  final jarBytes = utf8.encode('FAKE-ZAKATV-JAR-BYTES-FOR-MARKET-TEST');
  final jarMd5 = md5.convert(jarBytes).toString();

  List<int> jarPackage({
    required String pluginId,
    required String stationId,
    required String stationName,
    required String className,
    String? rowJarMd5,
  }) {
    return buildFxpPackageBytes(
      pluginId: pluginId,
      name: stationName,
      version: '1.0.0',
      stations: [
        {
          'id': stationId,
          'name': stationName,
          'zone': 'video',
          'contentType': 'video',
          'adult': false,
          'sort': 0,
          'kind': 'jarImport',
          'homeUrl': 'https://example.com/',
          'ext': '',
          'jarFile': 'zakatv.jar',
          'className': className,
          'jarMd5': rowJarMd5 ?? jarMd5,
        },
      ],
      payloads: [(type: 'jar', name: 'zakatv.jar', bytes: jarBytes)],
    );
  }

  MarketPluginEntry entryOf(String pluginId) => MarketPluginEntry(
        pluginId: pluginId,
        name: '测试 jar 站',
        version: '1.0.0',
        url: 'packages/x.exe',
        format: 'fxp1',
        sha256: '',
        size: 0,
        stations: 1,
        category: '影视',
        updatedAt: '',
      );

  SourceEntry? registered(String pluginId) {
    for (final e in SourceRegistry.instance.custom) {
      if (e.extra['fxpPluginId'] == pluginId) return e;
    }
    return null;
  }

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    support = await Directory.systemTemp.createTemp('fxp_jar_test_');
    messenger.setMockMethodCallHandler(pathProviderChannel, (call) async {
      if (call.method == 'getApplicationSupportDirectory') return support.path;
      if (call.method == 'getApplicationDocumentsDirectory') {
        return support.path;
      }
      return null;
    });
    messenger.setMockMethodCallHandler(jarChannel, (call) async {
      final args = Map<String, dynamic>.from(call.arguments as Map);
      switch (call.method) {
        case 'ensureJar':
          return {'path': args['url'], 'md5': args['md5']};
        case 'call':
          switch (args['method']) {
            case 'homeContent':
              return {
                'text': jsonEncode({
                  'class': [
                    {'type_id': '1', 'type_name': '电影'},
                  ],
                  'list': [],
                }),
              };
            case 'detailContent':
              return {
                'text': jsonEncode({
                  'list': [
                    {
                      'vod_id': '42',
                      'vod_name': '测试片',
                      'vod_play_from': '线路一',
                      'vod_play_url': '第1集\$https://example.com/1.m3u8',
                    },
                  ],
                }),
              };
          }
          return {'text': '{}'};
        default:
          return null;
      }
    });
  });

  tearDown(() async {
    JarBridge.debugForceSupported = null;
    messenger.setMockMethodCallHandler(pathProviderChannel, null);
    messenger.setMockMethodCallHandler(jarChannel, null);
    if (await support.exists()) await support.delete(recursive: true);
  });

  test('真包点装全链：登记成站、jar 落盘、详情能开、卸载摘净', () async {
    JarBridge.debugForceSupported = true;
    const pluginId = 'com.fanren.plugin.jar.testalpha';
    final bytes = jarPackage(
      pluginId: pluginId,
      stationId: 'jar:testalpha',
      stationName: '测试甲站',
      className: 'Alpha',
    );
    final outcome = await PluginMarketStore.instance
        .installLocalPackageBytes(bytes, fileName: 'testalpha.exe');
    expect(outcome.ok, isTrue, reason: outcome.message);
    expect(outcome.addedSites, 1);

    // 站行出现且形态与手动 jar 导入站同形。
    final entry = registered(pluginId);
    expect(entry, isNotNull);
    expect(entry!.kind, SourceKind.jarImport);
    expect(entry.extra['className'], 'Alpha');
    expect(entry.extra['md5'], jarMd5);
    expect(entry.extra['configId'], 'fxpjar_$jarMd5');

    // jar 真落盘：fxp_jars/<md5>.jar，字节逐字一致。
    final jarFile = File('${support.path}/fxp_jars/$jarMd5.jar');
    expect(await jarFile.exists(), isTrue);
    expect(await jarFile.readAsBytes(), jarBytes);
    expect(entry.extra['jarUrl'], jarFile.path);

    // 已装账落了。
    final installed = await PluginMarketStore.instance.installedVersions();
    expect(installed[pluginId], '1.0.0');

    // 详情能开：客户端经 JarBridge 桥拿到分类与详情。
    final client = await SourceRegistry.instance.clientFor(entry.id);
    expect(client, isNotNull);
    final categories = await client!.categories();
    expect(categories.map((c) => c.name), contains('电影'));
    final detail = await client.detail('42');
    expect(detail.title, '测试片');
    expect(detail.episodes, hasLength(1));

    // 卸载摘净：站行没、jar 文件删、已装账摘。
    final un = await PluginMarketStore.instance.uninstall(entryOf(pluginId));
    expect(un.ok, isTrue, reason: un.message);
    expect(registered(pluginId), isNull);
    expect(await jarFile.exists(), isFalse);
    final after = await PluginMarketStore.instance.installedVersions();
    expect(after.containsKey(pluginId), isFalse);
  });

  test('同 jar 两包共用一份落盘：先卸一个文件还在，卸完才删', () async {
    JarBridge.debugForceSupported = true;
    const p1 = 'com.fanren.plugin.jar.testbeta';
    const p2 = 'com.fanren.plugin.jar.testgamma';
    final o1 = await PluginMarketStore.instance.installLocalPackageBytes(
      jarPackage(
        pluginId: p1,
        stationId: 'jar:testbeta',
        stationName: '测试乙站',
        className: 'Beta',
      ),
      fileName: 'testbeta.exe',
    );
    expect(o1.ok, isTrue, reason: o1.message);
    final o2 = await PluginMarketStore.instance.installLocalPackageBytes(
      jarPackage(
        pluginId: p2,
        stationId: 'jar:testgamma',
        stationName: '测试丙站',
        className: 'Gamma',
      ),
      fileName: 'testgamma.exe',
    );
    expect(o2.ok, isTrue, reason: o2.message);

    final jarDir = Directory('${support.path}/fxp_jars');
    final jars = jarDir.listSync().whereType<File>().toList();
    expect(jars, hasLength(1), reason: '同 md5 只落一份');
    expect(registered(p1), isNotNull);
    expect(registered(p2), isNotNull);

    await PluginMarketStore.instance.uninstall(entryOf(p1));
    expect(registered(p1), isNull);
    expect(await jars.single.exists(), isTrue, reason: '丙站还在用，不许删');
    await PluginMarketStore.instance.uninstall(entryOf(p2));
    expect(registered(p2), isNull);
    expect(await jars.single.exists(), isFalse);
  });

  test('jarMd5 与载荷对不上：整行跳过、不登记、不落盘、文案不误导', () async {
    JarBridge.debugForceSupported = true;
    const pluginId = 'com.fanren.plugin.jar.testbad';
    final bytes = jarPackage(
      pluginId: pluginId,
      stationId: 'jar:testbad',
      stationName: '坏站',
      className: 'Bad',
      rowJarMd5: '00000000000000000000000000000000',
    );
    final outcome = await PluginMarketStore.instance
        .installLocalPackageBytes(bytes, fileName: 'testbad.exe');
    expect(outcome.ok, isFalse);
    expect(outcome.message, isNot(contains('格式本机不支持')));
    expect(registered(pluginId), isNull);
    expect(await Directory('${support.path}/fxp_jars').exists(), isFalse);
  });

  test('判定改真：安卓真绿、非安卓条目级判红给中文原因', () async {
    final jarEntry = entryOf('com.fanren.plugin.jar.airav');
    JarBridge.debugForceSupported = true;
    expect(jarEntry.isJarPackage, isTrue);
    expect(jarEntry.installable, isTrue, reason: '安卓有 jar 运行时应真绿');

    JarBridge.debugForceSupported = false;
    expect(jarEntry.installable, isFalse);
    expect(jarEntry.unsupportedReason, contains('jar'));
    expect(jarEntry.unsupportedReason, contains('安卓'));
    // 非 jar 包不受这道门影响。
    final pyEntry = entryOf('com.fanren.plugin.py.chaoliu');
    expect(pyEntry.isJarPackage, isFalse);
    expect(pyEntry.installable, isTrue);

    // 非安卓点装在下载前就被条目级判定拦下。
    final outcome = await PluginMarketStore.instance.install(jarEntry);
    expect(outcome.ok, isFalse);
    expect(outcome.message, jarEntry.unsupportedReason);
  });

  test('非安卓本地直装 jar 包：如实报平台原因、不登记、文案不误导', () async {
    JarBridge.debugForceSupported = false;
    const pluginId = 'com.fanren.plugin.jar.testnoplat';
    final bytes = jarPackage(
      pluginId: pluginId,
      stationId: 'jar:testnoplat',
      stationName: '无平台站',
      className: 'NoPlat',
    );
    final outcome = await PluginMarketStore.instance
        .installLocalPackageBytes(bytes, fileName: 'testnoplat.exe');
    expect(outcome.ok, isFalse);
    expect(outcome.message, contains('本机平台装不了'));
    expect(outcome.message, isNot(contains('格式本机不支持')));
    expect(registered(pluginId), isNull);
  });

  test('登记口分工：远程 addJarImport 仍只收 http，本地口拒不存在文件', () async {
    JarBridge.debugForceSupported = true;
    final registry = SourceRegistry.instance;
    await registry.load();
    await expectLater(
      registry.addJarImport('远程口', '/local/path.jar', 'Alpha', '', ''),
      throwsStateError,
    );
    await expectLater(
      registry.addJarImportFromFile(
        '本地口',
        filePath: '${support.path}/no_such.jar',
        className: 'Alpha',
        md5: jarMd5,
      ),
      throwsStateError,
    );
  });
}
