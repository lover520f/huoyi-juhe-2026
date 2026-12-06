// 外来数据库兼容读取·真实样本实测（2026-12-06 合并搬
// 运批）：经 MountedLibraryReader.open 打开用户真库
// 「AV资源总库.db」（results 361,681 行），断言去重口
// 径与独立实测账一致——作品 1,352 部、带 m3u8 播放线
// 1,267 部、带磁力 337 部、无视频线只有磁力 85 部、
// 各一级分类之和恰等于总数。
//
// 后端：dart:ffi 直连系统 libsqlite3 按真 SQL 语义执
// 行（只读打开 SQLITE_OPEN_READONLY），不是假后端；
// 样本文件不在盘上时整组跳过（CI 无样本属正常）。
import 'dart:ffi';
import 'dart:io';

import 'package:ffi/ffi.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fqapp/actress/mounted_library.dart';
import 'package:fqapp/actress/mounted_open_profile.dart';
import 'package:path/path.dart' as path;
import 'package:sqflite/sqflite.dart';
// ignore: implementation_imports, depend_on_referenced_packages
import 'package:sqflite_common/src/mixin/factory.dart'
    show buildDatabaseFactory;

// —— libsqlite3 最小绑定（只用查询路） ——
typedef _OpenV2C =
    Int32 Function(
      Pointer<Utf8>,
      Pointer<Pointer<Void>>,
      Int32,
      Pointer<Utf8>,
    );
typedef _OpenV2D =
    int Function(Pointer<Utf8>, Pointer<Pointer<Void>>, int, Pointer<Utf8>);
typedef _PrepareC =
    Int32 Function(
      Pointer<Void>,
      Pointer<Utf8>,
      Int32,
      Pointer<Pointer<Void>>,
      Pointer<Pointer<Void>>,
    );
typedef _PrepareD =
    int Function(
      Pointer<Void>,
      Pointer<Utf8>,
      int,
      Pointer<Pointer<Void>>,
      Pointer<Pointer<Void>>,
    );
typedef _BindTextC =
    Int32 Function(Pointer<Void>, Int32, Pointer<Utf8>, Int32, Pointer<Void>);
typedef _BindTextD =
    int Function(Pointer<Void>, int, Pointer<Utf8>, int, Pointer<Void>);
typedef _BindIntC = Int32 Function(Pointer<Void>, Int32, Int64);
typedef _BindIntD = int Function(Pointer<Void>, int, int);
typedef _BindDoubleC = Int32 Function(Pointer<Void>, Int32, Double);
typedef _BindDoubleD = int Function(Pointer<Void>, int, double);
typedef _BindNullC = Int32 Function(Pointer<Void>, Int32);
typedef _BindNullD = int Function(Pointer<Void>, int);
typedef _StepC = Int32 Function(Pointer<Void>);
typedef _StepD = int Function(Pointer<Void>);
typedef _ColCountC = Int32 Function(Pointer<Void>);
typedef _ColNameC = Pointer<Utf8> Function(Pointer<Void>, Int32);
typedef _ColNameD = Pointer<Utf8> Function(Pointer<Void>, int);
typedef _ColTypeC = Int32 Function(Pointer<Void>, Int32);
typedef _ColTypeD = int Function(Pointer<Void>, int);
typedef _ColIntC = Int64 Function(Pointer<Void>, Int32);
typedef _ColIntD = int Function(Pointer<Void>, int);
typedef _ColDoubleC = Double Function(Pointer<Void>, Int32);
typedef _ColDoubleD = double Function(Pointer<Void>, int);
typedef _ColTextC = Pointer<Utf8> Function(Pointer<Void>, Int32);
typedef _FinalizeC = Int32 Function(Pointer<Void>);
typedef _CloseC = Int32 Function(Pointer<Void>);
typedef _ErrmsgC = Pointer<Utf8> Function(Pointer<Void>);
typedef _ErrmsgD = Pointer<Utf8> Function(Pointer<Void>);

class _Sqlite {
  _Sqlite._() {
    final lib = DynamicLibrary.open('libsqlite3.so.0');
    openV2 = lib.lookupFunction<_OpenV2C, _OpenV2D>('sqlite3_open_v2');
    prepare = lib.lookupFunction<_PrepareC, _PrepareD>('sqlite3_prepare_v2');
    bindText = lib.lookupFunction<_BindTextC, _BindTextD>('sqlite3_bind_text');
    bindInt = lib.lookupFunction<_BindIntC, _BindIntD>('sqlite3_bind_int64');
    bindDouble = lib
        .lookupFunction<_BindDoubleC, _BindDoubleD>('sqlite3_bind_double');
    bindNull = lib.lookupFunction<_BindNullC, _BindNullD>('sqlite3_bind_null');
    step = lib.lookupFunction<_StepC, _StepD>('sqlite3_step');
    columnCount = lib.lookupFunction<_ColCountC, _StepD>(
      'sqlite3_column_count',
    );
    columnName = lib.lookupFunction<_ColNameC, _ColNameD>(
      'sqlite3_column_name',
    );
    columnType = lib.lookupFunction<_ColTypeC, _ColTypeD>(
      'sqlite3_column_type',
    );
    columnInt = lib.lookupFunction<_ColIntC, _ColIntD>('sqlite3_column_int64');
    columnDouble = lib.lookupFunction<_ColDoubleC, _ColDoubleD>(
      'sqlite3_column_double',
    );
    columnText = lib.lookupFunction<_ColTextC, _ColNameD>(
      'sqlite3_column_text',
    );
    finalize = lib.lookupFunction<_FinalizeC, _StepD>('sqlite3_finalize');
    close = lib.lookupFunction<_CloseC, _StepD>('sqlite3_close');
    errmsg = lib.lookupFunction<_ErrmsgC, _ErrmsgD>('sqlite3_errmsg');
  }

  static final instance = _Sqlite._();

  late final _OpenV2D openV2;
  late final _PrepareD prepare;
  late final _BindTextD bindText;
  late final _BindIntD bindInt;
  late final _BindDoubleD bindDouble;
  late final _BindNullD bindNull;
  late final _StepD step;
  late final _StepD columnCount;
  late final _ColNameD columnName;
  late final _ColTypeD columnType;
  late final _ColIntD columnInt;
  late final _ColDoubleD columnDouble;
  late final _ColNameD columnText;
  late final _StepD finalize;
  late final _StepD close;
  late final _ErrmsgD errmsg;

  static const _ok = 0;
  static const _row = 100;
  static const _done = 101;
  static const _openReadonly = 0x1;

  Pointer<Void> openReadonly(String filePath) {
    final namePtr = filePath.toNativeUtf8();
    final dbPtr = calloc<Pointer<Void>>();
    try {
      final rc = openV2(namePtr, dbPtr, _openReadonly, nullptr);
      if (rc != _ok) {
        throw StateError('sqlite 打开失败 rc=$rc：$filePath');
      }
      return dbPtr.value;
    } finally {
      calloc.free(namePtr);
      calloc.free(dbPtr);
    }
  }

  List<Map<String, Object?>> query(
    Pointer<Void> db,
    String sql,
    List<Object?> args,
  ) {
    final sqlPtr = sql.toNativeUtf8();
    final stmtPtr = calloc<Pointer<Void>>();
    final boundStrings = <Pointer<Utf8>>[];
    try {
      final rc = prepare(db, sqlPtr, -1, stmtPtr, nullptr);
      if (rc != _ok) {
        throw StateError('sqlite 预编译失败：${errmsg(db).toDartString()} ← $sql');
      }
      final stmt = stmtPtr.value;
      try {
        for (var i = 0; i < args.length; i++) {
          final value = args[i];
          final index = i + 1;
          if (value == null) {
            bindNull(stmt, index);
          } else if (value is int) {
            bindInt(stmt, index, value);
          } else if (value is double) {
            bindDouble(stmt, index, value);
          } else {
            // SQLITE_STATIC（析构器为空）：字符串内存活
            // 到本查询结束才释放，安全。
            final textPtr = value.toString().toNativeUtf8();
            boundStrings.add(textPtr);
            bindText(stmt, index, textPtr, -1, nullptr);
          }
        }
        final out = <Map<String, Object?>>[];
        while (true) {
          final stepRc = step(stmt);
          if (stepRc == _done) break;
          if (stepRc != _row) {
            throw StateError(
              'sqlite 执行失败：${errmsg(db).toDartString()} ← $sql',
            );
          }
          final count = columnCount(stmt);
          final row = <String, Object?>{};
          for (var c = 0; c < count; c++) {
            final name = columnName(stmt, c).toDartString();
            row[name] = switch (columnType(stmt, c)) {
              1 => columnInt(stmt, c),
              2 => columnDouble(stmt, c),
              3 => columnText(stmt, c).toDartString(),
              _ => null,
            };
          }
          out.add(row);
        }
        return out;
      } finally {
        finalize(stmt);
      }
    } finally {
      calloc.free(sqlPtr);
      calloc.free(stmtPtr);
      for (final ptr in boundStrings) {
        calloc.free(ptr);
      }
    }
  }
}

/// 真 sqlite 后端：按 sqflite 工厂协议应答，query 一律
/// 交给 libsqlite3 在真文件上执行。
class _RealSqliteBackend {
  final _dbs = <int, Pointer<Void>>{};
  var _nextId = 0;

  Future<dynamic> invoke(String method, [Object? arguments]) async {
    final args = (arguments as Map?)?.cast<String, Object?>() ?? const {};
    switch (method) {
      case 'openDatabase':
        final db = _Sqlite.instance.openReadonly(args['path'] as String);
        final id = ++_nextId;
        _dbs[id] = db;
        return id;
      case 'closeDatabase':
        final db = _dbs.remove(args['id']);
        if (db != null) _Sqlite.instance.close(db);
        return null;
      case 'query':
        final db = _dbs[args['id']];
        if (db == null) throw StateError('库未打开：${args['id']}');
        final sqlArgs = (args['arguments'] as List?)?.cast<Object?>() ?? [];
        return _Sqlite.instance.query(db, args['sql'] as String, sqlArgs);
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

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  final home = Platform.environment['HOME'] ?? '';
  final samplePath = path.join(
    home,
    'workspace',
    'db_check_20261205',
    'av_total.db',
  );
  final sampleExists = File(samplePath).existsSync();

  tearDown(() {
    databaseFactory = null;
  });

  group(
    '真实样本（AV资源总库.db）',
    () {
      late MountedLibraryReader reader;
      late int sizeBefore;
      late int mtimeBefore;
      late int walSizeBefore;

      setUp(() async {
        if (!sampleExists) return;
        final stat = File(samplePath).statSync();
        sizeBefore = stat.size;
        mtimeBefore = stat.modified.millisecondsSinceEpoch;
        final wal = File('$samplePath-wal');
        walSizeBefore = wal.existsSync() ? wal.lengthSync() : -1;
        databaseFactory = buildDatabaseFactory(
          invokeMethod: _RealSqliteBackend().invoke,
        );
        final tempDir = Directory.systemTemp.createTempSync('real_sample');
        addTearDown(() => tempDir.deleteSync(recursive: true));
        final result = await MountedLibraryReader.open(
          samplePath,
          profileStore: MountedOpenProfileStore(
            directoryResolver: () async => tempDir,
          ),
        );
        expect(result.isOk, isTrue, reason: result.error ?? '');
        reader = result.reader!;
        addTearDown(reader.close);
      });

      test(
        '指纹命中爬虫成果库、去重总数 1,352 部',
        () async {
          expect(reader.isForeign, isTrue);
          expect(reader.tableName, '爬虫成果库');
          expect(await reader.count(), 1352);
        },
        timeout: const Timeout(Duration(minutes: 5)),
      );

      test(
        '一级分类计数之和恰等于总数',
        () async {
          final categories = await reader.categories();
          expect(categories, isNotEmpty);
          final sum = categories.fold<int>(0, (a, c) => a + c.count);
          expect(sum, 1352);
          // 二级分类随机抽一个一级验同口径。
          final first = categories.first;
          final subs = await reader.subCategories(first.name);
          final subSum = subs.fold<int>(0, (a, c) => a + c.count);
          expect(subSum, first.count);
          expect(
            await reader.count(category: first.name),
            first.count,
          );
        },
        timeout: const Timeout(Duration(minutes: 5)),
      );

      test(
        '全量分页扫完：带 m3u8 1,267 部、带磁力 337 部、无视频线只有磁力 85 部',
        () async {
          var total = 0;
          var withVideo = 0;
          var withMagnet = 0;
          var magnetOnly = 0;
          var withNothing = 0;
          var offset = 0;
          while (true) {
            final items = await reader.items(offset: offset, limit: 200);
            if (items.isEmpty) break;
            for (final item in items) {
              total++;
              final episodes = item.episodes;
              final hasVideo = episodes.any((e) => !e.isMagnet);
              final hasMagnet = episodes.any((e) => e.isMagnet);
              if (hasVideo) withVideo++;
              if (hasMagnet) withMagnet++;
              if (!hasVideo && hasMagnet) magnetOnly++;
              if (!hasVideo && !hasMagnet) withNothing++;
            }
            offset += items.length;
            if (items.length < 200) break;
          }
          expect(total, 1352);
          expect(withVideo, 1267);
          expect(withMagnet, 337);
          // 「85 部无线」的确切口径（sqlite3 独立复核同
          // 数）：85 部没有视频线、但全都有磁力；两样都
          // 没有的是 0 部。
          expect(magnetOnly, 85);
          expect(withNothing, 0);
        },
        timeout: const Timeout(Duration(minutes: 10)),
      );

      test(
        '三面可搜：番号/标题关键词/女优名都命中且口径一致',
        () async {
          final firstPage = await reader.items(limit: 5);
          expect(firstPage, isNotEmpty);
          final coded = firstPage.firstWhere(
            (item) => item.code.isNotEmpty,
            orElse: () => firstPage.first,
          );
          if (coded.code.isNotEmpty) {
            final byCode = await reader.items(query: coded.code, limit: 50);
            expect(
              byCode.any((item) => item.code == coded.code),
              isTrue,
            );
            expect(
              await reader.count(query: coded.code),
              byCode.length,
            );
          }
          final actresses = await reader.actresses();
          expect(actresses, isNotEmpty);
          final top = actresses.first;
          final byActress = await reader.items(
            actress: top.name,
            limit: 500,
          );
          expect(byActress.length, top.count);
          expect(
            byActress.every((item) => item.actress == top.name),
            isTrue,
          );
          final byActressName = await reader.items(
            query: top.name,
            limit: 500,
          );
          expect(
            byActressName.any((item) => item.actress == top.name),
            isTrue,
          );
        },
        timeout: const Timeout(Duration(minutes: 10)),
      );

      test(
        '只读：库文件大小/修改时间不变、-wal 不增长、无 -journal',
        () async {
          await reader.count();
          final stat = File(samplePath).statSync();
          expect(stat.size, sizeBefore);
          expect(stat.modified.millisecondsSinceEpoch, mtimeBefore);
          // -wal 是样本自带的空文件（0 字节）：只读打开不
          // 许往里写。-shm 是 WAL 模式的协调文件，任何连
          // 接（含只读）都会按需生成/更新，不算写库本体；
          // -journal 出现才说明走了写事务。
          final wal = File('$samplePath-wal');
          if (wal.existsSync()) expect(wal.lengthSync(), walSizeBefore);
          expect(File('$samplePath-journal').existsSync(), isFalse);
        },
        timeout: const Timeout(Duration(minutes: 5)),
      );
    },
    skip: sampleExists ? null : '样本库不在盘上（CI 无样本）',
  );
}
