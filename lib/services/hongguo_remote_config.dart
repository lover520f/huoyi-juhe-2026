import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart' show rootBundle;
import 'package:http/http.dart' as http;
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// 红果远程配置当前值：签名参数（field21／信封 flags）、线路 host 与
/// 版本画像。签名栈与取流链只读这里的当前值，来源切换不改变调用方。
///
/// 线路口径（2026-12-05 自有线路保留补正）：[host] 是当前优先 host
/// （远程同步到位时是远程首位、尝鲜优先）；[remoteHosts] 是远程线路
/// 表，合并只增不删改；我方自有线路 [ownHosts] 不进远程表、由
/// [hostCandidates] 恒占表头保底——远程全挂时自有逐条仍可选。
class HongguoRemoteValues {
  const HongguoRemoteValues({
    required this.field21,
    required this.flagsHex,
    required this.host,
    required this.versionCode,
    required this.versionName,
    required this.channel,
    required this.deviceType,
    required this.deviceBrand,
    required this.osVersion,
    required this.osApi,
    this.remoteHosts = const [],
  });

  /// medusa 字段 21。包内基线 = 369（312 是已知坏值，见
  /// [HongguoRemoteRules.field21Blacklist]）。
  final int field21;

  /// medusa 字段 10（信封 flags），16 位十六进制串。包内基线全零。
  final String flagsHex;

  /// 红果 App 取流基址 host（只消费 host，路径仍走自有 POST 家族）。
  /// 当前优先值：远程同步到位后是远程首位；我方自有线路不靠这个
  /// 字段保底，靠 [hostCandidates]（见 [ownHosts]）。
  final String host;

  /// 远程同步来的线路表（优先级序）。合并只增不删改、同名不顶替，
  /// 上限 [maxRemoteHosts] 只挤这张表的尾部；我方自有线路不入此表。
  final List<String> remoteHosts;

  /// 我方自有取流线路全集（包内写死、与远程并存）：恒占
  /// [hostCandidates] 表头，任何同步/上限/去重都不许动它们。
  /// 账号线（sinfonlinea，hongguo_account_sync 自有写死）与网页兜底
  /// （hongguoduanju.com）不在双通道范围内、不入此表。
  static const List<String> ownHosts = [
    'api5-normal-sinfonlineb.fqnovel.com',
  ];

  /// 远程线路表上限：只挤远程，不挤自有。
  static const int maxRemoteHosts = 8;

  /// 取流候选全表（登记序）：自有线路恒占表头，其后远程线路表，
  /// 当前优先 host 若不在表内补在末尾。逐条都可被取流链选中。
  List<String> get hostCandidates {
    final out = <String>[];
    void add(String value) {
      if (!out.contains(value)) out.add(value);
    }

    for (final own in ownHosts) {
      add(own);
    }
    for (final remote in remoteHosts) {
      add(remote);
    }
    add(host);
    return out;
  }

  /// 取流尝试序：优先 host 先试（远程到位先用他的），其后按候选表
  /// 逐条回落——自有线路在远程之后第一顺位保底，函数级必达。
  List<String> get attemptHosts {
    final out = <String>[host];
    for (final candidate in hostCandidates) {
      if (!out.contains(candidate)) out.add(candidate);
    }
    return out;
  }

  final int versionCode;
  final String versionName;
  final String channel;
  final String deviceType;
  final String deviceBrand;
  final String osVersion;
  final String osApi;

  String get baseUrl => 'https://$host';

  List<int> get flagsBytes {
    final out = <int>[];
    for (var i = 0; i + 1 < flagsHex.length; i += 2) {
      out.add(int.parse(flagsHex.substring(i, i + 2), radix: 16));
    }
    return out;
  }

  /// 包内基线：2026-12-05 按唐三果现行值修正（field21 312→369、
  /// flags 旧值→全零）；画像 74332／7.4.3.32 在白名单区间内不动。
  static const baseline = HongguoRemoteValues(
    field21: 369,
    flagsHex: '0000000000000000',
    host: 'api5-normal-sinfonlineb.fqnovel.com',
    versionCode: 74332,
    versionName: '7.4.3.32',
    channel: 'update_64',
    deviceType: '25053RT47C',
    deviceBrand: 'Redmi',
    osVersion: '16',
    osApi: '36',
  );

  HongguoRemoteValues copyWith({
    int? field21,
    String? flagsHex,
    String? host,
    int? versionCode,
    String? versionName,
    String? channel,
    String? deviceType,
    String? deviceBrand,
    String? osVersion,
    String? osApi,
    List<String>? remoteHosts,
  }) {
    return HongguoRemoteValues(
      field21: field21 ?? this.field21,
      flagsHex: flagsHex ?? this.flagsHex,
      host: host ?? this.host,
      versionCode: versionCode ?? this.versionCode,
      versionName: versionName ?? this.versionName,
      channel: channel ?? this.channel,
      deviceType: deviceType ?? this.deviceType,
      deviceBrand: deviceBrand ?? this.deviceBrand,
      osVersion: osVersion ?? this.osVersion,
      osApi: osApi ?? this.osApi,
      remoteHosts: remoteHosts ?? this.remoteHosts,
    );
  }

  static bool _listEq(List<String> a, List<String> b) {
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      if (a[i] != b[i]) return false;
    }
    return true;
  }

  @override
  bool operator ==(Object other) =>
      other is HongguoRemoteValues &&
      other.field21 == field21 &&
      other.flagsHex == flagsHex &&
      other.host == host &&
      other.versionCode == versionCode &&
      other.versionName == versionName &&
      other.channel == channel &&
      other.deviceType == deviceType &&
      other.deviceBrand == deviceBrand &&
      other.osVersion == osVersion &&
      other.osApi == osApi &&
      _listEq(other.remoteHosts, remoteHosts);

  @override
  int get hashCode => Object.hash(
    field21,
    flagsHex,
    host,
    versionCode,
    versionName,
    channel,
    deviceType,
    deviceBrand,
    osVersion,
    osApi,
    Object.hashAll(remoteHosts),
  );
}

/// 白名单校验与两通道的解析／合并（纯函数，对位唐三果 PlaybackWire
/// 的白名单口径：逐项校验、任一不合整项不采、字段缺失保留旧值）。
class HongguoRemoteRules {
  HongguoRemoteRules._();

  /// 312 来自 SDK 入口，对新匿名会话回 HTTP 200／0 字节，永不采。
  static const Set<int> field21Blacklist = {312};

  /// 已知过期 flags：我方旧值与唐方 stale 集各一，并列入拒收。
  static const Set<String> staleFlagsHex = {
    '4001000000000000',
    '4480000000000000',
  };

  static bool field21Ok(int value) =>
      value >= 200 && value <= 500 && !field21Blacklist.contains(value);

  static bool flagsOk(String hex) {
    final normalized = hex.trim().toLowerCase();
    return RegExp(r'^[0-9a-f]{16}$').hasMatch(normalized) &&
        !staleFlagsHex.contains(normalized);
  }

  static bool versionCodeOk(int value) => value >= 74000 && value <= 79999;

  static bool versionNameOk(String value) {
    final match = RegExp(
      r'^7\.(\d+)\.\d+\.\d+$',
    ).firstMatch(value.trim());
    if (match == null) return false;
    return (int.tryParse(match.group(1)!) ?? 0) >= 4;
  }

  static bool channelOk(String value) =>
      RegExp(r'^[A-Za-z0-9_]{1,32}$').hasMatch(value.trim());

  static bool deviceTypeOk(String value) =>
      RegExp(r'^[A-Za-z0-9]{4,20}$').hasMatch(value.trim());

  static bool deviceBrandOk(String value) =>
      RegExp(r'^[A-Za-z][A-Za-z0-9 ]{0,19}$').hasMatch(value.trim());

  static bool osVersionOk(String value) =>
      RegExp(r'^\d{1,2}(\.\d{1,2})?$').hasMatch(value.trim());

  static bool osApiOk(String value) {
    final parsed = int.tryParse(value.trim());
    return parsed != null && parsed >= 21 && parsed <= 40;
  }

  static bool hostOk(String value) {
    final host = value.trim().toLowerCase();
    if (!host.endsWith('.fqnovel.com')) return false;
    if (host.contains('/') || host.contains(':') || host.contains(' ')) {
      return false;
    }
    return host
        .split('.')
        .every((label) => RegExp(r'^[a-z0-9]([a-z0-9-]*[a-z0-9])?$')
            .hasMatch(label));
  }

  /// 从 routes.json 本体抽 host 列表（顺序即优先级）。兼容
  /// `{routes:[{host,path}]}`、`{data:{routes:[...]}}`、裸数组、
  /// 字符串条目与完整 URL；JSON 里抽不到时按唐方 endpoint 正则
  /// 扫正文里的取源端点。只收 `.fqnovel.com` 合法 host。
  static List<String> hostsFromRoutesJson(String body) {
    final hosts = <String>[];
    void addCandidate(String raw) {
      var value = raw.trim();
      if (value.isEmpty) return;
      if (value.contains('://')) {
        final uri = Uri.tryParse(value);
        if (uri == null) return;
        value = uri.host;
      } else {
        value = value.split('/').first;
      }
      value = value.toLowerCase();
      if (hostOk(value) && !hosts.contains(value)) hosts.add(value);
    }

    try {
      final decoded = jsonDecode(body);
      void walk(dynamic node, int depth) {
        if (node == null || depth > 3) return;
        if (node is String) {
          addCandidate(node);
          return;
        }
        if (node is List) {
          for (final entry in node) {
            walk(entry, depth + 1);
          }
          return;
        }
        if (node is Map) {
          for (final key in const [
            'host',
            'url',
            'base',
            'baseUrl',
            'apiHost',
            'api_host',
          ]) {
            final value = node[key];
            if (value is String) addCandidate(value);
          }
          for (final key in const ['routes', 'hosts', 'lines', 'data', 'list']) {
            if (node.containsKey(key)) walk(node[key], depth + 1);
          }
        }
      }

      walk(decoded, 0);
    } catch (_) {
      // 非 JSON 本体走下面的正文扫描。
    }
    if (hosts.isEmpty) {
      final endpoint = RegExp(
        r'https://([A-Za-z0-9.\-]+)/reading/bookapi/video_tab/video_model',
      );
      for (final match in endpoint.allMatches(body)) {
        addCandidate(match.group(1)!);
      }
    }
    return hosts;
  }

  /// 从 Kotlin 源码文本抠常量（原始字符串），校验在 [merge] 做。
  static Map<String, String> constantsFromKotlin(String source) {
    final out = <String, String>{};
    String? grab(List<RegExp> patterns) {
      for (final pattern in patterns) {
        final match = pattern.firstMatch(source);
        if (match != null) return match.group(1);
      }
      return null;
    }

    RegExp assignNum(String name, String digits) => RegExp(
      '\\b$name\\b\\s*(?::\\s*[A-Za-z0-9_<>.]+\\s*)?=\\s*"?(\\d{$digits})"?',
      caseSensitive: false,
    );
    RegExp assignStr(String name, String valuePattern) => RegExp(
      '\\b$name\\b\\s*(?::\\s*[A-Za-z0-9_<>.]+\\s*)?=\\s*"($valuePattern)"',
      caseSensitive: false,
    );

    final field21 = grab([
      assignNum('field21', '1,6'),
      assignNum('field_21', '1,6'),
      RegExp(r'"field21"\s*(?:to|:)\s*"?(\d{1,6})"?'),
    ]);
    if (field21 != null) out['field21'] = field21;

    final flags = grab([
      assignStr('medusaFlags', '[0-9a-fA-F]{16}'),
      assignStr('flags', '[0-9a-fA-F]{16}'),
      RegExp(
        r'\bflags\b\s*(?::\s*[A-Za-z0-9_<>.]+\s*)?=\s*([0-9a-fA-F]{16})\b',
        caseSensitive: false,
      ),
      RegExp(
        r'\bf10\b\s*(?::\s*[A-Za-z0-9_<>.]+\s*)?=\s*"?([0-9a-fA-F]{16})"?',
        caseSensitive: false,
      ),
    ]);
    if (flags != null) out['flags'] = flags.toLowerCase();

    final versionCode = grab([
      assignNum('versionCode', '5'),
      assignNum('version_code', '5'),
    ]);
    if (versionCode != null) out['versionCode'] = versionCode;

    final versionName = grab([
      assignStr('versionName', r'[\d.]+'),
      assignStr('version_name', r'[\d.]+'),
    ]);
    if (versionName != null) out['versionName'] = versionName;

    final channel = grab([
      assignStr('channel', '[A-Za-z0-9_]+'),
    ]);
    if (channel != null) out['channel'] = channel;

    final deviceType = grab([
      assignStr('deviceType', '[A-Za-z0-9]+'),
      assignStr('device_type', '[A-Za-z0-9]+'),
    ]);
    if (deviceType != null) out['deviceType'] = deviceType;

    final deviceBrand = grab([
      assignStr('deviceBrand', '[A-Za-z0-9 ]+'),
      assignStr('device_brand', '[A-Za-z0-9 ]+'),
      assignStr('brand', '[A-Za-z0-9 ]+'),
    ]);
    if (deviceBrand != null) out['deviceBrand'] = deviceBrand;

    final osVersion = grab([
      assignStr('osVersion', r'\d+(\.\d+)?'),
      assignStr('os_version', r'\d+(\.\d+)?'),
      assignNum('osVersion', '1,2'),
      assignNum('os_version', '1,2'),
    ]);
    if (osVersion != null) out['osVersion'] = osVersion;

    final osApi = grab([
      assignNum('osApi', '1,2'),
      assignNum('os_api', '1,2'),
      assignStr('osApi', r'\d{1,2}'),
      assignStr('os_api', r'\d{1,2}'),
    ]);
    if (osApi != null) out['osApi'] = osApi;

    return out;
  }

  /// 合并：线路通道把远程线路并入远程表（只增不删改、同名不顶替、
  /// 自有线路不入远程表、上限只挤远程尾部），优先 host 换远程首位
  /// （尝鲜优先；自有线路由候选表恒占表头保底，不靠这个字段）；
  /// 协议通道逐项过白名单，缺失或不合的字段保留 [base] 现值
  /// （整项不采只针对该字段）。
  static HongguoRemoteValues merge({
    required HongguoRemoteValues base,
    List<String> routeHosts = const [],
    Map<String, String> constants = const {},
  }) {
    var values = base;
    if (routeHosts.isNotEmpty) {
      final merged = <String>[...base.remoteHosts];
      for (final raw in routeHosts) {
        final host = raw.trim().toLowerCase();
        if (!hostOk(host)) continue;
        if (HongguoRemoteValues.ownHosts.contains(host)) continue;
        if (!merged.contains(host)) merged.add(host);
      }
      while (merged.length > HongguoRemoteValues.maxRemoteHosts) {
        merged.removeLast();
      }
      final first = routeHosts.first.trim().toLowerCase();
      values = values.copyWith(
        host: hostOk(first) ? first : base.host,
        remoteHosts: merged,
      );
    }
    final field21 = int.tryParse(constants['field21'] ?? '');
    if (field21 != null && field21Ok(field21)) {
      values = values.copyWith(field21: field21);
    }
    final flags = constants['flags'];
    if (flags != null && flagsOk(flags)) {
      values = values.copyWith(flagsHex: flags.trim().toLowerCase());
    }
    final versionCode = int.tryParse(constants['versionCode'] ?? '');
    if (versionCode != null && versionCodeOk(versionCode)) {
      values = values.copyWith(versionCode: versionCode);
    }
    final versionName = constants['versionName'];
    if (versionName != null && versionNameOk(versionName)) {
      values = values.copyWith(versionName: versionName);
    }
    final channel = constants['channel'];
    if (channel != null && channelOk(channel)) {
      values = values.copyWith(channel: channel);
    }
    final deviceType = constants['deviceType'];
    if (deviceType != null && deviceTypeOk(deviceType)) {
      values = values.copyWith(deviceType: deviceType);
    }
    final deviceBrand = constants['deviceBrand'];
    if (deviceBrand != null && deviceBrandOk(deviceBrand)) {
      values = values.copyWith(deviceBrand: deviceBrand);
    }
    final osVersion = constants['osVersion'];
    if (osVersion != null && osVersionOk(osVersion)) {
      values = values.copyWith(osVersion: osVersion);
    }
    final osApi = constants['osApi'];
    if (osApi != null && osApiOk(osApi)) {
      values = values.copyWith(osApi: osApi);
    }
    return values;
  }
}

/// 取文本的注入点：返回 null 表示这一路失败（非 200／超时／断网）。
typedef HongguoTextFetcher = Future<String?> Function(Uri uri);

/// 红果远程配置服务（双通道，对位唐三果 UpstreamRouteSync 语义）：
/// - 线路通道：唐三果 routes.json，只消费 host；
/// - 协议通道：N3urda hongguoTV 三源码文件抠常量＋白名单校验；
/// - 回落五级：GitHub 加速1（gh-proxy.com）→加速2（gh-proxy.org）
///   →直连→自有镜像（包内 assets 副本＋落盘刷新）→内置基线；
/// - 触发纪律：正常播放零联网；播放失败才补拉，10 分钟最多一次；
///   无缓存时启动补一次。失败全程 fail-soft，保留当前值。
class HongguoRemoteConfig {
  HongguoRemoteConfig({
    HongguoTextFetcher? fetcher,
    Future<SharedPreferences> Function()? prefsFactory,
    Future<String?> Function()? mirrorLoader,
    Future<void> Function(String body)? mirrorWriter,
    DateTime Function()? clock,
  }) : _fetcherOverride = fetcher,
       _prefsFactory = prefsFactory ?? SharedPreferences.getInstance,
       _mirrorLoaderOverride = mirrorLoader,
       _mirrorWriterOverride = mirrorWriter,
       _clock = clock ?? DateTime.now;

  static final HongguoRemoteConfig shared = HongguoRemoteConfig();

  /// 签名栈与取流链同步读取的当前值。进程启动时是包内基线，
  /// 缓存装载／同步命中后整体替换。
  static HongguoRemoteValues current = HongguoRemoteValues.baseline;

  /// 测试用：把当前值复位到包内基线。
  static void resetCurrentForTests() {
    current = HongguoRemoteValues.baseline;
  }

  /// 唐三果 routes.json（其服务端预消化、当天更新）。
  static const String routesUrl =
      'http://193.123.86.190:14888/TV/ck/routes.json';

  /// 协议通道三源码（N3urda/hongguoTV，main 分支）。
  static const List<String> protocolPaths = [
    'kotlin-tv/core/src/main/kotlin/com/hongguotv/core/V5Constants.kt',
    'kotlin-tv/core/src/main/kotlin/com/hongguotv/core/VendorConstants.kt',
    'kotlin-tv/core/src/main/kotlin/com/hongguotv/core/Signer.kt',
  ];
  static const String protocolRawBase =
      'https://raw.githubusercontent.com/N3urda/hongguoTV/main/';

  /// GitHub 回落前缀序：加速1→加速2→直连（空前缀）。
  static const List<String> proxyPrefixes = [
    'https://gh-proxy.com/',
    'https://gh-proxy.org/',
    '',
  ];

  static const Duration syncThrottle = Duration(minutes: 10);
  static const String mirrorAssetPath = 'assets/hongguo/routes_mirror.json';
  static const int _maxBodyBytes = 1024 * 1024;

  static const String _keyField21 = 'hongguo_remote_field21';
  static const String _keyFlags = 'hongguo_remote_flags';
  static const String _keyHost = 'hongguo_remote_host';
  static const String _keyRemoteHosts = 'hongguo_remote_hosts';
  static const String _keyVersionCode = 'hongguo_remote_version_code';
  static const String _keyVersionName = 'hongguo_remote_version_name';
  static const String _keyChannel = 'hongguo_remote_channel';
  static const String _keyDeviceType = 'hongguo_remote_device_type';
  static const String _keyDeviceBrand = 'hongguo_remote_device_brand';
  static const String _keyOsVersion = 'hongguo_remote_os_version';
  static const String _keyOsApi = 'hongguo_remote_os_api';
  static const String _keyLastSyncMs = 'hongguo_remote_last_sync_ms';

  final HongguoTextFetcher? _fetcherOverride;
  final Future<SharedPreferences> Function() _prefsFactory;
  final Future<String?> Function()? _mirrorLoaderOverride;
  final Future<void> Function(String body)? _mirrorWriterOverride;
  final DateTime Function() _clock;

  http.Client? _client;
  bool _loaded = false;
  bool _syncing = false;
  DateTime? _lastSyncAttempt;

  /// 协议通道候选地址全表（前缀序 × 文件序，对位唐方 protocolUrls）。
  static List<String> protocolUrls() {
    return [
      for (final prefix in proxyPrefixes)
        for (final path in protocolPaths) '$prefix$protocolRawBase$path',
    ];
  }

  Future<String?> _fetch(Uri uri) async {
    final override = _fetcherOverride;
    if (override != null) return override(uri);
    try {
      _client ??= http.Client();
      final response = await _client!
          .get(
            uri,
            headers: const {'User-Agent': 'duanjuzhijia-route-sync/1.0'},
          )
          .timeout(const Duration(seconds: 6));
      if (response.statusCode != 200) return null;
      var body = utf8.decode(response.bodyBytes, allowMalformed: true);
      if (body.length > _maxBodyBytes) body = body.substring(0, _maxBodyBytes);
      return body;
    } catch (_) {
      return null;
    }
  }

  /// GitHub 五级回落里的前三级：加速1→加速2→直连，首个非空即止。
  Future<String?> _fetchGithub(String rawUrl) async {
    for (final prefix in proxyPrefixes) {
      final body = await _fetch(Uri.parse('$prefix$rawUrl'));
      if (body != null && body.isNotEmpty) return body;
    }
    return null;
  }

  /// 启动装载：落盘缓存优先，其次自有镜像（落盘刷新件→包内资产），
  /// 都没有就用包内基线并补一次同步（无缓存才补，对位唐方
  /// refreshIfStale）。全程 fail-soft，不抛错。
  Future<void> ensureLoaded() async {
    if (_loaded) return;
    _loaded = true;
    try {
      final prefs = await _prefsFactory();
      final cached = _valuesFromPrefs(prefs);
      if (cached != null) {
        current = cached;
        return;
      }
      final mirror = await _loadMirror();
      if (mirror != null) {
        final hosts = HongguoRemoteRules.hostsFromRoutesJson(mirror);
        if (hosts.isNotEmpty) {
          current = HongguoRemoteRules.merge(base: current, routeHosts: hosts);
        }
      }
      unawaited(_syncGuarded());
    } catch (_) {
      // 装载失败保持基线，不挡启动。
    }
  }

  /// 播放失败钩子：10 分钟节流内直接返回，不发任何请求。
  Future<void> notePlaybackFailure() async {
    final now = _clock();
    var last = _lastSyncAttempt;
    if (last == null) {
      try {
        final prefs = await _prefsFactory();
        final stored = prefs.getInt(_keyLastSyncMs);
        if (stored != null) {
          last = DateTime.fromMillisecondsSinceEpoch(stored);
        }
      } catch (_) {
        // 读不到落盘节流戳就只看内存戳。
      }
    }
    if (last != null && now.difference(last) < syncThrottle) return;
    _lastSyncAttempt = now;
    await _syncGuarded();
  }

  Future<void> _syncGuarded() async {
    if (_syncing) return;
    _syncing = true;
    try {
      await syncNow();
    } catch (_) {
      // 同步失败保留当前值。
    } finally {
      _syncing = false;
    }
  }

  /// 执行一次双通道同步。返回是否有任一通道拉到合法内容；
  /// 拉到才落盘（含刷新自有镜像），拉不到保留当前值不动。
  Future<bool> syncNow() async {
    var anyHit = false;

    // 线路通道：routes.json 只消费 host。
    var routeHosts = const <String>[];
    final routesBody = await _fetch(Uri.parse(routesUrl));
    if (routesBody != null && routesBody.isNotEmpty) {
      routeHosts = HongguoRemoteRules.hostsFromRoutesJson(routesBody);
      if (routeHosts.isNotEmpty) {
        anyHit = true;
        await _saveMirror(routesBody);
      }
    }

    // 协议通道：三源码逐个走加速回落，抠常量后逐项白名单校验。
    final constants = <String, String>{};
    var protocolHit = false;
    for (final path in protocolPaths) {
      final text = await _fetchGithub('$protocolRawBase$path');
      if (text == null) continue;
      protocolHit = true;
      for (final entry in HongguoRemoteRules.constantsFromKotlin(text).entries) {
        constants.putIfAbsent(entry.key, () => entry.value);
      }
    }
    if (protocolHit) anyHit = true;

    if (!anyHit) return false;
    current = HongguoRemoteRules.merge(
      base: current,
      routeHosts: routeHosts,
      constants: constants,
    );
    await _persist(current);
    return true;
  }

  HongguoRemoteValues? _valuesFromPrefs(SharedPreferences prefs) {
    if (!prefs.containsKey(_keyField21)) return null;
    final base = HongguoRemoteValues.baseline;
    final field21 = prefs.getInt(_keyField21);
    final flags = prefs.getString(_keyFlags);
    final host = prefs.getString(_keyHost);
    final versionCode = prefs.getInt(_keyVersionCode);
    final versionName = prefs.getString(_keyVersionName);
    final channel = prefs.getString(_keyChannel);
    final deviceType = prefs.getString(_keyDeviceType);
    final deviceBrand = prefs.getString(_keyDeviceBrand);
    final osVersion = prefs.getString(_keyOsVersion);
    final osApi = prefs.getString(_keyOsApi);
    // 远程线路表落盘往返：逐条过白名单、自有不入远程表、上限只挤
    // 远程。旧版没有这张表时为空表——自有线路由候选表恒占表头，
    // 不受影响。
    final remoteHosts = <String>[];
    final storedHosts = prefs.getString(_keyRemoteHosts);
    if (storedHosts != null) {
      for (final raw in storedHosts.split('\n')) {
        final host = raw.trim().toLowerCase();
        if (!HongguoRemoteRules.hostOk(host)) continue;
        if (HongguoRemoteValues.ownHosts.contains(host)) continue;
        if (!remoteHosts.contains(host)) remoteHosts.add(host);
        if (remoteHosts.length >= HongguoRemoteValues.maxRemoteHosts) break;
      }
    }
    // 落盘值同样过白名单：被篡改或旧版写坏的值不采，逐项回基线。
    return HongguoRemoteValues(
      remoteHosts: remoteHosts,
      field21: field21 != null && HongguoRemoteRules.field21Ok(field21)
          ? field21
          : base.field21,
      flagsHex: flags != null && HongguoRemoteRules.flagsOk(flags)
          ? flags.toLowerCase()
          : base.flagsHex,
      host: host != null && HongguoRemoteRules.hostOk(host)
          ? host
          : base.host,
      versionCode:
          versionCode != null && HongguoRemoteRules.versionCodeOk(versionCode)
          ? versionCode
          : base.versionCode,
      versionName:
          versionName != null && HongguoRemoteRules.versionNameOk(versionName)
          ? versionName
          : base.versionName,
      channel: channel != null && HongguoRemoteRules.channelOk(channel)
          ? channel
          : base.channel,
      deviceType:
          deviceType != null && HongguoRemoteRules.deviceTypeOk(deviceType)
          ? deviceType
          : base.deviceType,
      deviceBrand:
          deviceBrand != null && HongguoRemoteRules.deviceBrandOk(deviceBrand)
          ? deviceBrand
          : base.deviceBrand,
      osVersion: osVersion != null && HongguoRemoteRules.osVersionOk(osVersion)
          ? osVersion
          : base.osVersion,
      osApi: osApi != null && HongguoRemoteRules.osApiOk(osApi)
          ? osApi
          : base.osApi,
    );
  }

  Future<void> _persist(HongguoRemoteValues values) async {
    try {
      final prefs = await _prefsFactory();
      await prefs.setInt(_keyField21, values.field21);
      await prefs.setString(_keyFlags, values.flagsHex);
      await prefs.setString(_keyHost, values.host);
      await prefs.setString(_keyRemoteHosts, values.remoteHosts.join('\n'));
      await prefs.setInt(_keyVersionCode, values.versionCode);
      await prefs.setString(_keyVersionName, values.versionName);
      await prefs.setString(_keyChannel, values.channel);
      await prefs.setString(_keyDeviceType, values.deviceType);
      await prefs.setString(_keyDeviceBrand, values.deviceBrand);
      await prefs.setString(_keyOsVersion, values.osVersion);
      await prefs.setString(_keyOsApi, values.osApi);
      await prefs.setInt(
        _keyLastSyncMs,
        _clock().millisecondsSinceEpoch,
      );
    } catch (_) {
      // 落盘失败不影响本次当前值生效。
    }
  }

  Future<File> _mirrorFile() async {
    final support = await getApplicationSupportDirectory();
    return File('${support.path}/hongguo/routes_mirror.json');
  }

  /// 自有镜像读取：落盘刷新件优先，包内资产兜底。
  Future<String?> _loadMirror() async {
    final override = _mirrorLoaderOverride;
    if (override != null) return override();
    try {
      final file = await _mirrorFile();
      if (await file.exists()) {
        final body = await file.readAsString();
        if (body.isNotEmpty) return body;
      }
    } catch (_) {
      // 落盘件读不到就看资产。
    }
    try {
      return await rootBundle.loadString(mirrorAssetPath);
    } catch (_) {
      return null;
    }
  }

  /// 拉到新版 routes 后刷新自有镜像（落盘副本），下次冷启动先读它。
  Future<void> _saveMirror(String body) async {
    final override = _mirrorWriterOverride;
    if (override != null) {
      await override(body);
      return;
    }
    try {
      final file = await _mirrorFile();
      await file.parent.create(recursive: true);
      await file.writeAsString(body);
    } catch (_) {
      // 镜像刷新失败不影响本次同步结果。
    }
  }
}
