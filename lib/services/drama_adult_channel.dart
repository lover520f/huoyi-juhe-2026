import 'dart:async';
import 'dart:math';

import '../models/media_item.dart';
import 'adult_site_order.dart';
import 'api_client.dart';
import 'drama_site_content.dart';
import 'drama_sites.dart';
import 'source_registry.dart';

/// 短剧区「成人」档的跨站混合推荐。
///
/// 与推荐 feed 的成人混入（`drama_feed_adult_mix.dart`）分工：混入往
/// 推荐流里插**影视站**的卡；本档是独立频道，装**成人短剧站**的推荐，
/// 跨站交错混合成一列三列海报格（短剧区瀑布格同款卡），点卡走
/// `openDramaSiteItem` 进原站详情/播放链，不新造详情页与播放页。
/// 形态照鸿蒙番茄 7dfa02a 原样移植，只按凡人现行口径改门禁一处（见下）。
///
/// 站池 = 短剧区自己的站表（[SourceRegistry.visibleShortDramaSites]，
/// 内置 + 已启用导入站），成人判据与源壳同款（显示名 🔞 前缀，
/// `readingZoneIsAdultEntry` 的条目判据在 DramaSite 形态下只剩名字
/// 一路）。门禁口径与源壳的差别只在分档锁：源壳按境界分档表过滤，
/// 凡人的分档/修为整套已随修仙体系摘除（全站直通，与混入池
/// `adultMixPool` 的既有改编先例一致），且源壳出厂总开关本就关着
/// 分档锁（合法档位恒解锁）——两边现行行为一致：在表里的站不另设
/// 锁、不在表里的站同样不另设锁（短剧区不分档是源壳既有惯例）。
/// 调用方据池子是否为空决定这一档进不进频道条。
///
/// 活站优先靠当场取数过滤：每站先取真实首分类再取第 1 页（与混入
/// 同一口径：核心站登记里只有「全部」兜底、直取多半是空），取不到
/// /超时/回空的站直接跳过、不进列、不报错整列；不为这一档另造
/// 站点健康系统。本函数永不抛错：全站失败回空列表，调用方给空态。

/// 一轮取数的站数窗口：一波并发试这么多站，不够再开下一波。
const int adultDramaSiteWave = 4;

/// 一轮最多试的站数：两波。死站再多也不无限换站。
const int adultDramaSiteAttempts = adultDramaSiteWave * 2;

/// 每站最多留的条目数（首分类第 1 页前几条）。
const int adultDramaItemsPerSite = 4;

/// 一轮混合最多留的条目数。
const int adultDramaMaxEntries = 48;

/// widget 层超时余量：与混入同口径（ApiClient 预算 + 5 秒兜底）。
const Duration _clientTimeoutMargin = Duration(seconds: 5);

/// 一条成人档条目：格卡用的条目 + 点开详情要的原站条目。
class AdultDramaEntry {
  const AdultDramaEntry({
    required this.item,
    required this.siteId,
    required this.siteItem,
  });

  /// 格卡条目（`kind: 'video'`，卡片下标「短剧」；`categories` 只放
  /// 站名作来源副标题，`ep` 放原站备注（集数/更新状态），不谎报）。
  final MediaItem item;

  /// 原站 id（`openDramaSiteItem` 用它取客户端、进详情页）。
  final String siteId;

  /// 原站条目原样（详情页的初始标题/封面/备注都从它来，不重建）。
  final DramaSiteItem siteItem;
}

/// 该短剧站是不是成人站：显示名带 🔞 前缀（全仓成人站的登记规则，
/// 与 `readingZoneIsAdultEntry` 的名字判据同款）。
bool isAdultDramaSite(DramaSite site) => site.name.trimLeft().startsWith('🔞');

/// 成人档站池：短剧区站表里的成人站。
///
/// [sites] 为空时读短剧区现行站表（内置 + 已启用导入站，已按短剧
/// 判据过滤）；测试注入假站表。同一裸 id 只留一行（种子/jar 行在
/// 站表层已去重，这里再兜一层，防注入表重复）。凡人无分档锁（见
/// 文件头），池里不做任何可见性过滤——与影视区混入池同口径。
List<DramaSite> adultDramaPool({List<DramaSite>? sites}) {
  final source =
      sites ??
      SourceRegistry.instance.visibleShortDramaSites(
        types: {ContentType.video, ContentType.mixed},
      );
  final out = <DramaSite>[];
  final seen = <String>{};
  for (final site in source) {
    if (!isAdultDramaSite(site)) continue;
    final bareId = adultSiteIdForUnifiedId(site.id);
    if (!seen.add(bareId)) continue;
    out.add(site);
  }
  return out;
}

/// 把各站的条目交错成一列：轮流从每个站取下一条，第一站的第一条、
/// 第二站的第一条……再回第一站的第二条。纯函数，同输入同输出。
/// 某站先取完就跳过它，其余站继续轮。
List<AdultDramaEntry> interleaveAdultDramaSites(
  List<List<AdultDramaEntry>> perSite,
) {
  final out = <AdultDramaEntry>[];
  var index = 0;
  var added = true;
  while (added) {
    added = false;
    for (final entries in perSite) {
      if (index < entries.length) {
        out.add(entries[index]);
        added = true;
      }
    }
    index++;
  }
  return out;
}

/// 取一轮成人档混合推荐：从站池随机洗牌，分波取数——每波
/// [adultDramaSiteWave] 站并发，一轮最多试 [adultDramaSiteAttempts]
/// 站；活站（取到内容的站）的条目交错混合，总量封顶
/// [adultDramaMaxEntries]。池子空 / 全站失败 / 全回空时回空列表，
/// 调用方给中文空态。本函数永不抛错（调用方是进档/刷新取数，
/// 抛错只会变成未处理异步错误）。`sites` 与 `clientForSite` 是测试
/// 注入缝；`random` 为空时用默认随机源。
Future<List<AdultDramaEntry>> fetchAdultDramaMix({
  List<DramaSite>? sites,
  Future<DramaSiteContentClient?> Function(String siteId)? clientForSite,
  Random? random,
}) async {
  try {
    final pool = adultDramaPool(sites: sites);
    if (pool.isEmpty) return const [];
    final shuffled = pool.toList()..shuffle(random ?? Random());
    final perSite = <List<AdultDramaEntry>>[];
    var collected = 0;
    for (
      var start = 0;
      start < shuffled.length &&
          start < adultDramaSiteAttempts &&
          collected < adultDramaMaxEntries;
      start += adultDramaSiteWave
    ) {
      final wave = shuffled.skip(start).take(adultDramaSiteWave);
      final results = await Future.wait([
        for (final site in wave) _fetchOneSite(site, clientForSite),
      ]);
      for (final result in results) {
        if (result.isEmpty) continue;
        perSite.add(result);
        collected += result.length;
      }
    }
    return interleaveAdultDramaSites(perSite)
        .take(adultDramaMaxEntries)
        .toList(growable: false);
  } catch (_) {
    return const [];
  }
}

/// 取一个站的推荐条目：真实首分类第 1 页前 [adultDramaItemsPerSite]
/// 条。任一步失败/超时/回空都回空列表（调用方跳过该站）。
///
/// 不做逐条验活：本档的卡点开走原站详情链（与站源浏览格同路），
/// 详情链自己处理取流失败；验活是推荐 feed 内联起播才需要的
/// （混入那边做），格卡不需要为此把整页详情都解析一遍。
Future<List<AdultDramaEntry>> _fetchOneSite(
  DramaSite site,
  Future<DramaSiteContentClient?> Function(String siteId)? clientForSite,
) async {
  try {
    final client = clientForSite != null
        ? await clientForSite(site.id)
        : dramaSiteContentClient(site.id) ??
              await SourceRegistry.instance.clientFor(site.id);
    if (client == null) return const [];
    // 先取真实首分类再取列表（与混入同口径，理由见彼处注释）。
    // 分类取不到就回落 'all'；超时按 ApiClient 预算 + 余量，不盖帽。
    var categoryId = 'all';
    try {
      final categories = await client.categories().timeout(
        ApiClient.dramaCategoriesTimeout + _clientTimeoutMargin,
      );
      final usable = categories
          .where((c) => c.id.isNotEmpty && c.id != 'all')
          .toList();
      if (usable.isNotEmpty) {
        categoryId = usable.first.id;
      } else if (categories.isNotEmpty) {
        categoryId = categories.first.id;
      }
    } catch (_) {}
    final page = await client
        .catalog(categoryId, 1)
        .timeout(ApiClient.dramaCatalogTimeout + _clientTimeoutMargin);
    return [
      for (final item in page.items.take(adultDramaItemsPerSite))
        AdultDramaEntry(
          item: MediaItem(
            id: 'adultdrama:${site.id}:${item.id}',
            title: item.title,
            cover: item.cover,
            author: '',
            badge: '',
            ep: item.remark,
            kind: 'video',
            categories: [site.name],
          ),
          siteId: site.id,
          siteItem: item,
        ),
    ];
  } catch (_) {
    return const [];
  }
}
