// 演员库数据库嗅探验收（2026-12-06 嗅探批）：
// 1. 纯函数分类：自家 / 丽影族 / 爬虫成果库 / 站点库 / 通
//    用 / 认不出六档，含丽影守门与自家优先。
// 2. 文件级嗅探（假 sqflite 后端＋真临时文件）：各样本形
//    态命中正确、计数与域名概要对数；未知格式报实际表
//    名；坏文件（非 SQLite / 压缩件 / 打不开 / 空 / 不存
//    在）逐一给中文实因。
// 3. 嗅探结论弹窗：认出给「挂载打开」、不过关只给原因、
//    点确认才回 true。
// 4. 已打开短路：打开档案在、文件戳没变就不重复嗅探；戳
//    变了回 false。
// 样本形态取自真库实测：女优库.db（323,798 部 / 29,237
// 位、域名 v.hersav.me）、AV 资源总库 av_total.db
// （results 361,681 行去重 1,352 部、域名
// v-proxy.imgcaches.cc）、扶桑丽影（六列、117.9 万行）。
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fqapp/actress/actress_db_kind.dart';
import 'package:fqapp/actress/actress_db_sniff.dart';
import 'package:fqapp/actress/actress_db_sniff_dialog.dart';
import 'package:fqapp/actress/actress_generic_db.dart';
import 'package:fqapp/actress/mounted_open_profile.dart';
import 'package:path/path.dart' as path;
import 'package:sqflite/sqflite.dart';
// ignore: implementation_imports
import 'package:sqflite_common/src/mixin/factory.dart'
    show buildDatabaseFactory;

/// 假 sqflite 后端：按夹具 schema 应答结构探测（表名 /
/// PRAGMA），按计数表应答 COUNT，按域名样本表应答采样。
class _SniffFakeBackend {
  _SniffFakeBackend({
    required this.schema,
    this.counts = const {},
    this.dedupCount = 0,
    this.domainRows = const {},
    this.throwOnOpen = false,
  });

  final Map<String, List<({String name, int pk})>> schema;
  final Map<String, int> counts;
  final int dedupCount;
  final Map<String, List<String>> domainRows;
  final bool throwOnOpen;

  var _nextId = 0;

  List<Map<String, Object?>> _respond(String sql) {
    final upper = sql.toUpperCase();
    if (upper.contains('QUICK_CHECK')) {
      return [
        {'quick_check': 'ok'},
      ];
    }
    if (upper.contains('SQLITE_MASTER')) {
      if (upper.contains('COUNT(')) {
        return [
          {'COUNT(*)': schema.length},
        ];
      }
      return [for (final table in schema.keys) {'name': table}];
    }
    if (upper.startsWith('PRAGMA')) {
      final table = RegExp(r'"([^"]+)"').firstMatch(sql)?.group(1) ?? '';
      return [
        for (final col in schema[table] ?? const [])
          {'name': col.name, 'pk': col.pk, 'type': 'TEXT'},
      ];
    }
    if (upper.contains('GROUP BY')) {
      return [
        {'COUNT(*)': dedupCount},
      ];
    }
    if (upper.contains(' AS V ')) {
      final table = RegExp(r'FROM "([^"]+)"').firstMatch(sql)?.group(1) ?? '';
      final col = RegExp(r'SELECT "([^"]+)"').firstMatch(sql)?.group(1) ?? '';
      return [
        for (final v in domainRows['$table.$col'] ?? const <String>[]) {'v': v},
      ];
    }
    if (upper.contains('COUNT(')) {
      final table = RegExp(r'FROM "([^"]+)"').firstMatch(sql)?.group(1) ?? '';
      return [
        {'COUNT(*)': counts[table] ?? 0},
      ];
    }
    return const [];
  }

  Future<dynamic> invoke(String method, [Object? arguments]) async {
    final args = (arguments as Map?)?.cast<String, Object?>() ?? const {};
    switch (method) {
      case 'openDatabase':
        if (throwOnOpen) throw StateError('fake open failure');
        return ++_nextId;
      case 'closeDatabase':
        return null;
      case 'query':
        return _respond((args['sql'] as String?) ?? '');
      case 'execute':
      case 'insert':
        return null;
      case 'update':
      case 'delete':
        return 0;
      case 'getDatabasesPath':
        return Directory.systemTemp.path;
      case 'databaseExists':
        return true;
      case 'batch':
        return const [];
      default:
        return null;
    }
  }
}

List<({String name, int pk})> _cols(List<String> names, {String pk = ''}) => [
  for (final name in names) (name: name, pk: name == pk ? 1 : 0),
];

Future<File> _writeDbFile(Directory dir, String name, List<int> bytes) async {
  final file = File(path.join(dir.path, name));
  await file.writeAsBytes(bytes);
  return file;
}

List<int> _sqliteHeadedBytes([int total = 256]) => [
  ...actressDbSqliteMagicBytes,
  ...List<int>.filled(total - actressDbSqliteMagicBytes.length, 0),
];

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory tmp;

  setUp(() async {
    tmp = await Directory.systemTemp.createTemp('db_sniff_test');
  });

  tearDown(() async {
    databaseFactory = null;
    try {
      await tmp.delete(recursive: true);
    } catch (_) {}
  });

  group('纯函数分类', () {
    test('自家女优库：videos＋actresses', () {
      final structure = ActressDbStructure({
        'videos': ['vod_id', 'title', 'pic_url', 'm3u8_url', 'vod_play_url'],
        'actresses': ['cate_id', 'name', 'avatar'],
        'video_play_urls': ['vod_id', 'play_url'],
      });
      expect(
        classifyActressDbStructure(structure),
        ActressDbSniffFormat.ownLibrary,
      );
    });

    test('自家合并库：只有 schema_meta 也认自家', () {
      final structure = ActressDbStructure({
        'schema_meta': ['key', 'value'],
        'videos': ['vod_id', 'title'],
      });
      expect(
        classifyActressDbStructure(structure),
        ActressDbSniffFormat.ownLibrary,
      );
    });

    test('丽影族：六列 videos、无 actresses', () {
      final structure = ActressDbStructure({
        'videos': [
          'vod_id',
          'vod_name',
          'vod_pic',
          'vod_remarks',
          'type_name',
          'vod_play_url',
        ],
      });
      expect(
        classifyActressDbStructure(structure),
        ActressDbSniffFormat.liyingVideos,
      );
    });

    test('丽影守门：videos 同时有自家 title＋pic_url 时不认丽影', () {
      final structure = ActressDbStructure({
        'videos': ['vod_name', 'vod_play_url', 'title', 'pic_url'],
      });
      expect(
        classifyActressDbStructure(structure),
        isNot(ActressDbSniffFormat.liyingVideos),
      );
    });

    test('爬虫成果库：results 四列指纹', () {
      final structure = ActressDbStructure({
        'results': [
          'id',
          'url',
          'title',
          'clean_title',
          'fanhao',
          'main_cate',
          'sub_cate',
          'magnet_list',
          'video_url',
          'is_youma',
          'time',
        ],
        'tasks': ['id', 'url', 'status'],
      });
      expect(
        classifyActressDbStructure(structure),
        ActressDbSniffFormat.crawlerResults,
      );
    });

    test('站点库：station_meta', () {
      final structure = ActressDbStructure({
        'station_meta': ['key', 'value'],
        'stations': ['id', 'name'],
      });
      expect(
        classifyActressDbStructure(structure),
        ActressDbSniffFormat.stationLibrary,
      );
    });

    test('通用格式：异名表有标题＋播放地址', () {
      final structure = ActressDbStructure({
        'movies': ['name', 'play_url', 'cover'],
      });
      expect(
        classifyActressDbStructure(structure),
        ActressDbSniffFormat.generic,
      );
    });

    test('认不出：杂表没有作品形态', () {
      final structure = ActressDbStructure({
        'notes': ['id', 'body'],
      });
      expect(
        classifyActressDbStructure(structure),
        ActressDbSniffFormat.unknown,
      );
    });

    test('通用分类同分裁决：video_url 压过裸 url 当播放列', () {
      final schema = classifyGenericTables({
        'results': [
          'id',
          'url',
          'title',
          'clean_title',
          'fanhao',
          'magnet_list',
          'video_url',
        ],
      });
      expect(schema.worksTable, isNotNull);
      expect(
        schema.worksTable!.columnFor(GenericDbRole.playUrl),
        'video_url',
      );
    });
  });

  group('文件级嗅探', () {
    test('自家样本：计数与域名对真库实测数', () async {
      databaseFactory = buildDatabaseFactory(
        invokeMethod: _SniffFakeBackend(
          schema: {
            'videos': _cols([
              'vod_id',
              'title',
              'pic_url',
              'm3u8_url',
              'vod_play_url',
            ], pk: 'vod_id'),
            'actresses': _cols(['cate_id', 'name', 'avatar'], pk: 'cate_id'),
            'video_play_urls': _cols(['vod_id', 'play_url']),
          },
          counts: const {'videos': 323798, 'actresses': 29237},
          domainRows: const {
            'videos.m3u8_url': [
              'https://v.hersav.me/20260101/aaa/index.m3u8',
              'https://v.hersav.me/20260102/bbb/index.m3u8',
            ],
          },
        ).invoke,
      );
      final file = await _writeDbFile(tmp, '女优库.db', _sqliteHeadedBytes());
      final result = await sniffActressDbFile(file.path);
      expect(result.fileState, ActressDbFileState.ok);
      expect(result.format, ActressDbSniffFormat.ownLibrary);
      expect(result.worksCount, 323798);
      expect(result.personsCount, 29237);
      expect(result.playDomains, ['v.hersav.me']);
      expect(result.playDomainTotal, 1);
      expect(result.integrity, ActressDbIntegrity.passed);
      expect(result.oneLineZh, contains('女优库（自家格式）'));
      expect(result.oneLineZh, contains('323,798'));
    });

    test('爬虫成果库样本：去重作品数与老域名', () async {
      databaseFactory = buildDatabaseFactory(
        invokeMethod: _SniffFakeBackend(
          schema: {
            'results': _cols([
              'id',
              'url',
              'title',
              'clean_title',
              'fanhao',
              'main_cate',
              'sub_cate',
              'magnet_list',
              'video_url',
              'is_youma',
              'time',
            ], pk: 'id'),
            'tasks': _cols(['id', 'url', 'status'], pk: 'id'),
          },
          dedupCount: 1352,
          domainRows: const {
            'results.video_url': [
              'https://v-proxy.imgcaches.cc/20260323/LLBFJSso/index.m3u8',
            ],
          },
        ).invoke,
      );
      final file = await _writeDbFile(tmp, 'av_total.db', _sqliteHeadedBytes());
      final result = await sniffActressDbFile(file.path);
      expect(result.format, ActressDbSniffFormat.crawlerResults);
      expect(result.worksCount, 1352);
      expect(result.personsCount, isNull);
      expect(result.playDomains, ['v-proxy.imgcaches.cc']);
      expect(
        result.summaryLinesZh.join('\n'),
        contains('作品：1,352 部'),
      );
    });

    test('丽影族样本：打包字段里提得出域名', () async {
      databaseFactory = buildDatabaseFactory(
        invokeMethod: _SniffFakeBackend(
          schema: {
            'videos': _cols([
              'vod_id',
              'vod_name',
              'vod_pic',
              'vod_remarks',
              'type_name',
              'vod_play_url',
            ]),
          },
          counts: const {'videos': 1179000},
          domainRows: const {
            'videos.vod_play_url': [
              '高清正片\$https://v-proxy.imgcaches.cc/abc/def.m3u8',
            ],
            'videos.vod_pic': ['https://v-proxy.imgcaches.cc/images/av/x.jpg'],
          },
        ).invoke,
      );
      final file = await _writeDbFile(tmp, '扶桑丽影.db', _sqliteHeadedBytes());
      final result = await sniffActressDbFile(file.path);
      expect(result.format, ActressDbSniffFormat.liyingVideos);
      expect(result.worksCount, 1179000);
      expect(result.playDomains, ['v-proxy.imgcaches.cc']);
    });

    test('认不出的库：结论带实际表名', () async {
      databaseFactory = buildDatabaseFactory(
        invokeMethod: _SniffFakeBackend(
          schema: {
            'notes': _cols(['id', 'body'], pk: 'id'),
            'memo': _cols(['id', 'text'], pk: 'id'),
          },
        ).invoke,
      );
      final file = await _writeDbFile(tmp, '杂库.db', _sqliteHeadedBytes());
      final result = await sniffActressDbFile(file.path);
      expect(result.fileState, ActressDbFileState.ok);
      expect(result.format, ActressDbSniffFormat.unknown);
      expect(result.isOpenable, isTrue);
      expect(result.tableNamesZh, contains('notes'));
      expect(result.summaryLinesZh.join('\n'), contains('探到的表：'));
      expect(result.summaryLinesZh.join('\n'), contains('memo'));
    });

    test('非 SQLite 文件：中文报实因、不开库', () async {
      var opens = 0;
      final backend = _SniffFakeBackend(schema: const {});
      databaseFactory = buildDatabaseFactory(
        invokeMethod: (method, [args]) async {
          if (method == 'openDatabase') opens++;
          return backend.invoke(method, args);
        },
      );
      final file = await _writeDbFile(
        tmp,
        '假库.db',
        utf8.encode('这是一份文本文件，不是数据库'),
      );
      final result = await sniffActressDbFile(file.path);
      expect(result.fileState, ActressDbFileState.notSqlite);
      expect(result.isOpenable, isFalse);
      expect(result.errorZh, contains('不是 SQLite 数据库'));
      expect(opens, 0);
    });

    test('gzip 压缩件：报压缩口径', () async {
      final file = await _writeDbFile(tmp, '库.db.gz', [
        0x1f,
        0x8b,
        ...List<int>.filled(64, 0),
      ]);
      final result = await sniffActressDbFile(file.path);
      expect(result.fileState, ActressDbFileState.compressed);
      expect(result.errorZh, contains('压缩文件'));
    });

    test('不存在与空文件', () async {
      final missing = await sniffActressDbFile(path.join(tmp.path, '没了.db'));
      expect(missing.fileState, ActressDbFileState.missing);
      expect(missing.errorZh, contains('找不到了'));
      final emptyFile = await _writeDbFile(tmp, '空.db', const []);
      final empty = await sniffActressDbFile(emptyFile.path);
      expect(empty.fileState, ActressDbFileState.empty);
      expect(empty.errorZh, contains('空的'));
    });

    test('打不开的库：报损坏口径', () async {
      databaseFactory = buildDatabaseFactory(
        invokeMethod: _SniffFakeBackend(
          schema: const {},
          throwOnOpen: true,
        ).invoke,
      );
      final file = await _writeDbFile(tmp, '坏库.db', _sqliteHeadedBytes());
      final result = await sniffActressDbFile(file.path);
      expect(result.fileState, ActressDbFileState.corrupt);
      expect(result.errorZh, contains('打不开'));
    });
  });

  group('嗅探结论弹窗', () {
    Widget host(
      ActressDbSniffResult sniffResult,
      void Function(Future<bool> outcome) onStart,
    ) {
      return MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (context) => FilledButton(
              onPressed: () {
                onStart(
                  confirmActressDbMountWithSniff(
                    context,
                    '/fake/某库.db',
                    runner: (p, {onProgress}) async => sniffResult,
                    profileStore: MountedOpenProfileStore(
                      directoryResolver: () async => tmp,
                    ),
                  ),
                );
              },
              child: const Text('选库'),
            ),
          ),
        ),
      );
    }

    /// 开弹窗并等结论落定：确认器先读打开档案（真文件
    /// IO），假时钟区里要靠 runAsync 放行才能走完。
    Future<void> openDialog(WidgetTester tester) async {
      await tester.tap(find.text('选库'));
      for (var i = 0; i < 30; i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 50)),
        );
        await tester.pump(const Duration(milliseconds: 50));
        if (find.text('挂载打开').evaluate().isNotEmpty ||
            find.text('知道了').evaluate().isNotEmpty) {
          return;
        }
      }
      fail('嗅探弹窗没出结论');
    }

    testWidgets('认出格式：摆结论、点挂载打开回 true', (tester) async {
      late Future<bool> outcome;
      await tester.pumpWidget(
        host(
          const ActressDbSniffResult(
            path: '/fake/某库.db',
            fileState: ActressDbFileState.ok,
            sizeBytes: 262144000,
            format: ActressDbSniffFormat.crawlerResults,
            integrity: ActressDbIntegrity.quickOnly,
            worksCount: 1352,
            playDomains: ['v-proxy.imgcaches.cc'],
            playDomainTotal: 1,
          ),
          (future) => outcome = future,
        ),
      );
      await openDialog(tester);
      expect(find.textContaining('格式：爬虫成果库'), findsOneWidget);
      expect(find.textContaining('作品：1,352 部'), findsOneWidget);
      expect(find.textContaining('v-proxy.imgcaches.cc'), findsOneWidget);
      await tester.tap(find.text('挂载打开'));
      await tester.pump();
      expect(await outcome, isTrue);
    });

    testWidgets('文件不过关：只给中文实因、回 false', (tester) async {
      late Future<bool> outcome;
      await tester.pumpWidget(
        host(
          const ActressDbSniffResult(
            path: '/fake/某库.db',
            fileState: ActressDbFileState.notSqlite,
            sizeBytes: 128,
            errorZh: '这个文件不是 SQLite 数据库（文件头对不上，可能已加密或选错了文件）',
          ),
          (future) => outcome = future,
        ),
      );
      await openDialog(tester);
      expect(find.textContaining('不是 SQLite 数据库'), findsOneWidget);
      expect(find.text('挂载打开'), findsNothing);
      await tester.tap(find.text('知道了'));
      await tester.pump();
      expect(await outcome, isFalse);
    });
  });

  group('已打开短路', () {
    test('档案在、戳没变 = 已打开；戳变了 = 没打开', () async {
      final store = MountedOpenProfileStore(
        directoryResolver: () async => tmp,
      );
      final file = await _writeDbFile(tmp, '开过的库.db', _sqliteHeadedBytes());
      final stat = await file.stat();
      await store.save(
        MountedOpenProfile(
          path: file.path,
          sizeBytes: stat.size,
          mtimeMs: stat.modified.millisecondsSinceEpoch,
          mapping: const GenericDbTableMapping(
            table: 'videos',
            columns: {},
            allColumns: [],
          ),
          relations: const [],
          useRowId: false,
          categories: const [],
          totalCount: 3,
          savedAtMs: 1,
        ),
      );
      expect(
        await actressDbAlreadyOpened(file.path, profileStore: store),
        isTrue,
      );
      await file.writeAsBytes(_sqliteHeadedBytes(512));
      expect(
        await actressDbAlreadyOpened(file.path, profileStore: store),
        isFalse,
      );
    });
  });
}
