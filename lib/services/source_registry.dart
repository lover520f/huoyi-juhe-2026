import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:http/http.dart' as http;
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../cloud_drive/cloud_drive_client.dart';
import '../cloud_drive/cloud_drive_stations.dart';
import '../hiker/hiker_sites.dart';
import 'adult_site_order.dart';
import 'drama_site_content.dart';
import 'drama_sites.dart';
import 'engine_site_content.dart';
import 'jar_bridge.dart';
import 'local_db_site_content.dart';
import 'm3u_export_db.dart';
import 'site_health_tracking_client.dart';
import 'site_identity.dart';
import 'zakatv_builtin.dart';
import 'idj_plugin_store.dart';
import 'idj_runtime.dart';
import 'js_bridge.dart';
import 'py_bridge.dart';
import 'legado_content.dart';
import 'tvbox_config.dart';
import 'xbpq_content.dart';

enum SourceKind {
  builtinDrama,
  customMaccms,
  remoteJson,
  pyImport,
  jsImport,
  jarImport,
  xbpqImport,
  legadoImport,
  // 本地 HTML 站源：只存文件、应用内浏览器打开看原文，不解析成站
  // （树里没有 HTML 解析器，见 addHtmlImport）。
  htmlImport,
  // idj1 插件站（.idjplugin）：包由 IdjPluginStore 管，登记行只是
  // 指针（extra['pluginId']），装/卸/启停后经 syncIdjPluginSites 对账。
  idjPlugin,
  // 网盘站（cloud:<网盘id>）：登录后的网盘当成一个站。条目只存
  // 内存（见 SourceRegistry.cloudDriveEntries），不落盘、不进
  // _custom 持久化，登录/退出后由 CloudDriveStations.refresh 重算。
  cloudDrive,
}

extension SourceKindLabel on SourceKind {
  String get label => switch (this) {
    SourceKind.builtinDrama => '内置短剧',
    SourceKind.customMaccms => '自定义 MacCMS',
    SourceKind.remoteJson => '远程 JSON 配置',
    SourceKind.pyImport => 'Python 导入',
    SourceKind.jsImport => 'JS 导入',
    SourceKind.jarImport => 'Jar 导入',
    SourceKind.xbpqImport => 'XBPQ 规则',
    SourceKind.legadoImport => '阅读书源',
    SourceKind.htmlImport => '本地网页',
    SourceKind.idjPlugin => 'JS 插件',
    SourceKind.cloudDrive => '网盘',
  };
}

enum ContentType { video, novel, comic, audio, mixed, music }

extension ContentTypeLabel on ContentType {
  String get label => switch (this) {
    ContentType.video => '影视',
    ContentType.novel => '小说',
    ContentType.comic => '漫画',
    ContentType.audio => '听书',
    ContentType.mixed => '综合',
    ContentType.music => '音乐',
  };

  String get key => switch (this) {
    ContentType.video => 'video',
    ContentType.novel => 'novel',
    ContentType.comic => 'comic',
    ContentType.audio => 'audio',
    ContentType.mixed => 'mixed',
    ContentType.music => 'music',
  };

  static ContentType fromKey(String? key) => switch (key) {
    'video' => ContentType.video,
    'novel' => ContentType.novel,
    'comic' => ContentType.comic,
    'audio' => ContentType.audio,
    'music' => ContentType.music,
    _ => ContentType.mixed,
  };
}

extension SourceEntryContentType on SourceEntry {
  ContentType get contentType =>
      ContentTypeLabel.fromKey(extra['contentType'] as String?);
}

ContentType contentTypeForLegadoSource(LegadoSource source) {
  switch (source.sourceType) {
    case 4:
      return ContentType.video;
    case 1:
      return ContentType.audio;
    case 2:
      return ContentType.comic;
    default:
      return ContentType.novel;
  }
}

/// py 蜘蛛内容自动分类：只看源码里的取流标记，显式选型优先。
/// 调用方只在 contentType == mixed（未指定）时用它：
/// novel:// 独占 → 小说；pics:// 独占 → 漫画；纯音频标记 → 听书；
/// 带视频标记、多种标记混用、无标记 → null（保持 mixed）。
/// 混站（视频+小说同蜘蛛、视频地址走接口无字面量）可能误判为小说，
/// 此时用站源管理的改类型手动纠正一次即可（显式选型不再被覆盖）。
ContentType? detectPyContentType(String source) {
  final lower = source.toLowerCase();
  final hasNovel = source.contains('novel://');
  final hasPics = source.contains('pics://');
  final hasVideo =
      lower.contains('.m3u8') ||
      lower.contains('.mp4') ||
      lower.contains('.flv') ||
      lower.contains('.mkv') ||
      lower.contains('.avi') ||
      lower.contains('.mov');
  final hasAudio =
      lower.contains('.mp3') ||
      lower.contains('.m4a') ||
      lower.contains('.aac') ||
      lower.contains('.flac') ||
      lower.contains('.ogg') ||
      lower.contains('.wav') ||
      lower.contains('audio_url') ||
      lower.contains('audiourl') ||
      lower.contains('audio/mpeg');
  if (hasNovel && !hasPics && !hasVideo && !hasAudio) {
    return ContentType.novel;
  }
  if (hasPics && !hasNovel && !hasVideo && !hasAudio) {
    return ContentType.comic;
  }
  if (hasAudio && !hasNovel && !hasPics && !hasVideo) {
    return ContentType.audio;
  }
  return null;
}

/// 书源导入输入的判定：阅读（Legado）导入框同款三态——JSON 对象/数组
/// 直接导入，http(s) 链接走远程拉取，其他内容不认（不硬猜、不发请求）。
enum BookSourceImportKind { remote, json, invalid }

BookSourceImportKind classifyBookSourceInput(String input) {
  final text = input.trim();
  if (text.isEmpty) return BookSourceImportKind.invalid;
  final lower = text.toLowerCase();
  if (lower.startsWith('http://') || lower.startsWith('https://')) {
    return BookSourceImportKind.remote;
  }
  if (text.startsWith('{') || text.startsWith('[')) {
    return BookSourceImportKind.json;
  }
  return BookSourceImportKind.invalid;
}

/// 书源与影视源的分界（只看内容类型，不看导入方式）：小说 / 漫画 / 听书
/// 是书源，影视与未分类（综合）是影视源。站源管理按此分两组列出，不再
/// 混在一个「自定义」里；py 小说源归书源、Legado 视频源归影视源。
bool isBookSourceEntry(SourceEntry entry) =>
    entry.contentType == ContentType.novel ||
    entry.contentType == ContentType.comic ||
    entry.contentType == ContentType.audio ||
    entry.contentType == ContentType.music;

class SourceEntry {
  const SourceEntry({
    required this.id,
    required this.name,
    required this.kind,
    this.address = '',
    this.detail = '',
    this.enabled = true,
    this.extra = const {},
  });

  final String id;
  final String name;
  final SourceKind kind;
  final String address;
  final String detail;
  final bool enabled;
  final Map<String, dynamic> extra;

  SourceEntry copyWith({bool? enabled, String? name, String? detail}) =>
      SourceEntry(
        id: id,
        name: name ?? this.name,
        kind: kind,
        address: address,
        detail: detail ?? this.detail,
        enabled: enabled ?? this.enabled,
        extra: extra,
      );

  Map<String, dynamic> toJson() => {
    'id': id,
    'name': name,
    'kind': kind.name,
    'address': address,
    'detail': detail,
    'enabled': enabled,
    'extra': extra,
  };

  static SourceEntry? fromJson(Map<String, dynamic> json) {
    final id = json['id'] as String? ?? '';
    final name = json['name'] as String? ?? '';
    if (id.isEmpty || name.isEmpty) return null;
    final kindName = json['kind'] as String? ?? '';
    SourceKind? kind;
    for (final candidate in SourceKind.values) {
      if (candidate.name == kindName) kind = candidate;
    }
    if (kind == null || kind == SourceKind.builtinDrama) return null;
    final extra = json['extra'];
    return SourceEntry(
      id: id,
      name: name,
      kind: kind,
      address: json['address'] as String? ?? '',
      detail: json['detail'] as String? ?? '',
      enabled: json['enabled'] != false,
      extra: extra is Map ? Map<String, dynamic>.from(extra) : const {},
    );
  }
}

List<String> parseRemoteJsonSiteNames(dynamic decoded) {
  final names = <String>[];
  List<dynamic>? rows;
  if (decoded is Map<String, dynamic>) {
    final sites = decoded['sites'];
    if (sites is List) rows = sites;
  } else if (decoded is List) {
    rows = decoded;
  }
  if (rows == null) return names;
  for (final entry in rows) {
    if (entry is! Map<String, dynamic>) continue;
    final name = (entry['name'] as String? ?? '').trim();
    if (name.isNotEmpty) names.add(name);
  }
  return names;
}

/// 午夜 jar 内置站：jar 内置批的视频站（含 YouTube）。
/// 这批归属午夜区，不进正常区列表（首页条带、搜索、短剧药丸）；
/// 午夜页单独列它们。音频听书站不是视频站，不在此列。
bool isMidnightJarBuiltin(SourceEntry entry) {
  if (entry.kind != SourceKind.jarImport) return false;
  if (entry.extra['builtin'] != true) return false;
  final type = entry.contentType;
  return type == ContentType.video || type == ContentType.mixed;
}

class SourceRegistry {
  SourceRegistry._();

  static final SourceRegistry instance = SourceRegistry._();

  /// 插件仓库（登记对账与插件站客户端共用一个实例）。
  final IdjPluginStore idjStore = IdjPluginStore();

  /// 测试专用重置：清掉已加载状态与全部登记行，让单测能模拟
  /// 全新安装态重新 load。生产代码不调。
  void debugResetForTest() {
    _loaded = false;
    _custom = const [];
    _disabledBuiltin = {};
    _deletedBuiltin = {};
    _deletedSeeds = {};
    _sqlMigrationRemoved = false;
  }

  static const _customKey = 'juhe_custom_sources';
  static const _disabledKey = 'juhe_disabled_builtin_sites';
  static const _deletedBuiltinKey = 'juhe_deleted_builtin_jar';
  static const _deletedSeedKey = 'juhe_deleted_builtin_seeds';
  static const _sqlMigrationKey = 'juhe_sql_builtin_migration_v1';

  bool _sqlMigrationRemoved = false;

  List<SourceEntry> _custom = const [];

  /// 网盘站内存条目（kind=cloudDrive）：只存内存、不落盘，
  /// 由 CloudDriveStations.refresh 按登录状态重算后整表替换。
  List<SourceEntry> _cloudEntries = const [];

  List<SourceEntry> get cloudDriveEntries => List.unmodifiable(_cloudEntries);

  void setCloudDriveEntries(List<SourceEntry> entries) {
    _cloudEntries = List.unmodifiable(entries);
  }

  Set<String> _disabledBuiltin = {};
  Set<String> _deletedBuiltin = {};
  Set<String> _deletedSeeds = {};
  bool _loaded = false;

  List<SourceEntry> get custom => List.unmodifiable(_custom);

  Future<void> load() async {
    if (_loaded) return;
    try {
      final preferences = await SharedPreferences.getInstance();
      final raw = preferences.getString(_customKey);
      if (raw != null && raw.isNotEmpty) {
        final decoded = jsonDecode(raw);
        if (decoded is List) {
          _custom = [
            for (final entry in decoded)
              if (entry is Map<String, dynamic>) SourceEntry.fromJson(entry),
          ].whereType<SourceEntry>().toList();
        }
      }
      final disabledRaw = preferences.getString(_disabledKey);
      if (disabledRaw != null && disabledRaw.isNotEmpty) {
        final decoded = jsonDecode(disabledRaw);
        if (decoded is List) {
          _disabledBuiltin = {
            for (final entry in decoded)
              if (entry is String) entry,
          };
        }
      }
      final deletedRaw = preferences.getString(_deletedBuiltinKey);
      if (deletedRaw != null && deletedRaw.isNotEmpty) {
        final decoded = jsonDecode(deletedRaw);
        if (decoded is List) {
          _deletedBuiltin = {
            for (final entry in decoded)
              if (entry is String) entry,
          };
        }
      }
      final deletedSeedRaw = preferences.getString(_deletedSeedKey);
      if (deletedSeedRaw != null && deletedSeedRaw.isNotEmpty) {
        final decoded = jsonDecode(deletedSeedRaw);
        if (decoded is List) {
          _deletedSeeds = {
            for (final entry in decoded)
              if (entry is String) entry,
          };
        }
      }
      // 一次性迁移清理：旧内置行（builtin==true 且带 seedId 的
      // 种子行、全部 jarImport 内置行）从登记表摘除——它们原由
      // 站点库供数，站点库已随 R15 摘除、不再重建。用户自导站
      // builtin 不为 true、不受影响；墓碑集
      // （_deletedSeeds/_deletedBuiltin）与禁用集保留不动，用户按
      // id 记的关/删状态继续生效。标记存 prefs 防重复执行。
      if (preferences.getBool(_sqlMigrationKey) != true) {
        final before = _custom.length;
        _custom = [
          for (final entry in _custom)
            if (!(entry.extra['builtin'] == true &&
                (entry.extra['seedId'] != null ||
                    entry.kind == SourceKind.jarImport)))
              entry,
        ];
        _sqlMigrationRemoved = _custom.length != before;
        await preferences.setBool(_sqlMigrationKey, true);
      }
    } catch (_) {}
    _loaded = true;
    if (_sqlMigrationRemoved) {
      _sqlMigrationRemoved = false;
      await _persist();
    }
    _registerCustomSites();
    await _autoClassifyMixedPy();
    await syncIdjPluginSites();
    // 网盘当站：启动加载后按登录状态刷新内存站表（登录/退出后
    // 由登录界面另行调用 refresh）。fail-soft 在 refresh 内部。
    unawaited(CloudDriveStations.refresh());
  }

  /// 存量 mixed py 站的一次性自动分类：读已导入文件跑检测，
  /// 命中小说/漫画/听书就改类型并持久化；未命中也打标记，
  /// 避免每次启动重复读文件。文件读不到时不动、不打标记，
  /// 下次启动再试。整体 fail-soft，绝不打断 load。
  Future<void> _autoClassifyMixedPy() async {
    try {
      var touched = false;
      var typeChanged = false;
      final next = <SourceEntry>[];
      for (final entry in _custom) {
        if (entry.kind != SourceKind.pyImport ||
            entry.contentType != ContentType.mixed ||
            entry.extra['typeDetected'] == true) {
          next.add(entry);
          continue;
        }
        final path = entry.extra['path'];
        String? text;
        if (path is String && path.isNotEmpty) {
          try {
            text = await File(path).readAsString();
          } catch (_) {}
        }
        if (text == null) {
          next.add(entry);
          continue;
        }
        final detected = detectPyContentType(text);
        final extra = Map<String, dynamic>.from(entry.extra)
          ..['typeDetected'] = true;
        if (detected != null) {
          extra['contentType'] = detected.key;
          typeChanged = true;
        }
        touched = true;
        next.add(
          SourceEntry(
            id: entry.id,
            name: entry.name,
            kind: entry.kind,
            address: entry.address,
            detail: entry.detail,
            enabled: entry.enabled,
            extra: extra,
          ),
        );
      }
      if (!touched) return;
      _custom = next;
      if (typeChanged) _registerCustomSites();
      await _persist();
    } catch (_) {}
  }

  /// 定制站的注册分类：优先读导入/注册时提取后持久化在
  /// entry.extra['extractedCategories'] 里的真实分类（[{id, name}]），
  /// 没提取到时才回落到只有「全部」。extra 随 toJson/fromJson 持久化，
  /// 故注册分类在重启后仍是真实分类，不用每次重新提取。
  static List<DramaSiteCategory> categoriesFromExtra(
    Map<String, dynamic> extra,
  ) {
    final raw = extra['extractedCategories'];
    if (raw is! List) return [const DramaSiteCategory('all', '全部')];
    final out = <DramaSiteCategory>[];
    for (final item in raw) {
      if (item is! Map) continue;
      final id = '${item['id'] ?? ''}'.trim();
      final name = '${item['name'] ?? ''}'.trim();
      if (id.isEmpty || name.isEmpty) continue;
      out.add(DramaSiteCategory(id, name));
    }
    if (out.isEmpty) return [const DramaSiteCategory('all', '全部')];
    return out;
  }

  void _registerCustomSites() {
    registerExtraDramaSites([
      for (final entry in _custom)
        if (entry.kind == SourceKind.customMaccms ||
            entry.kind == SourceKind.pyImport ||
            entry.kind == SourceKind.jarImport ||
            entry.kind == SourceKind.jsImport ||
            entry.kind == SourceKind.xbpqImport ||
            entry.kind == SourceKind.idjPlugin ||
            entry.kind == SourceKind.legadoImport)
          DramaSite(entry.id, entry.name, categoriesFromExtra(entry.extra)),
    ]);
  }

  /// 站点分类提取：拿该站客户端调 categories()，结果写进
  /// entry.extra['extractedCategories'] 并持久化，同时刷新注册。
  /// 任何一步失败都静默回落到现有分类，绝不打断导入与打开流程。
  /// 调用方在导入完成后 fire-and-forget 触发一次；分类页打开影视
  /// tab 时若本站仍只有「全部」，也会现场调一次。
  Future<List<DramaSiteCategory>> extractSiteCategories(String siteId) async {
    final current = categoriesFromExtra(customById(siteId)?.extra ?? const {});
    try {
      final client = await clientFor(siteId);
      if (client == null) return current;
      final cats = await client.categories().timeout(
        const Duration(seconds: 30),
      );
      final valid = [
        for (final c in cats)
          if (c.id.trim().isNotEmpty && c.name.trim().isNotEmpty) c,
      ];
      if (valid.isEmpty) return current;
      await load();
      final index = _custom.indexWhere((e) => e.id == siteId);
      if (index < 0) return valid;
      final old = _custom[index];
      final extra = Map<String, dynamic>.from(old.extra)
        ..['extractedCategories'] = [
          for (final c in valid) {'id': c.id, 'name': c.name},
        ];
      _custom = [
        for (var i = 0; i < _custom.length; i++)
          if (i == index)
            SourceEntry(
              id: old.id,
              name: old.name,
              kind: old.kind,
              address: old.address,
              detail: old.detail,
              enabled: old.enabled,
              extra: extra,
            )
          else
            _custom[i],
      ];
      _registerCustomSites();
      await _persist();
      return valid;
    } catch (_) {
      return current;
    }
  }

  /// 导入完成后的提取触发：fire-and-forget，不阻塞导入返回。
  void _triggerCategoryExtraction(String siteId) {
    unawaited(extractSiteCategories(siteId));
  }

  Future<void> _persist() async {
    try {
      final preferences = await SharedPreferences.getInstance();
      await preferences.setString(
        _customKey,
        jsonEncode([for (final entry in _custom) entry.toJson()]),
      );
      await preferences.setString(
        _disabledKey,
        jsonEncode(_disabledBuiltin.toList()),
      );
      await preferences.setString(
        _deletedBuiltinKey,
        jsonEncode(_deletedBuiltin.toList()),
      );
      await preferences.setString(
        _deletedSeedKey,
        jsonEncode(_deletedSeeds.toList()),
      );
    } catch (_) {}
  }

  bool isBuiltinEnabled(String siteId) => !_disabledBuiltin.contains(siteId);

  Future<void> setBuiltinEnabled(String siteId, bool enabled) async {
    await load();
    if (enabled) {
      _disabledBuiltin.remove(siteId);
    } else {
      _disabledBuiltin.add(siteId);
    }
    await _persist();
  }

  /// 短剧区裸站 id 的后备登记条目：种子 py / jar 内置站只在登记表里
  /// 以 `seed_<id>` / `jar:<jarId>:<key>` 形式存在，短剧区站表
  /// （dramaSites）里却是裸 id。短剧区加载代码走这条通用兜底找条目，
  /// 不给单个站写特判——新站（种子 py / jar）只要进了 dramaSites
  /// 与登记表，裸 id 就能取到客户端。
  ///
  /// 顺序：直连条目 → 种子条目 → jar 内置条目（key 按
  /// adult_site_order.dart 的 adultJarKeyToCoreId 归一化，如
  /// `ZakaHgdj`→`hgdj`、`ZakaHddj`→`hddj`）。用户自导的 jar 也算，
  /// 不只认 builtin。调用前须已 load（clientFor 内已 load；
  /// 同步调用方须保证登记表已加载，与 customById 同款约定）。
  SourceEntry? backingEntryForDramaSite(String siteId) {
    final direct = customById(siteId);
    if (direct != null && direct.enabled) return direct;
    final seed = customById('seed_$siteId');
    if (seed != null && seed.enabled) return seed;
    for (final entry in _custom) {
      if (entry.kind != SourceKind.jarImport) continue;
      if (!entry.enabled) continue;
      final id = entry.id;
      if (!id.startsWith('jar:')) continue;
      final key = id.split(':').last;
      if (adultJarKeyToCoreId(key) == siteId) return entry;
    }
    return null;
  }

  /// 短剧区裸站 id 有没有取数客户端（同步判断，供首页短剧页
  /// “有客户端画网格、没客户端走原站流”的分流用）：Dart/核心客户端、
  /// 直连条目、种子条目、jar 内置条目任一能取到即为真。
  bool hasDramaContentClient(String siteId) {
    // 激活门禁已随 2026-11-28 取消激活令摘除（2026-11-29 复
    // 盘落实）：工厂客户端有就认，不再按「站点库未导入」拦。
    if (dramaSiteContentClient(siteId) != null) {
      return true;
    }
    return backingEntryForDramaSite(siteId) != null;
  }

  List<DramaSite> visibleDramaSites({Set<ContentType>? types}) {
    final sites = <DramaSite>[];
    final listedBareIds = <String>{
      for (final site in dramaSites)
        if (isBuiltinEnabled(site.id)) site.id,
    };
    for (final site in dramaSites) {
      if (isBuiltinEnabled(site.id)) sites.add(site);
    }
    for (final entry in _custom) {
      if (!entry.enabled) continue;
      if (isMidnightJarBuiltin(entry)) continue;
      if (types != null && !types.contains(entry.contentType)) continue;
      if (entry.kind != SourceKind.customMaccms &&
          entry.kind != SourceKind.pyImport &&
          entry.kind != SourceKind.jarImport &&
          entry.kind != SourceKind.jsImport &&
          entry.kind != SourceKind.xbpqImport &&
          entry.kind != SourceKind.legadoImport) {
        continue;
      }
      // 种子/内置 jar 行若已有裸站行代表（seedId 或 jar key 归一化后
      // 与 dramaSites 里的裸 id 相同），不重复列出：短剧区药丸里一个站
      // 只出现一次，点裸行走 backingEntryForDramaSite 取客户端。
      // 只认已列出的裸行：裸行被用户关掉时，对应条目不跟着藏。
      final seedId = entry.extra['seedId'] as String?;
      if (seedId != null &&
          seedId.isNotEmpty &&
          listedBareIds.contains(seedId)) {
        continue;
      }
      if (entry.kind == SourceKind.jarImport &&
          entry.id.startsWith('jar:') &&
          listedBareIds.contains(
            adultJarKeyToCoreId(entry.id.split(':').last),
          )) {
        continue;
      }
      if (listedBareIds.contains(entry.id)) continue;
      sites.add(
        DramaSite(entry.id, entry.name, [const DramaSiteCategory('all', '全部')]),
      );
    }
    return sites;
  }

  /// 短剧区站表：只留短剧站，影视站不进。
  ///
  /// 在 [visibleDramaSites] 之上按短剧判据过滤：裸 id 在短剧集里
  /// 或名字带「短剧」的才留；种子/jar 行先归一化成裸 id 再判
  /// （`seed_yaguo`→`yaguo`、`jar:zakatv:ZakaHddj`→`hddj`）。
  /// [visibleDramaSites] 本身不动：站源搜索要搜全部站。
  List<DramaSite> visibleShortDramaSites({Set<ContentType>? types}) {
    final out = <DramaSite>[];
    for (final site in visibleDramaSites(types: types)) {
      final bareId = adultSiteIdForUnifiedId(site.id);
      if (isShortDramaSite(bareId, site.name)) out.add(site);
    }
    return out;
  }

  List<SourceEntry> builtinEntries() => [
    for (final site in dramaSites)
      SourceEntry(
        id: site.id,
        name: site.name,
        kind: SourceKind.builtinDrama,
        enabled: isBuiltinEnabled(site.id),
      ),
  ];

  SourceEntry? customById(String id) {
    for (final entry in _custom) {
      if (entry.id == id) return entry;
    }
    // 网盘站只存内存列表，名字/类型解析也要认它（网格卡片种类、
    // 详情页站名都走这个口）。
    for (final entry in _cloudEntries) {
      if (entry.id == id) return entry;
    }
    return null;
  }

  static String customIdForUrl(String url) {
    var hash = 0;
    for (final code in url.codeUnits) {
      hash = ((hash << 5) - hash + code) & 0x7fffffff;
    }
    return 'custom_$hash';
  }

  static String _sanitizeFileBase(String raw) {
    final cleaned = raw
        .toLowerCase()
        .replaceAll(RegExp(r'[^a-z0-9_]+'), '_')
        .replaceAll(RegExp(r'_+'), '_')
        .replaceAll(RegExp(r'^_+|_+$'), '');
    return cleaned.isEmpty ? 'site' : cleaned;
  }

  static int _importSequence = 0;

  /// 导入站 id：毫秒时间戳后跟进程内自增序号。批量导入同毫秒内连调
  /// 多次会撞 id（原来只有毫秒时间戳），同毫秒也不重；沿用 import_
  /// 前缀，不动既有 id 形态。
  String _nextImportId([String? suffix]) {
    final base =
        'import_${DateTime.now().millisecondsSinceEpoch}_${++_importSequence}';
    return suffix == null ? base : '${base}_$suffix';
  }

  static Future<void> _deleteQuietly(String path) async {
    try {
      final file = File(path);
      if (await file.exists()) {
        await file.delete();
      }
    } catch (_) {}
  }

  Future<SourceEntry> addCustomMaccms(
    String name,
    String baseUrl, {
    ContentType contentType = ContentType.mixed,
  }) async {
    await load();
    final trimmed = baseUrl.trim();
    if (!trimmed.toLowerCase().startsWith('http')) {
      throw StateError('MacCMS 地址需要以 http 开头');
    }
    final normalized = trimmed.endsWith('/')
        ? trimmed.substring(0, trimmed.length - 1)
        : trimmed;
    final entry = SourceEntry(
      id: customIdForUrl(normalized),
      name: name.trim().isEmpty ? normalized : name.trim(),
      kind: SourceKind.customMaccms,
      address: normalized,
      extra: {'contentType': contentType.key},
    );
    _custom = [
      for (final existing in _custom)
        if (existing.id != entry.id) existing,
      entry,
    ];
    _registerCustomSites();
    await _persist();
    _triggerCategoryExtraction(entry.id);
    return entry;
  }

  Future<SourceEntry> addRemoteJson(String name, String url) async {
    await load();
    final trimmed = url.trim();
    if (!trimmed.toLowerCase().startsWith('http')) {
      throw StateError('远程 JSON 地址需要以 http 开头');
    }
    final response = await http
        .get(Uri.parse(trimmed))
        .timeout(const Duration(seconds: 20));
    if (response.statusCode != 200) {
      throw StateError('远程 JSON 拉取失败：HTTP ${response.statusCode}');
    }
    final dynamic decoded;
    try {
      decoded = jsonDecode(response.body);
    } on FormatException {
      throw StateError('远程 JSON 不是有效的 JSON');
    }
    final parsed = parseTvboxConfig(decoded);
    if (parsed.sites.isEmpty) {
      throw StateError('远程配置里没有可展开的站点');
    }
    return _expandTvboxConfig(
      configId: customIdForUrl(trimmed),
      displayName: name.trim().isEmpty ? trimmed : name.trim(),
      address: trimmed,
      parsed: parsed,
      originDetail: '来自远程配置',
    );
  }

  /// 本地 TVBox 配置 JSON 文件版：与 addRemoteJson 共用同一套按站展开
  /// 循环（见 [_expandTvboxConfig]），只差来源是文件内容不是 URL 拉取。
  /// 文件名定配置号：同名文件重导会替换上一次展开的子站，不重复建站。
  Future<SourceEntry> addLocalTvboxConfig(
    String jsonText, {
    String? fileName,
  }) async {
    await load();
    final dynamic decoded;
    try {
      decoded = jsonDecode(jsonText.trim());
    } on FormatException {
      throw StateError('本地配置不是有效的 JSON');
    }
    final parsed = parseTvboxConfig(decoded);
    if (parsed.sites.isEmpty) {
      throw StateError('本地配置里没有可展开的站点');
    }
    final rawBase = (fileName ?? 'tvbox').split('/').last.split('\\').last;
    final stem = rawBase.contains('.')
        ? rawBase.substring(0, rawBase.lastIndexOf('.'))
        : rawBase;
    final slug = _sanitizeFileBase(stem);
    final display = fileName?.trim() ?? '';
    return _expandTvboxConfig(
      configId: 'localtvbox_$slug',
      displayName: display.isEmpty ? '本地 TVBox 配置' : display,
      address: display,
      parsed: parsed,
      originDetail: '来自本地 JSON 配置',
    );
  }

  /// TVBox 配置按站展开（远程与本地共用）：先清掉同一配置号的上一次
  /// 展开，再按 xbpq/jar/api/py 四种逐站展开；单个子站失败只记进
  /// skipped、不掀整批；全部展开失败才抛错。
  Future<SourceEntry> _expandTvboxConfig({
    required String configId,
    required String displayName,
    required String address,
    required TvboxConfigParse parsed,
    required String originDetail,
  }) async {
    final skipped = [...parsed.skipped];
    _custom = [
      for (final existing in _custom)
        if (existing.extra['remoteConfigId'] != configId &&
            existing.id != configId)
          existing,
    ];
    final usedIds = <String>{};
    String childId(String slug) {
      var id = '${configId}_$slug';
      var suffix = 2;
      while (usedIds.contains(id)) {
        id = '${configId}_${slug}_$suffix';
        suffix++;
      }
      usedIds.add(id);
      return id;
    }

    final children = <SourceEntry>[];
    for (final site in parsed.sites) {
      switch (site.kind) {
        case TvboxSiteKind.xbpq:
          try {
            var ruleText = site.ext.trim();
            if (ruleText.toLowerCase().startsWith('http')) {
              final ruleResponse = await http
                  .get(Uri.parse(ruleText))
                  .timeout(const Duration(seconds: 20));
              if (ruleResponse.statusCode != 200) {
                throw StateError('HTTP ${ruleResponse.statusCode}');
              }
              ruleText = utf8.decode(
                ruleResponse.bodyBytes,
                allowMalformed: true,
              );
            }
            final decoded = jsonDecode(ruleText);
            if (decoded is! Map<String, dynamic>) {
              throw StateError('规则不是 JSON 对象');
            }
            final rule = XbpqRule(decoded);
            if (rule.base.isEmpty && rule.cateUrl.isEmpty) {
              throw StateError('规则缺少主页地址与分类地址');
            }
            final id = childId(site.key);
            final directory = await getApplicationSupportDirectory();
            final dir = Directory('${directory.path}/imported_xbpq');
            if (!await dir.exists()) await dir.create(recursive: true);
            final file = File('${dir.path}/$id.json');
            await file.writeAsString(ruleText);
            children.add(
              SourceEntry(
                id: id,
                name: site.name,
                kind: SourceKind.xbpqImport,
                address: '$id.json',
                detail: originDetail,
                extra: {
                  'path': file.path,
                  'remoteConfigId': configId,
                  'contentType': 'video',
                },
              ),
            );
          } catch (error) {
            skipped.add('${site.name}：XBPQ 规则无效（$error），已跳过');
          }
        case TvboxSiteKind.jar:
          children.add(
            SourceEntry(
              id: childId(site.key),
              name: site.name,
              kind: SourceKind.jarImport,
              address: site.jarUrl,
              detail: originDetail,
              extra: {
                'configId': configId,
                'className': site.className,
                'jarUrl': site.jarUrl,
                'md5': site.md5,
                'ext': site.ext,
                'remoteConfigId': configId,
                'contentType': 'video',
              },
            ),
          );
        case TvboxSiteKind.api:
          children.add(
            SourceEntry(
              id: childId(site.key),
              name: site.name,
              kind: SourceKind.customMaccms,
              address: site.apiUrl,
              detail: '$originDetail · 接口地址已转站首页抓取',
              extra: {'remoteConfigId': configId, 'contentType': 'video'},
            ),
          );
        case TvboxSiteKind.py:
          try {
            final pyResponse = await http
                .get(Uri.parse(site.apiUrl))
                .timeout(const Duration(seconds: 20));
            if (pyResponse.statusCode != 200) {
              throw StateError('HTTP ${pyResponse.statusCode}');
            }
            final id = childId(site.key);
            final directory = await getApplicationSupportDirectory();
            final dir = Directory('${directory.path}/imported_py');
            if (!await dir.exists()) await dir.create(recursive: true);
            final file = File('${dir.path}/$id.py');
            await file.writeAsString(pyResponse.body);
            children.add(
              SourceEntry(
                id: id,
                name: site.name,
                kind: SourceKind.pyImport,
                address: site.apiUrl,
                detail: originDetail,
                extra: {
                  'path': file.path,
                  'ext': site.ext,
                  'remoteConfigId': configId,
                  'contentType': 'video',
                },
              ),
            );
          } catch (error) {
            skipped.add('${site.name}：py 下载失败（$error），已跳过');
          }
      }
    }
    if (children.isEmpty) {
      throw StateError('配置里的站点全部展开失败');
    }
    final entry = SourceEntry(
      id: configId,
      name: displayName,
      kind: SourceKind.remoteJson,
      address: address,
      detail:
          '已展开 ${children.length} 个站'
          '${skipped.isEmpty ? '' : '，跳过 ${skipped.length} 个'}',
    );
    _custom = [..._custom, entry, ...children];
    await _persist();
    for (final child in children) {
      _triggerCategoryExtraction(child.id);
    }
    return entry;
  }

  Future<SourceEntry> addJsImport(
    String name,
    String source, {
    ContentType contentType = ContentType.mixed,
  }) async {
    await load();
    final text = source.trim();
    if (text.isEmpty) {
      throw StateError('蜘蛛源码不能为空');
    }
    final id = _nextImportId();
    final directory = await getApplicationSupportDirectory();
    final dir = Directory('${directory.path}/imported_js');
    if (!await dir.exists()) await dir.create(recursive: true);
    final file = File('${dir.path}/$id.js');
    await file.writeAsString(text);
    var detail = 'JS 蜘蛛 · 已导入';
    final status = await JsBridge.status();
    if (!status.available) {
      detail = 'JS 蜘蛛 · 已导入，当前安装包无 JS 桥，暂不可播放';
    }
    final entry = SourceEntry(
      id: id,
      name: name.trim().isEmpty ? '$id.js' : name.trim(),
      kind: SourceKind.jsImport,
      address: '$id.js',
      detail: detail,
      extra: {'path': file.path, 'contentType': contentType.key},
    );
    _custom = [..._custom, entry];
    _registerCustomSites();
    await _persist();
    _triggerCategoryExtraction(entry.id);
    return entry;
  }

  Future<SourceEntry> addPyImport(
    String name,
    String source, {
    ContentType contentType = ContentType.mixed,
    String? fileBaseName,
    bool oneClick = false,
    String? downloadPath,
  }) async {
    await load();
    final text = source.trim();
    if (text.isEmpty) {
      throw StateError('蜘蛛源码不能为空');
    }
    final id = _nextImportId();
    final directory = await getApplicationSupportDirectory();
    final dir = Directory('${directory.path}/imported_py');
    if (!await dir.exists()) await dir.create(recursive: true);
    var base = _sanitizeFileBase(fileBaseName ?? id);
    var fileName = '$base.py';
    var counter = 2;
    while (await File('${dir.path}/$fileName').exists()) {
      fileName = '${base}_$counter.py';
      counter++;
    }
    final file = File('${dir.path}/$fileName');
    await file.writeAsString(text);
    final effectiveType = contentType == ContentType.mixed
        ? (detectPyContentType(text) ?? contentType)
        : contentType;
    var detail = 'Python 蜘蛛 · 已导入';
    final validation = await PyBridge.validate(text);
    if (validation == null) {
      detail = 'Python 蜘蛛 · 已导入，当前安装包无 Python 桥，暂不可播放';
    } else if (!validation.ok) {
      detail = 'Python 蜘蛛 · 校验未通过：${validation.error}';
    }
    final entry = SourceEntry(
      id: id,
      name: name.trim().isEmpty ? fileName : name.trim(),
      kind: SourceKind.pyImport,
      address: fileName,
      detail: detail,
      extra: {
        'path': file.path,
        'ext': '',
        'contentType': effectiveType.key,
        if (contentType == ContentType.mixed) 'typeDetected': true,
        if (oneClick) 'oneClick': true,
        'downloadPath': ?downloadPath,
      },
    );
    _custom = [..._custom, entry];
    _registerCustomSites();
    await _persist();
    _triggerCategoryExtraction(entry.id);
    return entry;
  }

  /// 模块包 py 源登记（换底段3 R23）：与 [addPyImport] 的区别
  /// 是 id 由调用方钉死（模块 module.json 的源文件 stem 加
  /// `seed_` 前缀，如 seed_missav——演员库 py 桥按这个 id 找
  /// 站）、同 id 重登先摘旧行再落新行（模块升级即覆盖），且
  /// 行上带 moduleManaged 标记与所属模块包 id，卸载模块时按
  /// 标记成批摘除。源文件落 imported_py/module_<id>.py，覆
  /// 盖写（模块目录才是源文件的正本，这里是运行时副本）。
  Future<SourceEntry> addModulePyImport({
    required String id,
    required String name,
    required String source,
    required String modulePluginId,
    String homeUrl = '',
    ContentType contentType = ContentType.video,
  }) async {
    await load();
    final text = source.trim();
    if (text.isEmpty) {
      throw StateError('蜘蛛源码不能为空');
    }
    if (customById(id) != null) {
      await removeCustom(id);
    }
    final directory = await getApplicationSupportDirectory();
    final dir = Directory('${directory.path}/imported_py');
    if (!await dir.exists()) await dir.create(recursive: true);
    final fileName = 'module_${_sanitizeFileBase(id)}.py';
    final file = File('${dir.path}/$fileName');
    await file.writeAsString(text);
    final effectiveType = detectPyContentType(text) ?? contentType;
    var detail = 'Python 蜘蛛 · 模块「$modulePluginId」供给';
    final validation = await PyBridge.validate(text);
    if (validation == null) {
      detail = 'Python 蜘蛛 · 已导入，当前安装包无 Python 桥，暂不可播放';
    } else if (!validation.ok) {
      detail = 'Python 蜘蛛 · 校验未通过：${validation.error}';
    }
    final entry = SourceEntry(
      id: id,
      name: name.trim().isEmpty ? fileName : name.trim(),
      kind: SourceKind.pyImport,
      address: fileName,
      detail: detail,
      extra: {
        'path': file.path,
        'ext': '',
        'contentType': effectiveType.key,
        'moduleManaged': true,
        'modulePluginId': modulePluginId,
        if (homeUrl.isNotEmpty) 'homeUrl': homeUrl,
      },
    );
    _custom = [..._custom, entry];
    _registerCustomSites();
    await _persist();
    _triggerCategoryExtraction(entry.id);
    return entry;
  }

  /// 摘除某模块包登记的全部源行（模块卸载时调）：按
  /// modulePluginId 标记成批摘，逐行走 [removeCustom] 的
  /// 文件清理口径。回实际摘掉的行数。
  Future<int> removeModuleSources(String modulePluginId) async {
    await load();
    final ids = [
      for (final entry in _custom)
        if (entry.extra['modulePluginId'] == modulePluginId) entry.id,
    ];
    for (final id in ids) {
      await removeCustom(id);
    }
    return ids.length;
  }

  /// 换域名重生成用的就地更新：只改 py 站，不新建站。
  /// 先校验源码再覆写原文件：校验不过时原文件与登记一字不动；
  /// 校验过（或当前包无桥时）才覆写 extra['path'] 指向的文件，
  /// 并把新下载路径、模板代号、新域名记进 extra。
  /// 站号（entry.id）不变，故本地库里该站的新旧数据天然共用
  /// 同一个站身份（py 站按登记编号归一），不重复建站。
  Future<SourceEntry> updatePyImportContent({
    required String id,
    required String source,
    String? downloadPath,
    String? templateCode,
    String? siteOrigin,
  }) async {
    await load();
    final index = _custom.indexWhere((entry) => entry.id == id);
    if (index < 0) {
      throw StateError('找不到要更新的站点');
    }
    final old = _custom[index];
    if (old.kind != SourceKind.pyImport) {
      throw StateError('只有 py 站能就地更新');
    }
    final text = source.trim();
    if (text.isEmpty) {
      throw StateError('蜘蛛源码不能为空');
    }
    final path = old.extra['path'];
    if (path is! String || path.isEmpty) {
      throw StateError('该站没有已导入的 py 文件路径，无法就地更新');
    }
    var detail = 'Python 蜘蛛 · 已导入';
    final validation = await PyBridge.validate(text);
    if (validation == null) {
      detail = 'Python 蜘蛛 · 已导入，当前安装包无 Python 桥，暂不可播放';
    } else if (!validation.ok) {
      throw StateError('新源码校验未通过：${validation.error}，旧站未动');
    }
    await File(path).writeAsString(text);
    final extra = Map<String, Object?>.from(old.extra);
    final wasAuto = old.extra['typeDetected'] == true;
    if (old.contentType == ContentType.mixed || wasAuto) {
      final detected = detectPyContentType(text);
      if (detected != null) {
        extra['contentType'] = detected.key;
      }
      extra['typeDetected'] = true;
    }
    if (downloadPath != null) {
      extra['downloadPath'] = downloadPath;
    }
    if (templateCode != null) {
      extra['templateCode'] = templateCode;
    }
    if (siteOrigin != null) {
      extra['siteOrigin'] = siteOrigin;
    }
    final updated = SourceEntry(
      id: old.id,
      name: old.name,
      kind: old.kind,
      address: old.address,
      detail: detail,
      extra: extra,
    );
    _custom = [
      for (var i = 0; i < _custom.length; i++)
        if (i == index) updated else _custom[i],
    ];
    _registerCustomSites();
    await _persist();
    _triggerCategoryExtraction(id);
    return updated;
  }

  Future<SourceEntry> addJarImport(
    String name,
    String jarUrl,
    String className,
    String md5,
    String ext, {
    ContentType contentType = ContentType.mixed,
  }) async {
    await load();
    final url = jarUrl.trim();
    if (!url.toLowerCase().startsWith('http')) {
      throw StateError('jar 地址需要以 http 开头');
    }
    if (!JarBridge.supported) {
      throw StateError('jar 桥仅支持 Android，当前平台无法导入 jar 站点');
    }
    final configId = customIdForUrl(url);
    var resolvedClass = className.trim();
    if (resolvedClass.isEmpty) {
      final jarPath = await JarBridge.ensureJarPath(
        configId: configId,
        url: url,
        md5: md5.trim(),
      );
      final classes = await JarBridge.enumerate(jarPath);
      JarClassInfo? first;
      for (final candidate in classes) {
        if (candidate.instantiable) {
          first = candidate;
          break;
        }
      }
      if (first == null) {
        throw StateError('jar 里没有可实例化的 Spider 类，请手动填类名');
      }
      resolvedClass = first.className;
    }
    final id = _nextImportId();
    final entry = SourceEntry(
      id: id,
      name: name.trim().isEmpty ? resolvedClass.split('.').last : name.trim(),
      kind: SourceKind.jarImport,
      address: url,
      detail: 'Jar 蜘蛛 · $resolvedClass',
      extra: {
        'configId': configId,
        'className': resolvedClass,
        'jarUrl': url,
        'md5': md5.trim(),
        'ext': ext.trim(),
        'contentType': contentType.key,
      },
    );
    _custom = [..._custom, entry];
    _registerCustomSites();
    await _persist();
    _triggerCategoryExtraction(entry.id);
    return entry;
  }

  /// 市场 jar 包的本地文件登记路（jar 分发补齐批）：包内 jar 载荷
  /// 已由市场层落盘成本地文件，这里只按本地路径登记——与
  /// [addJarImport] 的远程地址形态是两个入口：远程那条的 http
  /// 开头硬性口径不动，本地这条要求文件实存、类名必填（市场 jar
  /// 行在格式层已钉死 className 必填，不走枚举猜类）。登记行与
  /// 手动导入站同形（configId/className/jarUrl/md5/ext），取数走
  /// 同一 JarSiteContentClient：jarUrl 是本地路径时原生 ensureJar
  /// 按本地文件拷贝落盘（与内置站 asset 落盘后同一条路）。
  /// configId 按 jar 的 md5 派生：51 个市场包共用同一份 jar 时
  /// 原生侧只落一份；[pluginId] 非空时打市场分发标记，重装同包
  /// 先按（pluginId＋className）摘旧行防重复建站，卸载时按标记
  /// 成批摘除（见 [removeFxpJarSources]）。
  Future<SourceEntry> addJarImportFromFile(
    String name, {
    required String filePath,
    required String className,
    required String md5,
    String ext = '',
    ContentType contentType = ContentType.mixed,
    String? pluginId,
  }) async {
    await load();
    final path = filePath.trim();
    if (path.isEmpty || !await File(path).exists()) {
      throw StateError('jar 文件不存在，无法登记');
    }
    if (!JarBridge.supported) {
      throw StateError('jar 桥仅支持 Android，当前平台无法导入 jar 站点');
    }
    final resolvedClass = className.trim();
    if (resolvedClass.isEmpty) {
      throw StateError('jar 站点缺少类名，无法登记');
    }
    final jarMd5 = md5.trim().toLowerCase();
    final configId =
        jarMd5.isNotEmpty ? 'fxpjar_$jarMd5' : customIdForUrl(path);
    if (pluginId != null) {
      final stale = [
        for (final entry in _custom)
          if (entry.kind == SourceKind.jarImport &&
              entry.extra['fxpPluginId'] == pluginId &&
              entry.extra['className'] == resolvedClass)
            entry.id,
      ];
      for (final id in stale) {
        await removeCustom(id);
      }
    }
    final id = _nextImportId();
    final entry = SourceEntry(
      id: id,
      name: name.trim().isEmpty ? resolvedClass.split('.').last : name.trim(),
      kind: SourceKind.jarImport,
      address: path,
      detail: 'Jar 蜘蛛 · $resolvedClass',
      extra: {
        'configId': configId,
        'className': resolvedClass,
        'jarUrl': path,
        'md5': jarMd5,
        'ext': ext.trim(),
        'contentType': contentType.key,
        'fxpPluginId': ?pluginId,
        'jarFilePath': path,
      },
    );
    _custom = [..._custom, entry];
    _registerCustomSites();
    await _persist();
    _triggerCategoryExtraction(entry.id);
    return entry;
  }

  /// 摘除某市场包登记的全部 jar 站行（市场卸载时调）：按
  /// fxpPluginId 标记成批摘，逐行走 [removeCustom] 口径；落盘
  /// jar 按 md5 去重多包共享，摘完后没有别的登记行再引用的
  /// 文件才真删。回实际摘掉的行数。
  Future<int> removeFxpJarSources(String pluginId) async {
    await load();
    final targets = [
      for (final entry in _custom)
        if (entry.kind == SourceKind.jarImport &&
            entry.extra['fxpPluginId'] == pluginId)
          entry,
    ];
    if (targets.isEmpty) return 0;
    final paths = <String>{};
    for (final entry in targets) {
      final path = entry.extra['jarFilePath'];
      if (path is String && path.isNotEmpty) paths.add(path);
    }
    for (final entry in targets) {
      await removeCustom(entry.id);
    }
    for (final path in paths) {
      final stillUsed = _custom.any(
        (entry) => entry.extra['jarFilePath'] == path,
      );
      if (!stillUsed) await _deleteQuietly(path);
    }
    return targets.length;
  }

  Future<SourceEntry> addXbpqImport(
    String name,
    String ruleJson, {
    ContentType contentType = ContentType.mixed,
  }) async {
    await load();
    final text = ruleJson.trim();
    if (text.isEmpty) {
      throw StateError('XBPQ 规则 JSON 不能为空');
    }
    final decoded = jsonDecode(text);
    if (decoded is! Map<String, dynamic>) {
      throw StateError('XBPQ 规则必须是单个 JSON 对象');
    }
    final rule = XbpqRule(decoded);
    if (rule.base.isEmpty && rule.cateUrl.isEmpty) {
      throw StateError('XBPQ 规则缺少主页地址与分类地址，无法使用');
    }
    final id = _nextImportId();
    final directory = await getApplicationSupportDirectory();
    final dir = Directory('${directory.path}/imported_xbpq');
    if (!await dir.exists()) await dir.create(recursive: true);
    final file = File('${dir.path}/$id.json');
    await file.writeAsString(text);
    final entry = SourceEntry(
      id: id,
      name: name.trim().isEmpty ? '$id.json' : name.trim(),
      kind: SourceKind.xbpqImport,
      address: '$id.json',
      detail: 'XBPQ 规则 · 已导入',
      extra: {'path': file.path, 'contentType': contentType.key},
    );
    _custom = [..._custom, entry];
    _registerCustomSites();
    await _persist();
    _triggerCategoryExtraction(entry.id);
    return entry;
  }

  /// 本地 HTML 站源：树里没有 HTML 解析器，也没有“本地文件当站首页”
  /// 的现成能力（WebView 只在 web_page_fetch 里离屏取远程页，从没
  /// 读过本地文件），所以最小可用版只做两件事：文件存进
  /// imported_html，登记一条本地网页条目，站源管理里点“打开”用
  /// 应用内浏览器看原文。不解析成站、不进影视区、不提供分类与播放。
  Future<SourceEntry> addHtmlImport(
    String name,
    String htmlText, {
    String? fileBaseName,
  }) async {
    await load();
    final text = htmlText.trim();
    if (text.isEmpty) {
      throw StateError('HTML 文件内容为空');
    }
    final id = _nextImportId();
    final directory = await getApplicationSupportDirectory();
    final dir = Directory('${directory.path}/imported_html');
    if (!await dir.exists()) await dir.create(recursive: true);
    var base = _sanitizeFileBase(fileBaseName ?? id);
    var fileName = '$base.html';
    var counter = 2;
    while (await File('${dir.path}/$fileName').exists()) {
      fileName = '${base}_$counter.html';
      counter++;
    }
    final file = File('${dir.path}/$fileName');
    await file.writeAsString(text);
    final entry = SourceEntry(
      id: id,
      name: name.trim().isEmpty ? fileName : name.trim(),
      kind: SourceKind.htmlImport,
      address: fileName,
      detail: '本地网页 · 已保存，点“打开”在应用内查看',
      extra: {'path': file.path, 'contentType': 'mixed'},
    );
    _custom = [..._custom, entry];
    _registerCustomSites();
    await _persist();
    return entry;
  }

  Future<List<SourceEntry>> addLegadoImport(
    String jsonText, {
    ContentType contentType = ContentType.mixed,
  }) async {
    await load();
    final decoded = jsonDecode(jsonText.trim());
    final raws = <Map<String, dynamic>>[];
    if (decoded is Map<String, dynamic>) {
      raws.add(decoded);
    } else if (decoded is List) {
      for (final item in decoded) {
        if (item is Map<String, dynamic>) raws.add(item);
      }
    } else {
      throw StateError('阅读书源 JSON 必须是对象或对象数组');
    }
    final entries = <SourceEntry>[];
    final directory = await getApplicationSupportDirectory();
    final dir = Directory('${directory.path}/imported_legado');
    if (!await dir.exists()) await dir.create(recursive: true);
    for (final raw in raws) {
      final source = LegadoSource(raw);
      if (source.name.isEmpty || source.url.isEmpty) continue;
      final type = contentType == ContentType.mixed
          ? contentTypeForLegadoSource(source)
          : contentType;
      final id = _nextImportId('${entries.length}');
      final file = File('${dir.path}/$id.json');
      await file.writeAsString(jsonEncode(raw));
      entries.add(
        SourceEntry(
          id: id,
          name: source.name,
          kind: SourceKind.legadoImport,
          address: source.url,
          detail: '阅读书源 · 已导入',
          extra: {
            'path': file.path,
            'contentType': type.key,
            'hasExplore': source.exploreUrl.trim().isNotEmpty,
          },
        ),
      );
    }
    if (entries.isEmpty) {
      throw StateError('没有可用的书源：每条须含书源名与书源地址');
    }
    _custom = [..._custom, ...entries];
    _registerCustomSites();
    await _persist();
    for (final entry in entries) {
      _triggerCategoryExtraction(entry.id);
    }
    return entries;
  }

  Future<List<SourceEntry>> addLegadoRemote(String url) async {
    final trimmed = url.trim();
    if (!trimmed.toLowerCase().startsWith('http')) {
      throw StateError('远程书源地址需要以 http 开头');
    }
    final response = await http
        .get(Uri.parse(trimmed))
        .timeout(const Duration(seconds: 20));
    if (response.statusCode != 200) {
      throw StateError('HTTP ${response.statusCode}');
    }
    return addLegadoImport(
      utf8.decode(response.bodyBytes, allowMalformed: true),
    );
  }

  /// 插件站对账：按插件仓库的已装清单，把 _custom 里的 idjPlugin
  /// 行增/改/删并重新登记。装/卸/启停后由 IdjPluginStore 的
  /// onInstalledChanged 回调触发（main.dart 接线）；load 末尾也调
  /// 一次兜底。整体 fail-soft：仓库读失败不动现有行。
  /// 只登记能当站点用的类型：video / shortdrama（走 home/category/
  /// detail/play 全链）；comic（走 pages）与 live 本批未接内容链，
  /// 装得上、市场里可见，但不登记成假站。
  Future<void> syncIdjPluginSites() async {
    try {
      await load();
      final installed = await idjStore.listInstalled();
      final wanted = <String, SourceEntry>{};
      for (final plugin in installed) {
        if (plugin.damaged || !plugin.entry.enabled) continue;
        final manifest = plugin.manifest;
        if (manifest == null) continue;
        if (manifest.type != 'video' && manifest.type != 'shortdrama') {
          continue;
        }
        final siteKey = plugin.entry.siteKey;
        if (siteKey.isEmpty) continue;
        wanted[siteKey] = SourceEntry(
          id: siteKey,
          name: manifest.name,
          kind: SourceKind.idjPlugin,
          enabled: true,
          extra: {
            'pluginId': manifest.id,
            'contentType': 'video',
            'adult': manifest.adult,
            'pluginVersion': manifest.version,
          },
        );
      }
      final oldPlugins = <String, SourceEntry>{
        for (final entry in _custom)
          if (entry.kind == SourceKind.idjPlugin) entry.id: entry,
      };
      var changed = oldPlugins.length != wanted.length;
      if (!changed) {
        for (final item in wanted.entries) {
          final old = oldPlugins[item.key];
          if (old == null ||
              old.name != item.value.name ||
              old.extra['pluginId'] != item.value.extra['pluginId'] ||
              old.extra['pluginVersion'] != item.value.extra['pluginVersion']) {
            changed = true;
            break;
          }
        }
      }
      if (!changed) return;
      _custom = [
        for (final entry in _custom)
          if (entry.kind != SourceKind.idjPlugin) entry,
        ...wanted.values,
      ];
      _registerCustomSites();
      await _persist();
    } catch (_) {
      // 对账失败不打断启动与选站；下次装/卸/启停会再触发。
    }
  }

  Future<void> removeCustom(String id) async {
    await load();
    final removed = customById(id);
    _custom = [
      for (final entry in _custom)
        if (entry.id != id && entry.extra['remoteConfigId'] != id) entry,
    ];
    if (removed?.extra['builtin'] == true) {
      // 内置 jar 站删后记墓碑，下次补齐不再复活；下载文件夹原文件不在此处处理。
      _deletedBuiltin.add(id);
    }
    final removedSeedId = removed?.extra['seedId'];
    if (removedSeedId is String && removedSeedId.isNotEmpty) {
      // 内置导入站删后记种子墓碑，下次补齐不再复活。
      _deletedSeeds.add(removedSeedId);
    }
    _registerCustomSites();
    await _persist();
    if (removed?.kind == SourceKind.pyImport) {
      final path = removed?.extra['path'] as String? ?? '';
      if (path.isNotEmpty) {
        await PyBridge.dispose(path);
        await _deleteQuietly(path);
      }
    }
    if (removed?.kind == SourceKind.htmlImport) {
      final path = removed?.extra['path'] as String? ?? '';
      if (path.isNotEmpty) {
        await _deleteQuietly(path);
      }
    }
    if (removed?.kind == SourceKind.jarImport) {
      unawaited(JarBridge.release(id));
    }
  }

  Future<void> setCustomEnabled(String id, bool enabled) async {
    await load();
    _custom = [
      for (final entry in _custom)
        if (entry.id == id) entry.copyWith(enabled: enabled) else entry,
    ];
    await _persist();
  }

  Future<void> setCustomContentType(String id, ContentType type) async {
    await load();
    _custom = [
      for (final entry in _custom)
        if (entry.id == id)
          SourceEntry(
            id: entry.id,
            name: entry.name,
            kind: entry.kind,
            address: entry.address,
            detail: entry.detail,
            enabled: entry.enabled,
            extra: {...entry.extra, 'contentType': type.key}
              ..remove('typeDetected'),
          )
        else
          entry,
    ];
    await _persist();
  }

  /// 归一键反查原站客户端：本地库播放现取地址时用。
  /// 先按登记条目（内置/采集/书源）的归一键匹配，再按内置剧站匹配；
  /// 找不到或原站不可用时回 null（播放保持旧报错）。
  Future<DramaSiteContentClient?> _liveClientForCanonicalKey(String key) async {
    await load();
    for (final entry in custom) {
      if (!entry.enabled) continue;
      final entryKey = canonicalSiteKey(
        siteId: entry.id,
        address: entry.address,
        addressIsSiteAddress: addressIsSiteAddressForKind(entry.kind.name),
      );
      if (entryKey == key) return clientFor(entry.id);
    }
    for (final site in allDramaSites) {
      if (canonicalSiteKey(siteId: site.id) != key) continue;
      if (!isBuiltinEnabled(site.id)) continue;
      final client = dramaSiteContentClient(site.id);
      if (client != null) return client;
    }
    return null;
  }

  /// 全树唯一的站点客户端出口（魔蚁同步批 A3 打点落点）：拿到
  /// 客户端后统一包一层 [SiteHealthTrackingClient]，详情 / 搜索 /
  /// 播放（取流）的最终成败在这里记一次。包装透明：返回值、异常、
  /// LocalProxyCapable 语义都原样透传。本类内部的递归调用也走这
  /// 个出口，一并打点。
  Future<DramaSiteContentClient?> clientFor(String siteId) async {
    final client = await _clientForRaw(siteId);
    if (client == null) return null;
    if (client is SiteHealthTrackingClient) return client;
    return SiteHealthTrackingClient(siteId: siteId, inner: client);
  }

  Future<DramaSiteContentClient?> _clientForRaw(String siteId) async {
    if (siteId.startsWith(hikerSiteIdPrefix)) {
      // 海阔规则站原生化（零回落）：hiker:<规则id> 走海阔壳原生
      // 客户端——分类/列表/搜索/详情/播放全走壳面，选站路径
      // 不再开规则自带运行页。站已不在海阔仓库里时回 null。
      return haikuoClientForSiteId(siteId);
    }
    if (siteId.startsWith('cloud:')) {
      // 网盘当站：cloud:<网盘id> 走网盘内容客户端（与
      // dramaSiteContentClient 工厂同一条分支，两处解析一致）。
      return CloudDriveContentClient(
        providerId: siteId.substring('cloud:'.length),
      );
    }
    if (siteId.startsWith('localdb:')) {
      // 本地库入口按归一键读库：同一站点的多入口（内置、采集、
      // 书源）读同一批记录；localdb: 后已是归一键时直接透传
      // （搜索分组就是按记录的归一键建组的）。
      final raw = siteId.substring('localdb:'.length);
      await load();
      final custom = customById(raw);
      final dbSiteId = canonicalSiteKey(
        siteId: raw,
        address: custom?.address ?? '',
        addressIsSiteAddress:
            custom != null && addressIsSiteAddressForKind(custom.kind.name),
      );
      return LocalDbContentClient(
        dbSiteId: dbSiteId,
        dbSink: HiveM3uExportDb.instance,
        // 播放自动爬取：库里只有浏览存下的元数据、没有地址时，
        // 现取原站地址并回写进库。
        liveResolver: (videoId) async {
          final live = custom != null
              ? await clientFor(raw)
              : await _liveClientForCanonicalKey(dbSiteId);
          if (live == null) return null;
          try {
            final detail = await live.detail(videoId);
            if (detail.episodes.isEmpty) return null;
            return await live.playSource(detail.episodes.first);
          } catch (_) {
            return null;
          }
        },
      );
    }
    await load();
    var custom = customById(siteId);
    if (custom != null) {
      if (!custom.enabled) return null;
      if (custom.kind == SourceKind.customMaccms) {
        return MaccmsContentClient(siteId, custom.address);
      }
      if (custom.kind == SourceKind.pyImport) {
        final path = custom.extra['path'] as String? ?? '';
        if (path.isEmpty) return null;
        return PySiteContentClient(
          path,
          ext: custom.extra['ext'] as String? ?? '',
        );
      }
      if (custom.kind == SourceKind.jsImport) {
        final path = custom.extra['path'] as String? ?? '';
        if (path.isEmpty) return null;
        final file = File(path);
        if (!await file.exists()) return null;
        return JsSiteContentClient(await file.readAsString());
      }
      if (custom.kind == SourceKind.legadoImport) {
        final path = custom.extra['path'] as String? ?? '';
        if (path.isEmpty) return null;
        final file = File(path);
        if (!await file.exists()) return null;
        final decoded = jsonDecode(await file.readAsString());
        if (decoded is! Map<String, dynamic>) return null;
        return LegadoContentClient(siteId, LegadoSource(decoded));
      }
      if (custom.kind == SourceKind.xbpqImport) {
        final path = custom.extra['path'] as String? ?? '';
        if (path.isEmpty) return null;
        final file = File(path);
        if (!await file.exists()) return null;
        final decoded = jsonDecode(await file.readAsString());
        if (decoded is! Map<String, dynamic>) return null;
        return XbpqContentClient(siteId, decoded);
      }
      if (custom.kind == SourceKind.idjPlugin) {
        final pluginId = custom.extra['pluginId'] as String? ?? '';
        if (pluginId.isEmpty) return null;
        return IdjSiteContentClient(pluginId: pluginId, store: idjStore);
      }
      if (custom.kind == SourceKind.jarImport) {
        final className = custom.extra['className'] as String? ?? '';
        var jarUrl = custom.extra['jarUrl'] as String? ?? '';
        final configId = custom.extra['configId'] as String? ?? '';
        if (className.isEmpty || jarUrl.isEmpty || configId.isEmpty) {
          return null;
        }
        if (jarUrl.startsWith('asset:')) {
          // 内置 jar 站：asset 不是文件路径，播放时现拷到应用目录再走本地路径。
          jarUrl = await JarBridge.resolveBuiltinJarAsset(
            assetPath: jarUrl.substring('asset:'.length),
            configId: configId,
            md5: custom.extra['md5'] as String? ?? '',
          );
        }
        var ext = custom.extra['ext'] as String? ?? '';
        final extPath = custom.extra['extPath'] as String? ?? '';
        if (ext.isEmpty && extPath.isNotEmpty) {
          // 站点库 jar 行的大 ext 只存文件路径，取数时现读该文件
          // 作 ext（替代原 youtubeConfig 现读 asset 的路）。
          try {
            ext = await File(extPath).readAsString();
          } catch (_) {}
        }
        if (custom.extra['youtubeConfig'] == true) {
          // YouTube 站的 ext 是 84KB 的 youtube3.json，使用时现取，不进登记表。
          try {
            ext = await rootBundle.loadString(youtubeConfigAsset);
          } catch (_) {}
        }
        return JarSiteContentClient(
          JarSiteSpec(
            siteId: custom.id,
            configId: configId,
            name: custom.name,
            className: className,
            jarUrl: jarUrl,
            jarMd5: custom.extra['md5'] as String? ?? '',
            ext: ext,
          ),
        );
      }
      return null;
    }
    if (!isBuiltinEnabled(siteId)) return null;
    // 工厂回落直通（激活门禁已摘除，见 hasDramaContentClient）。
    final dartClient = dramaSiteContentClient(siteId);
    if (dartClient != null) return dartClient;
    // 短剧区裸站 id 的通用兜底：Dart/核心里没有的站，按种子 py /
    // jar 内置条目取客户端（backingEntryForDramaSite）。只补原来
    // 回 null 的站，已有客户端的站行为不变；hddj（只剩 jar 版）与
    // 种子 py 短剧站（ai2026/ai4k/aidj/aiduanju/aimove/aisxpc、
    // aihi/aipornx）走这条路进短剧区。
    final backing = backingEntryForDramaSite(siteId);
    if (backing != null) return clientFor(backing.id);
    return null;
  }

  Future<String?> checkSite(String siteId) async {
    final client = await clientFor(siteId);
    if (client == null) return '该站源当前不可用';
    try {
      final categories = await client.categories().timeout(
        const Duration(seconds: 20),
      );
      final categoryId = categories.isEmpty ? 'all' : categories.first.id;
      final page = await client
          .catalog(categoryId, 1)
          .timeout(const Duration(seconds: 20));
      if (page.items.isEmpty) return '分类或列表为空';
      return null;
    } catch (e) {
      return e.toString();
    }
  }
}
