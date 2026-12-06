// 外来数据库兼容读取（2026-12-05 用户令）：用户拿来的 .db
// 不是自家格式时，壳子原生只读适配，不许让用户转库改文件
// （250MB 的库改一遍不现实；且「以后来个不一样的怎么搞」
// ——所以做成可扩展的适配注册表，不是给某一个文件打补丁）。
//
// 机制三件：
// 1. 指纹：开库时读 sqlite_master 的表名＋每张表的列名，
//    拼成 [ForeignDbFingerprint]。自家格式（女优库
//    videos/actresses、合并库 schema_meta、站点库
//    station_meta）的判定优先于一切外来适配，行为不变。
// 2. 注册表：[foreignDbAdapters] 是「指纹判定＋工厂」的
//    列表，以后新格式＝往列表尾加一条适配器，挂载读取面
//    与界面都不用再动。认不出的库由挂载层把指纹里的实
//    际表名写进中文失败原因，用户截图就能看出是什么格式。
// 3. 适配读取面：[ForeignDbWorksSource] 是适配器交出来
//    的统一作品读取面（分类/计数/分页/搜索/女优），挂载
//    读取器（mounted_library.dart）把它翻译成既有的
//    MountedLibraryItem，浏览页与详情页不另起平行 UI。
//
// 第一个适配＝「爬虫成果库」：某爬虫工具的成果库，results
// 表一行一条爬取结果（id,url,title,clean_title,fanhao,
// main_cate,sub_cate,magnet_list,video_url,is_youma,
// time），tasks 是它的任务表、读取时忽略。这份库实测严
// 重重复：36 万行按（番号＋clean_title）去重只有千余部
// 作品——适配读取必须按番号（空番号退 clean_title）去重
// 成作品，同作品多行的不同 video_url/magnet 取并集作多
// 条线路；计数、分页、分类数全部按去重后的作品算，去
// 重用 SQL GROUP BY 完成，不许全量拉进内存再数。作品
// 的分类归属以代表行（分组内 MIN(id) 那一行）为准：同
// 作品的重复行可能挂在不同分类下（真库实测 FC2 按任一
// 行命中算 811 部、按代表行算 336 部），分类计数与分
// 类页必须同口径、各分类之和恰等于总数。
//
// 女优关联（2026-12-05 12:18 用户追加令，仅限此格式按
// 下面规则提取，别处不许照搬硬抠）：clean_title 最后一
// 个空格分段＝女优名候选，且与 title 里日期（YYYY-MM-
// DD）前一段一致时才采信；候选须 2–10 字、纯文字（无标
// 点、无数字混杂）。双口径对不上/校验不过＝这部作品没
// 有女优，如实为空，不编造。提取在读取时按作品（去重
// 后）算，女优→作品关联、作品卡回挂女优、三面（番号/
// 标题/女优名）搜索都建在这上面。

import 'dart:convert';

import 'package:sqflite/sqflite.dart';

/// 数据库结构指纹：表名 → 列名（保持库内原始大小写，比
/// 对时不分大小写）。
class ForeignDbFingerprint {
  const ForeignDbFingerprint(this.tables);

  /// 表名（库内原始写法）→ 列名列表。
  final Map<String, List<String>> tables;

  List<String> get tableNames => tables.keys.toList();

  bool hasTable(String name) {
    final wanted = name.toLowerCase();
    return tables.keys.any((table) => table.toLowerCase() == wanted);
  }

  /// 某张表的列名小写集合（表不存在回空集）。
  Set<String> columnsOf(String table) {
    final wanted = table.toLowerCase();
    for (final entry in tables.entries) {
      if (entry.key.toLowerCase() == wanted) {
        return {for (final column in entry.value) column.toLowerCase()};
      }
    }
    return const {};
  }

  /// 表在、且列名（不分大小写）全含 [columns] 才算命中。
  bool hasColumns(String table, List<String> columns) {
    final owned = columnsOf(table);
    if (owned.isEmpty) return false;
    return columns.every((column) => owned.contains(column.toLowerCase()));
  }

  /// 从已打开的库读指纹：sqlite_master 列出全部表（不含
  /// sqlite_ 内部表），逐表 PRAGMA table_info 列字段。
  static Future<ForeignDbFingerprint> read(Database db) async {
    final rows = await db.rawQuery(
      "SELECT name FROM sqlite_master "
      "WHERE type='table' AND name NOT LIKE 'sqlite_%' ORDER BY name",
    );
    final tables = <String, List<String>>{};
    for (final row in rows) {
      final table = row['name'].toString();
      final escaped = table.replaceAll('"', '""');
      final cols = await db.rawQuery('PRAGMA table_info("$escaped")');
      tables[table] = [for (final col in cols) col['name'].toString()];
    }
    return ForeignDbFingerprint(tables);
  }
}

/// 自家格式指纹：命中就不许走外来适配（自家判定优先、
/// 行为完全不变）。女优库认 videos＋actresses 两表；合
/// 并库/瘦身库认 schema_meta；站点库认 station_meta。
bool isOwnLibraryFingerprint(ForeignDbFingerprint fingerprint) {
  if (fingerprint.hasTable('videos') && fingerprint.hasTable('actresses')) {
    return true;
  }
  return fingerprint.hasTable('schema_meta') ||
      fingerprint.hasTable('station_meta');
}

/// 一部外来作品（适配器统一产出，挂载层再翻译成
/// MountedLibraryItem）。线路已分好类：[videoUrls] 是在
/// 线播放线（一条一线）、[magnetUrls] 是磁力线。
class ForeignWork {
  const ForeignWork({
    required this.workId,
    required this.title,
    required this.code,
    required this.mainCategory,
    required this.subCategory,
    required this.actress,
    required this.dateText,
    required this.videoUrls,
    required this.magnetUrls,
  });

  /// 作品稳定标识（同库同作品恒同值，挂载层拿它做行键）。
  final int workId;

  /// 展示标题（clean_title 优先，空时退原 title）。
  final String title;

  /// 番号（没有为空）。
  final String code;

  /// 一级/二级分类（没有为空）。
  final String mainCategory;
  final String subCategory;

  /// 关联女优名（提不到为空，不编造）。
  final String actress;

  /// 库里的时间原值（如爬取时间），只作展示参考。
  final String dateText;

  final List<String> videoUrls;
  final List<String> magnetUrls;
}

/// 适配器交出来的统一作品读取面。计数与分页必须走 SQL
/// （COUNT / GROUP BY / LIMIT / OFFSET），不许把全表拉
/// 进内存再数；只有女优维度（名字要从标题文本按规则提
/// 取、SQL 表达不了）才许建作品索引——索引按去重后的
/// 作品建（一行一部），不是按原始行建。
abstract class ForeignDbWorksSource {
  /// 格式中文名（诊断/日志用）。
  String get formatName;

  /// 一级分类＋作品数（按去重后的作品算），数多在前。
  Future<List<({String name, int count})>> mainCategories();

  /// 某一级分类下的二级分类＋作品数。
  Future<List<({String name, int count})>> subCategories(String mainCategory);

  /// 女优清单（名字＋作品数），作品数倒序、同数按名字。
  Future<List<({String name, int count})>> actresses();

  /// 作品计数：分类/女优/关键词任意组合（都为空＝总数）。
  Future<int> count({
    String? mainCategory,
    String? subCategory,
    String? actress,
    String query = '',
  });

  /// 分页读作品：筛选口径与 [count] 一致，作品按新在前
  /// （库内序号大者优先）。
  Future<List<ForeignWork>> page({
    String? mainCategory,
    String? subCategory,
    String? actress,
    String query = '',
    required int offset,
    required int limit,
  });
}

/// 一个外来格式适配器：指纹判定＋开出读取面。新增格式
/// ＝新写一个实现并加进 [foreignDbAdapters]。
abstract class ForeignDbAdapter {
  const ForeignDbAdapter();

  /// 格式中文名。
  String get formatName;

  /// 这份指纹是不是本格式（只认结构，不读数据行）。
  bool matches(ForeignDbFingerprint fingerprint);

  /// 在已只读打开的库上开出读取面（适配器不关库，库的
  /// 开关归挂载读取器）。
  ForeignDbWorksSource open(Database db, ForeignDbFingerprint fingerprint);
}

/// 外来适配注册表：按登记顺序逐个问指纹，第一个命中的
/// 接管。以后新格式往表尾加一条即可。
const List<ForeignDbAdapter> foreignDbAdapters = <ForeignDbAdapter>[
  CrawlerResultsAdapter(),
];

/// 按指纹找适配器：没有命中回 null（调用方走原有通用探
/// 结构路，再认不出才报失败）。
ForeignDbAdapter? foreignAdapterFor(ForeignDbFingerprint fingerprint) {
  for (final adapter in foreignDbAdapters) {
    if (adapter.matches(fingerprint)) return adapter;
  }
  return null;
}

/// HTML 实体还原（磁力串里 &amp; 一类）：只处理常见五
/// 个，其余原样。
String unescapeHtmlEntities(String text) {
  if (!text.contains('&')) return text;
  return text
      .replaceAll('&amp;', '&')
      .replaceAll('&lt;', '<')
      .replaceAll('&gt;', '>')
      .replaceAll('&quot;', '"')
      .replaceAll('&#39;', "'")
      .replaceAll('&apos;', "'");
}

/// 解析一格 magnet_list（JSON 数组文本）：还原 HTML 转
/// 义后解码，逐项取 magnet: 开头的串，去重保序。解不开
/// 时退一步：全文里正则捞 magnet:?xt= 串（转义态的 &amp;
/// 先还原再捞）。
List<String> parseCrawlerMagnetList(String? raw) {
  final text = (raw ?? '').trim();
  if (text.isEmpty || text == '[]') return const [];
  final unescaped = unescapeHtmlEntities(text);
  final out = <String>[];
  final seen = <String>{};
  void add(String value) {
    final magnet = value.trim();
    if (magnet.toLowerCase().startsWith('magnet:') && seen.add(magnet)) {
      out.add(magnet);
    }
  }

  try {
    final decoded = jsonDecode(unescaped);
    if (decoded is List) {
      for (final item in decoded) {
        if (item is String) add(item);
      }
      return out;
    }
    if (decoded is String) {
      add(decoded);
      return out;
    }
  } catch (_) {
    // 不是合法 JSON：往下正则捞。
  }
  // 正则只捞到引号/空白为止：磁力串内部的 ] , 等字符
  // （dn=[javdb.com]…）是串的一部分不许截断；捞到的尾
  // 巴粘上 JSON 标点（, ] ）时剥掉。
  for (final match in RegExp(
    r'magnet:\?xt=urn:btih:[^"\\\s]+',
  ).allMatches(unescaped)) {
    var magnet = match.group(0)!;
    while (magnet.endsWith(',') || magnet.endsWith(']')) {
      magnet = magnet.substring(0, magnet.length - 1);
    }
    add(magnet);
  }
  return out;
}

final _crawlerDatePattern = RegExp(r'\d{4}-\d{2}-\d{2}');

/// 女优名校验：2–10 字、纯文字（Unicode 字母，含汉字/
/// 假名/谚文/拉丁字母），不许带标点、不许数字混杂。
bool isPlausibleCrawlerActressName(String name) {
  final runes = name.runes.length;
  if (runes < 2 || runes > 10) return false;
  return RegExp(r'^\p{L}+$', unicode: true).hasMatch(name);
}

/// 只保留文字（Unicode 字母）：title 侧的名字段常粘着
/// 括注（如「園田みおん(园田美璎)」），比对前先剥掉非文
/// 字部分再看是否同一个名字。
String _lettersOnly(String text) =>
    text.replaceAll(RegExp(r'[^\p{L}]', unicode: true), '');

/// 爬虫成果库的女优提取（纯函数，规则见文件头）：
///
/// - clean_title 按空白切段，末段是候选，候选本身先过
///   [isPlausibleCrawlerActressName] 校验（2–10 字、纯
///   文字，标点/数字混杂直接出局）；
/// - title 里找日期（YYYY-MM-DD），日期前紧邻的那一
///   段（日期与名字粘连时把日期剥掉）剥掉非文字后必须
///   与候选一字不差——title 侧常把译名括注粘在名字后
///   面（「園田みおん(园田美璎)2026-03-18」），剥掉括注
///   才对得上，这是真库实测的主要形态。
/// 任一条不过回空串（这部作品没有女优，如实不编）。
String extractCrawlerActressName({
  required String cleanTitle,
  required String title,
}) {
  final clean = cleanTitle.trim();
  if (clean.isEmpty) return '';
  final cleanSegments = clean.split(RegExp(r'\s+'));
  if (cleanSegments.length < 2) return '';
  final candidate = cleanSegments.last.trim();
  if (!isPlausibleCrawlerActressName(candidate)) return '';
  final dateMatch = _crawlerDatePattern.firstMatch(title);
  if (dateMatch == null) return '';
  final beforeDate = title.substring(0, dateMatch.start).trim();
  if (beforeDate.isEmpty) return '';
  final titleSegments = beforeDate.split(RegExp(r'\s+'));
  final titleCandidate = _lettersOnly(titleSegments.last.trim());
  if (titleCandidate != candidate) return '';
  return candidate;
}

/// 「爬虫成果库」适配器：results 表含 fanhao /
/// magnet_list / video_url / title 四列即认（tasks 等其
/// 余表一律忽略）。
class CrawlerResultsAdapter extends ForeignDbAdapter {
  const CrawlerResultsAdapter();

  @override
  String get formatName => '爬虫成果库';

  @override
  bool matches(ForeignDbFingerprint fingerprint) {
    return fingerprint.hasColumns('results', const [
      'fanhao',
      'magnet_list',
      'video_url',
      'title',
    ]);
  }

  @override
  ForeignDbWorksSource open(Database db, ForeignDbFingerprint fingerprint) {
    return CrawlerResultsSource(db);
  }
}

/// 爬虫成果库读取面：作品＝results 按（番号, clean_title）
/// 去重后的组，代表行取组内 MIN(id) 那行（SQLite 单
/// MIN 聚合时裸列取该行值）；线路按组并集，按页一次查
/// 回（DISTINCT video_url / magnet_list，行值 IN 页内
/// 去重键集合）。浏览/分类计数走纯 SQL 分组；女优过滤
/// 与三面搜索走惰性作品索引（去重后一行一部，量小），
/// 索引只在第一次用到女优/搜索时建。
class CrawlerResultsSource implements ForeignDbWorksSource {
  CrawlerResultsSource(this._db);

  final Database _db;

  @override
  String get formatName => '爬虫成果库';

  /// 番号归一表达式：NULL/空白番号一律归空串（与
  /// clean_title 一起组成去重键，空番号靠 clean_title
  /// 兜底成作品）。
  static const _codeKey = "COALESCE(NULLIF(TRIM(fanhao), ''), '')";

  /// 标题去重键：clean_title 为 NULL 归空串。
  static const _titleKey = "COALESCE(clean_title, '')";

  /// 分类过滤片段：拼在分组子查询之外（对代表行过
  /// 滤）。作品的分类以代表行（最早一行）为准——同一
  /// 作品的重复行可能挂在不同分类下（真库实测：按任一
  /// 行命中算 FC2 有 811 部、按代表行算 336 部），分类
  /// 计数与分类页必须同口径、且各分类之和恰等于总数，
  /// 所以只能取代表行一种口径，不许分组前过滤。
  (String, List<Object?>) _categoryWhere({
    String? mainCategory,
    String? subCategory,
  }) {
    final clauses = <String>[];
    final args = <Object?>[];
    if (mainCategory != null && mainCategory.isNotEmpty) {
      clauses.add('main_cate = ?');
      args.add(mainCategory);
    }
    if (subCategory != null && subCategory.isNotEmpty) {
      clauses.add('sub_cate = ?');
      args.add(subCategory);
    }
    return (clauses.isEmpty ? '' : ' WHERE ${clauses.join(' AND ')}', args);
  }

  /// 分组代表行查询（浏览路）：先分组出代表行、再按代
  /// 表行分类过滤（见 [_categoryWhere] 的口径说明）。
  Future<List<Map<String, Object?>>> _groupedRows({
    String? mainCategory,
    String? subCategory,
    int? limit,
    int offset = 0,
  }) async {
    final where = _categoryWhere(
      mainCategory: mainCategory,
      subCategory: subCategory,
    );
    final sql = StringBuffer(
      'SELECT wid, fanhao, clean_title, title, main_cate, '
      'sub_cate, time FROM ('
      'SELECT MIN(id) AS wid, fanhao, clean_title, title, '
      'main_cate, sub_cate, time FROM results '
      'GROUP BY $_codeKey, $_titleKey'
      ')${where.$1} ORDER BY wid DESC',
    );
    final args = [...where.$2];
    if (limit != null) {
      sql.write(' LIMIT ? OFFSET ?');
      args.addAll([limit, offset]);
    }
    return _db.rawQuery(sql.toString(), args);
  }

  @override
  Future<List<({String name, int count})>> mainCategories() async {
    final rows = await _db.rawQuery(
      'SELECT name, COUNT(*) AS c FROM ('
      'SELECT MIN(id) AS wid, main_cate AS name FROM results '
      'GROUP BY $_codeKey, $_titleKey'
      ') GROUP BY name ORDER BY c DESC, name ASC',
    );
    return [
      for (final row in rows)
        if ((row['name']?.toString() ?? '').trim().isNotEmpty)
          (
            name: row['name']!.toString().trim(),
            count: (row['c'] as num?)?.toInt() ?? 0,
          ),
    ];
  }

  @override
  Future<List<({String name, int count})>> subCategories(
    String mainCategory,
  ) async {
    if (mainCategory.isEmpty) return const [];
    final rows = await _db.rawQuery(
      'SELECT name, COUNT(*) AS c FROM ('
      'SELECT MIN(id) AS wid, main_cate AS m, sub_cate AS name '
      'FROM results GROUP BY $_codeKey, $_titleKey'
      ') WHERE m = ? GROUP BY name ORDER BY c DESC, name ASC',
      [mainCategory],
    );
    return [
      for (final row in rows)
        if ((row['name']?.toString() ?? '').trim().isNotEmpty)
          (
            name: row['name']!.toString().trim(),
            count: (row['c'] as num?)?.toInt() ?? 0,
          ),
    ];
  }

  @override
  Future<int> count({
    String? mainCategory,
    String? subCategory,
    String? actress,
    String query = '',
  }) async {
    if ((actress != null && actress.isNotEmpty) || query.trim().isNotEmpty) {
      final entries = await _filteredIndex(
        mainCategory: mainCategory,
        subCategory: subCategory,
        actress: actress,
        query: query,
      );
      return entries.length;
    }
    final where = _categoryWhere(
      mainCategory: mainCategory,
      subCategory: subCategory,
    );
    final rows = await _db.rawQuery(
      'SELECT COUNT(*) AS c FROM ('
      'SELECT MIN(id) AS wid, main_cate, sub_cate FROM results '
      'GROUP BY $_codeKey, $_titleKey'
      ')${where.$1}',
      where.$2,
    );
    if (rows.isEmpty) return 0;
    return (rows.first['c'] as num?)?.toInt() ?? 0;
  }

  @override
  Future<List<ForeignWork>> page({
    String? mainCategory,
    String? subCategory,
    String? actress,
    String query = '',
    required int offset,
    required int limit,
  }) async {
    if ((actress != null && actress.isNotEmpty) || query.trim().isNotEmpty) {
      final entries = await _filteredIndex(
        mainCategory: mainCategory,
        subCategory: subCategory,
        actress: actress,
        query: query,
      );
      final slice = entries.skip(offset).take(limit).toList();
      return _attachLines([for (final entry in slice) entry.toRow()]);
    }
    final rows = await _groupedRows(
      mainCategory: mainCategory,
      subCategory: subCategory,
      limit: limit,
      offset: offset,
    );
    return _attachLines(rows);
  }

  @override
  Future<List<({String name, int count})>> actresses() async {
    final index = await _ensureIndex();
    final counts = <String, int>{};
    for (final entry in index) {
      if (entry.actress.isEmpty) continue;
      counts[entry.actress] = (counts[entry.actress] ?? 0) + 1;
    }
    final result = [
      for (final entry in counts.entries) (name: entry.key, count: entry.value),
    ];
    result.sort((a, b) {
      final byCount = b.count.compareTo(a.count);
      return byCount != 0 ? byCount : a.name.compareTo(b.name);
    });
    return result;
  }

  /// 代表行列 → 去重键（与 SQL 的 $_codeKey / $_titleKey
  /// 同口径：番号 trim 后空归空串、clean_title NULL 归空串）。
  static (String, String) _keyOf(Map<String, Object?> row) {
    final fanhao = (row['fanhao']?.toString() ?? '').trim();
    final cleanTitle = row['clean_title']?.toString() ?? '';
    return (fanhao, cleanTitle);
  }

  /// 一页作品的线路并集（同组全部行的 DISTINCT 值）：
  /// 按页的去重键集合一次查回（行值 IN），整页只扫两
  /// 遍表（video_url 一遍、magnet_list 一遍），不许逐作
  /// 品各扫一遍——原始表 36 万行时逐作品查会慢成灾难。
  Future<Map<(String, String), List<String>>> _distinctValuesByKey(
    String column,
    List<(String, String)> keys,
  ) async {
    if (keys.isEmpty) return const {};
    final placeholders = [for (final _ in keys) '(?, ?)'].join(', ');
    final notEmptyList = column == 'magnet_list'
        ? "AND TRIM($column) <> '[]' "
        : '';
    final rows = await _db.rawQuery(
      'SELECT DISTINCT $_codeKey AS ck, $_titleKey AS tk, '
      '$column AS v FROM results '
      "WHERE $column IS NOT NULL AND TRIM($column) <> '' "
      '$notEmptyList'
      'AND ($_codeKey, $_titleKey) IN (VALUES $placeholders) '
      'ORDER BY ck, tk, v',
      [
        for (final key in keys) ...[key.$1, key.$2],
      ],
    );
    final out = <(String, String), List<String>>{};
    for (final row in rows) {
      final key = (row['ck']?.toString() ?? '', row['tk']?.toString() ?? '');
      (out[key] ??= []).add(row['v']?.toString() ?? '');
    }
    return out;
  }

  /// 代表行列 → 作品：挂上预查回的线路并集＋提取女优。
  Future<List<ForeignWork>> _attachLines(
    List<Map<String, Object?>> repRows,
  ) async {
    if (repRows.isEmpty) return const [];
    final keys = [for (final row in repRows) _keyOf(row)];
    final videosByKey = await _distinctValuesByKey('video_url', keys);
    final magnetsByKey = await _distinctValuesByKey('magnet_list', keys);
    return [
      for (final row in repRows)
        () {
          final key = _keyOf(row);
          final fanhao = key.$1;
          final cleanTitle = key.$2;
          final title = (row['title']?.toString() ?? '');
          final magnetUrls = <String>[];
          final seenMagnets = <String>{};
          for (final cell in magnetsByKey[key] ?? const <String>[]) {
            for (final magnet in parseCrawlerMagnetList(cell)) {
              if (seenMagnets.add(magnet)) magnetUrls.add(magnet);
            }
          }
          return ForeignWork(
            workId: (row['wid'] as num?)?.toInt() ?? 0,
            title: cleanTitle.trim().isNotEmpty
                ? cleanTitle.trim()
                : title.trim(),
            code: fanhao,
            mainCategory: (row['main_cate']?.toString() ?? '').trim(),
            subCategory: (row['sub_cate']?.toString() ?? '').trim(),
            actress: extractCrawlerActressName(
              cleanTitle: cleanTitle,
              title: title,
            ),
            dateText: (row['time']?.toString() ?? '').trim(),
            videoUrls: [
              for (final url in videosByKey[key] ?? const <String>[])
                if (url.trim().isNotEmpty) url.trim(),
            ],
            magnetUrls: magnetUrls,
          );
        }(),
    ];
  }

  // —— 作品索引（女优/搜索路）：去重后一行一部，惰性建
  // 一次后缓存。原始行再多也只在这里按组扫一遍。 ——

  List<_CrawlerWorkIndexEntry>? _index;

  Future<List<_CrawlerWorkIndexEntry>> _ensureIndex() async {
    final cached = _index;
    if (cached != null) return cached;
    final rows = await _groupedRows();
    final index = [
      for (final row in rows)
        _CrawlerWorkIndexEntry(
          wid: (row['wid'] as num?)?.toInt() ?? 0,
          code: (row['fanhao']?.toString() ?? '').trim(),
          cleanTitle: (row['clean_title']?.toString() ?? ''),
          title: (row['title']?.toString() ?? ''),
          mainCategory: (row['main_cate']?.toString() ?? '').trim(),
          subCategory: (row['sub_cate']?.toString() ?? '').trim(),
          timeText: (row['time']?.toString() ?? '').trim(),
        ),
    ];
    _index = index;
    return index;
  }

  Future<List<_CrawlerWorkIndexEntry>> _filteredIndex({
    String? mainCategory,
    String? subCategory,
    String? actress,
    String query = '',
  }) async {
    final index = await _ensureIndex();
    final wantedActress = (actress ?? '').trim();
    final q = query.trim().toLowerCase();
    return [
      for (final entry in index)
        if ((mainCategory == null ||
                mainCategory.isEmpty ||
                entry.mainCategory == mainCategory) &&
            (subCategory == null ||
                subCategory.isEmpty ||
                entry.subCategory == subCategory) &&
            (wantedActress.isEmpty || entry.actress == wantedActress) &&
            (q.isEmpty ||
                entry.code.toLowerCase().contains(q) ||
                entry.cleanTitle.toLowerCase().contains(q) ||
                entry.title.toLowerCase().contains(q) ||
                entry.actress.toLowerCase().contains(q)))
          entry,
    ];
  }
}

/// 作品索引一行（一部去重后的作品）：女优在建索引时按
/// 规则提取一次，之后过滤/计数都走内存（量＝作品数）。
class _CrawlerWorkIndexEntry {
  _CrawlerWorkIndexEntry({
    required this.wid,
    required this.code,
    required this.cleanTitle,
    required this.title,
    required this.mainCategory,
    required this.subCategory,
    required this.timeText,
  }) : actress = extractCrawlerActressName(
         cleanTitle: cleanTitle,
         title: title,
       );

  final int wid;
  final String code;
  final String cleanTitle;
  final String title;
  final String mainCategory;
  final String subCategory;
  final String timeText;
  final String actress;

  /// 还原成 _materialize 吃的代表行形状（线路另查）。
  Map<String, Object?> toRow() => {
    'wid': wid,
    'fanhao': code,
    'clean_title': cleanTitle,
    'title': title,
    'main_cate': mainCategory,
    'sub_cate': subCategory,
    'time': timeText,
  };
}
