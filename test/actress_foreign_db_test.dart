// 外来数据库兼容读取（2026-12-05 番茄供体、2026-12-06 凡人合并搬运）验收：
// 1. 指纹与注册表：爬虫成果库指纹命中、自家格式优先、
// 缺列不命中、大小写不敏感。
// 2. 女优提取纯函数：双口径一致才采信，命中/各种不命
// 中（无日期/两口径不一致/含数字/带标点/一段式）。
// 3. 磁力解析：&amp; 还原、去重、坏 JSON 正则兜底。
// 4. 爬虫成果库适配读取（假 sqflite 后端按真 SQL 语义
// 执行分组）：去重成作品、线路并集、分类两级计数走
// 去重口径、分页、三面搜索、女优清单与按女优分页。
// 5. 挂载读取器接入：适配库经 MountedLibraryReader.open
// 打开走同一读取面；认不出的库失败原因列出实际表名；
// 自家格式库（videos/actresses 在场）不被适配接管。
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:fqapp/actress/actress_foreign_db.dart';
import 'package:fqapp/actress/actress_generic_db.dart';
import 'package:fqapp/actress/mounted_library.dart';
import 'package:fqapp/actress/mounted_open_profile.dart';
import 'package:path/path.dart' as path;
import 'package:sqflite/sqflite.dart';
// ignore: implementation_imports, depend_on_referenced_packages
import 'package:sqflite_common/src/mixin/factory.dart'
    show buildDatabaseFactory;

/// 假 sqflite 后端：在内存行集上按真 SQL 语义执行适配
/// 器发出的查询形状（分组键＝番号 trim 归一＋clean_
/// title、代表行＝组内 MIN(id)、分类过滤落在代表行
/// 上、线路 DISTINCT＋行值 IN）。只实现被测代码真正发
/// 出的形状，其余回空——形状对不上时测试会以计数/行为
/// 不符暴露，不会假绿。
class _ForeignFakeBackend {
  _ForeignFakeBackend({required this.schema, required this.resultsRows});

  /// 表名 → 列（name/pk）。
  final Map<String, List<({String name, int pk})>> schema;

  /// results 表行集（原始行，含重复）。
  final List<Map<String, Object?>> resultsRows;

  /// 自家格式测试用的 videos 行（读取器别名键形态）。
  List<Map<String, Object?>> videosRows = const [];
  List<({String name, int count})> videosCategories = const [];

  var _nextId = 0;

  static String _codeKeyOf(Map<String, Object?> row) =>
      (row['fanhao']?.toString() ?? '').trim();

  static String _titleKeyOf(Map<String, Object?> row) =>
      row['clean_title']?.toString() ?? '';

  /// 分组语义与适配器 SQL 一致：先按去重键分组取代表
  /// 行（MIN(id)），分类过滤落在代表行上（跨分类重复行
  /// 只算代表行那一类）。
  List<({Map<String, Object?> rep})> _groups(String? main, String? sub) {
    final byKey = <String, List<Map<String, Object?>>>{};
    for (final row in resultsRows) {
      byKey
          .putIfAbsent('${_codeKeyOf(row)}\u0001${_titleKeyOf(row)}', () => [])
          .add(row);
    }
    var groups = [
      for (final entry in byKey.entries)
        (
          rep: entry.value.reduce(
            (a, b) => (a['id'] as int) <= (b['id'] as int) ? a : b,
          ),
        ),
    ];
    if (main != null) {
      groups = [
        for (final group in groups)
          if (group.rep['main_cate'] == main) group,
      ];
    }
    if (sub != null) {
      groups = [
        for (final group in groups)
          if (group.rep['sub_cate'] == sub) group,
      ];
    }
    groups.sort((a, b) => (b.rep['id'] as int).compareTo(a.rep['id'] as int));
    return groups;
  }

  (String?, String?, List<Object?>) _whereFromSql(
    String sql,
    List<Object?> args,
  ) {
    var i = 0;
    String? main;
    String? sub;
    if (sql.contains('main_cate =')) main = args[i++]?.toString();
    if (sql.contains('sub_cate =')) sub = args[i++]?.toString();
    return (main, sub, args.sublist(i));
  }

  List<Map<String, Object?>> _countRows(Map<String, int> counts) {
    final entries = counts.entries.toList()
      ..sort((a, b) {
        final byCount = b.value.compareTo(a.value);
        return byCount != 0 ? byCount : a.key.compareTo(b.key);
      });
    return [
      for (final entry in entries) {'name': entry.key, 'c': entry.value},
    ];
  }

  List<Map<String, Object?>> _respondResults(String sql, List<Object?> args) {
    // 线路并集：DISTINCT 值＋行值 IN 页内键集合。
    if (sql.contains('IN (VALUES')) {
      final column = sql.contains('video_url AS v')
          ? 'video_url'
          : 'magnet_list';
      final pairs = <(String, String)>{};
      for (var i = 0; i + 1 < args.length; i += 2) {
        pairs.add((args[i]?.toString() ?? '', args[i + 1]?.toString() ?? ''));
      }
      final seen = <String>{};
      final out = <Map<String, Object?>>[];
      for (final row in resultsRows) {
        final key = (_codeKeyOf(row), _titleKeyOf(row));
        if (!pairs.contains(key)) continue;
        final value = row[column]?.toString();
        if (value == null || value.trim().isEmpty) continue;
        if (column == 'magnet_list' && value.trim() == '[]') continue;
        if (!seen.add('${key.$1}\u0001${key.$2}\u0001$value')) continue;
        out.add({'ck': key.$1, 'tk': key.$2, 'v': value});
      }
      out.sort((a, b) {
        final byKey = '${a['ck']}\u0001${a['tk']}'.compareTo(
          '${b['ck']}\u0001${b['tk']}',
        );
        return byKey != 0
            ? byKey
            : (a['v'] as String).compareTo(b['v'] as String);
      });
      return out;
    }
    // 一级分类计数（子查询分组、外层按代表行分类计数）。
    if (sql.contains('main_cate AS name')) {
      final counts = <String, int>{};
      for (final group in _groups(null, null)) {
        final name = group.rep['main_cate']?.toString() ?? '';
        counts[name] = (counts[name] ?? 0) + 1;
      }
      return _countRows(counts);
    }
    // 二级分类计数。
    if (sql.contains('sub_cate AS name')) {
      final main = args.isEmpty ? '' : args.first?.toString() ?? '';
      final counts = <String, int>{};
      for (final group in _groups(null, null)) {
        if ((group.rep['main_cate']?.toString() ?? '') != main) continue;
        final name = group.rep['sub_cate']?.toString() ?? '';
        counts[name] = (counts[name] ?? 0) + 1;
      }
      return _countRows(counts);
    }
    // 作品计数（分组后数）。
    if (sql.contains('SELECT COUNT(*) AS c FROM (')) {
      final (main, sub, _) = _whereFromSql(sql, args);
      return [
        {'c': _groups(main, sub).length},
      ];
    }
    // 分组代表行（分页 / 作品索引）。
    if (sql.contains('MIN(id) AS wid')) {
      final (main, sub, rest) = _whereFromSql(sql, args);
      var groups = _groups(main, sub);
      if (sql.contains('LIMIT')) {
        final limit = (rest[rest.length - 2] as num).toInt();
        final offset = (rest.last as num).toInt();
        groups = groups.skip(offset).take(limit).toList();
      }
      return [
        for (final group in groups)
          {
            'wid': group.rep['id'],
            'fanhao': group.rep['fanhao'],
            'clean_title': group.rep['clean_title'],
            'title': group.rep['title'],
            'main_cate': group.rep['main_cate'],
            'sub_cate': group.rep['sub_cate'],
            'time': group.rep['time'],
          },
      ];
    }
    return const [];
  }

  List<Map<String, Object?>> _respondVideos(String sql, List<Object?> args) {
    final upper = sql.toUpperCase();
    if (upper.contains('GROUP BY')) {
      return [
        for (final c in videosCategories) {'name': c.name, 'c': c.count},
      ];
    }
    if (upper.contains('COUNT(*) AS C')) {
      return [
        {'c': videosRows.length},
      ];
    }
    if (sql.contains('__title')) {
      final limit = args.length >= 2
          ? (args[args.length - 2] as num).toInt()
          : videosRows.length;
      final offset = args.isNotEmpty ? (args.last as num).toInt() : 0;
      return videosRows.skip(offset).take(limit).toList();
    }
    return const [];
  }

  List<Map<String, Object?>> _respond(String sql, List<Object?> args) {
    final upper = sql.toUpperCase();
    if (upper.contains('SQLITE_MASTER')) {
      if (upper.contains('COUNT(')) {
        return [
          {'COUNT(*)': schema.length},
        ];
      }
      final names = [
        for (final table in schema.keys)
          if (!table.startsWith('sqlite_')) table,
      ]..sort();
      return [
        for (final name in names) {'name': name},
      ];
    }
    if (upper.startsWith('PRAGMA')) {
      final table = RegExp(r'"([^"]+)"').firstMatch(sql)?.group(1) ?? '';
      return [
        for (final col in schema[table] ?? const [])
          {'name': col.name, 'pk': col.pk, 'type': 'TEXT'},
      ];
    }
    if (sql.contains('FROM results')) return _respondResults(sql, args);
    if (sql.contains('FROM "videos"')) return _respondVideos(sql, args);
    return const [];
  }

  Future<dynamic> invoke(String method, [Object? arguments]) async {
    final args = (arguments as Map?)?.cast<String, Object?>() ?? const {};
    switch (method) {
      case 'openDatabase':
        return ++_nextId;
      case 'closeDatabase':
        return null;
      case 'query':
        final sql = (args['sql'] as String?) ?? '';
        final sqlArgs = (args['arguments'] as List?)?.cast<Object?>() ?? [];
        return _respond(sql, sqlArgs);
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

void _installBackend(_ForeignFakeBackend backend) {
  databaseFactory = buildDatabaseFactory(invokeMethod: backend.invoke);
}

List<({String name, int pk})> _cols(List<String> names, {String pk = 'id'}) => [
  for (final name in names) (name: name, pk: name == pk ? 1 : 0),
];

Map<String, List<({String name, int pk})>> _crawlerSchema() => {
  'results': _cols(const [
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
  ]),
  'tasks': _cols(const [
    'id',
    'url',
    'title',
    'clean_title',
    'fanhao',
    'main_cate',
    'sub_cate',
    'is_youma',
    'status',
    'retry',
  ]),
};

Map<String, Object?> _resultRow(
  int id, {
  required String fanhao,
  required String cleanTitle,
  required String title,
  required String mainCate,
  required String subCate,
  required String? magnetList,
  required String? videoUrl,
}) => {
  'id': id,
  'url': 'https://site.example/zh/$fanhao',
  'title': title,
  'clean_title': cleanTitle,
  'fanhao': fanhao,
  'main_cate': mainCate,
  'sub_cate': subCate,
  'magnet_list': magnetList,
  'video_url': videoUrl,
  'is_youma': 1,
  'time': '2026-03-25 09:38',
};

/// 夹具行集：A（ROE-360）三行重复、线路并集＋磁力去
/// 重；B（IPX-177）女优命中；C 空番号两行靠 clean_title
/// 去重、女优提不到；D 两口径不一致女优落空；E 与 A 同
/// 女优的第二部。
List<Map<String, Object?>> _fixtureResults() => [
  _resultRow(
    1,
    fanhao: 'ROE-360',
    cleanTitle: '傳奇復活 愛田流花',
    title: 'ROE-360 傳奇復活 愛田流花2026-03-24',
    mainCate: '在线看',
    subCate: '有码',
    magnetList: '["magnet:?xt=urn:btih:AAA&amp;dn=roe"]',
    videoUrl: 'https://cdn.example/roe360/index.m3u8',
  ),
  _resultRow(
    2,
    fanhao: 'ROE-360',
    cleanTitle: '傳奇復活 愛田流花',
    title: 'ROE-360 傳奇復活 愛田流花2026-03-24',
    mainCate: '在线看',
    subCate: '有码',
    magnetList: '["magnet:?xt=urn:btih:AAA&amp;dn=roe"]',
    videoUrl: 'https://cdn2.example/roe360/index.m3u8',
  ),
  _resultRow(
    3,
    fanhao: 'ROE-360',
    cleanTitle: '傳奇復活 愛田流花',
    title: 'ROE-360 傳奇復活 愛田流花2026-03-24',
    mainCate: '在线看',
    subCate: '有码',
    magnetList: '["magnet:?xt=urn:btih:BBB"]',
    videoUrl: 'https://cdn.example/roe360/index.m3u8',
  ),
  _resultRow(
    4,
    fanhao: 'IPX-177',
    cleanTitle: '新人登場 桃乃木香奈',
    title: 'IPX-177 新人登場 桃乃木香奈2025-11-02',
    mainCate: '有码',
    subCate: '有码',
    magnetList: '[]',
    videoUrl: 'https://cdn.example/ipx177.m3u8',
  ),
  _resultRow(
    5,
    fanhao: '',
    cleanTitle: 'Western Movie Title',
    title: 'Western Movie Title',
    mainCate: '欧美',
    subCate: '欧美',
    magnetList: null,
    videoUrl: 'https://cdn.example/w1.m3u8',
  ),
  {
    'id': 6,
    'url': 'https://site.example/western',
    'title': 'Western Movie Title',
    'clean_title': 'Western Movie Title',
    'fanhao': null,
    'main_cate': '欧美',
    'sub_cate': '欧美',
    'magnet_list': '',
    'video_url': 'https://cdn.example/w2.m3u8',
    'is_youma': 0,
    'time': '2026-03-25 09:38',
  },
  _resultRow(
    7,
    fanhao: 'ABC-123',
    cleanTitle: '標題 甲女優',
    title: 'ABC-123 標題 乙太太2024-01-15',
    mainCate: '无码',
    subCate: '无码',
    magnetList: '["magnet:?xt=urn:btih:CCC&amp;x=1"]',
    videoUrl: '',
  ),
  _resultRow(
    8,
    fanhao: 'ROE-361',
    cleanTitle: '續集 愛田流花',
    title: 'ROE-361 續集 愛田流花2026-04-01',
    mainCate: '有码',
    subCate: '有码',
    magnetList: '[]',
    videoUrl: 'https://cdn.example/roe361.m3u8',
  ),
  // F：同作品两行挂不同分类（真库实测形态）——作品归
  // 代表行（id 小者）的分类，不许两边都算。
  _resultRow(
    9,
    fanhao: 'XYZ-001',
    cleanTitle: '跨類 重複行',
    title: 'XYZ-001 跨類 重複行',
    mainCate: '有码',
    subCate: '有码',
    magnetList: '[]',
    videoUrl: 'https://cdn.example/xyz.m3u8',
  ),
  _resultRow(
    10,
    fanhao: 'XYZ-001',
    cleanTitle: '跨類 重複行',
    title: 'XYZ-001 跨類 重複行',
    mainCate: '无码',
    subCate: '无码',
    magnetList: '[]',
    videoUrl: 'https://cdn.example/xyz.m3u8',
  ),
];

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  tearDown(() {
    databaseFactory = null;
  });

  group('指纹与注册表', () {
    test('爬虫成果库指纹命中', () {
      final fp = ForeignDbFingerprint({
        'results': const [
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
        'tasks': const ['id', 'status'],
      });
      final adapter = foreignAdapterFor(fp);
      expect(adapter, isNotNull);
      expect(adapter!.formatName, '爬虫成果库');
      expect(isOwnLibraryFingerprint(fp), isFalse);
    });

    test('缺关键列不命中', () {
      final fp = ForeignDbFingerprint({
        'results': const ['id', 'title', 'video_url', 'fanhao'],
      });
      expect(foreignAdapterFor(fp), isNull);
    });

    test('表名列名大小写不敏感', () {
      final fp = ForeignDbFingerprint({
        'RESULTS': const ['FANHAO', 'MAGNET_LIST', 'VIDEO_URL', 'TITLE'],
      });
      expect(foreignAdapterFor(fp), isNotNull);
    });

    test('自家格式优先：videos/actresses/schema_meta/station_meta', () {
      expect(
        isOwnLibraryFingerprint(
          ForeignDbFingerprint({
            'videos': const ['vod_id'],
            'actresses': const ['cate_id'],
            'results': const ['fanhao', 'magnet_list', 'video_url', 'title'],
          }),
        ),
        isTrue,
      );
      expect(
        isOwnLibraryFingerprint(
          ForeignDbFingerprint({
            'schema_meta': const ['format'],
            'results': const ['fanhao', 'magnet_list', 'video_url', 'title'],
          }),
        ),
        isTrue,
      );
      expect(
        isOwnLibraryFingerprint(
          ForeignDbFingerprint({
            'station_meta': const ['format'],
          }),
        ),
        isTrue,
      );
    });
  });

  group('女优提取（extractCrawlerActressName）', () {
    test('双口径一致命中（真库样本形态）', () {
      expect(
        extractCrawlerActressName(
          cleanTitle: '超級傳奇美巨乳人妻復活第二彈 愛田流花',
          title: 'ROE-360ROE-360 超級傳奇美巨乳人妻復活第二彈 愛田流花2026-03-24',
        ),
        '愛田流花',
      );
      expect(
        extractCrawlerActressName(
          cleanTitle: '新人登場 桃乃木香奈',
          title: 'IPX-177 新人登場 桃乃木香奈2025-11-02',
        ),
        '桃乃木香奈',
      );
    });

    test('title 侧名字粘译名括注、剥非文字后一致命中（真库形态）', () {
      expect(
        extractCrawlerActressName(
          cleanTitle: '【ABP-601】本能剥き出し 園田みおん园田美璎',
          title: 'ABP-6011 本能剥き出し 園田みおん(园田美璎)2026-03-18',
        ),
        '園田みおん园田美璎',
      );
    });

    test('title 没有日期不采信', () {
      expect(
        extractCrawlerActressName(
          cleanTitle: 'Western Movie Title',
          title: 'Western Movie Title',
        ),
        '',
      );
    });

    test('两口径不一致不采信', () {
      expect(
        extractCrawlerActressName(
          cleanTitle: '標題 甲女優',
          title: 'ABC-123 標題 乙太太2024-01-15',
        ),
        '',
      );
    });

    test('候选含数字混杂不采信', () {
      expect(
        extractCrawlerActressName(
          cleanTitle: '標題 ABC123',
          title: 'X-1 標題 ABC1232024-01-15',
        ),
        '',
      );
    });

    test('候选带标点不采信', () {
      expect(
        extractCrawlerActressName(
          cleanTitle: '標題 女優・名',
          title: 'X-2 標題 女優・名2024-01-15',
        ),
        '',
      );
    });

    test('clean_title 只有一段不采信', () {
      expect(
        extractCrawlerActressName(cleanTitle: '愛田流花', title: '愛田流花2026-03-24'),
        '',
      );
    });

    test('候选过短/过长不采信', () {
      expect(
        extractCrawlerActressName(
          cleanTitle: '標題 花',
          title: 'X-3 標題 花2024-01-15',
        ),
        '',
      );
      expect(
        extractCrawlerActressName(
          cleanTitle: '標題 一二三四五六七八九十甲',
          title: 'X-4 標題 一二三四五六七八九十甲2024-01-15',
        ),
        '',
      );
    });
  });

  group('磁力解析（parseCrawlerMagnetList）', () {
    test('&amp; 还原＋JSON 数组', () {
      expect(parseCrawlerMagnetList('["magnet:?xt=urn:btih:AAA&amp;dn=roe"]'), [
        'magnet:?xt=urn:btih:AAA&dn=roe',
      ]);
    });

    test('多条去重保序', () {
      expect(
        parseCrawlerMagnetList(
          '["magnet:?xt=urn:btih:AAA", "magnet:?xt=urn:btih:BBB", '
          '"magnet:?xt=urn:btih:AAA"]',
        ),
        ['magnet:?xt=urn:btih:AAA', 'magnet:?xt=urn:btih:BBB'],
      );
    });

    test('空形态回空', () {
      expect(parseCrawlerMagnetList(null), isEmpty);
      expect(parseCrawlerMagnetList(''), isEmpty);
      expect(parseCrawlerMagnetList('[]'), isEmpty);
    });

    test('坏 JSON 正则兜底不截断 dn 里的方括号', () {
      expect(
        parseCrawlerMagnetList(
          'magnet:?xt=urn:btih:0cdace&amp;dn=[javdb.com]ROE-360-C.torrent,',
        ),
        ['magnet:?xt=urn:btih:0cdace&dn=[javdb.com]ROE-360-C.torrent'],
      );
    });
  });

  group('线路打包（buildForeignRawPlay）', () {
    test('在线两线＋磁力两条拆集形态正确', () {
      final raw = buildForeignRawPlay(
        videoUrls: const [
          'https://a.example/1.m3u8',
          'https://b.example/2.m3u8',
        ],
        magnetUrls: const [
          'magnet:?xt=urn:btih:AAA',
          'magnet:?xt=urn:btih:BBB',
        ],
      );
      final episodes = splitMountedPlayField(raw);
      expect(episodes.length, 4);
      expect(episodes[0].url, 'https://a.example/1.m3u8');
      expect(episodes[0].isMagnet, isFalse);
      expect(episodes[0].sourceLabel, '线路1');
      expect(episodes[1].sourceLabel, '线路2');
      expect(episodes[2].isMagnet, isTrue);
      expect(episodes[2].name, '磁力1');
      expect(episodes[3].name, '磁力2');
      expect(episodes[3].sourceLabel, '线路3');
    });

    test('只有磁力也能成集', () {
      final raw = buildForeignRawPlay(
        videoUrls: const [],
        magnetUrls: const ['magnet:?xt=urn:btih:AAA'],
      );
      final episodes = splitMountedPlayField(raw);
      expect(episodes.length, 1);
      expect(episodes.single.isMagnet, isTrue);
    });
  });

  group('爬虫成果库适配读取', () {
    late CrawlerResultsSource source;

    setUp(() async {
      _installBackend(
        _ForeignFakeBackend(
          schema: _crawlerSchema(),
          resultsRows: _fixtureResults(),
        ),
      );
      final db = await openDatabase(
        'fixture.db',
        readOnly: true,
        singleInstance: false,
      );
      source = CrawlerResultsSource(db);
    });

    test('计数按去重后的作品算（10 行 → 6 部）', () async {
      expect(await source.count(), 6);
      expect(await source.count(mainCategory: '有码'), 3);
      expect(await source.count(mainCategory: '在线看', subCategory: '有码'), 1);
      expect(await source.count(mainCategory: '欧美'), 1);
      // F 的第二行挂无码，但作品归代表行（有码）：无码
      // 只数 D 一部，各分类之和恰等于总数。
      expect(await source.count(mainCategory: '无码'), 1);
    });

    test('一级分类计数走去重口径、数多在前同数按名', () async {
      final categories = await source.mainCategories();
      expect(categories, [
        (name: '有码', count: 3),
        (name: '在线看', count: 1),
        (name: '无码', count: 1),
        (name: '欧美', count: 1),
      ]);
    });

    test('二级分类计数', () async {
      expect(await source.subCategories('有码'), [(name: '有码', count: 3)]);
      expect(await source.subCategories('在线看'), [(name: '有码', count: 1)]);
      expect(await source.subCategories('不存在'), isEmpty);
    });

    test('跨分类重复行只算代表行那一类', () async {
      final noCode = await source.page(
        mainCategory: '无码',
        offset: 0,
        limit: 10,
      );
      expect([for (final w in noCode) w.code], ['ABC-123']);
      final withCode = await source.page(
        mainCategory: '有码',
        offset: 0,
        limit: 10,
      );
      expect(
        [for (final w in withCode) w.code],
        ['XYZ-001', 'ROE-361', 'IPX-177'],
      );
    });

    test('分页按新在前、LIMIT/OFFSET 对齐', () async {
      final all = await source.page(offset: 0, limit: 60);
      expect(
        [for (final work in all) work.code],
        ['XYZ-001', 'ROE-361', 'ABC-123', '', 'IPX-177', 'ROE-360'],
      );
      final page1 = await source.page(offset: 0, limit: 2);
      expect([for (final w in page1) w.code], ['XYZ-001', 'ROE-361']);
      final page2 = await source.page(offset: 2, limit: 2);
      expect([for (final w in page2) w.code], ['ABC-123', '']);
      final page3 = await source.page(offset: 4, limit: 2);
      expect([for (final w in page3) w.code], ['IPX-177', 'ROE-360']);
    });

    test('同番号多行去重成一部、线路取并集', () async {
      final works = await source.page(query: 'ROE-360', offset: 0, limit: 10);
      expect(works.length, 1);
      final work = works.single;
      expect(work.workId, 1);
      expect(work.title, '傳奇復活 愛田流花');
      expect(work.videoUrls, [
        'https://cdn.example/roe360/index.m3u8',
        'https://cdn2.example/roe360/index.m3u8',
      ]);
      expect(work.magnetUrls, [
        'magnet:?xt=urn:btih:AAA&dn=roe',
        'magnet:?xt=urn:btih:BBB',
      ]);
      expect(work.actress, '愛田流花');
      expect(work.mainCategory, '在线看');
      expect(work.subCategory, '有码');
    });

    test('空番号靠 clean_title 去重、女优如实为空', () async {
      final works = await source.page(mainCategory: '欧美', offset: 0, limit: 10);
      expect(works.length, 1);
      final work = works.single;
      expect(work.code, '');
      expect(work.actress, '');
      expect(work.videoUrls, [
        'https://cdn.example/w1.m3u8',
        'https://cdn.example/w2.m3u8',
      ]);
      expect(work.magnetUrls, isEmpty);
    });

    test('女优清单按作品数排序＋按女优分页', () async {
      expect(await source.actresses(), [
        (name: '愛田流花', count: 2),
        (name: '桃乃木香奈', count: 1),
      ]);
      final works = await source.page(actress: '愛田流花', offset: 0, limit: 10);
      expect([for (final w in works) w.code], ['ROE-361', 'ROE-360']);
      expect(await source.count(actress: '愛田流花'), 2);
      // 女优与分类叠加。
      final combined = await source.page(
        mainCategory: '有码',
        actress: '愛田流花',
        offset: 0,
        limit: 10,
      );
      expect([for (final w in combined) w.code], ['ROE-361']);
    });

    test('三面搜索：番号/标题/女优名', () async {
      final byCode = await source.page(query: 'ROE-361', offset: 0, limit: 10);
      expect([for (final w in byCode) w.code], ['ROE-361']);
      final byTitle = await source.page(query: '新人登場', offset: 0, limit: 10);
      expect([for (final w in byTitle) w.code], ['IPX-177']);
      final byActress = await source.page(query: '香奈', offset: 0, limit: 10);
      expect([for (final w in byActress) w.code], ['IPX-177']);
      final byActressFull = await source.page(
        query: '愛田',
        offset: 0,
        limit: 10,
      );
      expect([for (final w in byActressFull) w.code], ['ROE-361', 'ROE-360']);
      expect(await source.count(query: '愛田'), 2);
      final none = await source.page(query: '查无此片', offset: 0, limit: 10);
      expect(none, isEmpty);
    });

    test('两口径不一致的作品女优为空、磁力照常出线', () async {
      final works = await source.page(query: 'ABC-123', offset: 0, limit: 10);
      expect(works.length, 1);
      expect(works.single.actress, '');
      expect(works.single.videoUrls, isEmpty);
      expect(works.single.magnetUrls, ['magnet:?xt=urn:btih:CCC&x=1']);
    });
  });

  group('挂载读取器接入', () {
    late Directory tempDir;

    setUp(() {
      tempDir = Directory.systemTemp.createTempSync('foreign_db_test');
      addTearDown(() => tempDir.deleteSync(recursive: true));
    });

    Future<MountedOpenResult> openDb(String dbPath) =>
        MountedLibraryReader.open(
          dbPath,
          profileStore: MountedOpenProfileStore(
            directoryResolver: () async => tempDir,
          ),
        );

    Future<String> fakeDbFile(String name) async {
      final file = File(path.join(tempDir.path, name));
      await file.writeAsBytes(const [1, 2, 3]);
      return file.path;
    }

    test('适配库经 open 打开、走同一读取面', () async {
      _installBackend(
        _ForeignFakeBackend(
          schema: _crawlerSchema(),
          resultsRows: _fixtureResults(),
        ),
      );
      final dbPath = await fakeDbFile('AV资源总库.db');
      final result = await openDb(dbPath);
      expect(result.isOk, isTrue, reason: result.error ?? '');
      final reader = result.reader!;
      addTearDown(reader.close);
      expect(await reader.count(), 6);
      final categories = await reader.categories();
      expect(categories.first, (name: '有码', count: 3));
      expect(await reader.subCategories('有码'), [(name: '有码', count: 3)]);
      expect(await reader.actresses(), [
        (name: '愛田流花', count: 2),
        (name: '桃乃木香奈', count: 1),
      ]);
      final items = await reader.items(limit: 60);
      expect(items.length, 6);
      final first = items.first;
      expect(first.code, 'XYZ-001');
      expect(first.actress, '');
      expect(first.rowKey, 'fr:9');
      final roe360 = items.firstWhere((item) => item.code == 'ROE-360');
      expect(roe360.category, '在线看 · 有码');
      expect(roe360.episodes.length, 4);
      expect(roe360.episodes.where((e) => e.isMagnet).length, 2);
      final byActress = await reader.items(actress: '愛田流花', limit: 10);
      expect(byActress.length, 2);
      final bySearch = await reader.items(query: '香奈', limit: 10);
      expect(bySearch.single.code, 'IPX-177');
    });

    test('认不出的库：失败原因列出实际表名', () async {
      _installBackend(
        _ForeignFakeBackend(
          schema: {
            'foo': _cols(const ['a', 'b'], pk: 'a'),
          },
          resultsRows: const [],
        ),
      );
      final dbPath = await fakeDbFile('unknown.db');
      final result = await openDb(dbPath);
      expect(result.isOk, isFalse);
      expect(result.error, contains('没找到能认的视频列表'));
      expect(result.error, contains('这个库里的表有：foo'));
    });

    test('自家格式库不被适配接管（videos 优先）', () async {
      final backend = _ForeignFakeBackend(
        schema: {
          'videos': _cols(const [
            'id',
            'title',
            'cover',
            'play_url',
            'category',
            'pubdate',
          ]),
          'actresses': _cols(const ['id', 'name']),
          'results': _crawlerSchema()['results']!,
        },
        resultsRows: _fixtureResults(),
      );
      backend.videosRows = [
        {
          '__mk': 1,
          '__title': '自家作品',
          '__cover': '',
          '__cat': '',
          '__code': '',
          '__play': 'https://cdn.example/own.m3u8',
        },
        {
          '__mk': 2,
          '__title': '自家作品二',
          '__cover': '',
          '__cat': '',
          '__code': '',
          '__play': 'https://cdn.example/own2.m3u8',
        },
      ];
      _installBackend(backend);
      final dbPath = await fakeDbFile('own.db');
      final result = await openDb(dbPath);
      expect(result.isOk, isTrue, reason: result.error ?? '');
      final reader = result.reader!;
      addTearDown(reader.close);
      // 自家库零影响回归（2026-12-05 12:56 用户硬验收
      // 线）：识别/计数/分页/详情与改前同一口径——同库里
      // 混着一张 results 表也不许被适配抢走。
      expect(reader.tableName, 'videos');
      expect(reader.isForeign, isFalse);
      expect(await reader.count(), 2);
      final page1 = await reader.items(limit: 1, offset: 0);
      expect(page1.single.title, '自家作品');
      expect(page1.single.rawPlay, 'https://cdn.example/own.m3u8');
      final page2 = await reader.items(limit: 1, offset: 1);
      expect(page2.single.title, '自家作品二');
      // 详情面：条目自带的线路解析（详情页消费的同一份
      // episodes）与改前一致；详情页支撑层本身由既有
      // mounted_library_detail_test 全套覆盖、不在本组
      // 重复。
      expect(page1.single.episodes.length, 1);
      expect(page1.single.episodes.single.url, 'https://cdn.example/own.m3u8');
    });
  });

  group('旧档案核验（foreignChecked）', () {
    late Directory tempDir;
    late MountedOpenProfileStore store;

    setUp(() {
      tempDir = Directory.systemTemp.createTempSync('foreign_profile_test');
      addTearDown(() => tempDir.deleteSync(recursive: true));
      store = MountedOpenProfileStore(
        directoryResolver: () async => tempDir,
      );
    });

    Future<String> fakeDbFile(String name) async {
      final file = File(path.join(tempDir.path, name));
      await file.writeAsBytes(const [1, 2, 3]);
      return file.path;
    }

    /// 预置一份旧版本留下的未核验档案（foreignChecked
    /// 缺省 false），戳与文件对齐。
    Future<void> seedLegacyProfile(
      String dbPath,
      GenericDbTableMapping mapping,
    ) async {
      final file = File(dbPath);
      await store.save(
        MountedOpenProfile(
          path: dbPath,
          sizeBytes: file.lengthSync(),
          mtimeMs: file.lastModifiedSync().millisecondsSinceEpoch,
          mapping: mapping,
          relations: const [],
          useRowId: false,
          categories: const [],
          totalCount: 999,
          savedAtMs: 0,
        ),
      );
    }

    test('旧档案误认 results 表：适配接管、不被档案挡住', () async {
      _installBackend(
        _ForeignFakeBackend(
          schema: _crawlerSchema(),
          resultsRows: _fixtureResults(),
        ),
      );
      final dbPath = await fakeDbFile('legacy.db');
      // 旧通用路的误认形态：results 被当作品表、url 列
      // 被认成播放链接（详情页地址），档案就是这么落的。
      await seedLegacyProfile(
        dbPath,
        const GenericDbTableMapping(
          table: 'results',
          columns: {
            GenericDbRole.title: 'title',
            GenericDbRole.playUrl: 'url',
          },
          allColumns: ['id', 'url', 'title'],
          idColumn: 'id',
        ),
      );
      final result = await MountedLibraryReader.open(
        dbPath,
        profileStore: store,
      );
      expect(result.isOk, isTrue, reason: result.error ?? '');
      final reader = result.reader!;
      addTearDown(reader.close);
      expect(reader.isForeign, isTrue);
      expect(reader.profileBacked, isFalse);
      expect(await reader.count(), 6);
    });

    test('旧档案是普通库：补核验标记后按档案接上', () async {
      _installBackend(
        _ForeignFakeBackend(
          schema: {
            'videos': _cols(const [
              'id',
              'title',
              'cover',
              'play_url',
              'category',
              'pubdate',
            ]),
            'actresses': _cols(const ['id', 'name']),
          },
          resultsRows: const [],
        ),
      );
      final dbPath = await fakeDbFile('legacy_generic.db');
      await seedLegacyProfile(
        dbPath,
        const GenericDbTableMapping(
          table: 'videos',
          columns: {
            GenericDbRole.title: 'title',
            GenericDbRole.playUrl: 'play_url',
          },
          allColumns: ['id', 'title', 'play_url'],
          idColumn: 'id',
        ),
      );
      final result = await MountedLibraryReader.open(
        dbPath,
        profileStore: store,
      );
      expect(result.isOk, isTrue, reason: result.error ?? '');
      final reader = result.reader!;
      addTearDown(reader.close);
      expect(reader.isForeign, isFalse);
      expect(reader.profileBacked, isTrue);
      // 补核通过：档案已被打上核验标记，下次重开走零查
      // 询快路（零查询本身由 mounted_open_profile_test
      // 的计数后端钉死）。
      final saved = await store.read(dbPath);
      expect(saved?.foreignChecked, isTrue);
    });
  });
}
