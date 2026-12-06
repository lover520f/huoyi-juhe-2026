import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import 'actress_generic_db.dart';

/// 挂载库「打开档案」（2026-12-03 本地数据库持久化批）：一份挂载
/// 库第一次打开成功后，把这次打开的成果落盘——文件戳（大小 +
/// 修改时间）、探明的结构映射（作品表/字段/关联）、分类清单与
/// 作品总数。下次再打开同一份库，戳对得上就按档案直接接上：
/// 不再重探结构、不再全表数分类，即用户口径的「打开过的数据
/// 库下次打开不用重新加载」。
///
/// 判定口径（与鸿蒙线对齐的定版，见本批报告「持久化设计」节）：
/// - 自动接上：文件在、且大小与修改时间都与档案一致 → 按档案
///   映射开库，只做一口系统表健全性查询，分类/总数用档案值。
/// - 戳变了（文件被替换/修改）：重探一次结构，成功就刷新档案，
///   失败清档案并回中文原因——不拿旧档案冒充新文件。
/// - 文件没了/不是库/认不出作品表：清档案，库回「未打开」态，
///   界面给中文提示，不静默假装还在。
///
/// 档案只落应用私有目录的一个 JSON，不写任何数据库本体；
/// 读写失败一律吞掉降级（档案没了最多退回重探，不挡打开）。
class MountedOpenProfile {
  const MountedOpenProfile({
    required this.path,
    required this.sizeBytes,
    required this.mtimeMs,
    required this.mapping,
    required this.relations,
    required this.useRowId,
    required this.categories,
    required this.totalCount,
    required this.savedAtMs,
    this.foreignChecked = false,
  });

  // categories 为 null = 还没数过分类（只探了结构）；空表 =
  // 数过且确实没分类。两者不许混：按档案接上时 null 要现算。

  /// 库文件绝对路径（档案的唯一键，与挂载登记同键）。
  final String path;

  /// 打开时的文件大小（戳的一半）。
  final int sizeBytes;

  /// 打开时的文件修改时间（毫秒，戳的另一半）。
  final int mtimeMs;

  /// 探明的作品表映射（角色 → 实际字段名）。
  final GenericDbTableMapping mapping;

  /// 跨表关联（播放地址在副表时用）。
  final List<GenericDbRelation> relations;

  /// 作品表无 id 列时是否用 rowid 排序（开库时验过）。
  final bool useRowId;

  /// 分类清单（名 + 计数，计数倒序，与读取器现算同形）；
  /// null = 尚未数过（见类头注）。
  final List<({String name, int count})>? categories;

  /// 作品总数（未数过为 null）。
  final int? totalCount;

  /// 档案落盘时间（毫秒）。
  final int savedAtMs;

  /// 这份档案落盘前是否已过外来格式指纹核验（2026-12-06
  /// 合并搬运批）：通用探结构会把爬虫成果库（results 表）
  /// 误认成作品表（url 列认成播放链接），旧版本若已给这
  /// 类库落过档案，戳命中直连就会把适配路永远挡在门外。
  /// 核验过的档案重开零结构查询直接接上；没核验过的旧
  /// 档案只在下次打开时补一次指纹核验（适配命中走适配
  /// 路、没命中给档案补上本标记），之后同样零查询。
  /// 旧 JSON 无此键 = 未核验。
  final bool foreignChecked;

  /// 文件戳是否与档案一致（大小 + 修改时间都同才算没变）。
  bool stampMatches({required int sizeBytes, required int mtimeMs}) =>
      this.sizeBytes == sizeBytes && this.mtimeMs == mtimeMs;

  MountedOpenProfile copyWith({
    List<({String name, int count})>? categories,
    int? totalCount,
    int? savedAtMs,
    bool? foreignChecked,
  }) {
    return MountedOpenProfile(
      path: path,
      sizeBytes: sizeBytes,
      mtimeMs: mtimeMs,
      mapping: mapping,
      relations: relations,
      useRowId: useRowId,
      categories: categories ?? this.categories,
      totalCount: totalCount ?? this.totalCount,
      savedAtMs: savedAtMs ?? this.savedAtMs,
      foreignChecked: foreignChecked ?? this.foreignChecked,
    );
  }

  Map<String, dynamic> toJson() => {
    'p': path,
    's': sizeBytes,
    'm': mtimeMs,
    'map': _mappingToJson(mapping),
    'rel': [for (final r in relations) _relationToJson(r)],
    'rowid': useRowId,
    'cats': categories == null
        ? null
        : [
            for (final c in categories!) {'n': c.name, 'c': c.count},
          ],
    'total': totalCount,
    'at': savedAtMs,
    'fc': foreignChecked,
  };

  static MountedOpenProfile? fromJson(Map<String, dynamic> json) {
    try {
      final path = (json['p'] as String?) ?? '';
      final mapJson = json['map'];
      if (path.isEmpty || mapJson is! Map<String, dynamic>) return null;
      final mapping = _mappingFromJson(mapJson);
      if (mapping == null) return null;
      final relJson = json['rel'];
      return MountedOpenProfile(
        path: path,
        sizeBytes: (json['s'] as num?)?.toInt() ?? 0,
        mtimeMs: (json['m'] as num?)?.toInt() ?? 0,
        mapping: mapping,
        relations: [
          if (relJson is List)
            for (final row in relJson)
              if (row is Map<String, dynamic>) _relationFromJson(row),
        ].whereType<GenericDbRelation>().toList(),
        useRowId: json['rowid'] == true,
        categories: json['cats'] is List
            ? [
                for (final row in json['cats'] as List)
                  if (row is Map<String, dynamic>)
                    (
                      name: (row['n'] as String?) ?? '',
                      count: (row['c'] as num?)?.toInt() ?? 0,
                    ),
              ]
            : null,
        totalCount: (json['total'] as num?)?.toInt(),
        savedAtMs: (json['at'] as num?)?.toInt() ?? 0,
        foreignChecked: json['fc'] == true,
      );
    } catch (_) {
      return null;
    }
  }

  static Map<String, dynamic> _mappingToJson(GenericDbTableMapping m) => {
    't': m.table,
    'cols': {
      for (final e in m.columns.entries) e.key.name: e.value,
    },
    'all': m.allColumns,
    'id': m.idColumn,
  };

  static GenericDbTableMapping? _mappingFromJson(Map<String, dynamic> json) {
    final table = (json['t'] as String?) ?? '';
    if (table.isEmpty) return null;
    final cols = <GenericDbRole, String>{};
    final rawCols = json['cols'];
    if (rawCols is Map<String, dynamic>) {
      for (final e in rawCols.entries) {
        final role = _roleByName(e.key);
        final col = e.value;
        if (role != null && col is String && col.isNotEmpty) {
          cols[role] = col;
        }
      }
    }
    return GenericDbTableMapping(
      table: table,
      columns: cols,
      allColumns: [
        if (json['all'] is List)
          for (final c in json['all'] as List)
            if (c is String) c,
      ],
      idColumn: json['id'] as String?,
    );
  }

  static Map<String, dynamic> _relationToJson(GenericDbRelation r) => {
    't': r.table,
    'fk': r.foreignKey,
    'pk': r.primaryKey,
    'cols': {
      for (final e in r.columns.entries) e.key.name: e.value,
    },
  };

  static GenericDbRelation? _relationFromJson(Map<String, dynamic> json) {
    final table = (json['t'] as String?) ?? '';
    final fk = (json['fk'] as String?) ?? '';
    final pk = (json['pk'] as String?) ?? '';
    if (table.isEmpty || fk.isEmpty || pk.isEmpty) return null;
    final cols = <GenericDbRole, String>{};
    final rawCols = json['cols'];
    if (rawCols is Map<String, dynamic>) {
      for (final e in rawCols.entries) {
        final role = _roleByName(e.key);
        final col = e.value;
        if (role != null && col is String && col.isNotEmpty) {
          cols[role] = col;
        }
      }
    }
    return GenericDbRelation(
      table: table,
      foreignKey: fk,
      primaryKey: pk,
      columns: cols,
    );
  }

  static GenericDbRole? _roleByName(String name) {
    for (final role in GenericDbRole.values) {
      if (role.name == name) return role;
    }
    return null;
  }
}

/// 打开档案存储：一个 JSON 文件落应用私有目录（与挂载登记
/// [MountedLibraryStore] 同路数的小存储），按库路径分条。
/// 全部方法失败吞错：档案读不到按没有处理、写不下不挡打开。
class MountedOpenProfileStore {
  MountedOpenProfileStore({Future<Directory> Function()? directoryResolver})
    : _directoryResolver = directoryResolver ?? _defaultDirectory;

  static final MountedOpenProfileStore instance = MountedOpenProfileStore();

  static Future<Directory> _defaultDirectory() =>
      getApplicationDocumentsDirectory();

  final Future<Directory> Function() _directoryResolver;

  Map<String, MountedOpenProfile>? _cache;

  Future<File> _file() async {
    final dir = await _directoryResolver();
    return File(p.join(dir.path, 'mounted_open_profiles.json'));
  }

  Future<Map<String, MountedOpenProfile>> _loadAll() async {
    final cached = _cache;
    if (cached != null) return cached;
    var all = <String, MountedOpenProfile>{};
    try {
      final file = await _file();
      if (await file.exists()) {
        final decoded = jsonDecode(await file.readAsString());
        if (decoded is Map<String, dynamic>) {
          for (final entry in decoded.entries) {
            final profile = MountedOpenProfile.fromJson(
              (entry.value as Map).cast<String, dynamic>(),
            );
            if (profile != null) all[profile.path] = profile;
          }
        }
      }
    } catch (_) {
      all = <String, MountedOpenProfile>{};
    }
    _cache = all;
    return all;
  }

  Future<void> _saveAll(Map<String, MountedOpenProfile> all) async {
    _cache = all;
    try {
      final file = await _file();
      await file.writeAsString(
        jsonEncode({for (final e in all.entries) e.key: e.value.toJson()}),
      );
    } catch (_) {
      // 落不下不挡功能：本次会话内缓存仍有效。
    }
  }

  /// 读一份库的打开档案；没有/读坏回 null。
  Future<MountedOpenProfile?> read(String path) async {
    final all = await _loadAll();
    return all[path];
  }

  /// 存/刷新一份库的打开档案。
  Future<void> save(MountedOpenProfile profile) async {
    final all = {...await _loadAll()};
    all[profile.path] = profile;
    await _saveAll(all);
  }

  /// 清一份库的打开档案（文件失效/探不出时回未打开态用）。
  Future<void> clear(String path) async {
    final all = {...await _loadAll()};
    if (all.remove(path) != null) await _saveAll(all);
  }
}
