import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:http/http.dart' as http;
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../actress/actress_db_market.dart';
import '../../actress/actress_db_package.dart';
import '../../actress/index_data_store.dart';
import '../../actress/jav_code_meta.dart';
import '../../actress/whos_json_index.dart';
import '../ds_app_installer.dart';
import '../ds_market.dart';
import '../ds_resource_packs.dart';
import '../idj_plugin_store.dart';
import '../jar_bridge.dart';
import '../live_subscriptions.dart';
import '../source_registry.dart';
import 'fxp_package.dart';
import 'module_install.dart';

/// 插件市场（鸿蒙口径的市场界面 + 凡人自己的落地方式）。
///
/// 市场索引只有一个来源：凡人/火蚁共用的 apk 插件仓库
/// `fanren-apk-plugins`，条目是 FXPK（fxp1）包或 `.idjplugin` 文本包。
/// 安装不另起运行时——把包里的载荷翻译成本树已有的东西：
///
/// - py 载荷（`assets/stations/py/*.py`）→ [SourceRegistry.addPyImport]，
///   装完即进站点列表，直接能选源、能播放（Python 桥在本包内已具备）。
/// - jar 载荷（jarImport 站行）→ 载荷按 md5 去重落盘 +
///   [SourceRegistry.addJarImportFromFile] 本地登记，装完走现成
///   JarBridge 运行时（仅 Android，非安卓平台条目级判红）。
/// - `.idjplugin`（JSON 脚本包）→ idj 插件仓库，装完由 idj 运行时接管。
/// - 直播/模块载荷各有消费链（直播订阅落盘 / 模块消费链）；没有
///   对应消费端的形态安装时如实报「本机不支持」，绝不装完假活。
///
/// 索引缓存落 SharedPreferences，断网时用上一次的；下载按条目 sha256
/// 校验，哈希不符拒装（损坏包不落盘）。

/// 市场索引地址（单一来源，与插件仓库同仓）。
const String kPluginMarketIndexUrl =
    'https://raw.githubusercontent.com/hoyittvggfh45/fanren-apk-plugins/main/index.json';

/// GitHub 加速前缀候选：直连失败按顺序重试（与市场同口径）。
const List<String> kPluginMarketProxies = <String>[
  'https://gh-proxy.com/',
  'https://gh-proxy.playdreamer.cn/',
];

/// 市场里的一个插件条目。
class MarketPluginEntry {
  const MarketPluginEntry({
    required this.pluginId,
    required this.name,
    required this.version,
    required this.url,
    required this.format,
    required this.sha256,
    required this.size,
    required this.stations,
    required this.category,
    required this.updatedAt,
    this.dsType = '',
    this.md5 = '',
    this.pkg,
    this.delisted = false,
    this.platforms = const [],
    this.abis = const [],
  });

  final String pluginId;
  final String name;
  final String version;
  final String url;
  final String format;
  final String sha256;
  final int size;
  final int stations;

  /// 仓库分类（影视 / 直播 / 听书 / 短剧 / 模块 / idj / app / env …）。
  final String category;
  final String updatedAt;

  /// DS 形态条目的原始 type（apk/import/server/source/live）；
  /// fxp1 条目为空。兼容判定见 [dsCompatFor]。
  final String dsType;

  /// DS 形态条目的登记 md5（fxp1 条目走 [sha256]，此项为空）。
  final String md5;

  /// DS apk 条目声明的安卓包名（只登记，不感知已装状态）。
  final String? pkg;

  /// 下架标记：解析保留、列表不摆（与兼容红绿点是两回事）。
  final bool delisted;

  /// DS 形态条目声明的适用平台（如 ['android'] / ['win32']；
  /// 四壳统一设备门用，见 [unsupportedReason]）。fxp1 条目无此
  /// 字段、恒空。
  final List<String> platforms;

  /// DS 形态条目声明的 CPU 架构（如 ['arm64-v8a'] /
  /// ['armeabi-v7a']；四壳统一设备门用）。未声明恒空 = 不挑。
  final List<String> abis;

  /// FXPK 二进制包（市场里的 `.exe` 分发名）。
  bool get isFxp => format == 'fxp1' || url.endsWith('.exe');

  /// DS 形态条目（DS 市场登记格式：id + md5 + type，与 fxp1
  /// 两套格式混排在同一索引里，见 ds_market.dart）。
  bool get isDs => !isFxp && dsType.isNotEmpty || !isFxp && md5.isNotEmpty;

  /// 文本插件包（`.idjplugin`）。
  bool get isIdj => !isFxp && !isDs;

  /// jar 站包（51 条同构：pluginId 形如 `com.fanren.plugin.jar.*`，
  /// 包内恰一个 jar 载荷 + jarImport 站行）。索引行没有站行明细，
  /// 条目级只能凭这个登记形态识别——包内行形态的最终把关在
  /// 格式层 parseFxpPackage 与分发层（见 _installFxpPackage）。
  bool get isJarPackage => isFxp && pluginId.contains('.jar.');

  /// data 标准件（女优库数据库/索引数据包）：只走专用路。
  bool get isDataPackage =>
      pluginId == ActressDbPackage.packageId ||
      pluginId == ActressIndexDataStore.packageId;

  /// 本树能不能真的用上（统一市场规格：全列 + 红绿点，红点
  /// 逐条带中文原因，见 [unsupportedReason]）。
  bool get installable => unsupportedReason.isEmpty;

  /// 给人看的不支持原因（可装的条目返回空串）。这是全市场
  /// 唯一的兼容把关口：解析层一律收条目（不静默丢），能不能
  /// 装只在这里判，判红必给中文原因。
  String get unsupportedReason {
    if (isDs) {
      // 形态判定（env 规则 + dsCompatFor）先出基础结论；基础结论
      // 判绿的再过设备门（平台 → 架构，四壳统一判定，与鸿蒙影视/
      // 鸿蒙同口径）。旧口径完全不看 platforms/abis：现行索引里
      // win32 独占与 32 位独占条目恰好全被形态门挡下、没出过假
      // 绿，但登记一变（win32 独占的 apk 条目上架）就会漏绿，
      // 故把设备门补在判绿出口，红点原因仍以形态判定为准。
      final base = category == 'env'
          ? '运行时组件，靠 DS 的服务宿主运行，凡人暂不支持'
          : dsCompatFor(id: pluginId, type: dsType).reason;
      if (base.isNotEmpty) return base;
      if (platforms.isNotEmpty && !platforms.contains('android')) {
        return '这是 Windows 专用的插件，安卓上装不了';
      }
      if (abis.isNotEmpty && !abis.contains('arm64-v8a')) {
        return '这是给 32 位设备用的插件，凡人只支持 64 位设备，装不了';
      }
      return '';
    }
    if (isIdj) return '';
    if (isDataPackage) return '';
    // jar 站包：消费端是 JarBridge（仅 Android）。非安卓平台在
    // 条目级就判红给原因，不许挂绿点让人下载完才在分发层失败
    // （判定改真：绿点 = 本机真有消费端）。
    if (isJarPackage && !JarBridge.supported) {
      return 'jar 站点要靠安卓的 jar 运行时，本机平台装不了';
    }
    return switch (category) {
      '影视' || '听书' || '短剧' || '小说' || '漫画' => '',
      // 直播包：包内 m3u 行走直播订阅落盘（见 _installFxpPackage）。
      '直播' => '',
      // 模块包（演员库/海阔）：module 载荷走模块消费链
      // （module_install.dart），白名单在格式层已核。
      'app' || '模块' => '',
      '数据' || '数据库' => '这个数据包本机没有对应的读取端，装上也用不了',
      'env' => '这是运行时组件包，不是站点插件',
      _ => '这类插件本版没有对应的运行入口',
    };
  }

  /// 转 DS 点装通道的条目形态（isDs 且绿点时用）。
  DsMarketEntry toDsEntry(Uri base) {
    final verdict = dsCompatFor(id: pluginId, type: dsType);
    return DsMarketEntry(
      id: pluginId,
      name: name,
      version: version,
      url: base.resolve(url),
      md5: md5,
      type: dsType,
      size: size,
      pkg: pkg,
      delisted: delisted,
      compat: verdict.compat,
      blockReason: verdict.reason,
    );
  }

  /// 解析一条索引行（统一市场规格：一律收，不静默丢）：fxp1
  /// 形态（pluginId）与 DS 形态（id + type + md5）都收；只有
  /// 连 id 与下载地址都缺的行才回 null（无从列起）。能不能
  /// 装由 [unsupportedReason] 一处把关，不在解析层藏条目。
  static MarketPluginEntry? fromJson(Map<String, dynamic> raw) {
    final id = '${raw['pluginId'] ?? raw['id'] ?? ''}'.trim();
    final url = '${raw['url'] ?? ''}'.trim();
    if (id.isEmpty && url.isEmpty) return null;
    final pkg = '${raw['pkg'] ?? ''}'.trim();
    return MarketPluginEntry(
      pluginId: id,
      name: '${raw['name'] ?? id}'.trim(),
      version: '${raw['version'] ?? ''}'.trim(),
      url: url,
      format: '${raw['format'] ?? ''}'.trim(),
      sha256: '${raw['sha256'] ?? ''}'.trim().toLowerCase(),
      size: raw['size'] is num ? (raw['size'] as num).toInt() : 0,
      stations: raw['stations'] is num ? (raw['stations'] as num).toInt() : 0,
      category: '${raw['category'] ?? ''}'.trim(),
      updatedAt: '${raw['updatedAt'] ?? ''}'.trim(),
      dsType: '${raw['type'] ?? ''}'.trim(),
      md5: '${raw['md5'] ?? ''}'.trim().toLowerCase(),
      pkg: pkg.isEmpty ? null : pkg,
      delisted: raw['delisted'] == true,
      platforms: <String>[
        if (raw['platforms'] is List)
          for (final p in raw['platforms'] as List) '$p'.trim(),
      ],
      abis: <String>[
        if (raw['abis'] is List)
          for (final a in raw['abis'] as List) '$a'.trim(),
      ],
    );
  }
}

/// 安装结果（界面据此给中文文案，不露技术原文）。
class MarketInstallOutcome {
  const MarketInstallOutcome({
    required this.ok,
    required this.message,
    this.addedSites = 0,
  });

  final bool ok;
  final String message;
  final int addedSites;
}

/// 安装进度回调：0..1 + 阶段文案。
typedef MarketProgress = void Function(double value, String label);

/// 市场数据层。
class PluginMarketStore {
  PluginMarketStore._();

  static final PluginMarketStore instance = PluginMarketStore._();

  static const String _cacheKey = 'fxp_market_cache_v1';
  static const String _installedKey = 'fxp_market_installed_v1';

  List<MarketPluginEntry> _entries = const <MarketPluginEntry>[];
  String _indexName = '';
  bool _loading = false;

  List<MarketPluginEntry> get entries => _entries;
  String get indexName => _indexName;
  bool get loading => _loading;

  Future<SharedPreferences> get _prefs => SharedPreferences.getInstance();

  /// 已装记录：pluginId → 装上的版本。
  Future<Map<String, String>> installedVersions() async {
    final prefs = await _prefs;
    final raw = prefs.getString(_installedKey);
    if (raw == null || raw.isEmpty) return <String, String>{};
    try {
      final decoded = jsonDecode(raw);
      if (decoded is Map) {
        return decoded.map((k, v) => MapEntry('$k', '$v'));
      }
    } catch (_) {
      // 记录损坏当没装过：界面会重新给「安装」，不会卡在假已装。
    }
    return <String, String>{};
  }

  Future<void> _writeInstalled(Map<String, String> value) async {
    final prefs = await _prefs;
    await prefs.setString(_installedKey, jsonEncode(value));
  }

  /// 读索引：优先缓存，[refresh] 时走网络；网络失败回退缓存。
  Future<List<MarketPluginEntry>> load({bool refresh = false}) async {
    if (_loading) return _entries;
    _loading = true;
    try {
      final prefs = await _prefs;
      if (!refresh) {
        final cached = prefs.getString(_cacheKey);
        if (cached != null && cached.isNotEmpty) {
          final parsed = _parseIndexText(cached);
          if (parsed != null) {
            _entries = parsed.plugins;
            _indexName = parsed.name;
            return _entries;
          }
        }
      }
      final text = await _fetchIndexText();
      if (text != null) {
        final parsed = _parseIndexText(text);
        if (parsed != null) {
          _entries = parsed.plugins;
          _indexName = parsed.name;
          await prefs.setString(_cacheKey, text);
          return _entries;
        }
      }
      final cached = prefs.getString(_cacheKey);
      if (cached != null && cached.isNotEmpty) {
        final parsed = _parseIndexText(cached);
        if (parsed != null) {
          _entries = parsed.plugins;
          _indexName = parsed.name;
          return _entries;
        }
      }
      return _entries;
    } finally {
      _loading = false;
    }
  }

  ({String name, List<MarketPluginEntry> plugins})? _parseIndexText(
    String text,
  ) {
    try {
      final decoded = jsonDecode(text);
      if (decoded is! Map) return null;
      final rows = decoded['plugins'];
      if (rows is! List) return null;
      final plugins = <MarketPluginEntry>[];
      for (final row in rows) {
        if (row is! Map) continue;
        final entry = MarketPluginEntry.fromJson(
          Map<String, dynamic>.from(row),
        );
        if (entry != null) plugins.add(entry);
      }
      return (name: '${decoded['name'] ?? '插件市场'}', plugins: plugins);
    } catch (_) {
      return null;
    }
  }

  Future<String?> _fetchIndexText() async {
    for (final url in <String>[
      kPluginMarketIndexUrl,
      for (final proxy in kPluginMarketProxies) '$proxy$kPluginMarketIndexUrl',
    ]) {
      try {
        final res = await http
            .get(Uri.parse(url))
            .timeout(const Duration(seconds: 20));
        if (res.statusCode == 200 && res.body.length > 64) return res.body;
      } catch (_) {
        // 换下一个前缀，直连失败才用加速。
      }
    }
    return null;
  }

  /// 安装一个条目：下载 → 校验 → 解包 → 按载荷类型落进本树。
  Future<MarketInstallOutcome> install(
    MarketPluginEntry entry, {
    MarketProgress? onProgress,
  }) async {
    final reason = entry.unsupportedReason;
    if (reason.isNotEmpty) {
      return MarketInstallOutcome(ok: false, message: reason);
    }
    // 数据库包走专用导入路（流式下载 + 后台导入任务，不经本
    // 方法的整包内存下载）：点装即转后台，进度去导入任务看。
    if (entry.pluginId == ActressDbPackage.packageId) {
      onProgress?.call(0.05, '正在转后台导入…');
      final started = await ActressDbMarketImport.start(entry: entry);
      return MarketInstallOutcome(
        ok: true,
        message: started ? '数据库已转后台导入，去「数据库管理」看导入进度' : '已有导入任务在跑，去「数据库管理」看导入进度',
      );
    }
    // DS 绿点条目：apk 走系统安装器、游戏资源包走解压落盘，
    // 两条通道都自带下载与 md5 校验，不经下面的整包下载。
    if (entry.isDs) {
      onProgress?.call(0.05, '正在准备…');
      return _installDsEntry(entry, onProgress: onProgress);
    }
    onProgress?.call(0.02, '正在连接插件源…');
    final bytes = await _download(entry, onProgress: onProgress);
    if (bytes == null) {
      return const MarketInstallOutcome(ok: false, message: '下载失败，检查网络后重试');
    }
    if (entry.sha256.isNotEmpty) {
      onProgress?.call(0.55, '正在校验文件…');
      final digest = sha256.convert(bytes).toString();
      if (digest != entry.sha256) {
        return const MarketInstallOutcome(ok: false, message: '文件校验没通过，已放弃安装');
      }
    } else if (entry.md5.isNotEmpty) {
      onProgress?.call(0.55, '正在校验文件…');
      if (md5.convert(bytes).toString() != entry.md5) {
        return const MarketInstallOutcome(ok: false, message: '文件校验没通过，已放弃安装');
      }
    }

    if (entry.isIdj) {
      onProgress?.call(0.65, '正在安装插件…');
      return _installIdjBytes(bytes, entry);
    }

    onProgress?.call(0.6, '正在解包…');
    final parsed = () {
      try {
        return parseFxpPackage(bytes);
      } catch (_) {
        return null;
      }
    }();
    if (parsed == null) {
      return const MarketInstallOutcome(ok: false, message: '这个包不是本机能识别的插件格式');
    }
    onProgress?.call(0.75, '正在释放文件…');
    return _installFxpPackage(
      parsed.manifest,
      parsed.files,
      entry,
      onProgress: onProgress,
    );
  }

  Future<List<int>?> _download(
    MarketPluginEntry entry, {
    MarketProgress? onProgress,
  }) async {
    final base = Uri.parse(kPluginMarketIndexUrl);
    final target = base.resolve(entry.url).toString();
    for (final url in <String>[
      target,
      for (final proxy in kPluginMarketProxies) '$proxy$target',
    ]) {
      try {
        onProgress?.call(0.1, '正在下载…');
        final res = await http
            .get(Uri.parse(url))
            .timeout(const Duration(seconds: 45));
        if (res.statusCode == 200 && res.bodyBytes.isNotEmpty) {
          onProgress?.call(0.5, '下载完成');
          return res.bodyBytes;
        }
      } catch (_) {
        // 换下一个前缀。
      }
    }
    return null;
  }

  /// 本地插件包字节直装（外部打开导入总闸 R12）：文件已经在
  /// 本机、不走下载——解析 FXPK 后按包内清单合成一条目，走与
  /// 市场点装同一条 [_installFxpPackage] 落账。不是 FXPK 包时
  /// [parseFxpPackage] 抛的中文 [FormatException] 原样上抛，
  /// 调用方（导入总闸）转成带原文件名的中文结果。
  Future<MarketInstallOutcome> installLocalPackageBytes(
    List<int> bytes, {
    required String fileName,
  }) async {
    final parsed = parseFxpPackage(bytes);
    final manifest = parsed.manifest;
    final entry = MarketPluginEntry(
      pluginId: manifest.pluginId,
      name: manifest.name.isEmpty ? fileName : manifest.name,
      version: manifest.version,
      url: '',
      format: 'fxp1',
      sha256: sha256.convert(bytes).toString(),
      size: bytes.length,
      stations: manifest.stations.length,
      category: manifest.moduleId.isNotEmpty ? '模块' : '影视',
      updatedAt: '',
    );
    return _installFxpPackage(manifest, parsed.files, entry);
  }

  /// DS 绿点条目的点装分流：游戏资源包解压落盘（自带账），
  /// apk 交系统安装器（不建账、不冒充已装——装没装由系统
  /// 安装器与用户定）。安装器自带下载与 md5 校验。
  Future<MarketInstallOutcome> _installDsEntry(
    MarketPluginEntry entry, {
    MarketProgress? onProgress,
  }) async {
    final dsEntry = entry.toDsEntry(Uri.parse(kPluginMarketIndexUrl));
    try {
      if (dsEntry.isGamePack) {
        onProgress?.call(0.4, '正在下载并解压资源包…');
        final record = await DsResourcePackStore.instance.install(dsEntry);
        final installed = await installedVersions();
        installed[entry.pluginId] = entry.version;
        await _writeInstalled(installed);
        return MarketInstallOutcome(
          ok: true,
          message: '资源包「${record.name}」已装好（${record.fileCount} 个文件）',
        );
      }
      onProgress?.call(0.4, '正在下载应用…');
      final failure = await DsAppInstaller.instance.downloadAndLaunchInstall(
        dsEntry,
      );
      if (failure == null) {
        return const MarketInstallOutcome(
          ok: true,
          message: '已打开系统安装器，装不装在系统界面里定',
        );
      }
      return MarketInstallOutcome(ok: false, message: failure.message);
    } on FormatException catch (e) {
      return MarketInstallOutcome(ok: false, message: e.message);
    } catch (_) {
      return const MarketInstallOutcome(ok: false, message: '安装失败，检查网络后重试');
    }
  }

  /// 文本插件包（.idjplugin）：交 idj 仓库装，装完进扩展区。
  Future<MarketInstallOutcome> _installIdjBytes(
    List<int> bytes,
    MarketPluginEntry entry,
  ) async {
    try {
      final text = utf8.decode(bytes, allowMalformed: true);
      final registry = SourceRegistry.instance;
      await registry.load();
      final plugin = await registry.idjStore.installBundleText(text);
      final installed = await installedVersions();
      installed[entry.pluginId] = entry.version;
      await _writeInstalled(installed);
      return MarketInstallOutcome(
        ok: true,
        message: '${plugin.entry.name} 已安装',
        addedSites: 1,
      );
    } catch (error) {
      return MarketInstallOutcome(
        ok: false,
        message: '安装失败：${idjPluginUserErrorText(error, '插件包不完整')}',
      );
    }
  }

  /// FXPK 包：py 载荷 → py 站点；jar 载荷 → 去重落盘 + 本地
  /// 登记（jarImport 站行）；直播行走订阅落盘；其余如实报不支持。
  Future<MarketInstallOutcome> _installFxpPackage(
    FxpManifest manifest,
    Map<String, List<int>> files,
    MarketPluginEntry entry, {
    MarketProgress? onProgress,
  }) async {
    // 模块包（头部 module 声明）：走模块消费链（落盘 + py 源
    // 登记 + 落账），不进下面的站行循环（模块包 stations 为空）。
    if (manifest.moduleId.isNotEmpty) {
      try {
        final result = await FxpModuleInstaller.install(
          pluginId: entry.pluginId,
          version: entry.version,
          manifest: manifest,
          files: files,
        );
        final installed = await installedVersions();
        installed[entry.pluginId] = entry.version;
        await _writeInstalled(installed);
        return MarketInstallOutcome(
          ok: true,
          message: result.sources > 0
              ? '模块已装好，${result.sources} 个源已登记'
              : '模块已装好',
          addedSites: result.sources,
        );
      } on FormatException catch (e) {
        return MarketInstallOutcome(ok: false, message: e.message);
      }
    }
    // data 载荷：只走专用路。索引数据包按标准件落点落盘
    // （ActressIndexDataStore 约定 + 读时复算哈希）；数据库包
    // 在 install() 已改道专用导入路、不到这里；其余数据包
    // 本机没有读取端，如实拒装（不落半截）。
    final dataNames = <String>[
      for (final key in files.keys)
        if (key.startsWith('$fxpDataDir/'))
          key.substring(fxpDataDir.length + 1),
    ];
    if (dataNames.isNotEmpty) {
      if (entry.pluginId == ActressIndexDataStore.packageId) {
        return _installIndexData(files, entry, onProgress: onProgress);
      }
      return const MarketInstallOutcome(
        ok: false,
        message: '这个数据包本机没有对应的读取端，装上也用不了',
      );
    }
    final registry = SourceRegistry.instance;
    await registry.load();
    var added = 0;
    final skipped = <String>[];
    // jar 行因平台无 jar 桥被跳过的计数：added==0 时据此给平台
    // 原因，不套「格式不支持」的误导文案（包本身是合规的）。
    var jarPlatformSkipped = 0;
    for (final row in manifest.stations) {
      // 直播行：包内 m3u 走直播订阅落盘、远程 m3u 走远程订阅；
      // 平台行（livePlatform）没有平台代码消费端，如实跳过计数。
      if (row.zone == 'live') {
        try {
          if (row.kind == 'liveM3u' && row.file.isNotEmpty) {
            final payload = files['$fxpLiveDir/${row.file}'];
            if (payload == null) {
              skipped.add(row.name);
              continue;
            }
            await LiveSubscriptionStore.instance.addLocal(
              name: row.name,
              content: utf8.decode(payload, allowMalformed: true),
              fileName: row.file,
            );
            added++;
          } else if (row.kind == 'liveM3u' && row.homeUrl.isNotEmpty) {
            await LiveSubscriptionStore.instance.addRemote(row.homeUrl);
            added++;
          } else {
            skipped.add(row.name);
          }
        } catch (_) {
          skipped.add(row.name);
        }
        continue;
      }
      // jar 站行：载荷按 jarMd5 去重落盘（51 个市场包共用同一份
      // zakatv.jar、只存一份），再走本地文件登记口进站点表，
      // 取数走现成 JarBridge 运行时。md5 对不上、平台没有 jar
      // 桥、登记失败都如实跳过计数，不装假活。
      if (row.kind == 'jarImport') {
        final payload = files['$fxpJarDir/${row.jarFile}'];
        if (payload == null) {
          skipped.add(row.name);
          continue;
        }
        if (!JarBridge.supported) {
          jarPlatformSkipped++;
          skipped.add(row.name);
          continue;
        }
        final actualMd5 = md5.convert(payload).toString();
        final expectedMd5 = row.jarMd5.trim().toLowerCase();
        if (expectedMd5.isNotEmpty && actualMd5 != expectedMd5) {
          skipped.add(row.name);
          continue;
        }
        try {
          final jarFile = await _writeFxpJarPayload(
            expectedMd5.isEmpty ? actualMd5 : expectedMd5,
            payload,
          );
          await registry.addJarImportFromFile(
            row.name,
            filePath: jarFile.path,
            className: row.className,
            md5: expectedMd5.isEmpty ? actualMd5 : expectedMd5,
            ext: row.ext,
            contentType: _contentTypeOf(row.zone),
            pluginId: manifest.pluginId,
          );
          added++;
        } catch (_) {
          skipped.add(row.name);
        }
        continue;
      }
      // 格式层里 py 站点行的 kind 值就是 pyImport（不是 py）。
      if (row.kind != 'pyImport' || row.file.isEmpty) {
        skipped.add(row.name);
        continue;
      }
      final payload = files['$fxpPyDir/${row.file}'];
      if (payload == null) {
        skipped.add(row.name);
        continue;
      }
      final source = utf8.decode(payload, allowMalformed: true);
      try {
        await registry.addPyImport(
          row.name,
          source,
          contentType: _contentTypeOf(row.zone),
          fileBaseName: '${manifest.pluginId}_${row.id}',
        );
        added++;
      } catch (_) {
        skipped.add(row.name);
      }
    }
    if (added == 0) {
      return MarketInstallOutcome(
        ok: false,
        message: skipped.isEmpty
            ? '包里没有能用的站点'
            : jarPlatformSkipped == skipped.length
                ? '这些是 jar 站点，要靠安卓的 jar 运行时，本机平台装不了'
                : '包里的站点本机没能导入（${skipped.length} 个未导入）',
      );
    }
    onProgress?.call(0.95, '正在登记站点…');
    final installed = await installedVersions();
    installed[entry.pluginId] = entry.version;
    await _writeInstalled(installed);
    return MarketInstallOutcome(
      ok: true,
      message: skipped.isEmpty
          ? '已装好 $added 个站点'
          : '已装好 $added 个站点，${skipped.length} 个跳过',
      addedSites: added,
    );
  }

  /// jar 载荷去重落盘：应用支持目录 `fxp_jars/<md5>.jar`，同
  /// md5 只存一份（51 个市场包共用同一份 zakatv.jar）；已落盘
  /// 且复算 md5 对得上就复用，对不上覆写自愈。
  Future<File> _writeFxpJarPayload(String md5Hex, List<int> payload) async {
    final support = await getApplicationSupportDirectory();
    final dir = Directory('${support.path}/fxp_jars');
    if (!await dir.exists()) await dir.create(recursive: true);
    final file = File('${dir.path}/$md5Hex.jar');
    if (await file.exists()) {
      try {
        if (md5.convert(await file.readAsBytes()).toString() == md5Hex) {
          return file;
        }
      } catch (_) {
        // 读不出来就覆写。
      }
    }
    await file.writeAsBytes(payload, flush: true);
    return file;
  }

  /// 索引数据包落盘（R6 标准件落点）：包内 data 载荷逐件写
  /// 进 ActressIndexDataStore 约定目录，按实算 sha256 写
  /// data_manifest.json（读取侧每次读复算对账）；落完让三
  /// 个加载器清缓存，下次读走新数据。缺件如实拒装、不落
  /// 半截（先全验齐再动目录）。
  Future<MarketInstallOutcome> _installIndexData(
    Map<String, List<int>> files,
    MarketPluginEntry entry, {
    MarketProgress? onProgress,
  }) async {
    for (final name in ActressIndexDataStore.dataFileNames) {
      if (files['$fxpDataDir/$name'] == null) {
        return MarketInstallOutcome(ok: false, message: '数据包不完整：缺 $name，已放弃安装');
      }
    }
    onProgress?.call(0.8, '正在释放数据文件…');
    try {
      final dir = await ActressIndexDataStore.dataDirectory();
      await dir.create(recursive: true);
      final hashes = <String, String>{};
      for (final name in ActressIndexDataStore.dataFileNames) {
        final bytes = files['$fxpDataDir/$name']!;
        hashes[name] = sha256.convert(bytes).toString();
        await File('${dir.path}/$name').writeAsBytes(bytes, flush: true);
      }
      await File('${dir.path}/${ActressIndexDataStore.manifestFileName}')
          .writeAsString(
            ActressIndexDataStore.buildManifestJson(
              pluginId: ActressIndexDataStore.packageId,
              version: entry.version,
              fileSha256: hashes,
            ),
            flush: true,
          );
    } catch (_) {
      return const MarketInstallOutcome(ok: false, message: '数据文件释放失败，现有索引没变');
    }
    WhosJsonIndex.invalidateCache();
    JavCodeMeta.invalidateCache();
    final installed = await installedVersions();
    installed[entry.pluginId] = entry.version;
    await _writeInstalled(installed);
    return const MarketInstallOutcome(ok: true, message: '女优库数据包已装好，索引已更新');
  }

  ContentType _contentTypeOf(String zone) => switch (zone) {
    'novel' => ContentType.novel,
    'comic' => ContentType.comic,
    'audio' => ContentType.audio,
    'drama' => ContentType.video,
    _ => ContentType.video,
  };

  /// 从链接/文本装插件（市场右上角「+」）：
  /// - http(s) 链接先当插件源（订阅列表）加；不是源再按远程插件包下载安装
  /// - 其它文本按 `.idjplugin` 包直接装
  Future<MarketInstallOutcome> installFromText(String raw) async {
    final text = raw.trim();
    if (text.isEmpty) {
      return const MarketInstallOutcome(ok: false, message: '内容为空');
    }
    final registry = SourceRegistry.instance;
    await registry.load();
    final store = registry.idjStore;
    if (text.startsWith('http://') || text.startsWith('https://')) {
      try {
        final subscription = await store.addSubscription(text);
        return MarketInstallOutcome(
          ok: true,
          message: '已添加插件源「${subscription.displayName}」',
        );
      } catch (_) {
        // 不是订阅列表：按远程插件包再试一次。
      }
      try {
        final body = await store.downloadText(
          Uri.parse(text),
          maxBytes: 8 * 1024 * 1024,
        );
        final plugin = await store.installBundleText(body);
        return MarketInstallOutcome(
          ok: true,
          message: '已安装插件「${plugin.entry.name}」',
          addedSites: 1,
        );
      } catch (error) {
        return MarketInstallOutcome(
          ok: false,
          message: idjPluginUserErrorText(error, '这个链接装不上，检查后再试'),
        );
      }
    }
    try {
      final plugin = await store.installBundleText(text);
      return MarketInstallOutcome(
        ok: true,
        message: '已安装插件「${plugin.entry.name}」',
        addedSites: 1,
      );
    } catch (error) {
      return MarketInstallOutcome(
        ok: false,
        message: idjPluginUserErrorText(error, '这段内容不是插件包'),
      );
    }
  }

  /// 卸载：模块包走模块消费链销账（摘源 + 删目录）；索引数据
  /// 包删落盘数据 + 清加载器缓存；DS 资源包走自己的账；其余
  /// 把装进来的站点从站点表里摘掉（站点按插件前缀登记）。
  Future<MarketInstallOutcome> uninstall(MarketPluginEntry entry) async {
    final moduleRecords = await FxpModuleInstaller.ledger();
    if (moduleRecords.containsKey(entry.pluginId)) {
      final removed = await FxpModuleInstaller.uninstall(entry.pluginId);
      final installed = await installedVersions();
      installed.remove(entry.pluginId);
      await _writeInstalled(installed);
      return MarketInstallOutcome(
        ok: true,
        message: removed > 0 ? '模块已卸载，$removed 个源已摘除' : '模块已卸载',
      );
    }
    if (entry.pluginId == ActressIndexDataStore.packageId) {
      try {
        final dir = await ActressIndexDataStore.dataDirectory();
        if (await dir.exists()) await dir.delete(recursive: true);
      } catch (_) {}
      WhosJsonIndex.invalidateCache();
      JavCodeMeta.invalidateCache();
      final installed = await installedVersions();
      installed.remove(entry.pluginId);
      await _writeInstalled(installed);
      return const MarketInstallOutcome(ok: true, message: '女优库数据包已卸载');
    }
    if (entry.isDs && dsGamePackIds.contains(entry.pluginId)) {
      await DsResourcePackStore.instance.uninstall(entry.pluginId);
      final installed = await installedVersions();
      installed.remove(entry.pluginId);
      await _writeInstalled(installed);
      return const MarketInstallOutcome(ok: true, message: '资源包已卸载');
    }
    final registry = SourceRegistry.instance;
    await registry.load();
    // jar 站行按分发标记摘（落盘 jar 无人再引用时由登记层一并
    // 删文件）；其余站行沿用按插件前缀对账的口径。
    final jarRemoved = await registry.removeFxpJarSources(entry.pluginId);
    final removed = <String>[];
    for (final source in registry.custom.toList()) {
      final address = source.address;
      if (!address.contains(entry.pluginId)) continue;
      try {
        await registry.removeCustom(source.id);
        removed.add(source.name);
      } catch (_) {
        // 单个删失败不影响其它站点。
      }
    }
    final installed = await installedVersions();
    installed.remove(entry.pluginId);
    await _writeInstalled(installed);
    final totalRemoved = removed.length + jarRemoved;
    if (totalRemoved == 0) {
      return const MarketInstallOutcome(ok: true, message: '已从已装列表移除');
    }
    return MarketInstallOutcome(ok: true, message: '已卸载 $totalRemoved 个站点');
  }
}
