import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';

import '../actress/actress_db_import.dart';
import '../actress/actress_db_market.dart';
import '../actress/actress_db_package.dart';
import '../actress/actress_db_source.dart';
import '../actress/import_job_service.dart';
import 'file_text_picker.dart';
import 'fxp/fxp_package.dart';
import 'fxp/plugin_market_store.dart';
import 'idj_plugin_store.dart';
import 'live_subscriptions.dart';
import 'local_file_import.dart';
import 'source_registry.dart';
import 'sql_text_stream.dart' show importFailureZh;

/// 外部打开导入分流（导入核查第二卷）：用户在电报/文件管理器里
/// 点开站源文件、选本 App 打开时，原生层（ExternalIntakePlugin，
/// 通道 fqapp/external_intake）保留原始文件名把文件交到这里。
/// 本服务只做一件事——**分流**：按扩展名＋文件头把文件送进现行
/// 各条导入链落账，不新造第二套账：
/// - 插件包（FXPK 魔数或 ZIP 魔数，.exe 改名也认）→ 市场本地
///   直装 [PluginMarketStore.installLocalPackageBytes]（与市场
///   点装同一条落账链）；包内是女优库数据库包时改走专用导入
///   路 [ActressDbMarketImport.startFromLocalFile]（流式、不
///   整包驻内存）；
/// - 文本类（py/js/json/html/xbpq…）→ [LocalFileImportService]
///   （与站源管理页批量导入同一条链：判型、登记、汇总同口径）；
///   文本里再分三股：播放列表文本（#EXTM3U/#EXTINF）→ 直播
///   订阅本地导入；DS 直播配置 JSON（带 lives 数组）→ 订阅
///   地址逐条走远程订阅；.py 没有 Spider 类 → 点名中文报错
///   不落账；
/// - .idjplugin → 登记表持有的 [IdjPluginStore.installBundleBytes]
///   （与扩展区本地安装同一条链）；
/// - .sql/.db/.gz（或文件头就是 SQLite/gzip）→ 统一导入分发
///   [UnifiedImportDispatch]，由 [ImportJobService] 驱动（与
///   数据库管理页「选其他文件」同一条链：认库＋分段导入）；
/// - 本地 .jar → 本树 jar 桥只认网址导入（登记表 addJarImport
///   只收 http 地址），这里给中文说明请用户走站源管理填地址，
///   不硬塞（第一卷登记的后续项）；
/// - 文本链认不出的内容 → 保留原名＋中文报错（importFailureZh
///   清洗），不改名、不露英文原文。

/// 外部文件分流到的现行导入链。
enum ExternalIntakeRoute {
  /// 文本类：走批量导入链按扩展名＋内容嗅探判型落账。
  text,

  /// FXPK/ZIP 魔数的插件包：走市场本地直装（数据库包改道
  /// 专用导入路）。
  pluginPackage,

  /// .idjplugin 插件包：走插件商店安装链。
  idjPlugin,

  /// 数据库文件：走统一导入认库分发链。
  library,

  /// 本地 .jar：现行链只收网址，给中文说明、不落账。
  localJar,
}

/// 分流判定（纯函数，单测钉住）：先看扩展名——idjplugin、jar、
/// sql/db/gz 各归其路；扩展名不在表里时再看文件头，SQLite 魔数
/// 或 gzip 魔数直接归数据库链（改了后缀的库文件也能进对路）；
/// 其余一律交文本链判型（文本链自己有内容嗅探与中文报错）。
ExternalIntakeRoute routeExternalIntakeFile(
  String name, {
  List<int> head = const [],
}) {
  final lowerName = name.toLowerCase();
  final ext = lowerName.contains('.') ? lowerName.split('.').last : '';
  if (ext == 'idjplugin') return ExternalIntakeRoute.idjPlugin;
  if (ext == 'jar') return ExternalIntakeRoute.localJar;
  if (ext == 'sql' || ext == 'db' || ext == 'gz') {
    return ExternalIntakeRoute.library;
  }
  if (_looksLikeLibraryBytes(head)) return ExternalIntakeRoute.library;
  if (_looksLikePackageBytes(head)) return ExternalIntakeRoute.pluginPackage;
  return ExternalIntakeRoute.text;
}

/// 文件头是不是插件包：FXPK 魔数「FXPK」，或 ZIP 魔数
/// 50 4B 03 04（.exe 改名或无后缀时靠它认；.idjplugin 与
/// .jar 同为 ZIP 形态、已在上面按扩展名先行分流，不落到
/// 这里；ZIP 头的杂包在包链里由解析器给中文原因）。
bool _looksLikePackageBytes(List<int> head) {
  if (head.length >= 4 &&
      head[0] == 0x46 &&
      head[1] == 0x58 &&
      head[2] == 0x50 &&
      head[3] == 0x4b) {
    return true;
  }
  return head.length >= 4 &&
      head[0] == 0x50 &&
      head[1] == 0x4b &&
      head[2] == 0x03 &&
      head[3] == 0x04;
}

/// 播放列表订阅的显示名：文件名去扩展名（sub 显示名口径，
/// 与旧树分流器一致）。
String _playlistDisplayName(String fileName) {
  final base = fileName.split('/').last.split('\\').last;
  final dot = base.lastIndexOf('.');
  return dot > 0 ? base.substring(0, dot) : base;
}

/// 文本是不是直播播放列表（m3u 口径：#EXTM3U 头或含
/// #EXTINF 行）。自旧树分流器原样对齐。
bool looksLikePlaylistText(String text) {
  final trimmed = text.trimLeft();
  return trimmed.startsWith('#EXTM3U') || trimmed.contains('#EXTINF');
}

/// DS 直播配置包的订阅地址清单：JSON 对象带 `lives` 数组、
/// 至少一条带 http(s) url 才算。认不出/没 url 条目回空——
/// 调用方照旧走文本链，legado/tvbox 等其它 JSON 格式不
/// 受影响。自旧树分流器原样对齐。
List<String> dsLivesUrlsOf(String text) {
  final trimmed = text.trimLeft();
  if (!trimmed.startsWith('{')) return const [];
  final Object? decoded;
  try {
    decoded = jsonDecode(trimmed);
  } catch (_) {
    return const [];
  }
  if (decoded is! Map) return const [];
  final lives = decoded['lives'];
  if (lives is! List) return const [];
  return [
    for (final raw in lives)
      if (raw is Map && '${raw['url'] ?? ''}'.trim().startsWith('http'))
        '${raw['url']}'.trim(),
  ];
}

/// 文件头是不是数据库链的东西：gzip 魔数 1F 8B（.sql.gz/.db.gz
/// 改名或无后缀时靠它认），或 SQLite 文件头「SQLite format 3」。
bool _looksLikeLibraryBytes(List<int> head) {
  if (head.length >= 2 && head[0] == 0x1f && head[1] == 0x8b) return true;
  if (head.length >= 15) {
    final magic = String.fromCharCodes(head.take(15));
    if (magic == 'SQLite format 3') return true;
  }
  return false;
}

/// 一次外部文件导入的结果：成功与否＋一句中文汇总（带原文件名
/// 的语境由呈现层补，message 本身只说导成了什么/为什么没成）。
class ExternalIntakeResult {
  const ExternalIntakeResult({
    required this.fileName,
    required this.ok,
    required this.message,
    this.siteIds = const [],
  });

  final String fileName;
  final bool ok;
  final String message;

  /// 文本链成功时新登记的站 id（其余链为空）。
  final List<String> siteIds;
}

/// 原生接收通道：待处理文件的推送（onExternalFile）与启动兜底
/// 取（takePendingFile）。非安卓环境没有原生侧，取为空、推送
/// 永不触发，整条外部打开链自然静默（桌面版无此入口）。
class ExternalFileIntakeChannel {
  ExternalFileIntakeChannel._();

  static const MethodChannel _channel = MethodChannel('fqapp/external_intake');

  /// 注册原生推送回调：App 运行中点开文件、原生拷好后推一次
  /// {name, path, ownedCopy, error?}。
  static void setPushHandler(
    void Function(Map<String, dynamic> payload) handler,
  ) {
    _channel.setMethodCallHandler((call) async {
      if (call.method == 'onExternalFile') {
        final payload = _asStringKeyedMap(call.arguments);
        if (payload != null) handler(payload);
      }
    });
  }

  /// 启动兜底取：冷启动的推送可能赶在回调注册之前，待处理项
  /// 在原生侧留着，启动后主动取一次。取回的项不自动清除——
  /// 处理完由 [clearPendingFile] 清，去重口径收在呈现层一处。
  static Future<Map<String, dynamic>?> takePendingFile() async {
    try {
      return _asStringKeyedMap(
        await _channel.invokeMethod<dynamic>('takePendingFile'),
      );
    } catch (_) {
      return null;
    }
  }

  /// 处理完清掉原生侧待处理项（连带删我们拷的临时副本；
  /// file URI 的原文件原生侧不会删）。
  static Future<void> clearPendingFile() async {
    try {
      await _channel.invokeMethod<void>('clearPendingFile');
    } catch (_) {}
  }

  static Map<String, dynamic>? _asStringKeyedMap(dynamic raw) {
    if (raw is Map) {
      return raw.map((key, value) => MapEntry(key.toString(), value));
    }
    return null;
  }
}

/// 外部文件导入服务：单例，把一个（原名＋本地路径）分流落账。
class ExternalFileIntakeService {
  ExternalFileIntakeService._();

  static final ExternalFileIntakeService instance =
      ExternalFileIntakeService._();

  /// 导入一个外部打开送进来的文件。任何失败都收成中文结果
  /// 返回，不抛给呈现层——呈现层只负责把结果给用户看。
  Future<ExternalIntakeResult> importFile({
    required String name,
    required String path,
  }) async {
    final List<int> bytes;
    try {
      bytes = await File(path).readAsBytes();
    } catch (e) {
      return ExternalIntakeResult(
        fileName: name,
        ok: false,
        message: '读取文件失败：${importFailureZh(e)}',
      );
    }
    final head = bytes.length > 512 ? bytes.sublist(0, 512) : bytes;
    final route = routeExternalIntakeFile(name, head: head);
    // 文本路守门：带 NUL 的二进制不是文本源文件，别塞进文本
    // 链瞎判型——保留原名中文报错（包/库形态已在分流里先行
    // 认走，不受这道门影响）。
    if (route == ExternalIntakeRoute.text && head.contains(0)) {
      return ExternalIntakeResult(
        fileName: name,
        ok: false,
        message: '「$name」不是本机能识别的插件包或源文件，导不进来',
      );
    }
    return switch (route) {
      ExternalIntakeRoute.text => await _importText(name, bytes),
      ExternalIntakeRoute.pluginPackage => await _importPackage(
        name,
        path,
        bytes,
      ),
      ExternalIntakeRoute.idjPlugin => await _importIdjPlugin(name, bytes),
      ExternalIntakeRoute.library => await _importLibrary(name, path),
      ExternalIntakeRoute.localJar => ExternalIntakeResult(
        fileName: name,
        ok: false,
        message: '本地 .jar 文件暂时导不了：请在站源管理的「导入蜘蛛」里填 jar 的网址地址导入',
      ),
    };
  }

  /// 插件包链：FXPK/ZIP 魔数认出的包。女优库数据库包走专用
  /// 导入路（流式读文件、不整包驻内存，与市场点装同一台任务
  /// 机）；其余 FXPK 包走市场本地直装（与市场点装同一条落账
  /// 链）；认不出格式时解析器的中文原因原样带出。
  Future<ExternalIntakeResult> _importPackage(
    String name,
    String path,
    List<int> bytes,
  ) async {
    final ({FxpManifest manifest, Map<String, List<int>> files}) parsed;
    try {
      parsed = parseFxpPackage(bytes);
    } on FormatException catch (e) {
      return ExternalIntakeResult(
        fileName: name,
        ok: false,
        message: e.message,
      );
    }
    if (parsed.manifest.pluginId == ActressDbPackage.packageId) {
      final job = ImportJobService.instance;
      if (job.isRunning) {
        return ExternalIntakeResult(
          fileName: name,
          ok: false,
          message: '数据库正在导入中，请等当前导入完成后再打开这个文件',
        );
      }
      final started = await ActressDbMarketImport.startFromLocalFile(
        file: File(path),
        displayName: name,
      );
      if (!started) {
        return ExternalIntakeResult(
          fileName: name,
          ok: false,
          message: '数据库正在导入中，请等当前导入完成后再打开这个文件',
        );
      }
      final state = job.state.value;
      if (state.phase == ImportJobPhase.succeeded) {
        return ExternalIntakeResult(
          fileName: name,
          ok: true,
          message: state.message ?? '数据库导入成功',
        );
      }
      return ExternalIntakeResult(
        fileName: name,
        ok: false,
        message: state.error ?? '数据库导入失败',
      );
    }
    try {
      final outcome = await PluginMarketStore.instance.installLocalPackageBytes(
        bytes,
        fileName: name,
      );
      return ExternalIntakeResult(
        fileName: name,
        ok: outcome.ok,
        message: outcome.message,
      );
    } catch (e) {
      return ExternalIntakeResult(
        fileName: name,
        ok: false,
        message: importFailureZh(e),
      );
    }
  }

  /// 文本链：先分三股内容形态（播放列表/DS 直播配置/.py 门），
  /// 其余与站源管理页批量导入同一条——单文件成一批，判型/
  /// 登记/失败口径全复用，结果取批里唯一一条。
  Future<ExternalIntakeResult> _importText(String name, List<int> bytes) async {
    final text = decodePickedText(bytes);
    // 播放列表文本：走直播订阅本地导入，不进站源链。
    if (looksLikePlaylistText(text)) {
      try {
        final sub = await LiveSubscriptionStore.instance.addLocal(
          name: _playlistDisplayName(name),
          content: text,
          fileName: name,
        );
        return ExternalIntakeResult(
          fileName: name,
          ok: true,
          message: '已添加本地直播订阅「${sub.name}」（${sub.channelCount} 个频道）',
        );
      } catch (e) {
        return ExternalIntakeResult(
          fileName: name,
          ok: false,
          message: importFailureZh(e),
        );
      }
    }
    // DS 直播配置（JSON 带 lives 数组）：订阅地址逐条走远程
    // 订阅；全灭时回第一条的中文原因，不假报成功。
    final livesUrls = dsLivesUrlsOf(text);
    if (livesUrls.isNotEmpty) {
      var added = 0;
      String? firstError;
      for (final url in livesUrls) {
        try {
          await LiveSubscriptionStore.instance.addRemote(url);
          added++;
        } catch (e) {
          firstError ??= importFailureZh(e);
        }
      }
      if (added > 0) {
        return ExternalIntakeResult(
          fileName: name,
          ok: true,
          message: '已添加 $added 个直播订阅',
        );
      }
      return ExternalIntakeResult(
        fileName: name,
        ok: false,
        message: firstError ?? '直播订阅添加失败',
      );
    }
    // .py 门：没有 Spider 类的 .py 不是蜘蛛源，点名报错不落账。
    if (name.toLowerCase().endsWith('.py') &&
        !RegExp(r'class\s+Spider\b').hasMatch(text)) {
      return ExternalIntakeResult(
        fileName: name,
        ok: false,
        message: '「$name」里没有 Spider 类，导不进来：.py 源文件要有一个 Spider 类才认',
      );
    }
    final batch = await LocalFileImportService.instance.importPickedFiles([
      (name: name, bytes: bytes, error: null),
    ]);
    final result = batch.results.single;
    if (!result.ok) {
      return ExternalIntakeResult(
        fileName: name,
        ok: false,
        message: importFailureZh(result.error),
      );
    }
    final sites = result.sites.map((s) => '${s.name}（${s.zone}）').join('、');
    return ExternalIntakeResult(
      fileName: name,
      ok: true,
      message: sites.isEmpty ? '已导入' : '已导入：$sites',
      siteIds: result.siteIds,
    );
  }

  /// 插件链：与扩展区本地安装同一条（登记表持有的商店实例，
  /// 装后通知登记侧对账的接线在商店静态回调上，各实例共用）。
  Future<ExternalIntakeResult> _importIdjPlugin(
    String name,
    List<int> bytes,
  ) async {
    try {
      final installed = await SourceRegistry.instance.idjStore
          .installBundleBytes(bytes);
      return ExternalIntakeResult(
        fileName: name,
        ok: true,
        message: '已安装插件「${installed.entry.name}」',
      );
    } catch (e) {
      return ExternalIntakeResult(
        fileName: name,
        ok: false,
        message: idjPluginUserErrorText(e, '安装失败，请稍后重试'),
      );
    }
  }

  /// 数据库链：与数据库管理页「选其他文件」同一条——统一分发
  /// 认库＋分段导入，由导入任务服务驱动（切后台照常跑完）；
  /// 这里等它落终局后取统一口汇总行。这里的 path 是原生层备
  /// 好的本地副本（content 拷贝或 file 原路径），分发只读不删，
  /// 临时副本的清理在原生侧 clearPendingFile 时做。
  Future<ExternalIntakeResult> _importLibrary(String name, String path) async {
    final job = ImportJobService.instance;
    if (job.isRunning) {
      return ExternalIntakeResult(
        fileName: name,
        ok: false,
        message: '数据库正在导入中，请等当前导入完成后再打开这个文件',
      );
    }
    final dispatch = UnifiedImportDispatch(
      source: ActressDbSource.instance,
      importService: ActressDbImportService(source: ActressDbSource.instance),
    );
    final started = await job.start(
      sourceName: name,
      runner: (onProgress, isCancelled) => dispatch.run(
        path: path,
        sourceName: name,
        deleteAfter: false,
        onProgress: onProgress,
        isCancelled: isCancelled,
      ),
    );
    if (!started) {
      return ExternalIntakeResult(
        fileName: name,
        ok: false,
        message: '数据库正在导入中，请等当前导入完成后再打开这个文件',
      );
    }
    final state = job.state.value;
    if (state.phase == ImportJobPhase.succeeded) {
      return ExternalIntakeResult(
        fileName: name,
        ok: true,
        message: state.message ?? '数据库导入成功',
      );
    }
    return ExternalIntakeResult(
      fileName: name,
      ok: false,
      message: state.error ?? '数据库导入失败',
    );
  }
}
