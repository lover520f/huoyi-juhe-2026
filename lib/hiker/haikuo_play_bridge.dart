import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

import '../models/media_item.dart';
import '../pages/kernel_player_page.dart';
import '../services/drama_playback.dart';
import '../services/local_media_proxy.dart';

/// 海阔播放转交桥（番茄移植新增，2026-12-05）：
///
/// 火蚁运行页自带页内播放器；番茄口径是播放一律走影视区播放器。
/// 本文件承接运行页 `play` 桥消息的载荷，做三件事：
/// 1. 载荷 → [HaikuoPlayRequest]（结构化）；
/// 2. [HaikuoPlayRequest] + 选中线路 → [DramaPlaySource]（番茄播放契约），
///    带请求头的直链经 [LocalMediaProxy] 带头（与 drama_site_play 的
///    `_proxyIfNeeded` 直链分支同口径）；
/// 3. 组装 [KernelPlayerPage] 起播：分集 = 规则给的 episodes，
///    每集的取流由运行页回调（走 JS 重走 lazy 解析）回填。
///
/// 海阔弹幕一期不跟随：载荷里的 danmaku 地址不透传（番茄播放器有
/// 自己的弹幕体系，海阔弹幕源格式不同，二期再议）。

/// 播放 JSON 的一条线路：名 + 地址 + 该条专用的头。
/// JS 侧 `sendPlay` 组装 `payload.lines` 时下标对齐，缺名已补默认名。
/// 播放 JSON 的一条线路：名 + 地址 + 该条专用的头。
/// JS 侧 `sendPlay` 组装 `payload.lines` 时下标对齐，缺名已补默认名。
class HaikuoPlayLine {
  const HaikuoPlayLine({
    required this.name,
    required this.url,
    this.headers = const {},
  });

  final String name;
  final String url;
  final Map<String, String> headers;

  @override
  bool operator ==(Object other) =>
      other is HaikuoPlayLine &&
      other.name == name &&
      other.url == url &&
      mapEquals(other.headers, headers);

  @override
  int get hashCode => Object.hash(name, url, headers);

  @override
  String toString() => 'HaikuoPlayLine($name, $url)';
}

/// 解析 play 消息的 `lines` 字段：缺省/空/无有效地址时回落为
/// 单条（名为空串、地址与头取 play 消息的主字段），行为与旧版一致。
List<HaikuoPlayLine> parseHaikuoPlayLines(
  Object? raw, {
  required String fallbackUrl,
  required Map<String, String> fallbackHeaders,
}) {
  final fallback = [
    HaikuoPlayLine(name: '', url: fallbackUrl, headers: fallbackHeaders),
  ];
  if (raw is! List || raw.isEmpty) return fallback;
  final lines = <HaikuoPlayLine>[];
  for (var i = 0; i < raw.length; i++) {
    final entry = raw[i];
    if (entry is! Map) continue;
    final url = '${entry['url'] ?? ''}';
    if (url.isEmpty) continue;
    final name = '${entry['name'] ?? ''}';
    final headers = switch (entry['headers']) {
      final Map map => <String, String>{
        for (final e in map.entries) '${e.key}': '${e.value}',
      },
      _ => const <String, String>{},
    };
    lines.add(
      HaikuoPlayLine(
        name: name.isEmpty ? '线路${i + 1}' : name,
        url: url,
        headers: headers,
      ),
    );
  }
  return lines.isEmpty ? fallback : lines;
}

/// 一次 `play` 桥消息的结构化载荷。
class HaikuoPlayRequest {
  const HaikuoPlayRequest({
    required this.title,
    required this.series,
    required this.url,
    required this.headers,
    required this.lines,
    required this.episodes,
    required this.index,
    required this.subtitleUrl,
  });

  /// 本集标题（缺省由调用方用规则名兜底后传入）。
  final String title;

  /// 所属剧名（详情页标题），可空。
  final String series;

  /// 主地址（= 当前线路地址）。
  final String url;

  /// 主地址的请求头。
  final Map<String, String> headers;

  /// 全部线路（至少一条：解析不出线路表时用主地址兜底一条）。
  final List<HaikuoPlayLine> lines;

  /// 分集名列表（与 [index] 下标对齐），可空（单集/直播）。
  final List<String> episodes;

  /// 当前集下标。
  final int index;

  /// 外挂字幕地址，可空。一期随源透传为空处理（播放器侧字幕走
  /// DramaPlaySource.subs 的结构化清单，海阔只给单个地址，映射
  /// 规则未定版前不硬塞）。
  final String subtitleUrl;
}

/// `play` 桥消息（已 jsonDecode 的 Map）→ [HaikuoPlayRequest]。
/// 解析口径与火蚁运行页原 `case 'play'` 逐项一致。
HaikuoPlayRequest haikuoPlayRequestFromPayload(
  Map<String, dynamic> payload, {
  required String fallbackTitle,
}) {
  final url = '${payload['url'] ?? ''}';
  final headers = switch (payload['headers']) {
    final Map map => <String, String>{
      for (final entry in map.entries) '${entry.key}': '${entry.value}',
    },
    _ => const <String, String>{},
  };
  final episodes = switch (payload['episodes']) {
    final List list => <String>[for (final e in list) '$e'],
    _ => const <String>[],
  };
  final index = switch (payload['index']) {
    final num n => n.toInt(),
    final String s => int.tryParse(s) ?? 0,
    _ => 0,
  };
  return HaikuoPlayRequest(
    title: '${payload['title'] ?? fallbackTitle}',
    series: '${payload['series'] ?? ''}',
    url: url,
    headers: headers,
    lines: parseHaikuoPlayLines(
      payload['lines'],
      fallbackUrl: url,
      fallbackHeaders: headers,
    ),
    episodes: episodes,
    index: index,
    subtitleUrl: '${payload['subtitle'] ?? ''}',
  );
}

/// 选中线路 → 番茄播放契约 [DramaPlaySource]（未过代理映射的原形）。
///
/// 主地址取该线路的 url/headers；其余线路里请求头与主线路一致的
/// 进 variants（播放器内可切的备用源），请求头不同的线路一期不塞
/// （DramaPlayVariant 没有头字段，硬塞会丢头播错），留二期。
DramaPlaySource haikuoPlaySourceForLine(
  HaikuoPlayRequest request,
  HaikuoPlayLine line,
) {
  final variants = <DramaPlayVariant>[];
  for (final other in request.lines) {
    if (identical(other, line) || other.url == line.url) continue;
    if (!_sameHeaders(other.headers, line.headers)) continue;
    variants.add(DramaPlayVariant(name: other.name, url: other.url));
  }
  return DramaPlaySource(
    url: line.url,
    headers: line.headers,
    variants: variants,
    originalUrl: line.url,
  );
}

bool _sameHeaders(Map<String, String> a, Map<String, String> b) {
  if (a.length != b.length) return false;
  for (final entry in a.entries) {
    if (b[entry.key] != entry.value) return false;
  }
  return true;
}

/// 播放源过本地媒体代理：带请求头的 http 直链经代理带头（与
/// drama_site_play `_proxyIfNeeded` 的直链分支同口径）；无头直链、
/// 非 http 地址原样。variants 逐条同法。
Future<DramaPlaySource> haikuoMapPlaySource(DramaPlaySource source) async {
  final proxy = LocalMediaProxy.instance;
  Future<String> mapOne(String url, Map<String, String> headers) async {
    if (headers.isNotEmpty && url.startsWith('http')) {
      return proxy.register(targetUrl: url, headers: headers);
    }
    return url;
  }

  return DramaPlaySource(
    url: await mapOne(source.url, source.headers),
    keyHex: source.keyHex,
    headers: source.headers,
    variants: [
      for (final variant in source.variants)
        DramaPlayVariant(
          name: variant.name,
          url: await mapOne(variant.url, source.headers),
          keyHex: variant.keyHex,
          height: variant.height,
        ),
    ],
    subs: source.subs,
    originalUrl: source.originalUrl,
    forceMpv: source.forceMpv,
  );
}

/// 打开影视区播放器播一次海阔取流。
///
/// 分集表 = [request.episodes]（空时单集）；每集取流走
/// [resolveEpisode]（运行页经 JS 重走该集 lazy 解析后回的新载荷），
/// 起始集直接用 [request] 本身、不再重解析。切集解析失败/超时时
/// [resolveEpisode] 回 null，contentLoader 抛中文错误让播放页出
/// 失败卡（不静默、不假播）。
Future<void> openHaikuoPlayback(
  BuildContext context, {
  required String programId,
  required HaikuoPlayRequest request,
  required Future<HaikuoPlayRequest?> Function(int index) resolveEpisode,
}) async {
  final episodeNames = request.episodes.isEmpty
      ? <String>[request.title]
      : request.episodes;
  final startIndex = request.index.clamp(0, episodeNames.length - 1);
  final chapters = <Chapter>[
    for (var i = 0; i < episodeNames.length; i++)
      Chapter(
        itemId: 'hiker-ep-$i',
        title: episodeNames[i],
        volumeName: request.series,
      ),
  ];
  final resolvedCache = <int, HaikuoPlayRequest>{startIndex: request};

  Future<Map<String, dynamic>> contentLoader(Chapter chapter) async {
    final index = chapters.indexOf(chapter);
    var req = resolvedCache[index];
    if (req == null) {
      req = await resolveEpisode(index);
      if (req == null) {
        throw StateError('这一集的播放地址没解析出来，请回详情页重选一次');
      }
      resolvedCache[index] = req;
    }
    final line = req.lines.isEmpty
        ? HaikuoPlayLine(name: '', url: req.url, headers: req.headers)
        : req.lines.first;
    final source = await haikuoMapPlaySource(
      haikuoPlaySourceForLine(req, line),
    );
    return source.toResponse();
  }

  await Navigator.of(context).push<void>(
    MaterialPageRoute<void>(
      builder: (_) => KernelPlayerPage(
        bookId: 'hiker:$programId',
        kind: 'video',
        title: request.series.isNotEmpty ? request.series : request.title,
        eps: chapters,
        startIndex: startIndex,
        contentLoader: contentLoader,
        sourceScopeId: 'hiker:$programId',
      ),
    ),
  );
}
