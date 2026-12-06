/// 红果详情页「全部季」（运维三件批件三）。
///
/// 数据来源是官方「相关作品」接口（plan 接口，
/// `from=detail_page_more_related`）——红果没有系列 ID 字段，
/// 各季靠客户端按标题词干聚合：剥掉标题尾部的「第X季」（含中文
/// 数字与「完结篇」版式）得到词干，同词干才算同系列；季号以
/// 标题 > 卡片标签 > 接口 season_index 三级互校（season_index
/// 在不同接口起算不一，只能兜底）。聚合规则照研读结论自研实现。
///
/// 未上线季（content_type=1007）的预约：登录态走官方
/// uncover_subscribe 真接口（经既有 HongguoAccountService.
/// reserveSeries，写后重读列表核对）；未登录时落本地预约账本
/// 兜底，页面如实标注「本机预约」。
library;

import 'dart:convert';

import 'package:shared_preferences/shared_preferences.dart';

import 'hongguo_account_sync.dart';

/// 相关作品接口里的一条作品（聚合前）。
class HongguoRelatedWork {
  const HongguoRelatedWork({
    required this.seriesId,
    required this.title,
    required this.cover,
    this.synopsis = '',
    this.episodeCount = 0,
    this.upcoming = false,
    this.seasonLabel = '',
    this.seasonIndex = 0,
  });

  final String seriesId;
  final String title;
  final String cover;
  final String synopsis;

  /// 已上线作品的集数；待上线为 0。
  final int episodeCount;

  /// content_type == 1007（待上线）。
  final bool upcoming;

  /// 卡片标签原文（如「第3季」），来自 tag_info.text。
  final String seasonLabel;

  /// 接口 season_index（起算口径不稳，只作季号兜底）。
  final int seasonIndex;
}

/// 解析 plan 接口回包：只取「相关作品」格（show_type 547 或
/// cell_name 为「相关作品」）里的短剧行（content_type 1004 已
/// 上线 / 1007 待上线）；已上线的若被禁播或集数为 0 则剔除。
List<HongguoRelatedWork> parseHongguoRelatedWorks(
  Map<String, dynamic> decoded,
  String currentId,
) {
  final code = decoded['code'];
  if (code != null && code != 0 && code != 200) return const [];
  final cells = decoded['data'];
  if (cells is! List) return const [];
  final out = <HongguoRelatedWork>[];
  final seen = <String>{};
  for (final cell in cells) {
    if (cell is! Map) continue;
    final cellMap = Map<String, dynamic>.from(cell);
    if (cellMap['show_type'] != 547 && cellMap['cell_name'] != '相关作品') {
      continue;
    }
    final rows = cellMap['video_data'];
    if (rows is! List) continue;
    for (final row in rows) {
      if (row is! Map) continue;
      final work = _relatedWorkFromRow(Map<String, dynamic>.from(row));
      if (work == null) continue;
      if (work.seriesId == currentId) continue;
      if (!seen.add(work.seriesId)) continue;
      out.add(work);
    }
  }
  return out;
}

HongguoRelatedWork? _relatedWorkFromRow(Map<String, dynamic> row) {
  final id = _stringOf(row['series_id']);
  final title = _stringOf(row['title']);
  final type = _intOf(row['content_type']);
  if (!RegExp(r'^\d{1,30}$').hasMatch(id) || title.isEmpty) return null;
  if (type != 1004 && type != 1007) return null;
  final upcoming = type == 1007;
  final episodeCount = _intOf(row['episode_cnt']);
  if (!upcoming && (row['disable_play'] == true || episodeCount <= 0)) {
    return null;
  }
  final tagInfo = row['tag_info'];
  final tagText = tagInfo is Map ? _stringOf(tagInfo['text']) : '';
  final seasonIndex = _intOf(row['season_index']);
  return HongguoRelatedWork(
    seriesId: id,
    title: title,
    cover: _stringOf(row['cover']),
    synopsis: _stringOf(row['video_desc']),
    episodeCount: episodeCount,
    upcoming: upcoming,
    seasonLabel: tagText.isNotEmpty
        ? tagText
        : (seasonIndex > 0 ? '第$seasonIndex季' : ''),
    seasonIndex: seasonIndex < 0 ? 0 : seasonIndex,
  );
}

/// 中文/阿拉伯季号解析：「3」「三」「十二」「两」等，解析不出
/// 回 null。只处理季号量级（个位到百位）。
int? parseSeasonNumberText(String raw) {
  final value = raw.trim();
  if (value.isEmpty) return null;
  final arabic = int.tryParse(value);
  if (arabic != null) return arabic > 0 ? arabic : null;
  const digits = '零一二三四五六七八九';
  var total = 0;
  var digit = 0;
  for (final ch in value.split('')) {
    if (ch == '十' || ch == '百') {
      total += (digit == 0 ? 1 : digit) * (ch == '十' ? 10 : 100);
      digit = 0;
    } else if (ch == '两') {
      digit = 2;
    } else if (ch == '〇') {
      digit = 0;
    } else {
      final idx = digits.indexOf(ch);
      if (idx < 0) return null;
      digit = idx;
    }
  }
  final result = total + digit;
  return result > 0 ? result : null;
}

final RegExp _seasonSuffixRe = RegExp(r'第?([0-9零〇一二两三四五六七八九十百]+)季$');
final RegExp _seasonEditionRe = RegExp(
  r'第([0-9零〇一二两三四五六七八九十百]+)季\s*(?:完结篇|完結篇)$',
);

/// 标题尾部的季标记：返回 (标记前的标题, 季号)。没有季标记
/// 回 null；「第X季」只在结尾才算标记（标题中段的「第三季」
/// 可能是剧名本身的一部分，不剥）。
({String head, int? number})? hongguoSeasonMarker(String title) {
  final trimmed = title.trim();
  final match = _seasonSuffixRe.firstMatch(trimmed) ??
      _seasonEditionRe.firstMatch(trimmed);
  if (match == null) return null;
  return (
    head: trimmed.substring(0, match.start),
    number: parseSeasonNumberText(match.group(1)!),
  );
}

/// 词干：剥季标记后去掉标点与空白，只留可比对的干名。
String hongguoSeasonStem(String title) {
  final marker = hongguoSeasonMarker(title);
  final head = marker?.head ?? title.trim();
  return head.replaceAll(RegExp(r'[\p{P}\p{Z}\s]', unicode: true), '');
}

/// 一条作品的季号：标题 > 标签 > season_index 三级互校。
/// 标题与标签都有且不一致时以标题为准（标签可能挂错）。
int? hongguoSeasonNumberOf({
  required String title,
  String seasonLabel = '',
  int seasonIndex = 0,
}) {
  final fromTitle = hongguoSeasonMarker(title)?.number;
  if (fromTitle != null) return fromTitle;
  if (seasonLabel.isNotEmpty) {
    final fromLabel = hongguoSeasonMarker(seasonLabel)?.number ??
        parseSeasonNumberText(seasonLabel.replaceAll('第', '').replaceAll('季', ''));
    if (fromLabel != null) return fromLabel;
  }
  return seasonIndex > 0 ? seasonIndex : null;
}

/// 详情页「全部季」区的一张卡。
class HongguoSeasonEntry {
  const HongguoSeasonEntry({
    required this.seriesId,
    required this.title,
    required this.cover,
    required this.seasonNumber,
    required this.upcoming,
    required this.isCurrent,
    this.episodeCount = 0,
  });

  final String seriesId;
  final String title;
  final String cover;

  /// 季号；判不出为 null（排在最后）。
  final int? seasonNumber;

  final bool upcoming;

  /// 是不是当前正在看的这一季。
  final bool isCurrent;

  final int episodeCount;

  /// 卡片副文案：当前季 / 待上线 · 预约 / 已上线 · 查看剧集。
  String get label {
    if (isCurrent) return '当前季';
    if (upcoming) return '待上线 · 预约';
    return '已上线 · 查看剧集';
  }
}

/// 把当前剧与相关作品聚合成「全部季」列表：含当前季本身、
/// 只留同词干的正式分季、按季号去重（同季号优先已上线）、
/// 按季号升序（判不出季号的排最后）。同词干不足 2 季时返回
/// 空——只有一季就不画这个区。
List<HongguoSeasonEntry> aggregateHongguoSeasons({
  required String currentId,
  required String currentTitle,
  required String currentCover,
  required List<HongguoRelatedWork> rows,
}) {
  final stem = hongguoSeasonStem(currentTitle);
  if (stem.isEmpty) return const [];
  final currentNumber =
      hongguoSeasonMarker(currentTitle)?.number ?? 1;
  final byNumber = <int, HongguoSeasonEntry>{};
  final unnumbered = <HongguoSeasonEntry>[];
  void offer(HongguoSeasonEntry entry) {
    final number = entry.seasonNumber;
    if (number == null) {
      unnumbered.add(entry);
      return;
    }
    final existing = byNumber[number];
    if (existing == null || (existing.upcoming && !entry.upcoming)) {
      byNumber[number] = entry;
    }
  }

  offer(
    HongguoSeasonEntry(
      seriesId: currentId,
      title: currentTitle,
      cover: currentCover,
      seasonNumber: currentNumber,
      upcoming: false,
      isCurrent: true,
    ),
  );
  for (final row in rows) {
    if (row.seriesId == currentId) continue;
    if (hongguoSeasonStem(row.title) != stem) continue;
    offer(
      HongguoSeasonEntry(
        seriesId: row.seriesId,
        title: row.title,
        cover: row.cover,
        seasonNumber: hongguoSeasonNumberOf(
          title: row.title,
          seasonLabel: row.seasonLabel,
          seasonIndex: row.seasonIndex,
        ),
        upcoming: row.upcoming,
        isCurrent: false,
        episodeCount: row.episodeCount,
      ),
    );
  }
  final numbered = byNumber.values.toList()
    ..sort((a, b) => a.seasonNumber!.compareTo(b.seasonNumber!));
  final all = [...numbered, ...unnumbered];
  // 只有当前季一部 = 没有「全部季」可言，整区不画。
  if (all.length < 2) return const [];
  return all;
}

/// 本地预约账本：未登录红果账号时，预约先落本机（键是剧 id
/// 集合）。登录后的云端预约走账号服务，不经这本账。
class HongguoReservationLedger {
  HongguoReservationLedger({Future<SharedPreferences> Function()? prefs})
    : _prefs = prefs ?? SharedPreferences.getInstance;

  static const _key = 'hongguo_local_reservations_v1';

  final Future<SharedPreferences> Function() _prefs;

  Future<Set<String>> reservedIds() async {
    try {
      final prefs = await _prefs();
      final raw = prefs.getString(_key);
      if (raw == null || raw.isEmpty) return const {};
      final decoded = jsonDecode(raw);
      if (decoded is! List) return const {};
      return {for (final e in decoded) '$e'};
    } catch (_) {
      return const {};
    }
  }

  Future<bool> isReserved(String seriesId) async =>
      (await reservedIds()).contains(seriesId);

  Future<void> add(String seriesId) async {
    final ids = {...await reservedIds(), seriesId};
    final prefs = await _prefs();
    await prefs.setString(_key, jsonEncode(ids.toList()));
  }

  Future<void> remove(String seriesId) async {
    final ids = {...await reservedIds()}..remove(seriesId);
    final prefs = await _prefs();
    await prefs.setString(_key, jsonEncode(ids.toList()));
  }
}

String _stringOf(dynamic value) => value == null ? '' : '$value'.trim();

int _intOf(dynamic value) {
  if (value is int) return value;
  if (value is num) return value.isFinite ? value.toInt() : 0;
  if (value is String) return int.tryParse(value.trim()) ?? 0;
  return 0;
}

/// 预约编排：登录态走账号服务的真预约（写后重读核对，它的
/// 返回文案直接透传）；未登录落本地账本并如实标注。
class HongguoSeasonReserveService {
  HongguoSeasonReserveService({
    HongguoAccountService? account,
    HongguoReservationLedger? ledger,
  }) : _account = account ?? HongguoAccountService.instance,
       _ledger = ledger ?? HongguoReservationLedger();

  final HongguoAccountService _account;
  final HongguoReservationLedger _ledger;

  /// 这部待上线作品当前是否已预约（云端或本机任一处算数）。
  Future<bool> isReserved(String seriesId) async {
    if (_account.isReserved(seriesId)) return true;
    return _ledger.isReserved(seriesId);
  }

  /// 预约一部待上线作品，返回给页面展示的一句话。
  Future<String> reserve(HongguoSeasonEntry entry) async {
    if (!entry.upcoming) return '只有待上线的作品可以预约';
    if (_account.signedIn) {
      return _account.reserveSeries(entry.seriesId, upcoming: true);
    }
    if (await _ledger.isReserved(entry.seriesId)) {
      return '已在本机预约（登录红果账号可同步云端预约）';
    }
    await _ledger.add(entry.seriesId);
    return '已在本机预约（登录红果账号可同步云端预约）';
  }

  /// 取消预约（与 [reserve] 对称）：云端有走账号服务的真取消
  /// （op_type=2、写后重读核对，文案透传），本机账本有就删账；
  /// 两处都没有时如实回“还没有预约”。
  Future<String> cancel(HongguoSeasonEntry entry) async {
    var message = '';
    if (_account.isReserved(entry.seriesId)) {
      message = await _account.cancelReservation(entry.seriesId);
    }
    if (await _ledger.isReserved(entry.seriesId)) {
      await _ledger.remove(entry.seriesId);
      if (message.isEmpty) message = '已取消本机预约';
    }
    return message.isEmpty ? '这部作品还没有预约' : message;
  }
}
