import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';

import '../cloud_drive/cloud_drive_client.dart';
import '../cloud_drive/cloud_drive_factory.dart';
import '../models/chapter_media.dart';
import '../models/media_item.dart';
import '../models/playlet_comment.dart';
import '../models/series_detail.dart';
import '../pages/engine_audio_page.dart';
import '../pages/engine_reading_detail_page.dart';
import '../pages/comic_reader_page.dart';
import '../pages/kernel_player_page.dart';
import '../pages/reader_page.dart';
import '../pages/search_page.dart';
import '../pages/series_detail_page.dart';
import '../pages/site_browse_page.dart';
import 'drama_playback.dart';
import 'drama_site_content.dart';
import 'drama_site_search.dart';
import 'drama_sites.dart';
import 'engine_reading_store.dart';
import 'hgtv_content.dart';
import 'hongguo_danmaku.dart';
import 'hongguo_seasons.dart';
import 'library_store.dart';
import 'midnight_gate.dart';
import 'player_kernel.dart';
import 'player_preferences.dart';
import 'reader_history.dart';
import 'episode_source_cache.dart';
import 'local_media_proxy.dart';
import 'media_history_store.dart';
import 'nonvideo_play.dart';
import 'shelf_store.dart';
import 'source_registry.dart';
import 'package:fqapp/widgets/xp/xp_dialog.dart';

/// 外站剧集的详情与播放入口：只用原始站点的详情页与播放页。
/// 详情页拿目录与标题封面，播放页拿选集与取流；评论与底部信息
/// 外站没有，不去原站接口取，返回空页，避免把外站 id 送去原站查。
/// 外站取流预加载：当前集解析完后，后台预取后面两集的播放地址，
///
/// 切到下一集时先命中缓存，不再等一次接口；预取失败直接丢弃，
///
/// 不影响当前播放。解析结果进进程内全局缓存
/// （DramaPlaySourceCache，键是站 + 视频 + 集，成功才缓存，10 分钟
/// 过期）：切到别的站、再切回来也不重新解析；退出进程即清空，不落盘。
/// 外来壳代理地址判定（可单测）：回环 host + 路径含 proxy，且不是
/// 本代理自己的会话地址（本代理地址也回环，但 owns 判定在前）。
bool isForeignProxyUrl(String url) {
  final uri = Uri.tryParse(url);
  if (uri == null) return false;
  if (uri.host != '127.0.0.1' && uri.host != 'localhost') return false;
  if (!uri.path.contains('proxy')) return false;
  return !LocalMediaProxy.instance.owns(url);
}

/// 外来壳代理地址解包（可单测）：从 127.0.0.1:9978/proxy 这类外壳代理
/// 地址里取出真正的上游地址；取不出（查询是不透明令牌、只能由蜘蛛
/// 自己的 localProxy 解析）时回空，调用方改走蜘蛛 localProxy 会话。
/// 常见形态：?url=、?u=、?target=、?src=、?link=、?playUrl=（值已解码
/// 一次，双重编码的再解一次），以及整个查询串本身就是一条 urlencoded
/// 上游地址；查询里带的 header/headers（JSON 对象）一并取出。
/// 注意：本函数只看查询形态，不判定是不是外来代理地址；生产调用方
/// 先过 isForeignProxyUrl 再调它，避免把正常带 url 参数的接口误解包。
({String target, Map<String, String> headers})? unwrapForeignProxyUrl(
  String url,
) {
  final uri = Uri.tryParse(url);
  if (uri == null || uri.query.isEmpty) return null;
  String? candidate;
  for (final key in const [
    'url',
    'u',
    'target',
    'src',
    'link',
    'playUrl',
    'playurl',
  ]) {
    final value = uri.queryParameters[key];
    if (value != null && value.isNotEmpty) {
      candidate = value;
      break;
    }
  }
  candidate ??= uri.query;
  var decoded = candidate;
  for (var i = 0; i < 2; i++) {
    if (decoded.contains('%3A') ||
        decoded.contains('%2F') ||
        decoded.contains('%3a') ||
        decoded.contains('%2f')) {
      try {
        decoded = Uri.decodeFull(decoded);
      } catch (_) {
        break;
      }
    } else {
      break;
    }
  }
  if (!decoded.startsWith('http://') && !decoded.startsWith('https://')) {
    return null;
  }
  final headers = <String, String>{};
  for (final key in const ['header', 'headers']) {
    final raw = uri.queryParameters[key];
    if (raw == null || raw.isEmpty) continue;
    try {
      final parsed = jsonDecode(raw);
      if (parsed is Map) {
        for (final entry in parsed.entries) {
          if (entry.value is String) {
            headers[entry.key.toString()] = entry.value as String;
          }
        }
      }
    } catch (_) {}
  }
  return (target: decoded, headers: headers);
}

/// 取流结果 → 播放器可播地址：逐条地址独立决策——外来壳代理地址先解包，
/// 解得出上游就走 /r/ 转发（带播放头与查询里的头，不再要求蜘蛛实现
/// localProxy）；解不出（不透明令牌）才走蜘蛛 localProxy 会话，蜘蛛没
/// 实现就报诚实错误；dict 头非空的直链经 /r/ 带上；其余直链原样。
/// 主地址与每个 variant 一起换，keyHex 与高度原样保留。
///
/// 混入验活的公开入口：推荐 feed 的混入取数在进卡前就要把已解析地址
/// 映射成播放器可直接用的地址（与详情页/播放页同一套映射，不另起逻辑）。
Future<DramaPlaySource> mapSitePlaySource(
  DramaSiteContentClient client,
  DramaPlaySource source,
) => _proxyIfNeeded(client, source);

/// 内置源品类：`novel` / `comic` / `audio`，非阅读站回 null。
///
/// 自建源按 contentType 判；核心阅读站按 coreReadingKinds 判。影视站、
/// 网盘站、短剧站都回 null，走原来的视频详情与播放器。
String? engineReadingKindOf(String siteId) {
  final entry = SourceRegistry.instance.customById(siteId);
  if (entry != null) {
    return switch (entry.contentType) {
      ContentType.novel => 'novel',
      ContentType.comic => 'comic',
      ContentType.audio => 'audio',
      _ => null,
    };
  }
  return switch (coreReadingKinds[normalizeReadingSiteId(siteId)]) {
    'novel' => 'novel',
    'comic' => 'comic',
    'audio' => 'audio',
    _ => null,
  };
}

/// 内置听书源的一集 → 可播地址：走站自己的 playSource，再过头信息代理
/// （直链需要 Referer/UA 的站靠这层），取流结果仍由 DramaPlaySourceCache
/// 统一缓存 10 分钟。
Future<DramaPlaySource> engineAudioSourceOf(
  DramaSiteContentClient client,
  String siteId,
  String seriesId,
  Chapter chapter,
) async {
  final raw = await DramaPlaySourceCache.instance.resolve(
    siteId: siteId,
    seriesId: seriesId,
    videoId: chapter.itemId,
    loader: () => client.playSource(
      DramaSiteEpisode(
        videoId: chapter.itemId,
        title: chapter.title,
        seriesId: seriesId,
      ),
    ),
  );
  return _proxyIfNeeded(client, raw);
}

Future<DramaPlaySource> _proxyIfNeeded(
  DramaSiteContentClient client,
  DramaPlaySource source,
) async {
  final proxy = LocalMediaProxy.instance;
  // /h/ 会话懒注册：只有遇到解不出上游的外来代理地址时才建。
  String? sessionUrl;
  Future<String> handlerSessionUrl() async {
    if (sessionUrl != null) return sessionUrl!;
    if (client is! LocalProxyCapable) {
      throw StateError('该站未实现本地代理，无法转接壳代理地址');
    }
    final capable = client as LocalProxyCapable;
    sessionUrl = await proxy.registerHandler(
      handler: (requestUri) async {
        final result = await capable.localProxy(requestUri);
        if (result == null) {
          throw StateError('该站未实现本地代理');
        }
        return result;
      },
    );
    return sessionUrl!;
  }

  Future<String> mapOne(String url) async {
    if (isForeignProxyUrl(url)) {
      final unwrapped = unwrapForeignProxyUrl(url);
      if (unwrapped != null) {
        final headers = {...unwrapped.headers, ...source.headers};
        return proxy.register(targetUrl: unwrapped.target, headers: headers);
      }
      final session = await handlerSessionUrl();
      final query = Uri.parse(url).query;
      return query.isEmpty ? session : '$session?$query';
    }
    if (source.headers.isNotEmpty && url.startsWith('http')) {
      return proxy.register(targetUrl: url, headers: source.headers);
    }
    return url;
  }

  // 漫画 pics://：把每张图也过一遍 mapOne——站方给的 Referer/UA
  // （如 kuaikan）本来只存在 source.headers 里，之前 parsePicsUrls
  // 只取 url 把头丢光，PicsViewerPage 拿裸 URL 直连 CDN，遇防盗链
  // 就 403/限速。有头时 mapOne 把图包进本地代理 9978（头随会话存），
  // 无头时原样返回，行为不变。
  if (source.url.startsWith('pics://')) {
    final picUrls = parsePicsUrls(source.url);
    final mapped = <String>[];
    for (final picUrl in picUrls) {
      mapped.add(await mapOne(picUrl));
    }
    return DramaPlaySource(
      url: 'pics://${mapped.join('&&')}',
      keyHex: source.keyHex,
      headers: source.headers,
      forceMpv: source.forceMpv,
      originalUrl: source.originalUrl.isNotEmpty
          ? source.originalUrl
          : source.url,
    );
  }

  final mappedUrl = await mapOne(source.url);
  final variants = <DramaPlayVariant>[];
  for (final variant in source.variants) {
    variants.add(
      DramaPlayVariant(
        name: variant.name,
        url: await mapOne(variant.url),
        keyHex: variant.keyHex,
        height: variant.height,
      ),
    );
  }
  return DramaPlaySource(
    url: mappedUrl,
    keyHex: source.keyHex,
    headers: source.headers,
    variants: variants,
    forceMpv: source.forceMpv,
    originalUrl: source.originalUrl.isNotEmpty
        ? source.originalUrl
        : source.url,
  );
}

List<SourceEntry> engineSwitchCandidates(
  List<SourceEntry> entries, {
  Set<ContentType>? types,
}) {
  return [
    for (final entry in entries)
      if (entry.enabled &&
          (types == null || types.contains(entry.contentType)) &&
          (entry.kind == SourceKind.pyImport ||
              entry.kind == SourceKind.jarImport ||
              entry.kind == SourceKind.jsImport ||
              entry.kind == SourceKind.xbpqImport ||
              entry.kind == SourceKind.legadoImport ||
              entry.extra['remoteConfigId'] != null))
        entry,
  ];
}

class _SwitchHit {
  const _SwitchHit({
    required this.siteId,
    required this.siteName,
    required this.item,
  });

  final String siteId;
  final String siteName;
  final DramaSiteItem item;
}

Future<void> showEngineSourceSwitch(
  BuildContext context, {
  required String title,
  required int currentIndex,
  required String currentSiteId,
  Set<ContentType> types = const {ContentType.mixed},
}) async {
  await MidnightGate.ensureLoaded();
  if (!context.mounted) return;
  final gateOpen = MidnightGate.activated.value;
  final candidates =
      engineSwitchCandidates(SourceRegistry.instance.custom, types: types)
          .where((entry) => entry.id != currentSiteId)
          .where((entry) => gateOpen || !MidnightGate.isAdultName(entry.name))
          .toList();
  final hits = await showDialog<List<_SwitchHit>>(
    context: context,
    builder: (dialogContext) => XpAlertDialog(
      title: const Text('换源'),
      content: SizedBox(
        width: double.maxFinite,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            ListTile(
              leading: const Icon(Icons.search),
              title: Text('原始版搜索：$title'),
              subtitle: const Text('去原始版（番茄）搜同名书'),
              onTap: () {
                Navigator.pop(dialogContext);
                Navigator.push(
                  context,
                  MaterialPageRoute<void>(
                    builder: (_) => SearchPage(initialQuery: title),
                  ),
                );
              },
            ),
            const Divider(height: 1),
            Flexible(
              child: candidates.isEmpty
                  ? const Padding(
                      padding: EdgeInsets.only(top: 16),
                      child: Text('没有其他可换源的导入站'),
                    )
                  : FutureBuilder<List<_SwitchHit>>(
                      future: Future.wait(
                        candidates.map((entry) async {
                          try {
                            final client = await SourceRegistry.instance
                                .clientFor(entry.id);
                            if (client == null) return null;
                            final results = await client
                                .search(title)
                                .timeout(const Duration(seconds: 15));
                            if (results.isEmpty) return null;
                            return _SwitchHit(
                              siteId: entry.id,
                              siteName: entry.name,
                              item: results.first,
                            );
                          } catch (_) {
                            return null;
                          }
                        }),
                      ).then((rows) => rows.whereType<_SwitchHit>().toList()),
                      builder: (context, snapshot) {
                        if (!snapshot.hasData) {
                          return const SizedBox(
                            height: 120,
                            child: Center(child: CircularProgressIndicator()),
                          );
                        }
                        final rows = snapshot.data!;
                        if (rows.isEmpty) {
                          return const Text('其他站没有搜到同名内容');
                        }
                        return ListView.builder(
                          shrinkWrap: true,
                          itemCount: rows.length,
                          itemBuilder: (_, i) {
                            final hit = rows[i];
                            return ListTile(
                              title: Text(hit.item.title),
                              subtitle: Text(hit.siteName),
                              onTap: () => Navigator.pop(dialogContext, [hit]),
                            );
                          },
                        );
                      },
                    ),
            ),
          ],
        ),
      ),
    ),
  );
  if (hits == null || hits.isEmpty) return;
  final picked = hits.first;
  if (!context.mounted) return;
  await openDramaSitePlayback(
    context,
    siteId: picked.siteId,
    seriesId: picked.item.id,
    title: picked.item.title,
    cover: picked.item.cover,
    startIndex: currentIndex,
  );
}

/// 站内条目（书架 / 历史里存下来的）解析结果：站 id + 书目 id。
class EngineItemRef {
  const EngineItemRef({required this.siteId, required this.seriesId});

  final String siteId;
  final String seriesId;

  /// 品类：听书站出音频，漫画站出图，小说站出文字。缺省按站点登记表判，
  /// 判不出来就当小说（阅读器本身对纯文本能兜）。
  String get bookId => 'engine:$siteId:$seriesId';
}

/// 把书架 / 历史里的站内条目解析成「站 id + 书目 id」。
///
/// 老版本存下来的条目字段不全，几种坏形态都要兜住：
/// - `source` 是 `engine:<站>`、`id` 是 `engine:<站>:<书>`（正常形态）；
/// - `seriesId` 丢了，只能从 `id` 里拆；
/// - `source` 整个丢了，只剩 `id` 里带 `engine:`；
/// - `source` 被写成 `engine:<站>:<书>`（站里带冒号的老写法）。
///
/// 返回 null 表示这条不是站内条目，或者拆不出书目——交给原来的番茄详情页
/// 逻辑处理，不在这里乱开。
EngineItemRef? engineItemRef(MediaItem item) {
  var source = item.source.trim();
  final id = item.id.trim();
  if (!source.startsWith('engine:')) {
    if (!id.startsWith('engine:')) return null;
    source = id;
  }
  final rest = source.substring('engine:'.length);
  if (rest.isEmpty) return null;
  final parts = rest.split(':');
  final siteId = parts.first.trim();
  if (siteId.isEmpty) return null;
  var seriesId = (item.seriesId ?? '').trim();
  if (seriesId.isEmpty && parts.length > 1) {
    seriesId = parts.sublist(1).join(':').trim();
  }
  if (seriesId.isEmpty) {
    final prefix = 'engine:$siteId:';
    if (id.startsWith(prefix) && id.length > prefix.length) {
      seriesId = id.substring(prefix.length).trim();
    }
  }
  // 拆出来的还是带前缀的整串，说明这门就没书目，别拿它去请求上游。
  if (seriesId.isEmpty || seriesId.startsWith('engine:')) return null;
  return EngineItemRef(siteId: siteId, seriesId: seriesId);
}

/// 书架 / 历史点站内条目：带着上次看到第几集（章）直接进对应品类的播放页
/// （听书→番茄听书播放器、漫画→看图、小说→阅读器）。
///
/// 以前这里没兜住 `seriesId` 丢字段的老条目，会把 `engine:站:书` 整串当
/// 书目 id 送去上游，结果要么报「目录加载失败」，要么掉进番茄详情页报
/// 「小说不存在」。
Future<void> openEngineShelfItem(
  BuildContext context,
  MediaItem item, {
  EngineItemRef? ref,
}) async {
  final resolved = ref ?? engineItemRef(item);
  if (resolved == null) return;
  final startIndex = await EngineReadingStore.instance.lastIndex(
    resolved.siteId,
    resolved.seriesId,
  );
  if (!context.mounted) return;
  await openDramaSitePlayback(
    context,
    siteId: resolved.siteId,
    seriesId: resolved.seriesId,
    title: item.title,
    cover: item.cover,
    startIndex: startIndex,
  );
}

/// 打开阅读/播放页的统一入口。
///
/// 书架、收听历史里存下来的站 id 可能是旧拼写（见
/// [normalizeReadingSiteId]），进这里先归一一次；归一后的 id 查不到
/// 任何站点时，说明这条记录来自早于核心站表的老版本，无法再对上游取
/// 目录——直接明说，不落到番茄详情页报一句「目录加载失败」。
Future<void> openDramaSitePlayback(
  BuildContext context, {
  required String siteId,
  required String seriesId,
  required String title,
  required String cover,
  List<Chapter>? episodes,
  int startIndex = 0,
  SeriesDetail? initialDetail,
}) {
  // 自建源按登记表里的 id 原样用（用户自己起的 id 可能跟内置站只差
  // 一个字母，不能被归一改写成内置站）；只有登记表里已经没有的 id 才
  // 按核心站表归一。
  final resolvedSiteId = SourceRegistry.instance.customById(siteId) != null
      ? siteId
      : normalizeReadingSiteId(siteId);
  return _openDramaSitePlayback(
    context,
    siteId: resolvedSiteId,
    seriesId: seriesId,
    title: title,
    cover: cover,
    episodes: episodes,
    startIndex: startIndex,
    initialDetail: initialDetail,
  );
}

Future<void> _openDramaSitePlayback(
  BuildContext context, {
  required String siteId,
  required String seriesId,
  required String title,
  required String cover,
  List<Chapter>? episodes,
  int startIndex = 0,
  SeriesDetail? initialDetail,
}) async {
  final client = await SourceRegistry.instance.clientFor(siteId);
  if (!context.mounted) return;
  if (client == null) {
    ScaffoldMessenger.of(
      context,
    ).showSnackBar(const SnackBar(content: Text('该站源当前不可用')));
    return;
  }
  final entry = SourceRegistry.instance.customById(siteId);
  // 播放页收藏与详情页收藏同规则：按站点登记的内容类型定架子，
  // 未登记的站按当前内容定（视频 video、音频 audio）。
  String shelfKind(String fallback) =>
      entry == null ? fallback : engineShelfKindFor(entry.contentType);
  DramaSiteDetail? cachedDetail;
  Future<DramaSiteDetail> loadSiteDetail() async {
    cachedDetail ??= await client.detail(seriesId);
    return cachedDetail!;
  }

  var resolvedEpisodes = episodes;
  if (resolvedEpisodes == null) {
    try {
      final loaded = await loadSiteDetail();
      resolvedEpisodes = [
        for (final episode in loaded.episodes)
          Chapter(
            itemId: episode.videoId,
            title: episode.title,
            volumeName: '',
          ),
      ];
    } catch (error) {
      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              '目录加载失败：${error is StateError ? error.message : error}',
            ),
          ),
        );
      }
      return;
    }
  }
  if (resolvedEpisodes.isEmpty) return;
  final safeIndex = startIndex.clamp(0, resolvedEpisodes.length - 1);
  final chapters = resolvedEpisodes;

  Future<DramaPlaySource> resolveSource(Chapter chapter) async {
    final episode = DramaSiteEpisode(
      videoId: chapter.itemId,
      title: chapter.title,
      seriesId: seriesId,
    );
    // 解析结果跨页缓存（站 + 视频 + 集）：切到别的站、再切回来时，
    // openDramaSitePlayback 会重建、但缓存是进程内全局的，命中就不
    // 再跑 client.playSource；只缓存解析成功的原始地址，代理映射与
    // 头信息每次都重走 _proxyIfNeeded，不会丢。
    final raw = await DramaPlaySourceCache.instance.resolve(
      siteId: siteId,
      seriesId: seriesId,
      videoId: episode.videoId,
      loader: () => client.playSource(episode),
    );
    final source = await _proxyIfNeeded(client, raw);
    // 下 2 集预取的下标直接用已拿到的目录（chapters）：之前这里
    // 又调了一次 loadSiteDetail()，详情页进来时目录明明已经传进
    // 来了（episodes 参数），等于每打开一本书就把目录（小说站是整
    // 本书的章节表）白抓一遍。loadSiteDetail 只在没传目录时才走。
    final found = chapters.indexWhere((c) => c.itemId == episode.videoId);
    if (found >= 0) {
      for (var i = 1; i <= 2; i++) {
        final next = found + i;
        if (next >= chapters.length) break;
        final nextChapter = chapters[next];
        final nextEpisode = DramaSiteEpisode(
          videoId: nextChapter.itemId,
          title: nextChapter.title,
          seriesId: seriesId,
        );
        DramaPlaySourceCache.instance.prefetch(
          siteId: siteId,
          seriesId: seriesId,
          videoId: nextEpisode.videoId,
          loader: () => client.playSource(nextEpisode),
        );
      }
    }
    return source;
  }

  void saveIndex(int index) {
    unawaited(EngineReadingStore.instance.saveIndex(siteId, seriesId, index));
  }

  void addToShelf({String kind = 'book'}) {
    final item = MediaItem(
      id: 'engine:$siteId:$seriesId',
      title: title,
      cover: cover,
      author: '',
      badge: siteId.startsWith('localdb:') ? '本地库' : '',
      ep: '',
      kind: kind,
      source: 'engine:$siteId',
      seriesId: seriesId,
    );
    unawaited(
      ShelfStore.instance.add(item).then((_) {
        if (context.mounted) {
          ScaffoldMessenger.of(
            context,
          ).showSnackBar(const SnackBar(content: Text('已加入书架')));
        }
      }),
    );
  }

  // F3 兜底分流接线（回贴游戏版 12.7 ce5ce89）：形态判成 video 时
  // 按登记类型改判（纯函数 adaptPlayKindForEntry 在
  // nonvideo_play.dart）。只在出口做——DramaPlaySourceCache 里仍存
  // 原始地址，逐章重走同口径；核心站/未登记站 entry 为空、
  // registeredType 为 null，行为与改前一致。新底适配一处：重组
  // DramaPlaySource 时多带 subs（外挂字幕，新底新增字段，不丢）。
  final registeredType = registeredPlayTypeFor(entry?.contentType);
  Future<({PlayUrlKind kind, DramaPlaySource source})> resolveAdapted(
    Chapter chapter,
  ) async {
    final source = await resolveSource(chapter);
    final adapted = adaptPlayKindForEntry(
      source.url,
      registeredType: registeredType,
      chapterTitle: chapter.title,
    );
    if (adapted.url == source.url) return (kind: adapted.kind, source: source);
    return (
      kind: adapted.kind,
      source: DramaPlaySource(
        url: adapted.url,
        keyHex: source.keyHex,
        headers: source.headers,
        variants: source.variants,
        forceMpv: source.forceMpv,
        originalUrl: source.originalUrl,
        subs: source.subs,
      ),
    );
  }

  DramaPlaySource first;
  PlayUrlKind firstKind;
  try {
    final resolvedFirst = await resolveAdapted(chapters[safeIndex]);
    first = resolvedFirst.source;
    firstKind = resolvedFirst.kind;
  } catch (error) {
    if (context.mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('取流失败：${error is StateError ? error.message : error}'),
        ),
      );
    }
    return;
  }
  if (!context.mounted) return;
  // 听书站的「集」就是音频流：站方给的常是 m3u8 或没有扩展名的直链，
  // 按扩展名判会被误判成视频送进视频内核（黑屏）。品类是听书的站直接
  // 定性成音频，其余走 F3 适配后的形态（firstKind：形态判成 video
  // 时按登记类型改判，见上方 resolveAdapted）。
  switch (engineReadingKindOf(siteId) == 'audio'
      ? PlayUrlKind.audio
      : firstKind) {
    case PlayUrlKind.novel:
      final engineBookId = 'engine:$siteId:$seriesId';
      var readerStart = safeIndex;
      try {
        final saved = await ReaderHistory(
          LibraryStore.instance,
        ).load(engineBookId);
        final chapterId = saved?['chapterId']?.toString();
        final episode = num.tryParse(saved?['episode']?.toString() ?? '');
        var historyIndex = chapterId == null
            ? -1
            : chapters.indexWhere((c) => c.itemId == chapterId);
        if (historyIndex < 0 && episode != null && episode.isFinite) {
          historyIndex = episode.toInt().clamp(0, chapters.length - 1).toInt();
        }
        if (historyIndex > readerStart) readerStart = historyIndex;
      } catch (_) {}
      if (!context.mounted) return;
      await Navigator.push(
        context,
        MaterialPageRoute<void>(
          builder: (_) => ReaderPage(
            bookId: engineBookId,
            title: title,
            cover: cover,
            chapters: chapters,
            startIndex: readerStart,
            localOnly: true,
            chapterLoader: (chapter) async => parseNovelPayload(
              (await resolveAdapted(chapter)).source.url,
            ).content,
            shelfItem: MediaItem(
              id: engineBookId,
              title: title,
              cover: cover,
              author: '',
              badge: '',
              ep: '',
              kind: 'book',
              source: 'engine:$siteId',
              seriesId: seriesId,
            ),
            onSwitchSource: (index) => showEngineSourceSwitch(
              context,
              title: title,
              currentIndex: index,
              currentSiteId: siteId,
              types: {ContentType.novel, ContentType.mixed},
            ),
          ),
        ),
      );
      try {
        final saved = await ReaderHistory(
          LibraryStore.instance,
        ).load(engineBookId);
        final chapterId = saved?['chapterId']?.toString();
        final episode = num.tryParse(saved?['episode']?.toString() ?? '');
        var historyIndex = chapterId == null
            ? -1
            : chapters.indexWhere((c) => c.itemId == chapterId);
        if (historyIndex < 0 && episode != null && episode.isFinite) {
          historyIndex = episode.toInt().clamp(0, chapters.length - 1).toInt();
        }
        if (historyIndex >= 0) saveIndex(historyIndex);
      } catch (_) {}
    case PlayUrlKind.pics:
      // F2（治 C1，回贴游戏版 12.7 e1d1c52）：第三方漫画改开番茄原生
      // ComicReaderPage，不再用简易 PicsViewerPage——条漫/翻页双模式、
      // 目录侧栏、章内位置记忆（manga 作用域历史）就此对第三方内容
      // 生效。数据只走其既有 chapterLoader 注入点：pics 图址逐张组
      // ComicImage，站方请求头（防盗链 Referer/UA）经 headers 字段
      // 承接，不再像简易面那样把头丢光。shelfItem 与原
      // addToShelf(kind: 'manga') 构造的条目逐字段一致。
      // 补项（主聊 2026-12-03 13:50 裁决「补」，回贴 5e054d5）：
      // ComicReaderPage 已加 onSwitchSource 注入点（与小说分支
      // ReaderPage 同款），页内换源钮挂回——点开同一套引擎换源面
      // （漫画取 {comic, mixed}，与详情页 manga 口径一致），选站后
      // openDramaSitePlayback 另开一页（与小说分支同行为）；区级
      // 当前源（comic_zone_site_id）仍由首页头像站点网格管，不另立键。
      final comicBookId = 'engine:$siteId:$seriesId';
      await Navigator.push(
        context,
        MaterialPageRoute<void>(
          builder: (_) => ComicReaderPage(
            bookId: comicBookId,
            title: title,
            cover: cover,
            chapters: chapters,
            startIndex: safeIndex,
            onSwitchSource: (index) => showEngineSourceSwitch(
              context,
              title: title,
              currentIndex: index,
              currentSiteId: siteId,
              types: {ContentType.comic, ContentType.mixed},
            ),
            chapterLoader: (chapter) async {
              final resolved = await resolveAdapted(chapter);
              return [
                for (final picUrl in parsePicsUrls(resolved.source.url))
                  ComicImage(url: picUrl, headers: resolved.source.headers),
              ];
            },
            shelfItem: MediaItem(
              id: comicBookId,
              title: title,
              cover: cover,
              author: '',
              badge: siteId.startsWith('localdb:') ? '本地库' : '',
              ep: '',
              kind: 'manga',
              source: 'engine:$siteId',
              seriesId: seriesId,
            ),
          ),
        ),
      );
      // 与小说分支同款：退出后把原生面历史（manga 作用域）里的
      // 章节位置回写 EngineReadingStore，书架「继续阅读」入口算
      // startIndex 的账不断（旧简易面靠 onIndexChanged 写同一本账）。
      try {
        final saved = await ReaderHistory(
          scopedHistoryStore(LibraryStore.instance, 'manga'),
        ).load(comicBookId);
        final chapterId = saved?['chapterId']?.toString();
        final historyIndex = chapterId == null
            ? -1
            : chapters.indexWhere((c) => c.itemId == chapterId);
        if (historyIndex >= 0) saveIndex(historyIndex);
      } catch (_) {}
    case PlayUrlKind.audio:
      // 内置听书源走番茄听书播放器：大封面 + 智能朗读/真人讲书 + 倍速 +
      // 定时 + 目录 + 边听边读。以前落到 ListenModePage（听视频那套），
      // m3u8 音频还会被判成视频送进视频内核变黑屏。
      await openEngineAudioPlayback(
        context,
        siteId: siteId,
        seriesId: seriesId,
        title: title,
        cover: cover,
        chapters: chapters,
        resolveSource: (chapter) =>
            engineAudioSourceOf(client, siteId, seriesId, chapter),
        startIndex: safeIndex,
      );
    case PlayUrlKind.video:
      // 镜像批件③：首集源带 forceMpv（网盘光盘镜像/ISO/VOB）时
      // 强制 MPV 起播；只有真改道（用户所选核不是 MPV）才出声
      // 提示，不许无声换核。普通源恒按用户所选核起播、无回退。
      final forcedKernel = first.forceMpv ? PlaybackKernel.mpv : null;
      if (forcedKernel != null &&
          effectivePlaybackKernel(PlayerPreferences.kernel.value) !=
              PlaybackKernel.mpv) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('该文件需用 MPV 内核播放，已自动切换')),
        );
      }
      await Navigator.push(
        context,
        MaterialPageRoute<void>(
          builder: (_) => KernelPlayerPage(
            bookId: seriesId,
            sourceScopeId: siteId,
            kind: 'video',
            title: title,
            cover: cover,
            eps: chapters,
            startIndex: safeIndex,
            shortSeries: true,
            forceKernel: forcedKernel,
            onAddToShelf: () => addToShelf(kind: shelfKind('video')),
            initialSeriesDetail: initialDetail,
            seriesLoader: initialDetail == null
                ? null
                : (_) async => initialDetail,
            contentLoader: (chapter) async {
              final source = await resolveSource(chapter);
              return source.toResponse();
            },
            // 播放失败逐出解析缓存：页内 EpisodeSourceCache 失效只挡
            // 一层，DramaPlaySourceCache 不逐出的话，重试（静默阶梯
            // 与手动）都会命中同一条死地址秒回（取址阶段 0ms）。
            onSourceFailed: (chapter) =>
                DramaPlaySourceCache.instance.invalidate(
                  siteId: siteId,
                  seriesId: seriesId,
                  videoId: chapter.itemId,
                ),
            // 红果弹幕（运维三件批件二）：只对红果客户端注入取数
            // 闭包——官方时间轴评论接口、匿名只读；其他站为 null，
            // 播放器不画弹幕入口。时长走接缝真值：播放页经调度器
            // 把本集真实时长盖进请求（durationMs），起播首批播放
            // 器还没吐出时长时才用上限常量兜底（窗口推进由服务
            // 端 next_query 驱动，不依赖兜底值精确）。
            danmakuFetcher: client is HgtvContentClient
                ? (request) => client.danmakuPage(
                    seriesId: seriesId,
                    episodeId: request.vid,
                    startOffsetMs: request.startOffsetMs,
                    durationMs: request.durationMs > 0
                        ? request.durationMs
                        : hongguoDanmakuDurationCapMs,
                    cursor: request.cursor,
                  )
                : null,
          ),
        ),
      );
  }
}

/// 登记内容类型 → F3 兜底分流的登记形态：只有阅读三区参与兜底，
/// video/mixed/未登记一律 null（行为零变化）；music 与书架口径
/// 一致按音频算（[engineShelfKindFor] 同口径）。
RegisteredPlayType? registeredPlayTypeFor(ContentType? type) {
  switch (type) {
    case ContentType.novel:
      return RegisteredPlayType.novel;
    case ContentType.comic:
      return RegisteredPlayType.comic;
    case ContentType.audio:
    case ContentType.music:
      return RegisteredPlayType.audio;
    default:
      return null;
  }
}

String engineShelfKindFor(ContentType type) {
  switch (type) {
    case ContentType.video:
      return 'video';
    case ContentType.comic:
      return 'manga';
    case ContentType.audio:
      return 'audio';
    case ContentType.music:
      return 'audio';
    default:
      return 'book';
  }
}

/// 影视区详情页分类标签点按（照原始版 fqapp：点标签 → 进标签分类
/// 列表 → 只出带这个标签的电影）：
/// * 先按标签名在本站分类里找分类 id（[findSiteCategoryIdForName]），
///   找到进本站浏览页并选中该分类，走站 `catalog` 接口拉目录；
/// * 找不到（标签不是站分类、或取分类失败、或站客户端取不到）退到
///   站源搜索，以标签为关键词只搜本站，不出空白页。
/// [client] 为空时走登记表现取；站名只作浏览页标题。
Future<void> openFilmCategoryTag(
  BuildContext context, {
  required String siteId,
  required String siteName,
  required DramaSiteContentClient? client,
  required String tag,
}) async {
  final resolvedClient =
      client ?? await SourceRegistry.instance.clientFor(siteId);
  if (!context.mounted) return;
  String? categoryId;
  if (resolvedClient != null) {
    try {
      categoryId = await findSiteCategoryIdForName(resolvedClient, tag);
    } catch (_) {
      categoryId = null;
    }
  }
  if (!context.mounted) return;
  if (categoryId != null && categoryId.isNotEmpty) {
    await Navigator.push(
      context,
      MaterialPageRoute<void>(
        builder: (_) => SiteBrowsePage(
          siteId: siteId,
          siteName: siteName,
          client: resolvedClient,
          initialCategoryId: categoryId,
        ),
      ),
    );
    return;
  }
  await Navigator.push(
    context,
    MaterialPageRoute<void>(
      builder: (_) => SearchPage(
        initialQuery: tagSearchQuery(tag),
        initialCategory: SearchCategory.sites,
        initialSiteIds: {siteId},
      ),
    ),
  );
}

/// 片库网格点按是否走「网盘文件夹下钻」分支（纯判定，可单测）：
/// 网盘站（siteId 以 `cloud:` 开头）的条目里，文件夹条目 id 带
/// `folder:` 前缀——这类条目没有详情/播放，点按应进钉死在该
/// 文件夹上的浏览页下钻，而不是走 detail（现状会报错）。
bool isCloudFolderDrillDown(String siteId, DramaSiteItem item) =>
    siteId.startsWith('cloud:') &&
    CloudDriveContentClient.isFolderItemId(item.id);

Future<void> openDramaSiteItem(
  BuildContext context,
  String siteId,
  DramaSiteItem item, {
  bool readingCore = false,
}) {
  final resolvedSiteId = SourceRegistry.instance.customById(siteId) != null
      ? siteId
      : normalizeReadingSiteId(siteId);
  return _openDramaSiteItem(
    context,
    resolvedSiteId,
    item,
    readingCore: readingCore,
  );
}

Future<void> _openDramaSiteItem(
  BuildContext context,
  String siteId,
  DramaSiteItem item, {

  /// 核心阅读站的结果：客户端走阅读工厂，不走登记表解析——`hongguo`
  /// 这个 id 视频站与听书站撞名，登记表解析会抢先拿到视频客户端。
  bool readingCore = false,
}) async {
  final client = readingCore
      ? (readingSiteContentClient(siteId) ??
            await SourceRegistry.instance.clientFor(siteId))
      : await SourceRegistry.instance.clientFor(siteId);
  if (!context.mounted) return;
  if (client == null) return;
  // 网盘文件夹下钻：文件夹条目不走详情/扣费，进钉死在该文件夹
  // 上的浏览页（rooted 客户端），标题用文件夹名，分类直接选中
  // 该文件夹；文件夹里的文件条目再点按走回本函数正常详情链。
  if (isCloudFolderDrillDown(siteId, item)) {
    final providerId = siteId.substring('cloud:'.length);
    final folderId = CloudDriveContentClient.folderCategoryOf(item.id);
    final rooted = CloudDriveFactory.rootedClient(
      providerId,
      folderId,
      rootFolderName: item.title,
    );
    await Navigator.push(
      context,
      MaterialPageRoute<void>(
        builder: (_) => SiteBrowsePage(
          siteId: siteId,
          siteName: item.title,
          client: rooted,
          initialCategoryId:
              '${CloudDriveContentClient.folderItemPrefix}$folderId',
        ),
      ),
    );
    return;
  }
  final entry = SourceRegistry.instance.customById(siteId);
  // 阅读站（小说/漫画/听书）详情 extra 是空的，相关推荐没有分类
  // 信号，兜底等于白抓两次上游；影视站保持老行为。
  final isReadingSite = entry == null
      ? coreReadingKinds[siteId] == 'novel' ||
            coreReadingKinds[siteId] == 'comic' ||
            coreReadingKinds[siteId] == 'audio'
      : entry.contentType != ContentType.video &&
            entry.contentType != ContentType.mixed;
  final isEngineSite =
      siteId.startsWith('localdb:') ||
      coreReadingSiteIds.contains(siteId) ||
      (entry != null &&
          entry.kind != SourceKind.customMaccms &&
          entry.kind != SourceKind.builtinDrama);
  DramaSiteDetail? cachedDetail;
  Future<DramaSiteDetail> loadSiteDetail() async {
    cachedDetail ??= await client.detail(item.id);
    return cachedDetail!;
  }

  // 阅读站（小说 / 漫画 / 听书）走品类自己的详情页：封面 + 书名 + 简介
  // + 目录 + 继续阅读。影视那套 SeriesDetailPage 的「共 N 集 / 追剧 /
  // 选集宫格」对书是错版式，点下去还落到视频内核变黑屏。
  // readingCore 是「这条结果本来就来自阅读区的发现/排行页」的明确信号：
  // 红果这类 id 视频站与听书站撞名，登记表会先拿到视频客户端，这里按
  // 调用方的信号认核心阅读品类。
  final readingKind = readingCore
      ? (coreReadingKinds[siteId] ?? engineReadingKindOf(siteId))
      : engineReadingKindOf(siteId);
  if (readingKind != null) {
    final siteLabel = entry?.name.isNotEmpty == true
        ? entry!.name
        : (coreReadingSiteNames[siteId] ?? siteId);
    Future<List<DramaSiteEpisode>> readEpisodes() async =>
        (await loadSiteDetail()).episodes;
    Future<String> readSynopsis() async => (await loadSiteDetail()).synopsis;
    if (readingKind == 'audio') {
      await Navigator.push(
        context,
        MaterialPageRoute<void>(
          builder: (_) => EngineAudioDetailPage(
            siteId: siteId,
            siteName: siteLabel,
            seriesId: item.id,
            title: item.title,
            cover: item.cover,
            loadEpisodes: readEpisodes,
            loadSynopsis: readSynopsis,
            resolveSource: (chapter) =>
                engineAudioSourceOf(client, siteId, item.id, chapter),
            onSwitchSource: () => showEngineSourceSwitch(
              context,
              title: item.title,
              currentIndex: 0,
              currentSiteId: siteId,
              types: const {ContentType.audio, ContentType.mixed},
            ),
          ),
        ),
      );
      return;
    }
    await Navigator.push(
      context,
      MaterialPageRoute<void>(
        builder: (_) => EngineReadingDetailPage(
          kind: readingKind == 'comic' ? 'manga' : 'book',
          siteId: siteId,
          siteName: siteLabel,
          seriesId: item.id,
          title: item.title,
          cover: item.cover,
          loadEpisodes: readEpisodes,
          loadSynopsis: readSynopsis,
          onPlay: (chapters, index) => openDramaSitePlayback(
            context,
            siteId: siteId,
            seriesId: item.id,
            title: item.title,
            cover: item.cover,
            episodes: chapters,
            startIndex: index,
          ),
          onSwitchSource: () => showEngineSourceSwitch(
            context,
            title: item.title,
            currentIndex: 0,
            currentSiteId: siteId,
            types: readingKind == 'comic'
                ? const {ContentType.comic, ContentType.mixed}
                : const {ContentType.novel, ContentType.mixed},
          ),
        ),
      ),
    );
    return;
  }

  final initialDetail = SeriesDetail(
    seriesId: item.id,
    title: item.title,
    cover: item.cover,
    episodeLabel: item.remark,
  );
  await Navigator.push(
    context,
    MaterialPageRoute<void>(
      builder: (_) => SeriesDetailPage(
        seriesId: item.id,
        kind: 'video',
        title: item.title,
        cover: item.cover,
        // 阅读区（小说 / 漫画 / 听书）不挂影视区那套视频内联播放器：
        // 那些站的「集」是章节，取流回来是 novel:// / pics:// / 音频直链，
        // 视频播放器接了只会报「获取播放地址失败」。关掉后选集与播放
        // 都走 onPlaySelection → openDramaSitePlayback 的分流。
        inlineVideoPlayback: !isReadingSite,
        engineSiteId: isEngineSite ? siteId : '',
        shelfKind: entry == null
            ? switch (coreReadingKinds[siteId]) {
                'comic' => 'manga',
                'audio' => 'audio',
                'novel' => 'book',
                _ => 'video',
              }
            : engineShelfKindFor(entry.contentType),
        initialDetail: initialDetail,
        directoryLoader: (id) async {
          final loaded = await loadSiteDetail();
          return [
            [
              for (final episode in loaded.episodes)
                Chapter(
                  itemId: episode.videoId,
                  title: episode.title,
                  volumeName: '',
                ),
            ],
          ];
        },
        // 影视区详情三区（简介 / 线路 / 剧照）的数据源：与目录加载器共用
        // 同一份缓存站详情，不多请求一次。
        siteDetailLoader: (id) async {
          final loaded = await loadSiteDetail();
          return FilmSiteDetail(
            synopsis: loaded.synopsis,
            extra: loaded.extra,
            stills: loaded.stills,
          );
        },
        commentLoader: (_) async => const PlayletCommentPage(),
        // 影视区非 JAV 回填：同站同名搜索（详情页提不出番号时按
        // 标题在本站搜同名条目补空缺资料）。
        siteSearchLoader: (query) => client.search(query),
        // 影视区内联播放器的取流：与整页播放器同一套站客户端取流
        // （client.playSource + 本地代理转接），内联会话的取流缓存
        // 按集去重，不重复请求。
        contentLoader: (itemId, tab) async {
          final episode = DramaSiteEpisode(
            videoId: itemId,
            title: '',
            seriesId: item.id,
          );
          final raw = await client.playSource(episode);
          final source = await _proxyIfNeeded(client, raw);
          return source.toResponse();
        },
        // 影视区相关推荐：与目录加载器共用同一份缓存站详情，不多请求
        // 一次；先按详情分类匹配同分类，取不到退本站首页。
        relatedLoader: (id) async {
          final loaded = await loadSiteDetail();
          return loadSiteRelatedItems(
            client,
            loaded,
            item.id,
            allowCatalogFallback: !isReadingSite,
          );
        },
        // 影视区相关推荐（第二块“相关推荐”）：本站首页目录；详情页里
        // 排除推荐视频区已展示的条目与当前这部。阅读站不传（详情 extra
        // 是空的，首页兜底对“相关”毫无意义，还多抓一次上游）。
        homeRelatedLoader: isReadingSite
            ? null
            : (id) async {
                final page = await client.catalog('all', 1);
                return page.items;
              },
        // 红果「全部季」（运维三件批件三）：只对红果客户端注入——
        // 数据走官方相关作品接口、客户端按标题词干聚合；点已上线
        // 季递归开该季详情页。其他站零注入、零变化。
        seasonsLoader: client is HgtvContentClient
            ? (id) async {
                final rows = await client.relatedWorks(id);
                return aggregateHongguoSeasons(
                  currentId: id,
                  currentTitle: item.title,
                  currentCover: item.cover,
                  rows: rows,
                );
              }
            : null,
        onSeasonTap: client is HgtvContentClient
            ? (entry) => openDramaSiteItem(
                context,
                siteId,
                DramaSiteItem(
                  id: entry.seriesId,
                  title: entry.title,
                  cover: entry.cover,
                ),
              )
            : null,
        onOpenRelatedFilm: (related) =>
            openDramaSiteItem(context, siteId, related),
        // 影视区分类标签点按：站名取注册名（定制站）/ 站表名（内置站），
        // 查不到的站直接用站号作标题，不编假名。
        onFilmCategoryTap: (tag) => openFilmCategoryTag(
          context,
          siteId: siteId,
          siteName: entry?.name.isNotEmpty == true
              ? entry!.name
              : (allDramaSites.any((s) => s.id == siteId)
                    ? dramaSiteById(siteId).name
                    : siteId),
          client: client,
          tag: tag,
        ),
        onPlaySelection: (index, episodes, detail) => openDramaSitePlayback(
          context,
          siteId: siteId,
          seriesId: item.id,
          title: item.title,
          cover: item.cover,
          episodes: episodes,
          startIndex: index,
          initialDetail: detail,
        ),
      ),
    ),
  );
}
