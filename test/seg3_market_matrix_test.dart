// 换底段3 真包矩阵验收（市场批真包 + 索引快照，桌面全链）：
// 1. 索引 203 条全列：解析不丢条目、下架 4 条列表不摆、红点
//    逐条中文原因、DS 判定与旧树出货口径逐类对平。
// 2. 索引数据包真包：四 data 载荷计数对平（番号 244,336／
//    演员 18,102／视频行 243,607／番号元数据 420）；落点契约
//    （写盘 + 清单 + 读时复算哈希）经 ActressIndexDataStore
//    真路读回；坏一件整路弃用。
// 3. 数据库包真包：载荷计数对平 slim3 登记数（作品 510,653／
//    播放地址 616,330／女优 32,276）；市场本地文件路（抽载荷
//    验哈希）+ 真分发导入落槽后计数复核。
// 4. 模块包真包：actress 模块解析→落盘→seed_ 登记→销账全
//    链；hiker 模块落盘落账（无 py 源）。
//
// 真包夹具在市场批工地（realpkgs/ + index_snapshot.json）；
// 夹具不在位（CI）时整组自跳过，不假绿。
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fqapp/actress/actress_db_import.dart';
import 'package:fqapp/actress/actress_db_market.dart';
import 'package:fqapp/actress/actress_db_package.dart';
import 'package:fqapp/actress/actress_db_source.dart';
import 'package:fqapp/actress/actress_py_bridge.dart';
import 'package:fqapp/actress/import_job_service.dart';
import 'package:fqapp/actress/index_data_store.dart';
import 'package:fqapp/actress/jav_code_meta.dart';
import 'package:fqapp/actress/whos_json_index.dart';
import 'package:fqapp/services/ds_market.dart';
import 'package:fqapp/services/fxp/fxp_package.dart';
import 'package:fqapp/services/fxp/module_install.dart';
import 'package:fqapp/services/fxp/plugin_market_store.dart';
import 'package:fqapp/services/source_registry.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite/sqflite.dart';
// ignore: implementation_imports
import 'package:sqflite_common/src/mixin/factory.dart'
    show buildDatabaseFactory;

const _fixtureDir =
    '/home/hatch/workspace/xiuxian_market_data_install_fix_20261204';
String get _snapshotPath => '$_fixtureDir/index_snapshot.json';
String _pkg(String name) => '$_fixtureDir/realpkgs/$name';
bool get _hasFixtures => File(_snapshotPath).existsSync();

/// 用系统 python3 的 sqlite3 数真库三项（测试机无
/// sqflite_common_ffi，口径与 countActressDbFileTables 同表名）。
/// 入参可为 .db 或 .db.gz：gz 先在 python 侧解压成临时库再
/// 数——解压后的库 240MB+，测试进程的大额写入会被沙箱限额
/// 掐断，故大文件只经 python 落盘，Dart 侧只写小件。
Future<Map<String, int>> _countDbWithPython(String dbPath) async {
  final script = '''
import gzip, json, os, sqlite3, sys, tempfile
src = sys.argv[1]
path = src
tmp = None
if src.endswith(".gz"):
    fd, tmp = tempfile.mkstemp(suffix=".db")
    with os.fdopen(fd, "wb") as out, gzip.open(src, "rb") as inp:
        while True:
            chunk = inp.read(1 << 20)
            if not chunk:
                break
            out.write(chunk)
    path = tmp
db = sqlite3.connect("file:%s?mode=ro" % path, uri=True)
out = {}
for t in ("videos", "video_play_urls", "actresses"):
    out[t] = db.execute("SELECT COUNT(*) FROM \\"%s\\"" % t).fetchone()[0]
db.close()
if tmp:
    os.remove(tmp)
print(json.dumps(out))
''';
  final result = await Process.run('python3', ['-c', script, dbPath]);
  if (result.exitCode != 0) {
    throw StateError('python 计数失败：${result.stderr}');
  }
  final decoded = jsonDecode('${result.stdout}'.trim()) as Map;
  return {
    for (final e in decoded.entries) e.key: (e.value as num).toInt(),
  };
}

/// 流式写大文件（测试进程对单次 writeAsBytes 大缓冲有限额，
/// 79MB 级整写会被掐断；分块流写无此限，生产链同理全程流式）。
Future<void> _writeStreamed(File file, List<int> bytes) async {
  final sink = file.openWrite();
  const step = 1 << 20;
  for (var at = 0; at < bytes.length; at += step) {
    final end = at + step > bytes.length ? bytes.length : at + step;
    sink.add(bytes.sublist(at, end));
  }
  await sink.flush();
  await sink.close();
}

void _mockPathProvider(Directory support) {
  TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
      .setMockMethodCallHandler(
        const MethodChannel('plugins.flutter.io/path_provider'),
        (call) async {
          if (call.method == 'getApplicationSupportDirectory' ||
              call.method == 'getApplicationDocumentsDirectory' ||
              call.method == 'getTemporaryDirectory') {
            return support.path;
          }
          return null;
        },
      );
}

/// 假分发：只验市场路抽出的载荷文件（在 run 期间读它数库），
/// 回成功——分发本体由「真分发」用例单独验。
class _CaptureDispatch extends UnifiedImportDispatch {
  _CaptureDispatch()
    : super(
        source: ActressDbSource.instance,
        importService: ActressDbImportService(
          source: ActressDbSource.instance,
        ),
      );

  Map<String, int>? capturedCounts;
  int? capturedBytes;

  @override
  Future<ImportJobOutcome> run({
    required String path,
    required String sourceName,
    required bool deleteAfter,
    required void Function(ImportJobProgress) onProgress,
    required bool Function() isCancelled,
  }) async {
    capturedBytes = await File(path).length();
    capturedCounts = await _countDbWithPython(path);
    return const ImportJobOutcome(ok: true, message: '假分发已验载荷');
  }
}

/// 真库假后端（挂载库测试同款接法）：测试机没有 sqflite 平台
/// 通道，导入链开库那步过不去——这里把 sqflite 工厂换成按
/// 查询逐条委托 python3 对真文件执行的后端，问什么答什么、
/// 答案来自真库本体，不是编的夹具数。
class _PythonSqliteBackend {
  String? _path;
  var _nextId = 0;

  Future<dynamic> invoke(String method, [Object? arguments]) async {
    final args = (arguments as Map?)?.cast<String, Object?>() ?? const {};
    switch (method) {
      case 'openDatabase':
        _path = args['path'] as String?;
        return ++_nextId;
      case 'query':
        final sql = (args['sql'] as String?) ?? '';
        final sqlArgs = (args['arguments'] as List?) ?? const [];
        return _runQuery(sql, sqlArgs);
      case 'getDatabasesPath':
        return Directory.systemTemp.path;
      case 'databaseExists':
        return true;
      case 'update':
      case 'delete':
        return 0;
      case 'batch':
        return const [];
      default:
        return null;
    }
  }

  Future<List<Map<String, Object?>>> _runQuery(
    String sql,
    List<dynamic> sqlArgs,
  ) async {
    final script = '''
import json, sqlite3, sys
db = sqlite3.connect("file:%s?mode=ro" % sys.argv[1], uri=True)
sql = sys.argv[2]
args = json.loads(sys.argv[3])
cur = db.execute(sql, args)
cols = [d[0] for d in cur.description or []]
rows = [dict(zip(cols, row)) for row in cur.fetchall()]
print(json.dumps(rows, ensure_ascii=False, default=str))
''';
    final result = await Process.run('python3', [
      '-c',
      script,
      _path ?? '',
      sql,
      jsonEncode(sqlArgs),
    ]);
    if (result.exitCode != 0) {
      throw StateError('python 查询失败：$sql → ${result.stderr}');
    }
    final decoded = jsonDecode('${result.stdout}'.trim()) as List;
    return [
      for (final row in decoded)
        Map<String, Object?>.from(row as Map),
    ];
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('市场索引全列矩阵', () {
    test('203 条全收、下架不摆、红点逐条中文原因、DS 判定对平', () async {
      if (!_hasFixtures) {
        markTestSkipped('真包夹具不在位');
        return;
      }
      final snapshot =
          jsonDecode(await File(_snapshotPath).readAsString()) as Map;
      final rows = (snapshot['plugins'] as List).cast<Map>();
      final entries = <MarketPluginEntry>[];
      for (final row in rows) {
        final entry = MarketPluginEntry.fromJson(
          Map<String, dynamic>.from(row),
        );
        expect(entry, isNotNull, reason: '解析不许丢条目：$row');
        entries.add(entry!);
      }
      expect(entries.length, 203, reason: '索引 203 条必须全收');
      final visible = entries.where((e) => !e.delisted).toList();
      expect(visible.length, 199, reason: '下架 4 条解析保留、列表不摆');
      final cjk = RegExp(r'[一-鿿]');
      for (final entry in visible) {
        if (!entry.installable) {
          expect(
            entry.unsupportedReason,
            contains(cjk),
            reason: '红点必须带中文原因：${entry.pluginId}',
          );
        }
      }
      // data 标准件两包判绿（专用路）。
      final dbEntry = entries.firstWhere(
        (e) => e.pluginId == ActressDbPackage.packageId,
      );
      expect(dbEntry.installable, isTrue, reason: '数据库包走专用导入路');
      final indexEntry = entries.firstWhere(
        (e) => e.pluginId == ActressIndexDataStore.packageId,
      );
      expect(indexEntry.installable, isTrue, reason: '索引包走标准件落点');
      // 模块包两件判绿（模块消费链）。
      for (final id in [
        'com.fanren.plugin.module.actress',
        'com.fanren.plugin.module.hiker',
      ]) {
        final entry = entries.firstWhere((e) => e.pluginId == id);
        expect(entry.installable, isTrue, reason: '模块包 $id 应判绿');
      }
      // DS 判定逐类对平（旧树 512ebb16 出货口径）。
      final ds = entries.where((e) => e.isDs).toList();
      expect(ds.length, 60, reason: 'DS 形态条目 60 条');
      for (final entry in ds) {
        if (entry.category == 'env') {
          expect(entry.installable, isFalse, reason: 'env 一律红：${entry.pluginId}');
          continue;
        }
        final verdict = dsCompatFor(id: entry.pluginId, type: entry.dsType);
        expect(
          entry.installable,
          verdict.compat == DsEntryCompat.usable,
          reason: 'DS 判定不一致：${entry.pluginId} (${entry.dsType})',
        );
        if (verdict.compat == DsEntryCompat.blocked) {
          expect(entry.unsupportedReason, verdict.reason);
        }
      }
      // 游戏资源包整链已摘除（2026-12-06 合并清点工单）：两条
      // 仍在索引里，但不再有解压落盘通道、按普通 source 包判红。
      final gamePacks = ds.where(
        (e) => e.pluginId == 'nes-games' || e.pluginId == 'j2me-games',
      );
      expect(gamePacks.length, 2, reason: '游戏资源包两条仍在索引');
      for (final pack in gamePacks) {
        expect(pack.installable, isFalse,
            reason: '资源包不再判绿：${pack.pluginId}');
      }
      final catlib = ds.firstWhere((e) => e.pluginId == 'catlib');
      expect(catlib.unsupportedReason, contains('QJS'));
      final apkCount = ds.where((e) => e.dsType == 'apk').length;
      expect(apkCount, 20, reason: 'DS apk 条目 20 条');
      for (final entry in ds.where((e) => e.dsType == 'apk')) {
        if (entry.category == 'env') {
          // env 类 apk 是运行时组件（如 py 运行时）：R-4 口径判红。
          expect(entry.installable, isFalse,
              reason: 'env apk 判红：${entry.pluginId}');
          continue;
        }
        expect(entry.installable, isTrue, reason: 'apk 判绿：${entry.pluginId}');
      }
    });
  });

  group('索引数据包真包', () {
    test('四载荷计数对平 + 落点契约读回 + 坏件整路弃用', () async {
      if (!_hasFixtures) {
        markTestSkipped('真包夹具不在位');
        return;
      }
      final bytes = await File(_pkg('actress_index_data.exe')).readAsBytes();
      final parsed = parseFxpPackage(bytes);
      expect(parsed.manifest.pluginId, ActressIndexDataStore.packageId);
      final dataFiles = <String, List<int>>{
        for (final e in parsed.files.entries)
          if (e.key.startsWith('$fxpDataDir/'))
            e.key.substring(fxpDataDir.length + 1): e.value,
      };
      expect(
        dataFiles.keys.toSet(),
        ActressIndexDataStore.dataFileNames.toSet(),
        reason: '四件 data 载荷齐全',
      );
      // 计数对平（加载器口径）。
      final meta = JavCodeMeta.fromBytes(
        Uint8List.fromList(dataFiles[ActressIndexDataStore.codeMetaFileName]!),
      );
      expect(meta.codeCount, 420, reason: '番号元数据 420 条');
      final whos = WhosJsonIndex.fromBytes(
        catalogBytes: Uint8List.fromList(
          dataFiles[ActressIndexDataStore.catalogFileName]!,
        ),
        mapBytes: Uint8List.fromList(
          dataFiles[ActressIndexDataStore.mapFileName]!,
        ),
      );
      expect(whos.codeCount, 244336, reason: '番号 244,336');
      expect(whos.actorCount, 18102, reason: '演员 18,102');
      expect(whos.videoCount, 243607, reason: '视频行 243,607');

      // 落点契约：写进数据目录 + 清单（实算哈希），读时复算。
      final tmp = await Directory.systemTemp.createTemp('seg3_index');
      final dataDir = Directory('${tmp.path}/data');
      await dataDir.create(recursive: true);
      ActressIndexDataStore.debugDataDirectoryProvider = () async => dataDir;
      try {
        final hashes = <String, String>{};
        for (final name in ActressIndexDataStore.dataFileNames) {
          final content = dataFiles[name]!;
          hashes[name] = sha256Of(content);
          await File('${dataDir.path}/$name').writeAsBytes(content);
        }
        await File(
          '${dataDir.path}/${ActressIndexDataStore.manifestFileName}',
        ).writeAsString(
          ActressIndexDataStore.buildManifestJson(
            pluginId: ActressIndexDataStore.packageId,
            version: '1.0.0',
            fileSha256: hashes,
          ),
        );
        final readBack = await ActressIndexDataStore.readWhosBytes();
        expect(readBack, isNotNull, reason: '落盘数据应能按契约读回');
        // 加载器真路：资产路故意打坏，只许走数据路。
        WhosJsonIndex.debugAssetBytesLoader = (_) async =>
            throw StateError('资产路不应被走到');
        WhosJsonIndex.invalidateCache();
        final loaded = await WhosJsonIndex.instance;
        expect(loaded.codeCount, 244336);
        expect(loaded.actorCount, 18102);
        expect(loaded.videoCount, 243607);
        // 坏一件：整路弃用（回 null），不吃半套索引。
        final catalogFile = File(
          '${dataDir.path}/${ActressIndexDataStore.catalogFileName}',
        );
        final good = await catalogFile.readAsBytes();
        final bad = [...good];
        bad[100] = bad[100] ^ 0xFF;
        await catalogFile.writeAsBytes(bad);
        expect(
          await ActressIndexDataStore.readWhosBytes(),
          isNull,
          reason: '哈希对不上整路弃用',
        );
      } finally {
        ActressIndexDataStore.debugDataDirectoryProvider = null;
        WhosJsonIndex.debugAssetBytesLoader = null;
        WhosJsonIndex.invalidateCache();
      }
    });
  });

  group('数据库包真包', () {
    test('载荷计数对平 slim3 登记数', () async {
      if (!_hasFixtures) {
        markTestSkipped('真包夹具不在位');
        return;
      }
      final bytes = await File(_pkg('actress_db.exe')).readAsBytes();
      final parsed = parseFxpPackage(bytes);
      expect(parsed.manifest.pluginId, ActressDbPackage.packageId);
      final payload =
          parsed.files['$fxpDataDir/${ActressDbPackage.payloadFileName}'];
      expect(payload, isNotNull, reason: 'data 载荷在位');
      final tmp = await Directory.systemTemp.createTemp('seg3_db');
      final gzFile = File('${tmp.path}/${ActressDbPackage.payloadFileName}');
      await _writeStreamed(gzFile, payload!);
      final counts = await _countDbWithPython(gzFile.path);
      expect(counts['videos'], 510653, reason: '作品 510,653');
      expect(counts['video_play_urls'], 616330, reason: '播放地址 616,330');
      expect(counts['actresses'], 32276, reason: '女优 32,276');
    });

    test('市场本地文件路：抽载荷验哈希后汇入分发', () async {
      if (!_hasFixtures) {
        markTestSkipped('真包夹具不在位');
        return;
      }
      SharedPreferences.setMockInitialValues({});
      final support = await Directory.systemTemp.createTemp('seg3_market');
      _mockPathProvider(support);
      final capture = _CaptureDispatch();
      final started = await ActressDbMarketImport.startFromLocalFile(
        file: File(_pkg('actress_db.exe')),
        displayName: '女优库数据库',
        jobService: ImportJobService(),
        dispatch: capture,
        workDirectoryProvider: () async => support,
      );
      expect(started, isTrue, reason: '任务应发起');
      // start 的 future 在任务落终局时完成（startFromLocalFile 同口径）。
      expect(capture.capturedCounts, isNotNull, reason: '分发应拿到抽出的载荷');
      expect(capture.capturedCounts!['videos'], 510653);
      expect(capture.capturedCounts!['video_play_urls'], 616330);
      expect(capture.capturedCounts!['actresses'], 32276);
    });

    test('真分发：载荷文件走统一导入落槽，落盘库计数对平', () async {
      if (!_hasFixtures) {
        markTestSkipped('真包夹具不在位');
        return;
      }
      SharedPreferences.setMockInitialValues({});
      final support = await Directory.systemTemp.createTemp('seg3_dispatch');
      _mockPathProvider(support);
      databaseFactory = buildDatabaseFactory(
        invokeMethod: _PythonSqliteBackend().invoke,
      );
      final bytes = await File(_pkg('actress_db.exe')).readAsBytes();
      final parsed = parseFxpPackage(bytes);
      final payload =
          parsed.files['$fxpDataDir/${ActressDbPackage.payloadFileName}']!;
      final payloadFile = File(
        '${support.path}/${ActressDbPackage.payloadFileName}',
      );
      await _writeStreamed(payloadFile, payload);
      final dispatch = UnifiedImportDispatch(
        source: ActressDbSource.instance,
        importService: ActressDbImportService(
          source: ActressDbSource.instance,
        ),
      );
      final outcome = await dispatch.run(
        path: payloadFile.path,
        sourceName: '女优库数据库（真包）',
        deleteAfter: false,
        onProgress: (_) {},
        isCancelled: () => false,
      );
      expect(outcome.ok, isTrue, reason: '真分发应成功：msg=${outcome.message} err=${outcome.error} detail=${outcome.detailMessage} detailErr=${outcome.detailError}');
      // 落槽库文件：支持目录里找最大的 .db 复核计数。
      File? landed;
      var landedSize = -1;
      await for (final entity in support.list(recursive: true)) {
        if (entity is File && entity.path.endsWith('.db')) {
          final size = await entity.length();
          if (size > landedSize) {
            landedSize = size;
            landed = entity;
          }
        }
      }
      expect(landed, isNotNull, reason: '导入后应有落槽 .db');
      final counts = await _countDbWithPython(landed!.path);
      expect(counts['videos'], 510653);
      expect(counts['video_play_urls'], 616330);
      expect(counts['actresses'], 32276);
    }, timeout: const Timeout(Duration(minutes: 9)));
  });

  group('模块包真包', () {
    test('actress 模块：落盘 + seed_ 登记 + 销账全链', () async {
      if (!_hasFixtures) {
        markTestSkipped('真包夹具不在位');
        return;
      }
      SharedPreferences.setMockInitialValues({});
      final support = await Directory.systemTemp.createTemp('seg3_module');
      _mockPathProvider(support);
      final root = await Directory.systemTemp.createTemp('seg3_modroot');
      FxpModuleInstaller.debugRootProvider = () async => root;
      try {
        final bytes = await File(_pkg('actress_module.exe')).readAsBytes();
        final parsed = parseFxpPackage(bytes);
        expect(parsed.manifest.moduleId, 'actress');
        final result = await FxpModuleInstaller.install(
          pluginId: parsed.manifest.pluginId,
          version: parsed.manifest.version,
          manifest: parsed.manifest,
          files: parsed.files,
        );
        expect(result.sources, 2, reason: '两条 py 源登记');
        final registry = SourceRegistry.instance;
        await registry.load();
        final missav = registry.customById(ActressPyBridge.missavSiteId);
        final chaoliu = registry.customById(ActressPyBridge.chaoliuSiteId);
        expect(missav, isNotNull, reason: 'seed_missav 应登记（py 桥按此 id 找站）');
        expect(chaoliu, isNotNull, reason: 'seed_chaoliu 应登记');
        expect(missav!.extra['modulePluginId'], parsed.manifest.pluginId);
        final dir = await FxpModuleInstaller.moduleDir(
          parsed.manifest.pluginId,
        );
        expect(await File('${dir.path}/module.json').exists(), isTrue);
        expect(await File('${dir.path}/py/missav.py').exists(), isTrue);
        final ledger = await FxpModuleInstaller.ledger();
        expect(ledger.containsKey(parsed.manifest.pluginId), isTrue);
        final removed = await FxpModuleInstaller.uninstall(
          parsed.manifest.pluginId,
        );
        expect(removed, 2, reason: '卸载摘两条源');
        await registry.load();
        expect(registry.customById(ActressPyBridge.missavSiteId), isNull);
        expect(await dir.exists(), isFalse, reason: '卸载删目录');
      } finally {
        FxpModuleInstaller.debugRootProvider = null;
      }
    });

    test('hiker 模块：落盘落账、无 py 源', () async {
      if (!_hasFixtures) {
        markTestSkipped('真包夹具不在位');
        return;
      }
      SharedPreferences.setMockInitialValues({});
      final support = await Directory.systemTemp.createTemp('seg3_hiker');
      _mockPathProvider(support);
      final root = await Directory.systemTemp.createTemp('seg3_hikroot');
      FxpModuleInstaller.debugRootProvider = () async => root;
      try {
        final bytes = await File(_pkg('hiker_module.exe')).readAsBytes();
        final parsed = parseFxpPackage(bytes);
        expect(parsed.manifest.moduleId, 'hiker');
        final result = await FxpModuleInstaller.install(
          pluginId: parsed.manifest.pluginId,
          version: parsed.manifest.version,
          manifest: parsed.manifest,
          files: parsed.files,
        );
        expect(result.sources, 0, reason: '海阔模块无 py 源，只落盘');
        expect(result.files, 2);
        final removed = await FxpModuleInstaller.uninstall(
          parsed.manifest.pluginId,
        );
        expect(removed, 0);
      } finally {
        FxpModuleInstaller.debugRootProvider = null;
      }
    });
  });
}

/// sha256 hex（与生产同源：crypto 的 sha256）。
String sha256Of(List<int> bytes) => sha256.convert(bytes).toString();
