/// 红果官方时间轴弹幕的数据层（运维三件批件二）。
///
/// 协议照红果官方评论接口（与唐三果研读对位后自研实现，未抄其
/// 代码）：`POST /novel/commentapi/comment/list/{集vid}/v1/`，
/// body 带 `comment_type=20`，条目时间点在 `comment.expand.
/// offset_time`，与集内时间轴对齐；下一窗口由回包
/// `data.extra.next_query_danmaku_list_time` 给出，游标与 has_more
/// 在 `data.common_list_info`。匿名只读：没有发送端点，壳里也不
/// 给红果弹幕做发送入口。
///
/// 解析口径：只收 `common.status == 1` 且 `group_id` 对得上本集
/// 的条目，时间点必须落在本窗口 `[start, end)` 内；窗口右端
/// `end = min(next_query, duration)`，next 到达/越过 duration 时
/// 本集弹幕到头（hasMore=false）。产出形状与既有
/// [PlayletCommentPage] 完全一致，直接喂现成的 DanmakuLoader /
/// DanmakuLayout / PlayletDanmakuLayer 与弹幕设置，不另造轮子。
library;

import '../models/playlet_comment.dart';

/// 取数请求里 playlet_item_duration 的兜底上限：播放页接缝
/// （DanmakuFetchRequest.durationMs）带本集真实时长（播放页
/// 经调度器盖入），只有起播首批、播放器还没吐出时长时才用
/// 这个上限兜底；红果单集远短于此，服务端按真实内容给
/// next_query，窗口推进不依赖兜底值精确。
const int hongguoDanmakuDurationCapMs = 3 * 60 * 60 * 1000;

/// 组 comment/list 的弹幕请求体（comment_type=20 时间轴评论）。
Map<String, dynamic> buildHongguoDanmakuPayload({
  required String seriesId,
  required String episodeId,
  required int startOffsetMs,
  required int durationMs,
  String cursor = '',
}) {
  return {
    'comment_source': 601,
    'server_channel': 1000,
    'group_id': episodeId,
    'group_type': 30,
    'comment_type': 20,
    'sort': 1,
    'count': 90,
    'cursor': cursor,
    'aid': 8662,
    'compliance_status': 0,
    'business_param': {
      'book_id': seriesId,
      'start_offset_time': startOffsetMs,
      'playlet_item_duration': durationMs,
      'need_danmaku_guide_type': [1, 3, 4, 2],
    },
  };
}

/// 解析一页红果时间轴弹幕。[durationMs] 是本集时长（未知时传
/// [hongguoDanmakuDurationCapMs]）；回包 next_query 不前进
/// （<= start）时按「已到头」收尾而不是死循环翻页。
PlayletCommentPage parseHongguoDanmakuPage(
  Map<String, dynamic> decoded, {
  required String episodeId,
  required int startMs,
  required int durationMs,
}) {
  final code = decoded['code'];
  if (code != null && code != 0 && code != 200) {
    return const PlayletCommentPage();
  }
  final raw = decoded['data'];
  if (raw is! Map) return const PlayletCommentPage();
  final data = Map<String, dynamic>.from(raw);
  final info = data['common_list_info'];
  final infoMap = info is Map ? info : const {};
  final extra = data['extra'];
  final extraMap = extra is Map ? extra : const {};
  final nextRaw = _intOf(extraMap['next_query_danmaku_list_time']);

  // 窗口语义：next 不前进 = 服务端没有下一段了。
  if (nextRaw <= startMs) {
    return PlayletCommentPage(
      comments: _filterWindow(
        data['data_list'],
        episodeId: episodeId,
        startMs: startMs,
        endMs: null,
      ),
      totalCount: _intOf(infoMap['total']),
      hasMore: false,
      cursor: '',
      nextQueryMs: startMs,
    );
  }
  final endMs = durationMs > 0 && nextRaw > durationMs ? durationMs : nextRaw;
  final atEnd = durationMs > 0 && nextRaw >= durationMs;
  final serverHasMore = infoMap['has_more'] == true;
  return PlayletCommentPage(
    comments: _filterWindow(
      data['data_list'],
      episodeId: episodeId,
      startMs: startMs,
      endMs: endMs,
    ),
    totalCount: _intOf(infoMap['total']),
    hasMore: !atEnd && serverHasMore,
    cursor: atEnd ? '' : _stringOf(infoMap['cursor']),
    nextQueryMs: endMs,
  );
}

/// 按窗口过滤原始条目：状态正常、属于本集、时间点落在
/// [startMs, endMs)（endMs 为 null 时只卡下限）。单窗口最多
/// 扫 300 行、收 90 条（与请求 count 同口径），按 id 去重。
List<PlayletComment> _filterWindow(
  dynamic list, {
  required String episodeId,
  required int startMs,
  required int? endMs,
}) {
  if (list is! List) return const [];
  final out = <PlayletComment>[];
  final seen = <String>{};
  var scanned = 0;
  for (final entry in list) {
    if (scanned++ >= 300 || out.length >= 90) break;
    if (entry is! Map) continue;
    final comment = entry['comment'];
    if (comment is! Map) continue;
    final common = comment['common'];
    if (common is! Map) continue;
    // 与官方消费口径一致：group_id 必须就是本集、status 必须
    // 为 1（正常），缺字段按不合格跳过，不拿别集/异常条目充数。
    if (_stringOf(common['group_id']) != episodeId) continue;
    if (_intOf(common['status']) != 1) continue;
    final parsed = PlayletComment.fromDanmakuRaw(entry);
    if (parsed == null || parsed.id.isEmpty) continue;
    if (parsed.offsetMs < startMs) continue;
    if (endMs != null && parsed.offsetMs >= endMs) continue;
    if (!seen.add(parsed.id)) continue;
    out.add(parsed);
  }
  out.sort((a, b) => a.offsetMs.compareTo(b.offsetMs));
  return List.unmodifiable(out);
}

String _stringOf(dynamic value) => value == null ? '' : '$value'.trim();

int _intOf(dynamic value) {
  if (value is int) return value;
  if (value is num) return value.isFinite ? value.toInt() : 0;
  if (value is String) return int.tryParse(value.trim()) ?? 0;
  return 0;
}
