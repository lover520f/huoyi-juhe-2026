import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:sqflite/sqflite.dart';

import 'actress_foreign_db.dart';
import 'actress_generic_db.dart';
import 'missav_categories.dart';
import 'mounted_open_profile.dart';
import 'actress_models.dart';
import 'actress_mytv_bind.dart';
import 'actress_working_db.dart';

/// 挂载库（2026-11-29 晚用户定版）：女优库只认导入版的数据
/// 库；其他 .db 走这里的「挂载库」简易模式——无视它的字段
/// 结构，只取四样：分类、标题、封面、播放链接，按分类浏览、
/// 点开进标准作品详情页的挂载形态（ActressWorkDetailPage.
/// mounted，2026-12-05 统一令；原自有详情页已删）、页内
/// 能播。挂载库与女优库严格分开：不进演员库名单/分类/搜
/// 索，挂载只是登记路径，不复制、不改原文件，取消挂载只
/// 取消登记、不删文件。
///
/// 数据补全总原则（2026-11-29 21:05 用户令）同样适用：
/// 每个数据只替换失效的、按需获取——只在用户打开某一部
/// 挂载作品的详情时才查这一部；取回值写进本文件的覆盖层
/// （[MountedOverlayStore]，App 私有小存储，不写挂载库本
/// 体、更不写共享库），读取时优先于 db 原值，修过不再重取。

/// 一份已挂载的数据库登记。
class MountedLibraryEntry {
  const MountedLibraryEntry({
    required this.path,
    required this.name,
    required this.sizeBytes,
    required this.mountedAtMs,
  });

  factory MountedLibraryEntry.fromFile(File file, {int? mountedAtMs}) {
    var size = 0;
    try {
      size = file.lengthSync();
    } catch (_) {
      size = 0;
    }
    return MountedLibraryEntry(
      path: file.path,
      name: p.basename(file.path),
      sizeBytes: size,
      mountedAtMs:
          mountedAtMs ?? DateTime.now().millisecondsSinceEpoch,
    );
  }

  final String path;
  final String name;
  final int sizeBytes;
  final int mountedAtMs;

  /// 覆盖层与详情缓存的挂载库标识（路径本身即唯一键）。
  String get mountKey => path;

  Map<String, dynamic> toJson() => {
    'p': path,
    'n': name,
    's': sizeBytes,
    'at': mountedAtMs,
  };

  factory MountedLibraryEntry.fromJson(Map<String, dynamic> json) =>
      MountedLibraryEntry(
        path: (json['p'] as String?) ?? '',
        name: (json['n'] as String?) ?? '',
        sizeBytes: (json['s'] as num?)?.toInt() ?? 0,
        mountedAtMs: (json['at'] as num?)?.toInt() ?? 0,
      );
}

/// 挂载登记存储：一个 JSON 文件落应用私有目录（与线路缓存
/// 同路数的小存储），不写任何数据库本体。
class MountedLibraryStore {
  MountedLibraryStore({Future<Directory> Function()? directoryResolver})
    : _directoryResolver = directoryResolver ?? _defaultDirectory;

  static final MountedLibraryStore instance = MountedLibraryStore();

  static Future<Directory> _defaultDirectory() =>
      getApplicationDocumentsDirectory();

  final Future<Directory> Function() _directoryResolver;

  List<MountedLibraryEntry>? _cache;

  Future<File> _file() async {
    final dir = await _directoryResolver();
    return File(p.join(dir.path, 'mounted_libraries.json'));
  }

  Future<List<MountedLibraryEntry>> load() async {
    final cached = _cache;
    if (cached != null) return cached;
    var entries = <MountedLibraryEntry>[];
    try {
      final file = await _file();
      if (await file.exists()) {
        final decoded = jsonDecode(await file.readAsString());
        if (decoded is List) {
          entries = [
            for (final row in decoded)
              if (row is Map<String, dynamic>)
                MountedLibraryEntry.fromJson(row),
          ]..removeWhere((e) => e.path.isEmpty);
        }
      }
    } catch (_) {
      entries = <MountedLibraryEntry>[];
    }
    _cache = entries;
    return entries;
  }

  Future<void> _save(List<MountedLibraryEntry> entries) async {
    _cache = entries;
    try {
      final file = await _file();
      await file.writeAsString(
        jsonEncode([for (final e in entries) e.toJson()]),
      );
    } catch (_) {
      // 落不下不挡功能：本次会话内缓存仍有效。
    }
  }

  Future<List<MountedLibraryEntry>> mount(String filePath) async {
    final entries = await load();
    // 手动挂载优先于自动挂载的跳过记录（用户亲手挂的，不许
    // 自动口径再把它当「卸过的」跳过）。
    await _clearAutoMountSkip(filePath);
    if (entries.any((e) => e.path == filePath)) return entries;
    final entry = MountedLibraryEntry.fromFile(File(filePath));
    final next = [...entries, entry];
    await _save(next);
    return next;
  }

  Future<List<MountedLibraryEntry>> unmount(String filePath) async {
    final entries = await load();
    final next = [
      for (final e in entries)
        if (e.path != filePath) e,
    ];
    if (next.length != entries.length) await _save(next);
    // 卸下时记一笔指纹（大小＋修改时刻）：这份文件还躺在默
    // 认文件夹里时，自动挂载别把它原样捞回来；文件被换过
    // （指纹变了）当新文件，自动挂载照常登记。
    await _recordAutoMountSkip(filePath);
    return next;
  }

  // —— 自动挂载跳过记录（与登记名单同目录的小文件） ——

  Future<File> _skipFile() async {
    final dir = await _directoryResolver();
    return File(p.join(dir.path, 'mounted_automount_skip.json'));
  }

  /// path → 指纹（'大小|修改毫秒'）。读不到按空。
  Future<Map<String, String>> _loadAutoMountSkip() async {
    try {
      final file = await _skipFile();
      if (!await file.exists()) return {};
      final decoded = jsonDecode(await file.readAsString());
      if (decoded is Map) {
        return {for (final e in decoded.entries) '${e.key}': '${e.value}'};
      }
    } catch (_) {}
    return {};
  }

  Future<void> _saveAutoMountSkip(Map<String, String> skip) async {
    try {
      final file = await _skipFile();
      await file.parent.create(recursive: true);
      await file.writeAsString(jsonEncode(skip));
    } catch (_) {
      // 落不下不挡功能：最坏是下次自动挂载把卸过的又捞回。
    }
  }

  static String _fingerprintOf(File file) {
    try {
      final stat = file.statSync();
      return '${stat.size}|${stat.modified.millisecondsSinceEpoch}';
    } catch (_) {
      return '';
    }
  }

  Future<void> _recordAutoMountSkip(String filePath) async {
    final fingerprint = _fingerprintOf(File(filePath));
    if (fingerprint.isEmpty) return;
    final skip = await _loadAutoMountSkip();
    if (skip[filePath] == fingerprint) return;
    skip[filePath] = fingerprint;
    await _saveAutoMountSkip(skip);
  }

  Future<void> _clearAutoMountSkip(String filePath) async {
    final skip = await _loadAutoMountSkip();
    if (skip.remove(filePath) == null) return;
    await _saveAutoMountSkip(skip);
  }

  /// 这份候选该不该被自动挂载跳过：跳过记录在、且文件指纹
  /// 与记录一致（还是卸下时那份）才跳；指纹变了（文件被换
  /// 过）清掉记录、照常挂。
  Future<bool> shouldSkipAutoMount(String filePath) async {
    final skip = await _loadAutoMountSkip();
    final recorded = skip[filePath];
    if (recorded == null) return false;
    final current = _fingerprintOf(File(filePath));
    if (current.isNotEmpty && current == recorded) return true;
    await _clearAutoMountSkip(filePath);
    return false;
  }

  Future<bool> isMounted(String filePath) async {
    final entries = await load();
    return entries.any((e) => e.path == filePath);
  }
}

/// MYTV/db 里扫到的一份待挂载 .db。
class MountedDbCandidate {
  const MountedDbCandidate({
    required this.filePath,
    required this.name,
    required this.sizeBytes,
  });

  final String filePath;
  final String name;
  final int sizeBytes;
}

/// 扫一个目录里的可挂载 .db（纯文件层，不开库）：只要 .db、
/// 跳过导入暂存/备份残留（.importing/.bak）、跳过空文件与
/// 排除名单（内部工作库本体）。目录不存在/列不出回空。
List<MountedDbCandidate> scanMountedDbCandidates(
  Directory dir, {
  Set<String> excludePaths = const {},
}) {
  final out = <MountedDbCandidate>[];
  List<FileSystemEntity> entries;
  try {
    if (!dir.existsSync()) return out;
    entries = dir.listSync();
  } catch (_) {
    return out;
  }
  for (final entity in entries) {
    if (entity is! File) continue;
    final name = p.basename(entity.path);
    if (!name.toLowerCase().endsWith('.db')) continue;
    if (name.contains('.importing') || name.contains('.bak')) continue;
    if (excludePaths.contains(entity.path)) continue;
    int size;
    try {
      size = entity.lengthSync();
    } catch (_) {
      continue;
    }
    if (size == 0) continue;
    out.add(
      MountedDbCandidate(filePath: entity.path, name: name, sizeBytes: size),
    );
  }
  out.sort((a, b) => a.name.compareTo(b.name));
  return out;
}

/// 默认挂载扫描结果：候选＋目录/权限实况（给管理页呈现）。
class MountedScanResult {
  const MountedScanResult({
    required this.candidates,
    required this.needsPermission,
    required this.dirPath,
  });

  final List<MountedDbCandidate> candidates;

  /// MYTV/db 读不到且原因是缺「所有文件访问权限」。
  final bool needsPermission;

  /// 实际扫到的目录（没扫到为 null）。
  final String? dirPath;
}

/// 默认扫描：MYTV/db（绑定成走绑定目录、未绑定走只读探查，
/// 与此前的兜底扫描同一个目录口径，但这里只列文件、不开
/// 库、不认结构——挂载时再探）。排除内部工作库本体。
Future<MountedScanResult> scanDefaultMountCandidates({
  ActressMytvBind? bind,
}) async {
  final b = bind ?? ActressMytvBind.instance;
  Directory? dir;
  var needsPermission = false;
  try {
    final result = await b.ensureBound();
    if (result.bound) {
      dir = result.jsonDir;
    } else {
      final probe = await b.probeDbDirForRead();
      dir = probe.dbDir;
      needsPermission = result.needsPermission || probe.needsPermission;
    }
  } catch (_) {
    dir = null;
  }
  if (dir == null) {
    return MountedScanResult(
      candidates: const [],
      needsPermission: needsPermission,
      dirPath: null,
    );
  }
  final workingPath = await actressWorkingDbPath();
  final candidates = scanMountedDbCandidates(
    dir,
    excludePaths: {workingPath},
  );
  return MountedScanResult(
    candidates: candidates,
    needsPermission: false,
    dirPath: dir.path,
  );
}

/// 默认文件夹自动挂载（2026-12-05 用户令）：.db 放进默认
/// 文件夹（MYTV/db）就自动登记进挂载名单、打开就能看，不
/// 用再手点「一键处理」或选文件添加。扫到还没登记的逐个
/// [MountedLibraryStore.mount]（只登记路径直读、不搬数据，
/// 与手动挂载同一口径）；已登记的跳过；用户亲手卸下且文件
/// 没换过的（跳过记录）不捞回来；目录扫不到（没授权/没绑
/// 定）回现有名单、不报错。手动添加路全保留。
/// 返回登记后的全名单。
Future<List<MountedLibraryEntry>> autoMountDefaultFolderDbs({
  required MountedLibraryStore store,
  ActressMytvBind? bind,
}) async {
  final scan = await scanDefaultMountCandidates(bind: bind);
  var entries = await store.load();
  for (final candidate in scan.candidates) {
    if (entries.any((e) => e.path == candidate.filePath)) continue;
    // 用户亲手卸下过、文件还是那份没换的：不捞回来。
    if (await store.shouldSkipAutoMount(candidate.filePath)) continue;
    entries = await store.mount(candidate.filePath);
  }
  return entries;
}

/// 挂载作品的一集（拆自播放链接字段）。
class MountedPlayEpisode {
  const MountedPlayEpisode({
    required this.name,
    required this.url,
    this.sourceLabel = '',
  });

  final String name;
  final String url;

  /// 多线路打包时的线路名（「线路1」），单线路为空。
  final String sourceLabel;

  bool get isMagnet => url.trim().toLowerCase().startsWith('magnet:');

  String get displayName =>
      sourceLabel.isEmpty ? name : '$sourceLabel · $name';

  Map<String, dynamic> toJson() => {'n': name, 'u': url, 's': sourceLabel};

  factory MountedPlayEpisode.fromJson(Map<String, dynamic> json) =>
      MountedPlayEpisode(
        name: (json['n'] as String?) ?? '',
        url: (json['u'] as String?) ?? '',
        sourceLabel: (json['s'] as String?) ?? '',
      );
}

/// 播放链接字段拆集（纯函数）：认常见打包格式——
/// - MacCMS 打包：`名称$链接#名称$链接`，多线路以 `$$$` 分隔；
/// - 裸链接（一行一个或整字段就一个地址）；
/// - JSON 数组/对象（走 [extractPlayUrl] 取值，数组逐个成集）。
/// 拆不出的段跳过；同址去重保序；单集无名时叫「正片」，
/// 多集无名按序叫「第N集」。
List<MountedPlayEpisode> splitMountedPlayField(String raw) {
  final text = raw.trim();
  if (text.isEmpty) return const [];
  if (text.startsWith('[')) {
    try {
      final decoded = jsonDecode(text);
      if (decoded is List) {
        final urls = <String>[];
        for (final item in decoded) {
          var url = '';
          if (item is Map) {
            // 已解码的对象：按常见键名直接取址（extractPlay-
            // Url 只吃字符串形态，Map 的 toString 不是 JSON）。
            for (final key in const [
              'url',
              'playUrl',
              'play_url',
              'src',
              'video',
              'href',
              'link',
            ]) {
              final value = item[key];
              if (value is String && value.trim().isNotEmpty) {
                url = value.trim();
                break;
              }
            }
          }
          if (url.isEmpty) url = extractPlayUrl(item);
          if (url.isNotEmpty) urls.add(url);
        }
        return _episodesFromUrls(urls);
      }
    } catch (_) {
      // 不是合法 JSON：往下按打包格式拆。
    }
  }
  if (text.startsWith('{')) {
    final url = extractPlayUrl(text);
    return url.isEmpty ? const [] : _episodesFromUrls([url]);
  }
  final sources = text.split(r'$$$');
  final out = <MountedPlayEpisode>[];
  final seen = <String>{};
  for (var s = 0; s < sources.length; s++) {
    final source = sources[s].trim();
    if (source.isEmpty) continue;
    var epIndex = 0;
    for (final segment in source.split('#')) {
      final seg = segment.trim();
      if (seg.isEmpty) continue;
      var name = '';
      var url = seg;
      final dollar = seg.indexOf(r'$');
      if (dollar >= 0) {
        name = seg.substring(0, dollar).trim();
        url = seg.substring(dollar + 1).trim();
      }
      if (!url.startsWith('http://') &&
          !url.startsWith('https://') &&
          !url.startsWith('magnet:')) {
        final extracted = extractPlayUrl(url);
        if (extracted.isNotEmpty) url = extracted;
      }
      if (url.isEmpty || !seen.add(url)) continue;
      epIndex++;
      out.add(
        MountedPlayEpisode(
          name: name.isNotEmpty ? name : '第$epIndex集',
          url: url,
          sourceLabel: sources.length > 1 ? '线路${s + 1}' : '',
        ),
      );
    }
  }
  if (out.length == 1 && out.first.name.startsWith('第')) {
    return [
      MountedPlayEpisode(
        name: '正片',
        url: out.first.url,
        sourceLabel: out.first.sourceLabel,
      ),
    ];
  }
  return out;
}

List<MountedPlayEpisode> _episodesFromUrls(List<String> urls) {
  final seen = <String>{};
  final unique = [for (final u in urls) if (seen.add(u)) u];
  return [
    for (var i = 0; i < unique.length; i++)
      MountedPlayEpisode(
        name: unique.length == 1 ? '正片' : '第${i + 1}集',
        url: unique[i],
      ),
  ];
}

/// 标题失效判定（纯函数）：空、磁力哈希串（magnet- 后跟
/// 十六进制串，或裸 32+ 位十六进制）、含替换符的乱码、整
/// 串就是磁力链接——都算失效，要去站点取真标题替换（总
/// 原则：只替换
/// 失效的）。
bool mountedTitleLooksBroken(String title) {
  final text = title.trim();
  if (text.isEmpty) return true;
  if (isMagnetHashText(text)) return true;
  // magnet- 前缀＋一段十六进制（isMagnetHashText 只认 16
  // 位以上，真机上截断显示的短哈希也要算失效）。
  if (RegExp(r'^magnet-[0-9a-fA-F]{8,}$').hasMatch(text)) return true;
  if (RegExp(r'^[0-9a-fA-F]{32,}$').hasMatch(text)) return true;
  if (text.contains('\uFFFD')) return true;
  if (text.toLowerCase().startsWith('magnet:')) return true;
  return false;
}

/// 封面失效判定（字段层，纯函数）：空、或不是 http(s) 地址
/// （相对路径/本地路径/垃圾串在这个简易模式里加载不出来）
/// 算失效。字段像样但图床死了的加载失败在详情页由图片错
/// 误回调兜（同一条替换路）。
bool mountedCoverLooksBroken(String cover) {
  final text = cover.trim();
  if (text.isEmpty) return true;
  return !text.startsWith('http://') && !text.startsWith('https://');
}

/// 播放链接探活结论：true 活、false 死、null 验不出（不拦
/// 播放——网络抖动/站点拒探活都算验不出，照常播原链接）。
typedef MountedPlayProbe = Future<bool?> Function(String url);

/// 默认探活：GET 带 Range 只取头部，4 秒超时；状态码 ≥400
/// 判死，2xx/3xx 判活，异常/超时算验不出。m3u8 地址在 200
/// 时多读一口正文，没有 #EXT 标记判死（防把 404 页/劫持页
/// 当活链接）。磁力链接不探活（回 null，走磁力链自己的结
/// 论）。
Future<bool?> defaultMountedPlayProbe(String url) async {
  final text = url.trim();
  if (!text.startsWith('http://') && !text.startsWith('https://')) {
    return null;
  }
  final client = HttpClient();
  client.connectionTimeout = const Duration(seconds: 4);
  try {
    final request = await client
        .getUrl(Uri.parse(text))
        .timeout(const Duration(seconds: 4));
    request.headers.set(HttpHeaders.rangeHeader, 'bytes=0-2047');
    final response = await request.close().timeout(
      const Duration(seconds: 4),
    );
    if (response.statusCode >= 400) {
      await response.drain<void>().catchError((_) {});
      return false;
    }
    if (text.contains('.m3u8')) {
      final bytes = await response
          .fold<List<int>>(<int>[], (acc, chunk) => acc..addAll(chunk))
          .timeout(const Duration(seconds: 4));
      final head = utf8.decode(bytes.take(512).toList(), allowMalformed: true);
      return head.contains('#EXT');
    }
    await response.drain<void>().catchError((_) {});
    return true;
  } catch (_) {
    return null;
  } finally {
    client.close(force: true);
  }
}

/// 一行挂载作品的覆盖层：站点取回的替换值与补全值（总原
/// 则的落盘形态）。某字段有值＝已修/已补，读取优先于 db
/// 原值、且不再重取；[settled] 记「已查过、结论为空」的补
/// 全字段（如演员查了真没有），免得每次打开都重查。
class MountedRowOverlay {
  const MountedRowOverlay({
    this.title,
    this.cover,
    this.playEpisodes,
    this.code = '',
    this.synopsis = '',
    this.cast = const [],
    this.dateText = '',
    this.scoreText = '',
    this.tags = const [],
    this.stills = const [],
    this.extraInfo = const [],
    this.settled = const {},
    this.atMs = 0,
  });

  /// 替换后的标题（db 标题失效时才写）。
  final String? title;

  /// 替换后的封面（db 封面失效/加载失败时才写）。
  final String? cover;

  /// 替换后的播放集（原链接判死、从站点取回现行链接时写）。
  final List<MountedPlayEpisode>? playEpisodes;

  /// 认定的番号（提取/命中后记下，后续补全与死链替换共用）。
  final String code;

  // —— 详情补全（四样之外，开详情时从站点取） ——
  final String synopsis;
  final List<({String name, String avatar})> cast;
  final String dateText;
  final String scoreText;
  final List<String> tags;
  final List<String> stills;
  final List<(String, String)> extraInfo;

  /// 已查结的补全字段名（cast/date/score/tags/stills/extra/
  /// synopsis）：在内＝查过（含查空），不再重查。
  final Set<String> settled;

  final int atMs;

  bool get hasRepairs =>
      title != null || cover != null || playEpisodes != null;

  MountedRowOverlay copyWith({
    String? title,
    String? cover,
    List<MountedPlayEpisode>? playEpisodes,
    String? code,
    String? synopsis,
    List<({String name, String avatar})>? cast,
    String? dateText,
    String? scoreText,
    List<String>? tags,
    List<String>? stills,
    List<(String, String)>? extraInfo,
    Set<String>? settled,
  }) => MountedRowOverlay(
    title: title ?? this.title,
    cover: cover ?? this.cover,
    playEpisodes: playEpisodes ?? this.playEpisodes,
    code: code ?? this.code,
    synopsis: synopsis ?? this.synopsis,
    cast: cast ?? this.cast,
    dateText: dateText ?? this.dateText,
    scoreText: scoreText ?? this.scoreText,
    tags: tags ?? this.tags,
    stills: stills ?? this.stills,
    extraInfo: extraInfo ?? this.extraInfo,
    settled: settled ?? this.settled,
    atMs: DateTime.now().millisecondsSinceEpoch,
  );

  Map<String, dynamic> toJson() => {
    if (title != null) 't': title,
    if (cover != null) 'c': cover,
    if (playEpisodes != null)
      'p': [for (final e in playEpisodes!) e.toJson()],
    if (code.isNotEmpty) 'code': code,
    if (synopsis.isNotEmpty) 'syn': synopsis,
    if (cast.isNotEmpty)
      'cast': [for (final c in cast) {'n': c.name, 'a': c.avatar}],
    if (dateText.isNotEmpty) 'date': dateText,
    if (scoreText.isNotEmpty) 'score': scoreText,
    if (tags.isNotEmpty) 'tags': tags,
    if (stills.isNotEmpty) 'stills': stills,
    if (extraInfo.isNotEmpty)
      'extra': [for (final kv in extraInfo) [kv.$1, kv.$2]],
    if (settled.isNotEmpty) 'done': settled.toList(),
    'at': atMs,
  };

  factory MountedRowOverlay.fromJson(Map<String, dynamic> json) =>
      MountedRowOverlay(
        title: json['t'] as String?,
        cover: json['c'] as String?,
        playEpisodes: json['p'] == null
            ? null
            : [
                for (final row in (json['p'] as List?) ?? const [])
                  if (row is Map<String, dynamic>)
                    MountedPlayEpisode.fromJson(row),
              ],
        code: (json['code'] as String?) ?? '',
        synopsis: (json['syn'] as String?) ?? '',
        cast: [
          for (final row in (json['cast'] as List?) ?? const [])
            if (row is Map)
              (
                name: (row['n'] as String?) ?? '',
                avatar: (row['a'] as String?) ?? '',
              ),
        ],
        dateText: (json['date'] as String?) ?? '',
        scoreText: (json['score'] as String?) ?? '',
        tags: [
          for (final row in (json['tags'] as List?) ?? const [])
            row.toString(),
        ],
        stills: [
          for (final row in (json['stills'] as List?) ?? const [])
            row.toString(),
        ],
        extraInfo: [
          for (final row in (json['extra'] as List?) ?? const [])
            if (row is List && row.length >= 2)
              (row[0].toString(), row[1].toString()),
        ],
        settled: {
          for (final row in (json['done'] as List?) ?? const [])
            row.toString(),
        },
        atMs: (json['at'] as num?)?.toInt() ?? 0,
      );
}

/// 覆盖层存储：一份 JSON（键＝「挂载库路径|行键」）落应用
/// 私有目录。整表内存缓存、写时整表落盘（量小）。
class MountedOverlayStore {
  MountedOverlayStore({Future<Directory> Function()? directoryResolver})
    : _directoryResolver = directoryResolver ?? _defaultDirectory;

  static final MountedOverlayStore instance = MountedOverlayStore();

  static Future<Directory> _defaultDirectory() =>
      getApplicationDocumentsDirectory();

  final Future<Directory> Function() _directoryResolver;

  Map<String, MountedRowOverlay>? _cache;

  static String keyOf(String mountPath, String rowKey) =>
      '$mountPath|$rowKey';

  Future<File> _file() async {
    final dir = await _directoryResolver();
    return File(p.join(dir.path, 'mounted_overlay.json'));
  }

  Future<Map<String, MountedRowOverlay>> _loadAll() async {
    final cached = _cache;
    if (cached != null) return cached;
    var all = <String, MountedRowOverlay>{};
    try {
      final file = await _file();
      if (await file.exists()) {
        final decoded = jsonDecode(await file.readAsString());
        if (decoded is Map<String, dynamic>) {
          all = {
            for (final entry in decoded.entries)
              if (entry.value is Map<String, dynamic>)
                entry.key: MountedRowOverlay.fromJson(
                  entry.value as Map<String, dynamic>,
                ),
          };
        }
      }
    } catch (_) {
      all = <String, MountedRowOverlay>{};
    }
    _cache = all;
    return all;
  }

  /// 某挂载库的全部覆盖（浏览页一次性取回、在内存里给列表
  /// 行叠加，不逐行读盘）。
  Future<Map<String, MountedRowOverlay>> forMount(String mountPath) async {
    final all = await _loadAll();
    final prefix = '$mountPath|';
    return {
      for (final entry in all.entries)
        if (entry.key.startsWith(prefix))
          entry.key.substring(prefix.length): entry.value,
    };
  }

  Future<MountedRowOverlay?> read(String mountPath, String rowKey) async {
    final all = await _loadAll();
    return all[keyOf(mountPath, rowKey)];
  }

  Future<void> write(
    String mountPath,
    String rowKey,
    MountedRowOverlay overlay,
  ) async {
    final all = await _loadAll();
    all[keyOf(mountPath, rowKey)] = overlay;
    try {
      final file = await _file();
      await file.writeAsString(
        jsonEncode({
          for (final entry in all.entries) entry.key: entry.value.toJson(),
        }),
      );
    } catch (_) {
      // 落不下不挡功能：本次会话内缓存仍有效。
    }
  }
}

/// 一行挂载作品（四样＋行键＋番号栏位原值）。[overlay] 非
/// 空时展示值优先走覆盖层（修过的字段不再回 db 原值）。
class MountedLibraryItem {
  const MountedLibraryItem({
    required this.rowKey,
    required this.title,
    required this.cover,
    required this.category,
    required this.rawPlay,
    this.code = '',
    this.actress = '',
    this.overlay,
  });

  final String rowKey;

  /// db 原值（未叠加覆盖层）。
  final String title;
  final String cover;
  final String category;

  /// db 原始播放链接字段（未拆集）。
  final String rawPlay;

  /// db 里番号类栏位的值（没有映射到番号列时为空，详情页
  /// 再从标题提）。
  final String code;

  /// 关联女优名：只有外来适配格式（actress_foreign_db）
  /// 按自家规则提取后才带得出，通用探结构路恒空。详情
  /// 页展示时覆盖层演员优先、本字段兜底。
  final String actress;

  final MountedRowOverlay? overlay;

  String get displayTitle {
    final repaired = overlay?.title;
    if (repaired != null && repaired.trim().isNotEmpty) return repaired;
    return title;
  }

  String get displayCover {
    final repaired = overlay?.cover;
    if (repaired != null && repaired.trim().isNotEmpty) return repaired;
    return cover;
  }

  List<MountedPlayEpisode> get episodes {
    final replaced = overlay?.playEpisodes;
    if (replaced != null) return replaced;
    return splitMountedPlayField(rawPlay);
  }

  MountedLibraryItem withOverlay(MountedRowOverlay? value) =>
      MountedLibraryItem(
        rowKey: rowKey,
        title: title,
        cover: cover,
        category: category,
        rawPlay: rawPlay,
        code: code,
        actress: actress,
        overlay: value,
      );
}

/// 外来适配作品的线路打包（喂 [splitMountedPlayField] 的
/// 既有拆集口径）：每条在线地址自成一条线路（集名「正
/// 片」），全部磁力打包成另一条线路（集名「磁力N」）。
/// 详情页点磁力集走 115 离线链、点在线集走探活直达，
/// 与同表字段拆出来的集行为一致。
String buildForeignRawPlay({
  required List<String> videoUrls,
  required List<String> magnetUrls,
}) {
  final sources = <String>[];
  for (final url in videoUrls) {
    if (url.trim().isNotEmpty) sources.add('正片\$${url.trim()}');
  }
  if (magnetUrls.isNotEmpty) {
    sources.add(
      [
        for (var i = 0; i < magnetUrls.length; i++)
          '磁力${i + 1}\$${magnetUrls[i]}',
      ].join('#'),
    );
  }
  return sources.join(r'$$$');
}

/// 挂载库打开结果：成功带 reader，失败带中文原因（不抛错
/// 到界面）。
class MountedOpenResult {
  const MountedOpenResult._({this.reader, this.error});

  factory MountedOpenResult.ok(MountedLibraryReader reader) =>
      MountedOpenResult._(reader: reader);

  factory MountedOpenResult.failed(String error) =>
      MountedOpenResult._(error: error);

  final MountedLibraryReader? reader;
  final String? error;

  bool get isOk => reader != null;
}

String _quoteIdent(String ident) => '"${ident.replaceAll('"', '""')}"';

/// 挂载库容错读取器：只读打开一份 .db，无视它的结构，只
/// 按 [probeGenericDbSchema] 的启发映射认出作品表与四样字
/// 段（分类/标题/封面/播放链接，外加番号列捎带），其余字
/// 段一律不读。认不出作品表时回中文原因、不崩。
class MountedLibraryReader {
  MountedLibraryReader._(
    this._db,
    this._mapping,
    this._useRowId, {
    List<GenericDbRelation> relations = const [],
    MountedOpenProfileStore? profileStore,
    String? profilePath,
    int profileSizeBytes = 0,
    int profileMtimeMs = 0,
    List<({String name, int count})>? cachedCategories,
    int? cachedTotalCount,
    bool fromProfile = false,
    bool profileForeignChecked = false,
  }) : _relations = relations,
       _profileForeignChecked = profileForeignChecked,
       _profileStore = profileStore,
       _profilePath = profilePath,
       _profileSizeBytes = profileSizeBytes,
       _profileMtimeMs = profileMtimeMs,
       _cachedCategories = cachedCategories,
       _cachedTotalCount = cachedTotalCount,
       _fromProfile = fromProfile,
       _foreignSource = null;

  /// 外来适配格式的打开路：没有通用映射，分类/计数/分
  /// 页全部委托 [source]（见 actress_foreign_db.dart）。
  /// 适配格式不落打开档案（档案存的是通用映射，对适配
  /// 格式无意义），每次打开按指纹现认。
  MountedLibraryReader._foreign(this._db, ForeignDbWorksSource source)
    : _mapping = null,
      _useRowId = false,
      _relations = const [],
      _profileStore = null,
      _profilePath = null,
      _profileSizeBytes = 0,
      _profileMtimeMs = 0,
      _cachedCategories = null,
      _cachedTotalCount = null,
      _fromProfile = false,
      _profileForeignChecked = false,
      _foreignSource = source;

  final Database _db;

  /// 通用探结构路的字段映射；外来适配路为 null（那条路
  /// 的每个入口都先判 [_foreignSource] 委托，不碰映射）。
  final GenericDbTableMapping? _mapping;
  final bool _useRowId;

  /// 外来适配读取面（非空＝本库是适配格式，见
  /// [MountedLibraryReader._foreign]）。
  final ForeignDbWorksSource? _foreignSource;

  // —— 打开档案接缝（2026-12-03 持久化批）——
  /// 档案存储（为空 = 本次打开不落档案，测试/探库口径）。
  final MountedOpenProfileStore? _profileStore;

  /// 本读者对应的库路径与打开时的文件戳：探后现算的分类/
  /// 总数按这个戳回写档案，下次戳对上直接接上。
  final String? _profilePath;
  final int _profileSizeBytes;
  final int _profileMtimeMs;

  /// 档案里带回的分类/总数（戳命中接上时有值）：有值时
  /// [categories]/[count] 直接用它，不再全表数。
  List<({String name, int count})>? _cachedCategories;
  int? _cachedTotalCount;

  /// 本读者是不是按打开档案直接接上的（没重探结构）。
  final bool _fromProfile;
  bool get profileBacked => _fromProfile;

  /// 本读者落盘的档案是否带外来格式核验标记（打开时已
  /// 核验/按已核验档案接上才为真，见 [MountedOpenProfile]
  /// 的 foreignChecked 说明）；回写档案时原样带上，不许
  /// 把已核验的标记在分类/总数回写时弄丢。
  final bool _profileForeignChecked;

  /// 把当前映射 + 已知分类/总数按打开时文件戳写回档案。
  Future<void> _persistProfile() async {
    final store = _profileStore;
    final path = _profilePath;
    if (store == null || path == null) return;
    await store.save(
      MountedOpenProfile(
        path: path,
        sizeBytes: _profileSizeBytes,
        mtimeMs: _profileMtimeMs,
        mapping: _mapping!,
        relations: _relations,
        useRowId: _useRowId,
        categories: _cachedCategories,
        totalCount: _cachedTotalCount,
        savedAtMs: DateTime.now().millisecondsSinceEpoch,
        foreignChecked: _profileForeignChecked,
      ),
    );
  }

  /// 跨表关联（分类器给出）：作品表自己没有播放地址列时
  /// （瘦身库就是这样——地址在 video_play_urls 副表里），
  /// 按它去副表取址。2026-11-30 挂载两 bug 自查：此前读
  /// 取器只认同表列，瘦身库挂载后分类计数照常出、作品列
  /// 表却因取不到播放列恒空——计数与列表就此对不上。
  final List<GenericDbRelation> _relations;

  /// 播放地址的副表关联（没有为 null）。
  GenericDbRelation? get _playRelation {
    for (final relation in _relations) {
      if (relation.columnFor(GenericDbRole.playUrl) != null) {
        return relation;
      }
    }
    return null;
  }

  /// 播放地址表达式：同表列优先；没有列时用副表标量子查
  /// 询（按外键 CAST 文本对齐——两边键类型可能一个 TEXT
  /// 一个 INTEGER，不 CAST 一条都连不上；一作品多址时取
  /// 排序第一条，详情页会再按需补全）。
  String? get _playExpr {
    final column = _playColumn;
    if (column != null) return _quoteIdent(column);
    final relation = _playRelation;
    if (relation == null) return null;
    final playCol = relation.columnFor(GenericDbRole.playUrl)!;
    return '(SELECT ${_quoteIdent(playCol)} FROM '
        '${_quoteIdent(relation.table)} WHERE '
        'CAST(${_quoteIdent(relation.foreignKey)} AS TEXT) = '
        'CAST(${_quoteIdent(_mapping!.table)}.'
        '${_quoteIdent(relation.primaryKey)} AS TEXT) '
        'ORDER BY ${_quoteIdent(playCol)} LIMIT 1)';
  }

  String get tableName => _foreignSource?.formatName ?? _mapping!.table;

  /// 本库是不是外来适配格式（页面/测试判读用）。
  bool get isForeign => _foreignSource != null;

  String? get _titleColumn => _mapping!.columnFor(GenericDbRole.title);
  String? get _coverColumn => _mapping!.columnFor(GenericDbRole.cover);
  String? get _playColumn => _mapping!.columnFor(GenericDbRole.playUrl);
  String? get _codeColumn => _mapping!.columnFor(GenericDbRole.code);

  /// 分类列：映射认出的 category 列优先，没有时退到该表其
  /// 余像分类的列（type/class/tags 等 facet 列）第一根。
  String? get _categoryColumn {
    final mapped = _mapping!.columnFor(GenericDbRole.category);
    if (mapped != null) return mapped;
    final facets = categoryFacetColumns(_mapping);
    return facets.isEmpty ? null : facets.first;
  }

  /// 打开一份挂载库（2026-12-03 持久化批改）：先查打开档案
  /// ——文件戳（大小 + 修改时间）与档案一致就按档案里的结构
  /// 映射直接接上（只做一口系统表健全性查询，分类/总数用档
  /// 案值，不重探、不全表数）；没档案或戳变了才走探结构，
  /// 探成后把映射与现算的分类/总数回写档案。文件没了/不是
  /// 库/认不出作品表，清档案回未打开态并回中文原因。
  /// [profileStore] 为空时用全局档案存储；测试可注入临时
  /// 目录的存储、或传 [MountedOpenProfileStore] 的哑实现关掉。
  static Future<MountedOpenResult> open(
    String filePath, {
    MountedOpenProfileStore? profileStore,
  }) async {
    final store = profileStore ?? MountedOpenProfileStore.instance;
    final file = File(filePath);
    if (!file.existsSync()) {
      await store.clear(filePath);
      return MountedOpenResult.failed('挂载的数据库文件找不到了：${p.basename(filePath)}');
    }
    int sizeBytes;
    int mtimeMs;
    try {
      sizeBytes = file.lengthSync();
      mtimeMs = file.lastModifiedSync().millisecondsSinceEpoch;
    } catch (_) {
      sizeBytes = 0;
      mtimeMs = 0;
    }
    Database? db;
    try {
      db = await openDatabase(
        filePath,
        readOnly: true,
        singleInstance: false,
      );
      // 先验是真 sqlite（随便查一口系统表）：不是库的文件在
      // 这里如实报，不往下探出怪结果。
      await db.rawQuery('SELECT COUNT(*) FROM sqlite_master');
    } catch (_) {
      await db?.close();
      await store.clear(filePath);
      return MountedOpenResult.failed('这个文件不是能读的数据库（.db）文件');
    }
    // 档案接上（第一段）：戳一致且档案已过外来格式指纹
    // 核验（foreignChecked）→ 按档案映射直连，零结构查
    // 询、不重探不重数（2026-12-03 持久化批的原口径，
    // 一字不变）。
    final profile = await store.read(filePath);
    final stampMatched =
        profile != null &&
        profile.stampMatches(sizeBytes: sizeBytes, mtimeMs: mtimeMs);
    MountedLibraryReader profileReader() => MountedLibraryReader._(
      db!,
      profile!.mapping,
      profile.useRowId,
      relations: profile.relations,
      profileStore: store,
      profilePath: filePath,
      profileSizeBytes: sizeBytes,
      profileMtimeMs: mtimeMs,
      cachedCategories: profile.categories,
      cachedTotalCount: profile.totalCount,
      fromProfile: true,
      profileForeignChecked: true,
    );
    if (stampMatched && profile.foreignChecked) {
      return MountedOpenResult.ok(profileReader());
    }
    // 外来适配格式（2026-12-06 合并搬运批，actress_
    // foreign_db.dart）：指纹核验——自家格式不许被适配
    // 接管（isOwnLibraryFingerprint 守门、判定与行为完
    // 全不变），命中注册表的走适配读取面：不走通用探结
    // 构（通用启发会把这类库认错：播放列认成详情页地
    // 址、分类列认不出、番号认成数字主键），也不落档案
    // （档案存的是通用映射，对适配格式无意义，每次打开
    // 按指纹现认）。核验只在两种时候发生：没有可用档案
    // （首次打开/戳变了，本来就要探结构），或档案是旧版
    // 本留下的未核验档案（戳虽对得上，旧通用路可能把
    // results 类库误认落了档案——只补核这一次，没命中
    // 就给档案补上核验标记，下次重开回到零查询快路）。
    // 指纹读失败不挡下面的档案/探结构原流程。
    ForeignDbFingerprint? fingerprint;
    try {
      fingerprint = await ForeignDbFingerprint.read(db);
    } catch (_) {
      fingerprint = null;
    }
    final fp = fingerprint;
    if (fp != null && !isOwnLibraryFingerprint(fp)) {
      final adapter = foreignAdapterFor(fp);
      if (adapter != null) {
        return MountedOpenResult.ok(
          MountedLibraryReader._foreign(db, adapter.open(db, fp)),
        );
      }
    }
    // 档案接上（第二段）：未核验的旧档案补核通过——补
    // 上标记后按档案直连（本次多花的只有一轮指纹读）。
    if (stampMatched) {
      await store.save(
        profile.copyWith(
          foreignChecked: true,
          savedAtMs: DateTime.now().millisecondsSinceEpoch,
        ),
      );
      return MountedOpenResult.ok(profileReader());
    }
    try {
      final schema = await probeGenericDbSchema(db);
      final works = schema.worksTable;
      if (works == null) {
        await db.close();
        await store.clear(filePath);
        // 认不出时把实际探到的表名带上（2026-12-06 嗅探
        // 批）：用户截图就能看出是什么库，不许只报「无法
        // 加载」。表名来自同一次结构探测，不另开库。
        final tableNames = [for (final t in schema.tables) t.table];
        // 表名来源两边合一：本次结构探测的表名优先，指纹
        // 名单兜底（results 适配与嗅探批的共同意图）。
        final knownTables = tableNames.isNotEmpty
            ? tableNames
            : (fp != null ? fp.tableNames : const <String>[]);
        return MountedOpenResult.failed(
          '这个数据库里没找到能认的视频列表：要有「标题」和「播放链接」'
          '两类字段的表才行'
          '${knownTables.isEmpty ? '' : '（这个库里有这些表：${knownTables.join('、')}）'}',
        );
      }
      var useRowId = works.idColumn == null;
      if (useRowId) {
        try {
          await db.rawQuery(
            'SELECT rowid FROM ${_quoteIdent(works.table)} LIMIT 0',
          );
        } catch (_) {
          useRowId = false;
        }
      }
      final reader = MountedLibraryReader._(
        db,
        works,
        useRowId,
        relations: schema.relations,
        profileStore: store,
        profilePath: filePath,
        profileSizeBytes: sizeBytes,
        profileMtimeMs: mtimeMs,
        // 本次打开已过指纹核验（就在上面）：落盘的档案
        // 带核验标记，下次重开走零查询快路。
        profileForeignChecked: true,
      );
      // 探成先把基础档案（映射 + 戳）落盘：分类/总数随后由
      // categories()/count() 现算时回写补全。这样即便本次
      // 没人问分类，下次打开也能直接按档案接上。
      await reader._persistProfile();
      return MountedOpenResult.ok(reader);
    } catch (_) {
      await db.close();
      await store.clear(filePath);
      return MountedOpenResult.failed('这个数据库读不出来，可能已经损坏');
    }
  }

  String get _orderExpr {
    final id = _mapping!.idColumn;
    if (id != null) return '${_quoteIdent(id)} ASC';
    if (_useRowId) return 'rowid ASC';
    return _titleColumn != null ? '${_quoteIdent(_titleColumn!)} ASC' : '1';
  }

  /// 分类清单（distinct 值＋计数，计数倒序）：没有分类列
  /// 回空（页面只有「全部」）。按打开档案接上的读者直接用
  /// 档案里的清单（同戳同文件，数过的不会变）；现算的读者
  /// 算完回写档案，下次打开不用再全表数。
  Future<List<({String name, int count})>> categories() async {
    final foreign = _foreignSource;
    if (foreign != null) {
      try {
        return await foreign.mainCategories();
      } catch (_) {
        return const [];
      }
    }
    final cached = _cachedCategories;
    if (cached != null) return cached;
    final column = _categoryColumn;
    if (column == null) {
      _cachedCategories = const [];
      await _persistProfile();
      return const [];
    }
    try {
      final rows = await _db.rawQuery(
        'SELECT COALESCE(${_quoteIdent(column)}, \'\') AS name, '
        'COUNT(*) AS c FROM ${_quoteIdent(_mapping!.table)} '
        'GROUP BY 1 ORDER BY c DESC LIMIT 300',
      );
      final result = <({String name, int count})>[
        for (final row in rows)
          if ((row['name']?.toString() ?? '').trim().isNotEmpty)
            (
              name: row['name']!.toString().trim(),
              count: (row['c'] as num?)?.toInt() ?? 0,
            ),
      ];
      _cachedCategories = result;
      await _persistProfile();
      return result;
    } catch (_) {
      return const [];
    }
  }

  /// 二级分类（一级分类下的子分类＋计数）：只有外来适
  /// 配格式有二级，通用路回空（页面不出第二行分类片）。
  Future<List<({String name, int count})>> subCategories(
    String mainCategory,
  ) async {
    final foreign = _foreignSource;
    if (foreign == null) return const [];
    try {
      return await foreign.subCategories(mainCategory);
    } catch (_) {
      return const [];
    }
  }

  /// 女优清单（名字＋作品数，作品数倒序）：只有外来适
  /// 配格式按自家规则提得出，通用路回空（页面不出女优
  /// 行）。算不出/超时由页面侧静默（与分类后补同口径）。
  Future<List<({String name, int count})>> actresses() async {
    final foreign = _foreignSource;
    if (foreign == null) return const [];
    try {
      return await foreign.actresses();
    } catch (_) {
      return const [];
    }
  }

  /// 计数：[subCategory]/[actress] 只对外来适配格式有意
  /// 义，通用路忽略（它的分类只有一级、没有女优维度）；
  /// 适配格式的 [query] 是番号/标题/女优名三面搜，通用
  /// 路计数不带关键词（与既有口径一致）。
  Future<int> count({
    String? category,
    String? subCategory,
    String? actress,
    String query = '',
  }) async {
    final foreign = _foreignSource;
    if (foreign != null) {
      try {
        return await foreign.count(
          mainCategory: category,
          subCategory: subCategory,
          actress: actress,
          query: query,
        );
      } catch (_) {
        return 0;
      }
    }
    // 无分类限定的总数走档案/缓存（戳命中时不重数）。
    if (category == null && _cachedTotalCount != null) {
      return _cachedTotalCount!;
    }
    try {
      final where = _categoryWhere(category);
      final rows = await _db.rawQuery(
        'SELECT COUNT(*) AS c FROM ${_quoteIdent(_mapping!.table)}'
        '${where.$1}',
        where.$2,
      );
      final total = (rows.first['c'] as num?)?.toInt() ?? 0;
      if (category == null) {
        _cachedTotalCount = total;
        await _persistProfile();
      }
      return total;
    } catch (_) {
      return 0;
    }
  }

  (String, List<Object?>) _categoryWhere(String? category) {
    final column = _categoryColumn;
    if (category == null || category.isEmpty || column == null) {
      return ('', const <Object?>[]);
    }
    return (' WHERE ${_quoteIdent(column)} = ?', <Object?>[category]);
  }

  /// 分页读作品（只读四样＋番号列）：覆盖层不在这里叠加，
  /// 由页面拿 [MountedOverlayStore.forMount] 的结果逐行叠。
  /// [subCategory]/[actress] 只对外来适配格式有意义（见
  /// [count]）；适配格式的 [query] 是番号/标题/女优名三
  /// 面搜，通用路是标题/番号 LIKE。
  Future<List<MountedLibraryItem>> items({
    String? category,
    String? subCategory,
    String? actress,
    int offset = 0,
    int limit = 60,
    String query = '',
  }) async {
    final foreign = _foreignSource;
    if (foreign != null) {
      try {
        final works = await foreign.page(
          mainCategory: category,
          subCategory: subCategory,
          actress: actress,
          query: query,
          offset: offset,
          limit: limit,
        );
        return [for (final work in works) _foreignItem(work)];
      } catch (_) {
        return const [];
      }
    }
    final titleCol = _titleColumn;
    final playExpr = _playExpr;
    if (titleCol == null || playExpr == null) return const [];
    final coverCol = _coverColumn;
    final codeCol = _codeColumn;
    final categoryCol = _categoryColumn;
    final idCol = _mapping!.idColumn;
    final select = <String>[
      if (idCol != null) '${_quoteIdent(idCol)} AS __mk',
      if (idCol == null && _useRowId) 'rowid AS __mk',
      '${_quoteIdent(titleCol)} AS __title',
      if (coverCol != null) '${_quoteIdent(coverCol)} AS __cover',
      if (categoryCol != null) '${_quoteIdent(categoryCol)} AS __cat',
      if (codeCol != null) '${_quoteIdent(codeCol)} AS __code',
      '$playExpr AS __play',
    ];
    final where = _categoryWhere(category);
    // 关键词（演员库搜索混排用，2026-11-30 挂载汇总
    // 令）：标题/番号 LIKE，两列有哪列算哪列。
    var whereSql = where.$1;
    final whereArgs = [...where.$2];
    final q = query.trim();
    if (q.isNotEmpty) {
      final likeCols = <String>[
        _quoteIdent(titleCol),
        if (codeCol != null) _quoteIdent(codeCol),
      ];
      final like = '%${q.replaceAll('%', '').replaceAll('_', '')}%';
      whereSql += whereSql.isEmpty ? ' WHERE ' : ' AND ';
      whereSql += '(${likeCols.map((c) => '$c LIKE ?').join(' OR ')})';
      whereArgs.addAll([for (final _ in likeCols) like]);
    }
    try {
      final rows = await _db.rawQuery(
        'SELECT ${select.join(', ')} FROM ${_quoteIdent(_mapping.table)}'
        '$whereSql ORDER BY $_orderExpr LIMIT ? OFFSET ?',
        [...whereArgs, limit, offset],
      );
      return [
        for (final row in rows)
          MountedLibraryItem(
            rowKey: _rowKeyOf(row),
            title: (row['__title']?.toString() ?? '').trim(),
            cover: resolveCoverUrl(row['__cover']),
            category: (row['__cat']?.toString() ?? '').trim(),
            rawPlay: row['__play']?.toString() ?? '',
            code: (row['__code']?.toString() ?? '').trim(),
          ),
      ];
    } catch (_) {
      return const [];
    }
  }

  /// 外来适配作品 → 挂载条目：行键按作品标识（同库同作
  /// 品恒同键，覆盖层才对得上）；分类展示串＝一级·二级
  /// （缺哪级省哪级）；封面此格式没有，留空走详情页按番
  /// 号补全的既有路；线路走 [buildForeignRawPlay] 打包。
  MountedLibraryItem _foreignItem(ForeignWork work) {
    final categoryText = [
      work.mainCategory,
      work.subCategory,
    ].where((part) => part.isNotEmpty).join(' · ');
    return MountedLibraryItem(
      rowKey: 'fr:${work.workId}',
      title: work.title,
      cover: '',
      category: categoryText,
      rawPlay: buildForeignRawPlay(
        videoUrls: work.videoUrls,
        magnetUrls: work.magnetUrls,
      ),
      code: work.code,
      actress: work.actress,
    );
  }

  String _rowKeyOf(Map<String, Object?> row) {
    final marked = row['__mk'];
    if (marked != null) return 'id:$marked';
    // 没有主键也没有 rowid（WITHOUT ROWID 且无 id 形列）：
    // 用标题＋播放字段的稳定哈希当行键（同库同行恒同键）。
    final seed =
        '${row['__title']?.toString() ?? ''}|${row['__play']?.toString() ?? ''}';
    var hash = 0x811c9dc5;
    for (final unit in seed.codeUnits) {
      hash ^= unit;
      hash = (hash * 0x01000193) & 0xffffffff;
    }
    return 'h:${hash.toRadixString(16)}';
  }

  Future<void> close() async {
    try {
      await _db.close();
    } catch (_) {
      // 关不掉不挡页面退出。
    }
  }
}


/// 跨挂载库取作品（2026-11-30 挂载汇总令）：演员库作品
/// 总流/搜索/关联三处共用。逐库打开、取一页、关库；单
/// 库失败跳过不挡其他库。[missavCategory] 非空时逐库对
/// 账：该库自己的分类名归一化后与 MissAV 分类的可匹配
/// 名对得上的才取（查询用库原生名）；[query] 非空时按
/// 标题/番号关键词取。
Future<List<({MountedLibraryEntry entry, MountedLibraryItem item})>>
fetchMountedWorks({
  MissavCategory? missavCategory,
  String query = '',
  int perMountLimit = 30,
}) async {
  final out = <({MountedLibraryEntry entry, MountedLibraryItem item})>[];
  List<MountedLibraryEntry> entries;
  try {
    entries = await MountedLibraryStore.instance.load();
  } catch (_) {
    return out;
  }
  for (final entry in entries) {
    try {
      final opened = await MountedLibraryReader.open(entry.path);
      if (!opened.isOk) continue;
      final reader = opened.reader!;
      try {
        var rows = <MountedLibraryItem>[];
        if (missavCategory == null) {
          rows = await reader.items(limit: perMountLimit, query: query);
        } else {
          final matchNames = missavMatchNames(missavCategory).toSet();
          final ownCategories = await reader.categories();
          for (final own in ownCategories) {
            if (!matchNames.contains(normalizeAvCategoryName(own.name))) {
              continue;
            }
            rows = [
              ...rows,
              ...await reader.items(
                category: own.name,
                limit: perMountLimit,
                query: query,
              ),
            ];
            if (rows.length >= perMountLimit) break;
          }
        }
        for (final row in rows) {
          out.add((entry: entry, item: row));
        }
      } finally {
        await reader.close();
      }
    } catch (_) {
      continue;
    }
  }
  return out;
}
