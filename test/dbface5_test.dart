/// 数据库面五改验收（2026-12-05，用户四张实报截图＋两条续令）：
/// 1. 导入窗传输动画右侧图标改电脑硬盘（画笔像素级断言：
///    盘片色在位、旧地球的海蓝/陆绿不在位、指示灯两态）；
/// 2. MYTV/db 默认文件夹 .db 自动挂载（放进去即登记；用户
///    亲手卸下的同指纹不捞回、文件换了重新认、手动挂载清
///    跳过记录）；
/// 3. 本地数据库页 ⋮ 菜单去重在 actress_local_db_page_test
///    里钉（本文件不重复）；
/// 4. 爬取不弹导入窗（管理页在场、爬取任务运行：导入窗零
///    出现；真导入任务仍照常弹窗）＋前台服务文案是爬取口径
///    ＋苹果CMS 详情带 magnet 线路时日志逐条打 [磁力] 行
///    ＋列表阶段后数据已实时入庫（详情还挂着库里已有数、
///    中途取消数据不丢）；
/// 5. 爬取运行中点标题栏 ✕ 也落小条（最小化标记置真）、
///    重开窗口日志不丢；管理页上小条同样可见可恢复。
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as path;
import 'package:shared_preferences/shared_preferences.dart';

import 'package:fqapp/actress/actress_db_import.dart';
import 'package:fqapp/actress/actress_db_manage_page.dart';
import 'package:fqapp/actress/actress_db_source.dart';
import 'package:fqapp/actress/actress_mytv_bind.dart';
import 'package:fqapp/actress/crawl_site.dart';
import 'package:fqapp/actress/import_job_service.dart';
import 'package:fqapp/actress/maccms_crawl_service.dart';
import 'package:fqapp/actress/mounted_library.dart';
import 'package:fqapp/actress/whos_crawl.dart';
import 'package:fqapp/actress/whos_crawl_service.dart';
import 'package:fqapp/widgets/whos_crawl_face.dart';
import 'package:fqapp/widgets/xp/xp_import_progress_dialog.dart';
import 'package:fqapp/widgets/xp/xp_window_kit.dart';

import 'actress_magnet_library_test.dart' show FfiDatabase;

class RecordingBridge implements ImportForegroundBridge {
  final List<String> startTexts = [];
  final List<String> stopTexts = [];

  @override
  Future<void> start(String text) async => startTexts.add(text);

  @override
  Future<void> update(String text, double fraction) async {}

  @override
  Future<void> stop({required bool success, required String text}) async =>
      stopTexts.add(text);

  @override
  Future<bool> confirmRunning() async => true;
}

Future<void> waitFor(
  bool Function() condition, {
  Duration timeout = const Duration(seconds: 30),
}) async {
  final deadline = DateTime.now().add(timeout);
  while (!condition()) {
    if (DateTime.now().isAfter(deadline)) {
      throw StateError('waitFor 超时');
    }
    await Future<void>.delayed(const Duration(milliseconds: 20));
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('件1 硬盘图标画笔', () {
    Future<ByteData> render({required bool active}) async {
      final recorder = ui.PictureRecorder();
      final canvas = ui.Canvas(recorder);
      paintXpHardDiskIcon(
        canvas,
        const Rect.fromLTWH(0, 0, 80, 68),
        active: active,
      );
      final image = await recorder.endRecording().toImage(80, 68);
      final bytes = await image.toByteData(
        format: ui.ImageByteFormat.rawRgba,
      );
      image.dispose();
      return bytes!;
    }

    int pixelAt(ByteData bytes, int x, int y) {
      final o = (y * 80 + x) * 4;
      return (bytes.getUint8(o + 3) << 24) |
          (bytes.getUint8(o) << 16) |
          (bytes.getUint8(o + 1) << 8) |
          bytes.getUint8(o + 2);
    }

    test('盘片/机身/指示灯颜色在位，旧地球配色全图不在位', () async {
      final idle = await render(active: false);
      // 盘片（中心左侧避开轴心与磁头臂的一点）。
      expect(pixelAt(idle, 18, 31), 0xFF9FB2C8);
      // 机身上部。
      expect(pixelAt(idle, 40, 13), 0xFFD8DCE2);
      // 指示灯未亮态。
      expect(pixelAt(idle, 69, 20), 0xFF8A94A6);
      final lit = await render(active: true);
      expect(pixelAt(lit, 69, 20), 0xFF35C759);
      // 旧地球图标的海蓝与陆绿：整图扫描不许出现。
      for (var i = 0; i < idle.lengthInBytes; i += 4) {
        final px =
            (idle.getUint8(i + 3) << 24) |
            (idle.getUint8(i) << 16) |
            (idle.getUint8(i + 1) << 8) |
            idle.getUint8(i + 2);
        expect(px, isNot(0xFF7EC3F2), reason: '地球海蓝不该出现');
        expect(px, isNot(0xFF4CAF7D), reason: '地球陆绿不该出现');
      }
    });
  });

  group('件2 默认文件夹自动挂载', () {
    test('跳过记录：卸下不捞回、文件变了重新认、手动挂载清记录', () async {
      final dir = await Directory.systemTemp.createTemp('dbface5_store_');
      addTearDown(() => dir.delete(recursive: true));
      final store = MountedLibraryStore(
        directoryResolver: () async =>
            Directory(path.join(dir.path, 'reg')),
      );
      final f = File(path.join(dir.path, '甲.db'));
      await f.writeAsBytes(List.filled(2048, 1));

      var entries = await store.mount(f.path);
      expect(entries.any((e) => e.path == f.path), isTrue);
      expect(await store.shouldSkipAutoMount(f.path), isFalse);

      entries = await store.unmount(f.path);
      expect(entries.any((e) => e.path == f.path), isFalse);
      expect(await store.shouldSkipAutoMount(f.path), isTrue);

      // 文件换了（大小不同＝指纹不同）：不再跳过。
      await f.writeAsBytes(List.filled(4096, 2));
      expect(await store.shouldSkipAutoMount(f.path), isFalse);

      // 卸下后再手动挂回来：mount 清掉跳过记录。
      await store.mount(f.path);
      await store.unmount(f.path);
      expect(await store.shouldSkipAutoMount(f.path), isTrue);
      await store.mount(f.path);
      expect(await store.shouldSkipAutoMount(f.path), isFalse);
    });

    test('放进 MYTV/db 即自动登记，卸下后自动挂载不捞回', () async {
      final root = await Directory.systemTemp.createTemp('dbface5_auto_');
      addTearDown(() => root.delete(recursive: true));
      final dbDir = Directory(path.join(root.path, 'MYTV', 'db'));
      await dbDir.create(recursive: true);
      final libFile = File(path.join(dbDir.path, '新片库.db'));
      await libFile.writeAsBytes(List.filled(4096, 7));
      final bind = ActressMytvBind(
        externalRoot: () async => root,
        hasAllFilesAccess: () async => true,
        documentsDir: () async => Directory(path.join(root.path, 'docs')),
        writeProbe: (dbDir, m3uDir) async => true,
        isIOS: () => false,
      );
      final store = MountedLibraryStore(
        directoryResolver: () async =>
            Directory(path.join(root.path, 'reg')),
      );

      final entries = await autoMountDefaultFolderDbs(
        store: store,
        bind: bind,
      );
      expect(
        entries.any((e) => e.path == libFile.path),
        isTrue,
        reason: '默认文件夹里的 .db 应自动登记',
      );

      await store.unmount(libFile.path);
      final again = await autoMountDefaultFolderDbs(store: store, bind: bind);
      expect(
        again.any((e) => e.path == libFile.path),
        isFalse,
        reason: '用户亲手卸下的库不许被自动挂载捞回',
      );
    });
  });

  group('件4 苹果CMS：磁力日志＋实时入庫', () {
    const api = 'https://bfzyapi.com/api.php/provide/vod/at/json';
    final entry = crawlSiteById('baofengzy')!;

    String listJson({
      List<Map<String, Object?>> classes = const [],
      List<Map<String, Object?>> items = const [],
      int pageCount = 1,
    }) => jsonEncode({
      'code': 1,
      'page': 1,
      'pagecount': pageCount,
      'total': items.length,
      'class': classes,
      'list': items,
    });

    Map<String, Object?> itemJson(int id, String name) => {
      'vod_id': id,
      'vod_name': name,
      'type_id': 32,
      'type_name': '欧美剧',
      'vod_pic': 'https://img.example/$id.jpg',
      'vod_remarks': '完结',
      'vod_year': '2026',
      'vod_area': '美国',
      'vod_play_from': 'bfzym3u8',
    };

    late Directory root;
    late Directory saveDir;

    setUp(() async {
      root = await Directory.systemTemp.createTemp('dbface5_maccms_');
      saveDir = Directory(path.join(root.path, 'save'));
      await saveDir.create(recursive: true);
    });

    tearDown(() async {
      if (root.existsSync()) await root.delete(recursive: true);
    });

    Future<int> siteVideoCount() async {
      final db = await FfiDatabase.open(
        path.join(saveDir.path, 'whos_library.db'),
      );
      try {
        final rows = await db.rawQuery(
          'SELECT COUNT(*) AS c FROM site_videos WHERE site_id = ?',
          ['baofengzy'],
        );
        return (rows.first['c'] as num).toInt();
      } finally {
        await db.close();
      }
    }

    const settings = WhosCrawlSettings(
      siteId: 'baofengzy',
      mode: WhosCrawlMode.category,
      siteCats: {'32'},
      videoPageLimit: 2,
    );

    test('详情带 magnet 线路：日志逐条打出 [磁力] 行', () async {
      final pages = <String, String>{
        '$api?ac=list&pg=1': listJson(
          classes: [
            {'type_id': 32, 'type_name': '欧美剧'},
          ],
          items: [itemJson(101, '磁力片')],
        ),
        '$api?ac=list&t=32&pg=1': listJson(items: [itemJson(101, '磁力片')]),
        '$api?ac=detail&ids=101': jsonEncode({
          'code': 1,
          'list': [
            {
              ...itemJson(101, '磁力片'),
              'vod_play_from': 'bfzym3u8\$\$\$magnet线路',
              'vod_play_url':
                  '第1集\$https://cdn.example/101/1.m3u8'
                  '\$\$\$第1集\$magnet:?xt=urn:btih:'
                  '0123456789ABCDEF0123456789ABCDEF01234567',
              'vod_blurb': '简介',
              'vod_actor': '演员',
              'vod_director': '导演',
            },
          ],
        }),
      };
      final logs = <String>[];
      final runner = MaccmsCrawlRunner(
        entry: entry,
        settings: settings,
        saveDir: saveDir.path,
        store: WhosCrawlStore(Directory(path.join(root.path, '账'))),
        fetcher: (url) async => pages[url] ?? '',
        dbOpener: (p, {bool readOnly = false}) => FfiDatabase.open(p),
        logger: logs.add,
      );
      final outcome = await runner.run((_) {}, () => false);
      expect(outcome.ok, isTrue, reason: outcome.error ?? '');
      expect(
        logs.where((l) => l.contains('[磁力]')).length,
        1,
        reason: '磁力链接应逐条进日志',
      );
      expect(
        logs.any(
          (l) =>
              l.contains('[磁力]') &&
              l.contains('magnet:?xt=urn:btih:0123456789ABCDEF'),
        ),
        isTrue,
      );
    });

    test('列表后已实时入庫：详情挂起时库里有数，中途取消不丢', () async {
      final detailGate = Completer<void>();
      final pages = <String, String>{
        '$api?ac=list&pg=1': listJson(
          classes: [
            {'type_id': 32, 'type_name': '欧美剧'},
          ],
          items: [itemJson(101, '片一'), itemJson(102, '片二')],
        ),
        '$api?ac=list&t=32&pg=1': listJson(
          items: [itemJson(101, '片一'), itemJson(102, '片二')],
        ),
        '$api?ac=detail&ids=101': jsonEncode({
          'code': 1,
          'list': [
            {
              ...itemJson(101, '片一'),
              'vod_play_url': '第1集\$https://cdn.example/101/1.m3u8',
            },
          ],
        }),
        '$api?ac=detail&ids=102': jsonEncode({
          'code': 1,
          'list': [
            {
              ...itemJson(102, '片二'),
              'vod_play_url': '第1集\$https://cdn.example/102/1.m3u8',
            },
          ],
        }),
      };
      Future<String> gatedFetch(String url) async {
        if (url.contains('ac=detail')) await detailGate.future;
        return pages[url] ?? '';
      }

      final logs = <String>[];
      var cancelled = false;
      final runner = MaccmsCrawlRunner(
        entry: entry,
        settings: settings,
        saveDir: saveDir.path,
        store: WhosCrawlStore(Directory(path.join(root.path, '账'))),
        fetcher: gatedFetch,
        dbOpener: (p, {bool readOnly = false}) => FfiDatabase.open(p),
        logger: logs.add,
      );
      final running = runner.run((_) {}, () => cancelled);
      // 详情还挂在门上，列表阶段的中途并入应已发生。
      await waitFor(() => logs.any((l) => l.contains('已实时写入库')));
      expect(await siteVideoCount(), 2, reason: '详情未完库里应已有列表数据');
      // 中途取消：跑批器口径是 ok＋「已取消」消息收尾（已爬
      // 到的先并入库），已入庫的数据不丢。
      cancelled = true;
      detailGate.complete();
      final outcome = await running;
      expect(outcome.ok, isTrue);
      expect(outcome.message, contains('已取消'));
      expect(await siteVideoCount(), 2);
    });
  });

  group('件4/5 管理页：爬取不弹导入窗＋小条在管理页可见', () {
    late Directory tempDir;
    late RecordingBridge bridge;
    late ImportJobService jobService;

    setUp(() {
      tempDir = Directory.systemTemp.createTempSync('dbface5_page_');
      bridge = RecordingBridge();
      jobService = ImportJobService(
        supportDirectoryProvider: () async => tempDir,
        foreground: bridge,
      );
      WhosCrawlFace.minimized.value = false;
    });

    tearDown(() {
      WhosCrawlFace.minimized.value = false;
      if (tempDir.existsSync()) tempDir.deleteSync(recursive: true);
    });

    testWidgets('爬取任务运行：导入窗零出现、前台文案是爬取口径、管理页小条可见', (
      tester,
    ) async {
      SharedPreferences.setMockInitialValues({});
      tester.view.physicalSize = const Size(800, 1600);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);
      final externalDb = '${tempDir.path}/external.db';
      final importedDb = '${tempDir.path}/actress/imported.db';
      Directory('${tempDir.path}/actress').createSync(recursive: true);
      File(externalDb).writeAsStringSync('EXTDB');
      final source = ActressDbSource(
        externalPath: () async => externalDb,
        importedPath: () async => importedDb,
        worksCounter: (_) async => 42,
        isIOS: () => false,
      );
      Widget page() => MaterialApp(
        home: ActressDbManagePage(
          source: source,
          importService: ActressDbImportService(
            source: source,
            dbValidator: (_) async =>
                const ActressDbValidation(ok: true, works: 1),
          ),
          importJobService: jobService,
          onLibraryChanged: () async {},
          magnetLibrariesLoader: () async => const [],
          mountStore: MountedLibraryStore(
            directoryResolver: () async =>
                Directory('${tempDir.path}/mounts'),
          ),
        ),
      );

      await tester.runAsync(() async {
        Future<void> settle() async {
          for (var i = 0; i < 10; i++) {
            await Future.delayed(const Duration(milliseconds: 50));
            await tester.pump(const Duration(milliseconds: 50));
          }
        }

        await tester.pumpWidget(page());
        await settle();

        // 爬取任务（sourceName 恒 whosCrawlJobName）在管理页
        // 在场时运行：不许弹「正在导入数据库」窗。
        final gate = Completer<void>();
        final crawlStarted = jobService.start(
          sourceName: whosCrawlJobName,
          foregroundStartText: '正在爬取：$whosCrawlJobName',
          foregroundDoneText: '爬取完成',
          foregroundFailText: '爬取失败',
          runner: (onProgress, isCancelled) async {
            onProgress(
              const ImportJobProgress(
                kind: 'videos',
                phaseLabel: '影片库 第 1/10 页',
                statements: 0,
                fraction: 0.1,
              ),
            );
            await gate.future;
            return const ImportJobOutcome(ok: true, message: '爬取完成');
          },
        );
        await waitFor(
          () => jobService.state.value.progress?.fraction == 0.1,
        );
        await settle();
        expect(find.byType(XpImportProgressDialog), findsNothing);
        expect(
          bridge.startTexts,
          contains('正在爬取：$whosCrawlJobName'),
          reason: '前台服务文案应是爬取口径',
        );
        expect(
          bridge.startTexts.where((t) => t.contains('正在导入数据库')),
          isEmpty,
        );

        // 最小化标记置真：管理页上小条可见（以前只有主页壳有）。
        // 小条读的是任务机单例状态（生产环境管理页用的正是
        // 单例，这里把同一份运行态注入单例对齐生产形态）。
        ImportJobService.instance.state.value = const ImportJobState(
          phase: ImportJobPhase.running,
          sourceName: whosCrawlJobName,
          progress: ImportJobProgress(
            kind: 'videos',
            phaseLabel: '影片库 第 1/10 页',
            statements: 0,
            fraction: 0.1,
          ),
        );
        WhosCrawlFace.minimized.value = true;
        await tester.pump(const Duration(milliseconds: 100));
        expect(
          find.byKey(const ValueKey('whos-crawl-strip')),
          findsOneWidget,
        );
        expect(find.textContaining('爬取中'), findsOneWidget);
        WhosCrawlFace.minimized.value = false;
        ImportJobService.instance.state.value = const ImportJobState();
        await tester.pump(const Duration(milliseconds: 100));

        gate.complete();
        expect(await crawlStarted, isTrue);
        jobService.dismissResult();

        // 对照：真导入任务运行，导入窗照常弹（闸没误伤正路）。
        final gate2 = Completer<void>();
        final importStarted = jobService.start(
          sourceName: '大文件.sql',
          runner: (onProgress, isCancelled) async {
            onProgress(
              const ImportJobProgress(
                kind: 'actress',
                phaseLabel: '正在导入',
                statements: 111,
                fraction: 0.3,
              ),
            );
            await gate2.future;
            return const ImportJobOutcome(ok: true, message: '导入完成');
          },
        );
        await waitFor(
          () => jobService.state.value.progress?.statements == 111,
        );
        await settle();
        expect(find.byType(XpImportProgressDialog), findsOneWidget);
        gate2.complete();
        expect(await importStarted, isTrue);
        jobService.dismissResult();
      });
    });
  });

  group('件5 爬取窗：运行中 ✕ 关窗落小条、重开日志不丢', () {
    setUp(() async {
      SharedPreferences.setMockInitialValues({});
      WhosCrawlFace.minimized.value = false;
      WhosCrawlLogBus.clear();
      whosCrawlStatus.value = const WhosCrawlRunStatus();
      ImportJobService.instance.dismissResult();
      final support = await Directory.systemTemp.createTemp(
        'dbface5_face_',
      );
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(
            const MethodChannel('plugins.flutter.io/path_provider'),
            (call) async => support.path,
          );
    });

    testWidgets('运行中点标题栏 ✕：窗收起、最小化标记置真、重开日志还在', (
      tester,
    ) async {
      ImportJobService.instance.state.value = const ImportJobState(
        phase: ImportJobPhase.running,
        sourceName: whosCrawlJobName,
        progress: ImportJobProgress(
          kind: 'videos',
          phaseLabel: '影片库 第 2/10 页',
          statements: 0,
          fraction: 0.2,
        ),
      );
      WhosCrawlLogBus.add('[影片库] 第 1 页 ✓ 12 条');

      await tester.pumpWidget(
        MaterialApp(
          home: Builder(
            builder: (context) => Scaffold(
              body: TextButton(
                onPressed: () => showWhosCrawlWindow(context),
                child: const Text('打开'),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('打开'));
      for (var i = 0; i < 5; i++) {
        await tester.pump(const Duration(milliseconds: 100));
      }
      expect(find.byKey(const ValueKey('whos-crawl-dialog')), findsOneWidget);
      expect(find.text('[影片库] 第 1 页 ✓ 12 条'), findsOneWidget);

      await tester.tap(find.byKey(const ValueKey('whos-crawl-title-close')));
      for (var i = 0; i < 6; i++) {
        await tester.pump(const Duration(milliseconds: 300));
      }
      expect(find.byKey(const ValueKey('whos-crawl-dialog')), findsNothing);
      expect(
        WhosCrawlFace.minimized.value,
        isTrue,
        reason: '运行中关窗应落小条，不是无声消失',
      );
      // 任务没被关窗杀掉：状态仍是运行中。
      expect(
        ImportJobService.instance.state.value.phase,
        ImportJobPhase.running,
      );

      // 点小条恢复的等价动作：清最小化标记重开窗，日志不丢。
      WhosCrawlFace.minimized.value = false;
      await tester.tap(find.text('打开'));
      for (var i = 0; i < 5; i++) {
        await tester.pump(const Duration(milliseconds: 100));
      }
      expect(find.byKey(const ValueKey('whos-crawl-dialog')), findsOneWidget);
      expect(find.text('[影片库] 第 1 页 ✓ 12 条'), findsOneWidget);

      ImportJobService.instance.state.value = const ImportJobState();
      WhosCrawlFace.minimized.value = false;
    });
  });
}
