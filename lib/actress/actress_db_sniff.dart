// 演员库数据库嗅探（2026-12-06 用户令「演员库添加对数据库嗅
// 探」）：演员库打开 / 导入 / 挂载任何数据库文件之前，先嗅探
// 再决定怎么读、并把结论给用户看——不再是「选了文件就闷头
// 挂载、读不出来只报一句无法加载」。
//
// 嗅探三层：
// 1. 文件本体：大小、SQLite 魔数（不靠后缀猜）、gzip 魔数、
//    完整性（小库 PRAGMA quick_check 全验；大库只验文件头与
//    结构、如实标「快速校验」，不许拿全表扫描拖死大库）。
// 2. 结构指纹：枚举表名与列名，按注册表逐条对指纹——自家
//    女优库、丽影族（苹果 CMS 六列）、爬虫成果库（results/
//    tasks）、站点库、通用格式（走既有通用结构分类）；命中
//    哪个格式，打开时就走哪个读取器。注册表是「指纹判定＋
//    概要口径」的数据表：以后新格式＝往表尾加一条，嗅探与
//    界面都不用再动（外来库适配注册表 foreignDbAdapters 合
//    入后，同一条指纹在两边同口径认得）。
// 3. 概要：作品数、演员数、播放域名清单概要——全部只读元
//    数据与计数 / 采样，绝不全表扫内容、绝不写目标库一字
//    节；每项查询都有超时，超时就留空如实标，不许转圈无结
//    论。
//
// 认不出的库：结论里带上实际探到的表名清单，用户截图就能
// 看出是什么库，不许只报「无法加载」。

import 'dart:async';
import 'dart:io';

import 'package:sqflite/sqflite.dart';

import '../services/gzip_sniff.dart';
import 'actress_db_kind.dart';
import 'actress_generic_db.dart';

/// 结构指纹：表名（库内原始大小写）→ 列名列表（原始大小
/// 写），比对时不分大小写。形态与外来库适配注册表的
/// ForeignDbFingerprint 对齐：同一份结构在两边认出同一格
/// 式。
class ActressDbStructure {
  const ActressDbStructure(this.tables, {this.pkColumns = const {}});

  /// 表名 → 列名（保持库内原始写法）。
  final Map<String, List<String>> tables;

  /// 表名 → 主键列名（探结构时顺手记下，通用分类要用）。
  final Map<String, String> pkColumns;

  List<String> get tableNames => tables.keys.toList();

  bool hasTable(String name) {
    final wanted = name.toLowerCase();
    return tables.keys.any((table) => table.toLowerCase() == wanted);
  }

  /// 库内实际写法的表名（入参不分大小写）；没有回 null。
  String? tableNamed(String name) {
    final wanted = name.toLowerCase();
    for (final table in tables.keys) {
      if (table.toLowerCase() == wanted) return table;
    }
    return null;
  }

  /// 某张表的列名小写集合（表不存在回空集）。
  Set<String> columnsOf(String table) {
    final actual = tableNamed(table);
    if (actual == null) return const {};
    return {for (final column in tables[actual]!) column.toLowerCase()};
  }

  /// 表在、且列名（不分大小写）全含 [columns] 才算命中。
  bool hasColumns(String table, List<String> columns) {
    final owned = columnsOf(table);
    if (owned.isEmpty) return false;
    return columns.every((column) => owned.contains(column.toLowerCase()));
  }

  /// 从已打开的库读指纹：sqlite_master 列出全部表（不含
  /// sqlite_ 内部表），逐表 PRAGMA table_info 列字段。
  static Future<ActressDbStructure> read(Database db) async {
    final rows = await db.rawQuery(
      "SELECT name FROM sqlite_master "
      "WHERE type='table' AND name NOT LIKE 'sqlite_%' ORDER BY name",
    );
    final tables = <String, List<String>>{};
    final pkColumns = <String, String>{};
    for (final row in rows) {
      final table = row['name'].toString();
      final escaped = table.replaceAll('"', '""');
      final cols = await db.rawQuery('PRAGMA table_info("$escaped")');
      final names = <String>[];
      for (final col in cols) {
        final name = col['name'].toString();
        names.add(name);
        if (col['pk'] == 1) pkColumns[table] = name;
      }
      tables[table] = names;
    }
    return ActressDbStructure(tables, pkColumns: pkColumns);
  }
}

/// 嗅探认出的数据库格式。
enum ActressDbSniffFormat {
  /// 自家女优库：videos＋actresses 表，或 schema_meta 标记
  /// （合并库 / 瘦身库同属自家）。
  ownLibrary,

  /// 丽影族：苹果 CMS 六列 videos（vod_name / vod_play_url
  /// 系），who's 那批库的形态。
  liyingVideos,

  /// 爬虫成果库：results / tasks 两表，爬虫工具的成果库。
  crawlerResults,

  /// 站点库：station_meta 表。
  stationLibrary,

  /// 通用格式：没有专属指纹，但通用结构分类认得出作品表。
  generic,

  /// 认不出：结构里没有能认的作品表。
  unknown,
}

extension ActressDbSniffFormatLabel on ActressDbSniffFormat {
  /// 给用户看的中文格式名。
  String get labelZh => switch (this) {
    ActressDbSniffFormat.ownLibrary => '女优库（自家格式）',
    ActressDbSniffFormat.liyingVideos => '丽影族数据库',
    ActressDbSniffFormat.crawlerResults => '爬虫成果库',
    ActressDbSniffFormat.stationLibrary => '站点库',
    ActressDbSniffFormat.generic => '通用数据库',
    ActressDbSniffFormat.unknown => '认不出的数据库',
  };
}

/// 文件本体状态：不是能读的库时，嗅探在这一步就定案。
enum ActressDbFileState {
  /// 文件在、是 SQLite 本体、能只读打开。
  ok,

  /// 文件不存在（被移动 / 删除）。
  missing,

  /// 文件是空的（0 字节）。
  empty,

  /// 文件头不是 SQLite 魔数（可能已加密、或根本不是数据库）。
  notSqlite,

  /// gzip 压缩文件：挂载 / 直读只认 .db 本体，压缩件走导入。
  compressed,

  /// 是 SQLite 本体但打不开 / 读不出结构（损坏、没下完）。
  corrupt,
}

/// 完整性结论。
enum ActressDbIntegrity {
  /// PRAGMA quick_check 全验通过。
  passed,

  /// 大库只做了快速校验（文件头＋结构可读），没做全量校验。
  quickOnly,

  /// quick_check 报错：文件已损坏。
  failed,

  /// 文件本体就不过关，没进到完整性这一步。
  notChecked,
}

/// 一条格式注册项：指纹判定＋概要口径。概要口径只声明「数
/// 哪张表、域名从哪几列采样」，具体查询由嗅探器统一执行
/// （带超时、只读、采样上限），新格式加一条即可，不用改
/// 嗅探器本体。
class ActressDbFormatDescriptor {
  const ActressDbFormatDescriptor({
    required this.format,
    required this.matches,
    this.worksTable,
    this.worksCountSql,
    this.personsTable,
    this.playSources = const [],
  });

  final ActressDbSniffFormat format;

  /// 指纹判定（纯函数，只看表名与列名）。
  final bool Function(ActressDbStructure structure) matches;

  /// 作品表（普通计数走 COUNT(*)）；与 [worksCountSql] 二选一。
  final String? worksTable;

  /// 作品数定制计数 SQL（需要去重口径的格式用，如爬虫成果
  /// 库按番号＋标题去重）；优先于 [worksTable]。
  final String? worksCountSql;

  /// 演员表（COUNT(*)）；没有演员维度的格式留空，不编造。
  final String? personsTable;

  /// 播放域名采样来源（表, 列）：逐个采样、提取域名汇总。
  final List<({String table, String column})> playSources;
}

/// 格式注册表（判定次序即列表次序）：自家格式优先于一切外
/// 来格式——与外来库适配注册表的自家守门口径一致，嗅探不
/// 许把自家库认成外来格式。
final List<ActressDbFormatDescriptor> actressDbFormatDescriptors = [
  // 自家女优库：videos＋actresses 两表，或 schema_meta 标
  // 记（合并库 / 瘦身库）。自家 videos 是 title/pic_url 列
  // 系，与丽影六列（vod_*）零重叠。
  ActressDbFormatDescriptor(
    format: ActressDbSniffFormat.ownLibrary,
    matches: (s) =>
        (s.hasTable('videos') && s.hasTable('actresses')) ||
        s.hasTable('schema_meta'),
    worksTable: 'videos',
    personsTable: 'actresses',
    playSources: const [
      (table: 'videos', column: 'm3u8_url'),
      (table: 'videos', column: 'vod_play_url'),
      (table: 'video_play_urls', column: 'play_url'),
    ],
  ),
  // 丽影族：videos 含 vod_name＋vod_play_url；守门——videos
  // 同时含自家 title＋pic_url 时不认（自家判定已在前优先，
  // 这里再设一道，双保险）。
  ActressDbFormatDescriptor(
    format: ActressDbSniffFormat.liyingVideos,
    matches: (s) =>
        s.hasColumns('videos', const ['vod_name', 'vod_play_url']) &&
        !s.hasColumns('videos', const ['title', 'pic_url']),
    worksTable: 'videos',
    playSources: const [
      (table: 'videos', column: 'vod_play_url'),
      (table: 'videos', column: 'vod_pic'),
    ],
  ),
  // 爬虫成果库：results 表含 fanhao / magnet_list /
  // video_url / title 四列即认（与外来库适配注册表
  // CrawlerResultsAdapter 同一条指纹）；作品数按（番号＋
  // clean_title）去重——成果库实测 36 万行去重后只有千余
  // 部，报原始行数会把用户吓错。去重键与适配器同口径。
  ActressDbFormatDescriptor(
    format: ActressDbSniffFormat.crawlerResults,
    matches: (s) => s.hasColumns('results', const [
      'fanhao',
      'magnet_list',
      'video_url',
      'title',
    ]),
    worksCountSql:
        'SELECT COUNT(*) FROM (SELECT 1 FROM results GROUP BY '
        "COALESCE(NULLIF(TRIM(fanhao), ''), ''), COALESCE(clean_title, ''))",
    playSources: const [(table: 'results', column: 'video_url')],
  ),
  // 站点库：station_meta 表。站点库的作品维度与演员库不
  // 同，不硬套作品 / 演员计数，只报格式与表清单。
  ActressDbFormatDescriptor(
    format: ActressDbSniffFormat.stationLibrary,
    matches: (s) => s.hasTable('station_meta'),
  ),
];

/// 纯函数分类：结构指纹 → 格式。注册表逐条对完都不命中，
/// 再走既有通用结构分类（认得出作品表 = 通用格式），还认
/// 不出 = unknown。测试直接验本函数，不碰数据库。
ActressDbSniffFormat classifyActressDbStructure(ActressDbStructure structure) {
  for (final descriptor in actressDbFormatDescriptors) {
    if (descriptor.matches(structure)) return descriptor.format;
  }
  final schema = classifyGenericTables(
    structure.tables,
    pkColumns: structure.pkColumns,
  );
  return schema.worksTable != null
      ? ActressDbSniffFormat.generic
      : ActressDbSniffFormat.unknown;
}

/// 嗅探进度回调：阶段中文文案（＋可选 0..1 分数，本嗅探以
/// 阶段为主、分数多数时候为 null）。
typedef ActressDbSniffProgress = void Function(String phaseZh, double? fraction);

/// 一次嗅探的完整结论：文件状态、格式、概要、完整性，全是
/// 给界面直接摆的数据，不带行为。
class ActressDbSniffResult {
  const ActressDbSniffResult({
    required this.path,
    required this.fileState,
    required this.sizeBytes,
    this.format,
    this.integrity = ActressDbIntegrity.notChecked,
    this.integrityDetail = '',
    this.worksCount,
    this.personsCount,
    this.playDomains = const [],
    this.playDomainTotal = 0,
    this.structure,
    this.errorZh,
  });

  final String path;

  /// 文件本体状态；非 [ActressDbFileState.ok] 时 [format] 为
  /// null、[errorZh] 带中文实因。
  final ActressDbFileState fileState;

  /// 文件大小（字节）；文件不存在时为 0。
  final int sizeBytes;

  /// 认出的格式（文件状态 ok 才有）。
  final ActressDbSniffFormat? format;

  /// 完整性结论与细节（校验报错的原始首行只进 detail 备
  /// 查，界面文案走中文，见 [summaryLinesZh]）。
  final ActressDbIntegrity integrity;
  final String integrityDetail;

  /// 作品数 / 演员数：数不出（超时 / 格式无此维度）为 null，
  /// 界面如实缺省，不编造。
  final int? worksCount;
  final int? personsCount;

  /// 播放域名概要：出现最多的前几个域名＋去重总数。
  final List<String> playDomains;
  final int playDomainTotal;

  /// 探到的结构（表名＋列名）：认不出的库靠它报实际表名。
  final ActressDbStructure? structure;

  /// 文件状态不过关时的中文实因。
  final String? errorZh;

  /// 能往下走打开 / 挂载（格式认不认得出都算能——通用读取
  /// 器与手动映射还可能读得出；只有文件本体不过关才拦）。
  bool get isOpenable => fileState == ActressDbFileState.ok;

  /// 探到的表名清单（顿号连接）；没结构时为空串。
  String get tableNamesZh =>
      structure?.tableNames.join('、') ?? '';

  /// 文件大小的人话写法。
  String get sizeZh {
    if (sizeBytes < 1024) return '$sizeBytes B';
    if (sizeBytes < 1024 * 1024) {
      return '${(sizeBytes / 1024).toStringAsFixed(1)} KB';
    }
    if (sizeBytes < 1024 * 1024 * 1024) {
      return '${(sizeBytes / (1024 * 1024)).toStringAsFixed(1)} MB';
    }
    return '${(sizeBytes / (1024 * 1024 * 1024)).toStringAsFixed(2)} GB';
  }

  /// 结论展示行（界面逐行摆）：格式、大小、作品、演员、
  /// 播放域名、完整性；认不出的库多一行实际表名。
  List<String> get summaryLinesZh {
    final format = this.format;
    if (!isOpenable || format == null) {
      return [errorZh ?? '这个文件读不了'];
    }
    final lines = <String>[
      '格式：${format.labelZh}',
      '大小：$sizeZh',
      if (worksCount != null) '作品：${_grouped(worksCount!)} 部',
      if (personsCount != null) '演员：${_grouped(personsCount!)} 位',
      if (playDomainTotal > 0)
        '播放域名：${playDomains.join('、')}'
            '${playDomainTotal > playDomains.length ? ' 等共 $playDomainTotal 个' : ''}',
      switch (integrity) {
        ActressDbIntegrity.passed => '完整性：校验通过',
        ActressDbIntegrity.quickOnly => '完整性：大文件仅做快速校验（文件头与结构正常）',
        ActressDbIntegrity.failed => '完整性：校验未通过，文件可能损坏',
        ActressDbIntegrity.notChecked => '完整性：未校验',
      },
      if (format == ActressDbSniffFormat.unknown && tableNamesZh.isNotEmpty)
        '探到的表：$tableNamesZh',
    ];
    return lines;
  }

  /// 一句话结论（列表副行 / 轻提示用）。
  String get oneLineZh {
    if (!isOpenable || format == null) return errorZh ?? '这个文件读不了';
    final buffer = StringBuffer('识别为${format!.labelZh}');
    if (worksCount != null) buffer.write('：${_grouped(worksCount!)} 部作品');
    if (personsCount != null) buffer.write('、${_grouped(personsCount!)} 位演员');
    return buffer.toString();
  }

  static String _grouped(int value) {
    final text = value.toString();
    final buffer = StringBuffer();
    for (var i = 0; i < text.length; i++) {
      if (i > 0 && (text.length - i) % 3 == 0) buffer.write(',');
      buffer.write(text[i]);
    }
    return buffer.toString();
  }
}

/// 嗅探参数口径（大库红线）：超过这个大小不跑全量
/// quick_check（250MB 级实测要数分钟量级），只做文件头＋
/// 结构快速校验并如实标注；计数与域名采样各自带超时与行
/// 数上限，整体不许无界。
abstract final class ActressDbSniffLimits {
  /// 全量完整性校验的文件大小上限：128MB。
  static const fullCheckMaxBytes = 128 * 1024 * 1024;

  /// 单项查询超时（计数 / 采样 / 校验各一份）。
  static const queryTimeout = Duration(seconds: 30);

  /// 每个域名采样来源最多读的行数。
  static const domainSampleRows = 800;

  /// 域名概要最多摆几个。
  static const domainListMax = 6;
}

String _quoteIdent(String ident) => '"${ident.replaceAll('"', '""')}"';

/// 嗅探一个数据库文件（全程只读：文件头直读、数据库以
/// readOnly 打开，绝不写目标库一字节）。坏文件不抛错、回
/// 带中文实因的结论；只有编程错误才可能抛。
Future<ActressDbSniffResult> sniffActressDbFile(
  String path, {
  ActressDbSniffProgress? onProgress,
}) async {
  void progress(String phase) => onProgress?.call(phase, null);
  final file = File(path);
  progress('正在检查文件');
  if (!await file.exists()) {
    return ActressDbSniffResult(
      path: path,
      fileState: ActressDbFileState.missing,
      sizeBytes: 0,
      errorZh: '文件找不到了（可能被移动或删除）',
    );
  }
  final sizeBytes = await file.length();
  if (sizeBytes == 0) {
    return ActressDbSniffResult(
      path: path,
      fileState: ActressDbFileState.empty,
      sizeBytes: 0,
      errorZh: '文件是空的，没有内容',
    );
  }
  // 文件头判定只认魔数不认后缀（与导入识别同口径）。
  final raf = await file.open();
  final head = await raf.read(16);
  await raf.close();
  if (hasGzipMagic(head)) {
    return ActressDbSniffResult(
      path: path,
      fileState: ActressDbFileState.compressed,
      sizeBytes: sizeBytes,
      errorZh: '这是压缩文件（.gz），请走「导入数据库」解压导入，挂载只认 .db 本体',
    );
  }
  if (!startsWithSqliteMagic(head)) {
    return ActressDbSniffResult(
      path: path,
      fileState: ActressDbFileState.notSqlite,
      sizeBytes: sizeBytes,
      errorZh: '这个文件不是 SQLite 数据库（文件头对不上，可能已加密或选错了文件）',
    );
  }
  progress('正在打开数据库');
  Database? db;
  try {
    db = await openDatabase(path, readOnly: true, singleInstance: false);
    // 先验是真能读的库：截断 / 坏页的库文件头是好的、身子
    // 是缺的，在这一口如实暴露，不往下探出怪结果。
    await db.rawQuery('SELECT COUNT(*) FROM sqlite_master');
  } catch (_) {
    await db?.close();
    return ActressDbSniffResult(
      path: path,
      fileState: ActressDbFileState.corrupt,
      sizeBytes: sizeBytes,
      errorZh: '数据库打不开，文件可能已损坏或没下完',
    );
  }
  try {
    // 完整性：小库全验、大库快速（见 ActressDbSniffLimits）。
    progress('正在校验完整性');
    var integrity = ActressDbIntegrity.quickOnly;
    var integrityDetail = '';
    if (sizeBytes <= ActressDbSniffLimits.fullCheckMaxBytes) {
      try {
        final rows = await db
            .rawQuery('PRAGMA quick_check')
            .timeout(ActressDbSniffLimits.queryTimeout);
        final complaints = [
          for (final row in rows)
            if (row.values.isNotEmpty &&
                row.values.first.toString().toLowerCase() != 'ok')
              row.values.first.toString(),
        ];
        if (complaints.isEmpty) {
          integrity = ActressDbIntegrity.passed;
        } else {
          integrity = ActressDbIntegrity.failed;
          integrityDetail = complaints.first;
        }
      } on TimeoutException {
        // 校验超时不拦嗅探：降为快速校验结论、如实标注。
        integrity = ActressDbIntegrity.quickOnly;
        integrityDetail = '完整性校验超时';
      } catch (_) {
        integrity = ActressDbIntegrity.quickOnly;
      }
    }
    progress('正在识别数据库格式');
    final structure = await ActressDbStructure.read(db);
    final format = classifyActressDbStructure(structure);
    progress('正在统计作品与播放域名');
    final summary = await _sniffSummary(db, structure, format);
    return ActressDbSniffResult(
      path: path,
      fileState: ActressDbFileState.ok,
      sizeBytes: sizeBytes,
      format: format,
      integrity: integrity,
      integrityDetail: integrityDetail,
      worksCount: summary.worksCount,
      personsCount: summary.personsCount,
      playDomains: summary.playDomains,
      playDomainTotal: summary.playDomainTotal,
      structure: structure,
    );
  } catch (_) {
    return ActressDbSniffResult(
      path: path,
      fileState: ActressDbFileState.corrupt,
      sizeBytes: sizeBytes,
      errorZh: '数据库读不出来，文件可能已损坏',
    );
  } finally {
    await db.close();
  }
}

/// 概要统计（计数＋域名采样）：逐项独立兜底——一项数不出
/// 只丢一项（回 null / 空），不拖垮整个嗅探结论。
Future<
  ({
    int? worksCount,
    int? personsCount,
    List<String> playDomains,
    int playDomainTotal,
  })
>
_sniffSummary(
  Database db,
  ActressDbStructure structure,
  ActressDbSniffFormat format,
) async {
  Future<int?> count(String sql) async {
    try {
      final rows = await db
          .rawQuery(sql)
          .timeout(ActressDbSniffLimits.queryTimeout);
      if (rows.isEmpty) return null;
      final value = rows.first.values.first;
      return value is num ? value.toInt() : null;
    } catch (_) {
      return null;
    }
  }

  Future<int?> countTable(String table) async {
    final actual = structure.tableNamed(table);
    if (actual == null) return null;
    return count('SELECT COUNT(*) FROM ${_quoteIdent(actual)}');
  }

  // 域名采样：从原始字段值里正则提取 http(s) 域名（打包字
  // 段「名$址」、JSON 数组都靠它一把抓），逐来源限行数。
  Future<void> sampleDomains(
    String table,
    String column,
    Map<String, int> tally,
  ) async {
    final actualTable = structure.tableNamed(table);
    if (actualTable == null) return;
    final actualColumn = structure.tables[actualTable]!.firstWhere(
      (c) => c.toLowerCase() == column.toLowerCase(),
      orElse: () => '',
    );
    if (actualColumn.isEmpty) return;
    try {
      final rows = await db
          .rawQuery(
            'SELECT ${_quoteIdent(actualColumn)} AS v '
            'FROM ${_quoteIdent(actualTable)} '
            'WHERE ${_quoteIdent(actualColumn)} IS NOT NULL '
            'LIMIT ${ActressDbSniffLimits.domainSampleRows}',
          )
          .timeout(ActressDbSniffLimits.queryTimeout);
      final hostPattern = RegExp('https?://([^/\\s"\'\\\\]+)');
      for (final row in rows) {
        final value = row['v']?.toString() ?? '';
        for (final match in hostPattern.allMatches(value)) {
          final host = match.group(1)!.toLowerCase();
          tally[host] = (tally[host] ?? 0) + 1;
        }
      }
    } catch (_) {
      // 采样失败不拦结论：域名概要留空。
    }
  }

  int? worksCount;
  int? personsCount;
  final sources = <({String table, String column})>[];
  final descriptor = _descriptorFor(format);
  if (descriptor != null) {
    if (descriptor.worksCountSql != null) {
      worksCount = await count(descriptor.worksCountSql!);
    } else if (descriptor.worksTable != null) {
      worksCount = await countTable(descriptor.worksTable!);
    }
    if (descriptor.personsTable != null) {
      personsCount = await countTable(descriptor.personsTable!);
    }
    sources.addAll(descriptor.playSources);
  } else if (format == ActressDbSniffFormat.generic) {
    // 通用格式没有注册口径：按通用结构分类现算作品表与播
    // 放列（与通用读取器同一次分类，不另起一套认法）。
    final schema = classifyGenericTables(
      structure.tables,
      pkColumns: structure.pkColumns,
    );
    final works = schema.worksTable;
    if (works != null) {
      worksCount = await countTable(works.table);
      final playColumn = works.columnFor(GenericDbRole.playUrl);
      if (playColumn != null) {
        sources.add((table: works.table, column: playColumn));
      }
    }
    final persons = schema.personsTable;
    if (persons != null) personsCount = await countTable(persons.table);
  }
  final tally = <String, int>{};
  for (final source in sources) {
    await sampleDomains(source.table, source.column, tally);
  }
  final sorted = tally.entries.toList()
    ..sort((a, b) => b.value.compareTo(a.value));
  return (
    worksCount: worksCount,
    personsCount: personsCount,
    playDomains: [
      for (final entry in sorted.take(ActressDbSniffLimits.domainListMax))
        entry.key,
    ],
    playDomainTotal: tally.length,
  );
}

ActressDbFormatDescriptor? _descriptorFor(ActressDbSniffFormat format) {
  for (final descriptor in actressDbFormatDescriptors) {
    if (descriptor.format == format) return descriptor;
  }
  return null;
}
