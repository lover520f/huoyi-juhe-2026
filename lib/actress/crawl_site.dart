import 'dart:async';
import 'dart:convert';
import 'dart:io';

/// 一键爬取的站点维度（2026-12-03 23:22/23:24 用户令）：
/// 爬取不写死 whos 一家——窗口里是**拉选清单**选站，列出
/// 的都是「我们已有现成爬法的站」，不给自由填网址的入口。
/// 站的地址与爬法都从所选条目自带：
///
/// - whos：内置第一家，走专用六面逻辑（whos_crawl.dart）。
/// - 苹果CMS（MacCMS）资源站：凡人内置站点生态
///   （assets/stations 的 py 站包）里带标准 provide 接口的
///   站，挂通用适配器——分类/分页列表/详情（含播放线路）
///   是这类站的公认接口形态。选站后先对条目自带地址探活：
///   探到标准接口才开爬；探不到给中文提示「暂不支持这个
///   站的爬法」，不许硬爬乱抓。
///
/// 清单里没有的站就不出现，本批不做「任意网址」。

/// 站点爬法类别。
enum CrawlSiteKind {
  /// whos 专用六面逻辑。
  whos,

  /// 苹果CMS 通用逻辑。
  maccms,
}

/// 拉选清单里的一家站（地址与爬法自带）。
class CrawlSiteEntry {
  const CrawlSiteEntry({
    required this.id,
    required this.name,
    required this.kind,
    this.baseUrl = '',
  });

  /// 站点 id（断点账作用域与落库分区的归属键）。
  final String id;

  /// 显示名（窗口清单与日志用）。
  final String name;

  final CrawlSiteKind kind;

  /// 接口根（maccms 用；whos 恒空，地址在专用逻辑里）。
  final String baseUrl;

  /// 爬法说明（清单里给用户看的一句）。
  String get logicLabel => switch (kind) {
    CrawlSiteKind.whos => '专用爬法（六个数据面）',
    CrawlSiteKind.maccms => '苹果CMS 通用爬法',
  };

  Map<String, Object?> toJson() => {
    'id': id,
    'name': name,
    'kind': kind.name,
    'baseUrl': baseUrl,
  };

  factory CrawlSiteEntry.fromJson(Map<String, Object?> json) => CrawlSiteEntry(
    id: '${json['id'] ?? ''}',
    name: '${json['name'] ?? ''}',
    kind:
        CrawlSiteKind.values.asNameMap()['${json['kind']}'] ??
        CrawlSiteKind.maccms,
    baseUrl: '${json['baseUrl'] ?? ''}',
  );
}

/// whos 的站点 id（设置默认值、作用域与分区的锚）。
const whosSiteId = 'whos';

/// 已知爬法站点清单：whos 第一家，其余是凡人内置站点生
/// 态（assets/stations/*.py，NAME/KEY/BASE 逐字抄录）里带
/// 标准苹果CMS provide 接口的资源站。
const crawlSiteCatalog = <CrawlSiteEntry>[
  CrawlSiteEntry(id: whosSiteId, name: 'whos', kind: CrawlSiteKind.whos),
  CrawlSiteEntry(
    id: 'aosikazy',
    name: '奥斯卡资源',
    kind: CrawlSiteKind.maccms,
    baseUrl: 'https://aosikazy1.com',
  ),
  CrawlSiteEntry(
    id: 'baofengzy',
    name: '暴风资源',
    kind: CrawlSiteKind.maccms,
    baseUrl: 'https://bfzyapi.com',
  ),
  CrawlSiteEntry(
    id: 'changzhangzy',
    name: '厂长资源',
    kind: CrawlSiteKind.maccms,
    baseUrl: 'https://api.changzhang.tv',
  ),
  CrawlSiteEntry(
    id: 'ckzy',
    name: 'CK伦理资源',
    kind: CrawlSiteKind.maccms,
    baseUrl: 'https://ckzy.me',
  ),
  CrawlSiteEntry(
    id: 'dadizy',
    name: '大地资源',
    kind: CrawlSiteKind.maccms,
    baseUrl: 'https://dadiapi.com',
  ),
  CrawlSiteEntry(
    id: 'danaizizy',
    name: '大奶子资源',
    kind: CrawlSiteKind.maccms,
    baseUrl: 'https://apidanaizi.com',
  ),
  CrawlSiteEntry(
    id: 'doudouzy',
    name: '豆豆资源',
    kind: CrawlSiteKind.maccms,
    baseUrl: 'https://api.douapi.cc',
  ),
  CrawlSiteEntry(
    id: 'dyttzy',
    name: '电影天堂资源',
    kind: CrawlSiteKind.maccms,
    baseUrl: 'http://caiji.dyttzyapi.com',
  ),
  CrawlSiteEntry(
    id: 'fanhaozy',
    name: '番号资源',
    kind: CrawlSiteKind.maccms,
    baseUrl: 'http://fhapi9.com',
  ),
  CrawlSiteEntry(
    id: 'feifanzy',
    name: '非凡资源',
    kind: CrawlSiteKind.maccms,
    baseUrl: 'http://api.ffzyapi.com',
  ),
  CrawlSiteEntry(
    id: 'guangsuzy',
    name: '光速资源',
    kind: CrawlSiteKind.maccms,
    baseUrl: 'https://api.guangsuapi.com',
  ),
  CrawlSiteEntry(
    id: 'haohuazy',
    name: '豪华资源',
    kind: CrawlSiteKind.maccms,
    baseUrl: 'https://hhzyapi.com',
  ),
  CrawlSiteEntry(
    id: 'heiheizy',
    name: '嘿嘿资源',
    kind: CrawlSiteKind.maccms,
    baseUrl: 'https://api.heiapi.cc',
  ),
  CrawlSiteEntry(
    id: 'heiliaozy',
    name: '黑料资源',
    kind: CrawlSiteKind.maccms,
    baseUrl: 'https://heiliaozyapi.com',
  ),
  CrawlSiteEntry(
    id: 'honglouzy',
    name: '红楼资源',
    kind: CrawlSiteKind.maccms,
    baseUrl: 'https://www.hlzyapi.vip',
  ),
  CrawlSiteEntry(
    id: 'hongniuzy',
    name: '红牛资源',
    kind: CrawlSiteKind.maccms,
    baseUrl: 'https://www.hongniuzy2.com',
  ),
  CrawlSiteEntry(
    id: 'hsckzy',
    name: '黄色仓库',
    kind: CrawlSiteKind.maccms,
    baseUrl: 'https://hsckzy888.com',
  ),
  CrawlSiteEntry(
    id: 'huosuzy',
    name: '火速资源',
    kind: CrawlSiteKind.maccms,
    baseUrl: 'https://api.huosuapi.cc',
  ),
  CrawlSiteEntry(
    id: 'huyazy',
    name: '虎牙资源',
    kind: CrawlSiteKind.maccms,
    baseUrl: 'https://www.huyaapi.com',
  ),
  CrawlSiteEntry(
    id: 'ikunzy',
    name: 'iKun资源',
    kind: CrawlSiteKind.maccms,
    baseUrl: 'https://ikunzyapi.com',
  ),
  CrawlSiteEntry(
    id: 'jipinzy',
    name: '极品资源',
    kind: CrawlSiteKind.maccms,
    baseUrl: 'https://jipinvip1.com',
  ),
  CrawlSiteEntry(
    id: 'jisuzy',
    name: '极速资源',
    kind: CrawlSiteKind.maccms,
    baseUrl: 'https://jszyapi.com',
  ),
  CrawlSiteEntry(
    id: 'jjzy',
    name: '吉吉资源',
    kind: CrawlSiteKind.maccms,
    baseUrl: 'http://caiji.jjzyapi.com',
  ),
  CrawlSiteEntry(
    id: 'jkunzy',
    name: 'jkun资源',
    kind: CrawlSiteKind.maccms,
    baseUrl: 'https://jkunzyapi.com',
  ),
  CrawlSiteEntry(
    id: 'jp98zy',
    name: '精品98',
    kind: CrawlSiteKind.maccms,
    baseUrl: 'https://jp98.vip',
  ),
  CrawlSiteEntry(
    id: 'kuaichezy',
    name: '快车资源',
    kind: CrawlSiteKind.maccms,
    baseUrl: 'https://caiji.kuaichezy.org',
  ),
  CrawlSiteEntry(
    id: 'laosepzy',
    name: '老色P资源',
    kind: CrawlSiteKind.maccms,
    baseUrl: 'https://apilsbzy1.com',
  ),
  CrawlSiteEntry(
    id: 'lebozy',
    name: '乐播资源',
    kind: CrawlSiteKind.maccms,
    baseUrl: 'https://lbapi9.com',
  ),
  CrawlSiteEntry(
    id: 'mangguozy',
    name: '芒果资源',
    kind: CrawlSiteKind.maccms,
    baseUrl: 'https://caiji.mgzyapi.com',
  ),
  CrawlSiteEntry(
    id: 'maoyanzy',
    name: '猫眼资源',
    kind: CrawlSiteKind.maccms,
    baseUrl: 'https://api.maoyanapi.top',
  ),
  CrawlSiteEntry(
    id: 'moduzy',
    name: '魔都资源',
    kind: CrawlSiteKind.maccms,
    baseUrl: 'https://www.mdzyapi.com',
  ),
  CrawlSiteEntry(
    id: 'naixxzy',
    name: '奶香香资源',
    kind: CrawlSiteKind.maccms,
    baseUrl: 'https://naixxzy.com',
  ),
  CrawlSiteEntry(
    id: 'niuniuzy',
    name: '牛牛资源',
    kind: CrawlSiteKind.maccms,
    baseUrl: 'https://api.niuniuzy.me',
  ),
  CrawlSiteEntry(
    id: 'okzy',
    name: 'ok资源站',
    kind: CrawlSiteKind.maccms,
    baseUrl: 'http://api.okzyw.net',
  ),
  CrawlSiteEntry(
    id: 'souavzy',
    name: '搜av资源',
    kind: CrawlSiteKind.maccms,
    baseUrl: 'https://api.souavzyw.net',
  ),
  CrawlSiteEntry(
    id: 'subozy',
    name: '速播资源',
    kind: CrawlSiteKind.maccms,
    baseUrl: 'https://subocj.com',
  ),
  CrawlSiteEntry(
    id: 'suonizy',
    name: '索尼资源',
    kind: CrawlSiteKind.maccms,
    baseUrl: 'https://suoniapi.com',
  ),
  CrawlSiteEntry(
    id: 'taohuazy',
    name: '桃花资源',
    kind: CrawlSiteKind.maccms,
    baseUrl: 'https://thzy1.me',
  ),
  CrawlSiteEntry(
    id: 'tianyazy',
    name: '天涯资源',
    kind: CrawlSiteKind.maccms,
    baseUrl: 'https://tyyszyapi.com',
  ),
  CrawlSiteEntry(
    id: 'wsyzy',
    name: '无水印资源',
    kind: CrawlSiteKind.maccms,
    baseUrl: 'https://api.wsyzy.net',
  ),
  CrawlSiteEntry(
    id: 'wujinzy',
    name: '无尽资源',
    kind: CrawlSiteKind.maccms,
    baseUrl: 'https://api.wujinapi.me',
  ),
  CrawlSiteEntry(
    id: 'xiguazy',
    name: '西瓜资源',
    kind: CrawlSiteKind.maccms,
    baseUrl: 'https://caiji.xgzyapi.com',
  ),
  CrawlSiteEntry(
    id: 'xingbazy',
    name: '杏吧资源',
    kind: CrawlSiteKind.maccms,
    baseUrl: 'https://xingba111.com',
  ),
  CrawlSiteEntry(
    id: 'xingyezy',
    name: '星夜资源站',
    kind: CrawlSiteKind.maccms,
    baseUrl: 'https://xyezy.com',
  ),
  CrawlSiteEntry(
    id: 'yayazy',
    name: '鸭鸭资源',
    kind: CrawlSiteKind.maccms,
    baseUrl: 'https://cj.yayazy.net',
  ),
  CrawlSiteEntry(
    id: 'yinghuazy',
    name: '樱花资源',
    kind: CrawlSiteKind.maccms,
    baseUrl: 'https://m3u8.apiyhzy.com',
  ),
  CrawlSiteEntry(
    id: 'yuanlibzy',
    name: '免费资源站',
    kind: CrawlSiteKind.maccms,
    baseUrl: 'https://yuanlib.com',
  ),
  CrawlSiteEntry(
    id: 'yutuzy',
    name: '玉兔资源',
    kind: CrawlSiteKind.maccms,
    baseUrl: 'https://apiyutu.com',
  ),
  CrawlSiteEntry(
    id: 'zuidazy',
    name: '最大资源',
    kind: CrawlSiteKind.maccms,
    baseUrl: 'https://api.zuidapi.com',
  ),
];

/// 按 id 查清单；查不到回 null（清单外的站不爬）。
CrawlSiteEntry? crawlSiteById(String id) {
  for (final entry in crawlSiteCatalog) {
    if (entry.id == id) return entry;
  }
  return null;
}

// ---------- 苹果CMS 通用逻辑 ----------

/// 取页器：给完整 URL 回正文；取不到回空串。测试注入假件。
typedef MaccmsFetcher = Future<String> Function(String url);

/// 取页失败分类（探活与日志据此给中文结论：是超时、连
/// 不上、站点回了错码，还是回包是空的——不许一律吞成
/// 「没取到」）。
enum MaccmsFetchFailureKind { timeout, network, badStatus, empty }

/// 一次取页失败的原因（短句，给日志与探活结论用）。
class MaccmsFetchFailure {
  const MaccmsFetchFailure(this.kind, this.detail);

  final MaccmsFetchFailureKind kind;

  /// 中文短句（如「超时（20 秒没取到）」）。
  final String detail;
}

/// 苹果CMS 取页实现：dart:io 直取（资源站多为直连口）。
///
/// 三个口径（2026-12-05 假死修复，对齐 whos 取页器）：
/// - **全程总时限**：单次尝试从 getUrl 起算封顶
///   （[attemptTimeout]）——连接（含 DNS 解析）、发请求、
///   读正文共用一条线，超时强断连接收口。此前 getUrl 没
///   包超时、connectionTimeout 又不含 DNS，手机上 DNS 被
///   VPN/网络拖住时这一句能长时间不返、整条探活假死。
/// - **逐次尝试日志**：失败不许静默吞掉——第几次、失败类
///   别经 [onAttemptLog] 出声；最近一次失败记在
///   [lastFailure]（成功清零），探活据此给结论。
/// - **代理口径同 whos**：读环境变量，NO_PROXY 名单内的
///   主机直连（桌面/测试环境有 egress 代理；手机上没有
///   就是直连，梯子由系统承接）。
class HttpMaccmsFetcher {
  HttpMaccmsFetcher({
    HttpClient Function()? clientFactory,
    Future<void> Function(Duration)? sleep,
    this.attemptTimeout = const Duration(seconds: 20),
    this.maxAttempts = 2,
    this.retryDelay = const Duration(seconds: 2),
  }) : _clientFactory = clientFactory ?? (() => HttpClient()),
       _sleep = sleep ?? Future.delayed;

  final HttpClient Function() _clientFactory;
  final Future<void> Function(Duration) _sleep;

  /// 单次尝试总时限（从 getUrl 起算封顶）。
  final Duration attemptTimeout;

  /// 常规取页的尝试次数（首取＋重试）。
  final int maxAttempts;

  /// 重试间隔。
  final Duration retryDelay;

  /// 最近一次取页失败的原因（成功后清零）。
  MaccmsFetchFailure? lastFailure;

  /// 逐次尝试日志出口（服务层接进日志框：取不到不许静
  /// 默重试，第几次、什么错——只打中文短句）。
  void Function(String message)? onAttemptLog;

  Future<String> call(String url) async {
    for (var attempt = 1; attempt <= maxAttempts; attempt++) {
      if (attempt > 1) await _sleep(retryDelay);
      final (body, failure) = await _fetchOnce(url);
      if (body != null && body.isNotEmpty) {
        lastFailure = null;
        return body;
      }
      final f =
          failure ??
          const MaccmsFetchFailure(MaccmsFetchFailureKind.empty, '回包是空的');
      lastFailure = f;
      if (attempt < maxAttempts) {
        onAttemptLog?.call(
          '取页第 $attempt 次没取到（${f.detail}），'
          '${retryDelay.inSeconds} 秒后重试：$url',
        );
      } else {
        onAttemptLog?.call('取页第 $attempt 次没取到（${f.detail}）：$url');
      }
    }
    return '';
  }

  /// 探活专用取页：单次尝试、不叠重试（探活的候选限时
  /// 与总预算在探活层另行封顶）；失败原因同样记
  /// [lastFailure]，日志由探活层逐候选打。
  Future<String> probeCall(String url) async {
    final (body, failure) = await _fetchOnce(url);
    if (body != null && body.isNotEmpty) {
      lastFailure = null;
      return body;
    }
    lastFailure =
        failure ??
        const MaccmsFetchFailure(MaccmsFetchFailureKind.empty, '回包是空的');
    return '';
  }

  /// 单次尝试：全程包在 [attemptTimeout] 里（从 getUrl
  /// 起算），到点强断连接让挂在 DNS/建连/读正文上的等
  /// 待立即收口。回 (正文, null) 或 (null, 失败分类)。
  Future<(String?, MaccmsFetchFailure?)> _fetchOnce(String url) async {
    final client = _clientFactory();
    try {
      _applyProxy(client);
      client.connectionTimeout = attemptTimeout;
      final (:statusCode, :body) = await _fetchRaw(client, url).timeout(
        attemptTimeout,
        onTimeout: () {
          client.close(force: true);
          throw TimeoutException('取页超过 ${attemptTimeout.inSeconds} 秒');
        },
      );
      if (statusCode != 200) {
        return (
          null,
          MaccmsFetchFailure(
            MaccmsFetchFailureKind.badStatus,
            '站点回了 HTTP $statusCode',
          ),
        );
      }
      if (body.isEmpty) {
        return (
          null,
          const MaccmsFetchFailure(MaccmsFetchFailureKind.empty, '回包是空的'),
        );
      }
      return (body, null);
    } on TimeoutException {
      return (
        null,
        MaccmsFetchFailure(
          MaccmsFetchFailureKind.timeout,
          '超时（${attemptTimeout.inSeconds} 秒没取到）',
        ),
      );
    } catch (_) {
      return (
        null,
        const MaccmsFetchFailure(MaccmsFetchFailureKind.network, '网络连不上'),
      );
    } finally {
      client.close(force: true);
    }
  }

  /// 一次裸取：回状态码与正文（正文按 UTF-8 解；非 200
  /// 只排空回状态码）。总时限由 [_fetchOnce] 在外层包。
  Future<({int statusCode, String body})> _fetchRaw(
    HttpClient client,
    String url,
  ) async {
    final request = await client.getUrl(Uri.parse(url));
    request.headers.set(
      HttpHeaders.userAgentHeader,
      'Mozilla/5.0 (Linux; Android 13) AppleWebKit/537.36 '
      'Chrome/120.0 Mobile Safari/537.36',
    );
    request.headers.set(HttpHeaders.acceptHeader, 'application/json');
    final response = await request.close();
    if (response.statusCode != 200) {
      await response.drain<void>();
      return (statusCode: response.statusCode, body: '');
    }
    final body = await response.transform(utf8.decoder).join();
    return (statusCode: 200, body: body);
  }

  /// 环境代理接线（与 whos 取页器同口径）：有代理变量才
  /// 挂；NO_PROXY 名单内的主机直连，免得本地/内网地址被
  /// 代理带偏。
  void _applyProxy(HttpClient client) {
    final proxy =
        Platform.environment['HTTPS_PROXY'] ??
        Platform.environment['https_proxy'] ??
        Platform.environment['HTTP_PROXY'] ??
        Platform.environment['http_proxy'];
    if (proxy == null || proxy.isEmpty) return;
    final authority = Uri.parse(proxy).authority;
    final noProxy =
        (Platform.environment['NO_PROXY'] ??
                Platform.environment['no_proxy'] ??
                '')
            .split(',')
            .map((e) => e.trim().toLowerCase())
            .where((e) => e.isNotEmpty)
            .toSet();
    client.findProxy = (uri) => noProxy.contains(uri.host.toLowerCase())
        ? 'DIRECT'
        : 'PROXY $authority';
  }
}

/// provide 接口的候选路径（JSON 形态优先，老形态兜底）。
List<String> maccmsApiCandidates(String baseUrl) {
  final base = baseUrl.replaceAll(RegExp(r'/+$'), '');
  return ['$base/api.php/provide/vod/at/json', '$base/api.php/provide/vod'];
}

/// 解一个 provide 回包：必须是 JSON 对象且 code == 1（资
/// 源站公认成功码）；不合回 null。
Map<String, Object?>? decodeMaccmsReply(String body) {
  if (body.isEmpty) return null;
  try {
    final decoded = jsonDecode(body);
    if (decoded is! Map) return null;
    final map = decoded.map((k, v) => MapEntry('$k', v));
    if ((map['code'] as num?)?.toInt() != 1) return null;
    return map;
  } catch (_) {
    return null;
  }
}

/// 探活判定：对所选条目自带地址逐个候选打 ac=list 第一
/// 页，回包是标准形态（code=1 且带 list 数组）才算探到。
/// 回命中的接口根（含候选路径）；全不中回 null——调用方
/// 据此给「暂不支持这个站的爬法」，不许硬爬。
Future<String?> probeMaccmsApi(MaccmsFetcher fetcher, String baseUrl) async {
  final result = await probeMaccmsApiDetailed(fetcher, baseUrl);
  return result.apiBase;
}

/// 探活结果：命中的接口根（没探到为 null）＋是否收到过
/// 任何回包正文——调用方据此分清「回了内容但不是标准
/// 接口」与「根本没连上」两种结论。
typedef MaccmsProbeResult = ({String? apiBase, bool sawBody});

/// 探活（带预算收口）：逐候选打日志（命中不打、由调用
/// 方报喜）、单候选限时 [candidateTimeout]、总预算
/// [budget]——取页器或网络假死（连接永不返回）时探活必
/// 在预算内收口，不再让用户对着静止的「正在探活」干等
/// （2026-12-05 假死修复：此前无总时限、无日志，最坏约
/// 6 分钟全程零反馈）。
Future<MaccmsProbeResult> probeMaccmsApiDetailed(
  MaccmsFetcher fetcher,
  String baseUrl, {
  Duration candidateTimeout = const Duration(seconds: 25),
  Duration budget = const Duration(seconds: 60),
  void Function(String message)? log,
}) async {
  final watch = Stopwatch()..start();
  var sawBody = false;
  for (final candidate in maccmsApiCandidates(baseUrl)) {
    final remaining = budget - watch.elapsed;
    if (remaining <= Duration.zero) break;
    final limit = candidateTimeout < remaining ? candidateTimeout : remaining;
    final host = Uri.parse(candidate).host;
    var body = '';
    var timedOut = false;
    try {
      body = await fetcher('$candidate?ac=list&pg=1').timeout(limit);
    } on TimeoutException {
      timedOut = true;
    }
    if (body.isNotEmpty) sawBody = true;
    final reply = decodeMaccmsReply(body);
    if (reply != null && reply['list'] is List) {
      return (apiBase: candidate, sawBody: true);
    }
    if (timedOut) {
      log?.call('[探活] $host 迟迟没回音（探活限时已到，跳过这个候选）');
    } else if (body.isNotEmpty) {
      log?.call('[探活] $host 回了内容，但不是标准苹果CMS接口');
    } else {
      log?.call('[探活] $host 没连上');
    }
  }
  return (apiBase: null, sawBody: sawBody);
}

/// 分类一条（provide 回包 class 数组）。
class MaccmsCategory {
  const MaccmsCategory({required this.typeId, required this.typeName});

  final int typeId;
  final String typeName;

  Map<String, Object?> toJson() => {'id': typeId, 'name': typeName};

  factory MaccmsCategory.fromJson(Map<String, Object?> json) => MaccmsCategory(
    typeId: (json['id'] as num?)?.toInt() ?? 0,
    typeName: '${json['name'] ?? ''}',
  );
}

/// 从 ac=list 回包取分类清单。
List<MaccmsCategory> parseMaccmsCategories(Map<String, Object?> reply) {
  final raw = reply['class'];
  if (raw is! List) return const [];
  final out = <MaccmsCategory>[];
  for (final item in raw) {
    if (item is! Map) continue;
    final id = (item['type_id'] as num?)?.toInt() ?? 0;
    final name = '${item['type_name'] ?? ''}'.trim();
    if (id > 0 && name.isNotEmpty) {
      out.add(MaccmsCategory(typeId: id, typeName: name));
    }
  }
  return out;
}

/// 列表一条（ac=list 的 list 数组元素，详情前的瘦身形）。
class MaccmsListItem {
  const MaccmsListItem({
    required this.vodId,
    required this.name,
    this.typeId = 0,
    this.typeName = '',
    this.pic = '',
    this.remarks = '',
    this.year = '',
    this.area = '',
    this.playFrom = '',
  });

  final int vodId;
  final String name;
  final int typeId;
  final String typeName;
  final String pic;
  final String remarks;
  final String year;
  final String area;

  /// 列表回包带的线路名（逗号分隔，详情为准，这里只留痕）。
  final String playFrom;

  Map<String, Object?> toJson() => {
    'vod_id': vodId,
    'name': name,
    'type_id': typeId,
    'type_name': typeName,
    'pic': pic,
    'remarks': remarks,
    'year': year,
    'area': area,
    'play_from': playFrom,
  };

  /// 接口原键（vod_name/vod_pic/…）与自家 toJson 键都认：
  /// 解析回包走接口键、断点账回读走自家键。
  factory MaccmsListItem.fromJson(Map<String, Object?> json) => MaccmsListItem(
    vodId: (json['vod_id'] as num?)?.toInt() ?? 0,
    name: '${json['vod_name'] ?? json['name'] ?? ''}',
    typeId: (json['type_id'] as num?)?.toInt() ?? 0,
    typeName: '${json['type_name'] ?? ''}',
    pic: '${json['vod_pic'] ?? json['pic'] ?? ''}',
    remarks: '${json['vod_remarks'] ?? json['remarks'] ?? ''}',
    year: '${json['vod_year'] ?? json['year'] ?? ''}',
    area: '${json['vod_area'] ?? json['area'] ?? ''}',
    playFrom: '${json['vod_play_from'] ?? json['play_from'] ?? ''}',
  );
}

/// 列表页解析：总页数/总数/条目。
({int pageCount, int total, List<MaccmsListItem> items}) parseMaccmsListPage(
  Map<String, Object?> reply,
) {
  final items = <MaccmsListItem>[];
  final raw = reply['list'];
  if (raw is List) {
    for (final item in raw) {
      if (item is! Map) continue;
      final parsed = MaccmsListItem.fromJson(
        item.map((k, v) => MapEntry('$k', v)),
      );
      if (parsed.vodId > 0) items.add(parsed);
    }
  }
  return (
    pageCount: (reply['pagecount'] as num?)?.toInt() ?? 0,
    total: (reply['total'] as num?)?.toInt() ?? items.length,
    items: items,
  );
}

/// 一条播放线路（详情 vod_play_url 按线路拆开后的一路）。
class MaccmsPlayLine {
  const MaccmsPlayLine({required this.from, required this.episodes});

  /// 线路名（vod_play_from 对应段，如 bfzym3u8）。
  final String from;

  /// 分集：（集名， 播放地址）。
  final List<({String name, String url})> episodes;

  Map<String, Object?> toJson() => {
    'from': from,
    'episodes': [
      for (final ep in episodes) {'name': ep.name, 'url': ep.url},
    ],
  };

  factory MaccmsPlayLine.fromJson(Map<String, Object?> json) => MaccmsPlayLine(
    from: '${json['from'] ?? ''}',
    episodes: [
      for (final ep in (json['episodes'] as List? ?? const []))
        if (ep is Map) (name: '${ep['name'] ?? ''}', url: '${ep['url'] ?? ''}'),
    ],
  );
}

/// 详情一条（ac=detail）：在列表字段之外带播放线路与简介。
class MaccmsDetail {
  const MaccmsDetail({
    required this.item,
    this.lines = const [],
    this.blurb = '',
    this.actor = '',
    this.director = '',
  });

  final MaccmsListItem item;
  final List<MaccmsPlayLine> lines;
  final String blurb;
  final String actor;
  final String director;

  Map<String, Object?> toJson() => {
    ...item.toJson(),
    'lines': [for (final line in lines) line.toJson()],
    'blurb': blurb,
    'actor': actor,
    'director': director,
  };

  factory MaccmsDetail.fromJson(Map<String, Object?> json) => MaccmsDetail(
    item: MaccmsListItem.fromJson(json),
    lines: [
      for (final line in (json['lines'] as List? ?? const []))
        if (line is Map)
          MaccmsPlayLine.fromJson(line.map((k, v) => MapEntry('$k', v))),
    ],
    blurb: '${json['blurb'] ?? ''}',
    actor: '${json['actor'] ?? ''}',
    director: '${json['director'] ?? ''}',
  );
}

/// 播放串拆解（公认格式）：vod_play_from 与 vod_play_url
/// 都以 `$$$` 分线路；线路内以 `#` 分集；每集 `集名$地址`
/// （无 `$` 时整段就是地址、集名用序号）。
List<MaccmsPlayLine> parseMaccmsPlayLines({
  required String playFrom,
  required String playUrl,
}) {
  if (playUrl.trim().isEmpty) return const [];
  final froms = playFrom.split('\$\$\$');
  final groups = playUrl.split('\$\$\$');
  final out = <MaccmsPlayLine>[];
  for (var i = 0; i < groups.length; i++) {
    final from = i < froms.length ? froms[i].trim() : '';
    final episodes = <({String name, String url})>[];
    for (final rawEp in groups[i].split('#')) {
      final ep = rawEp.trim();
      if (ep.isEmpty) continue;
      final cut = ep.indexOf('\$');
      if (cut < 0) {
        episodes.add((name: '第${episodes.length + 1}集', url: ep));
      } else {
        final name = ep.substring(0, cut).trim();
        final url = ep.substring(cut + 1).trim();
        if (url.isEmpty) continue;
        episodes.add((
          name: name.isEmpty ? '第${episodes.length + 1}集' : name,
          url: url,
        ));
      }
    }
    if (episodes.isNotEmpty) {
      out.add(MaccmsPlayLine(from: from, episodes: episodes));
    }
  }
  return out;
}

/// 从 ac=detail 回包取详情条目（list 数组逐条）。
List<MaccmsDetail> parseMaccmsDetails(Map<String, Object?> reply) {
  final raw = reply['list'];
  if (raw is! List) return const [];
  final out = <MaccmsDetail>[];
  for (final item in raw) {
    if (item is! Map) continue;
    final map = item.map((k, v) => MapEntry('$k', v));
    final parsed = MaccmsListItem.fromJson(map);
    if (parsed.vodId <= 0) continue;
    out.add(
      MaccmsDetail(
        item: parsed,
        lines: parseMaccmsPlayLines(
          playFrom: '${map['vod_play_from'] ?? ''}',
          playUrl: '${map['vod_play_url'] ?? ''}',
        ),
        blurb: '${map['vod_blurb'] ?? map['vod_content'] ?? ''}',
        actor: '${map['vod_actor'] ?? ''}',
        director: '${map['vod_director'] ?? ''}',
      ),
    );
  }
  return out;
}
