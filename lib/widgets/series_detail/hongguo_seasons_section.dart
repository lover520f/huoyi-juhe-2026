/// 详情页「全部季」区（运维三件批件三）：同系列各季的海报卡
/// 网格，版式与推荐区同一套列宽档（列宽 85、HomeMediaCard）。
///
/// 数据由注入的 loader 给（红果相关作品聚合，见
/// hongguo_seasons.dart）；取不到或不足两季时整区不画、不占位。
/// 点卡分流：已上线季进该季详情页；待上线季走预约（登录态真
/// 预约、未登录落本机账本，结论以中文提示明示）；当前季不动作。
library;

import 'package:flutter/material.dart';

import '../../models/media_item.dart';
import '../../services/hongguo_seasons.dart';
import '../home/home_design.dart';
import '../home/home_media_card.dart';
import '../home/home_shelf.dart';
import 'series_detail_common.dart';

class HongguoSeasonsSection extends StatefulWidget {
  const HongguoSeasonsSection({
    super.key,
    required this.loader,
    required this.onOpenSeason,
    this.reserveService,
  });

  /// 聚合后的季列表（已含当前季、已排序）。
  final Future<List<HongguoSeasonEntry>> Function() loader;

  /// 点已上线季的卡：进该季详情页（宿主决定怎么开）。
  final void Function(HongguoSeasonEntry entry) onOpenSeason;

  /// 预约编排（单测注入用）；为空时用生产实现。
  final HongguoSeasonReserveService? reserveService;

  @override
  State<HongguoSeasonsSection> createState() => _HongguoSeasonsSectionState();
}

class _HongguoSeasonsSectionState extends State<HongguoSeasonsSection> {
  late final HongguoSeasonReserveService _reserve =
      widget.reserveService ?? HongguoSeasonReserveService();

  List<HongguoSeasonEntry> _entries = const [];
  bool _done = false;
  final Set<String> _reservedIds = {};
  final Set<String> _reservingIds = {};

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      final entries = await widget.loader();
      final reserved = <String>{};
      for (final entry in entries) {
        if (entry.upcoming && await _reserve.isReserved(entry.seriesId)) {
          reserved.add(entry.seriesId);
        }
      }
      if (!mounted) return;
      setState(() {
        _entries = entries;
        _reservedIds.addAll(reserved);
        _done = true;
      });
    } catch (_) {
      if (!mounted) return;
      setState(() => _done = true);
    }
  }

  Future<void> _onTap(HongguoSeasonEntry entry) async {
    if (entry.isCurrent) return;
    if (!entry.upcoming) {
      widget.onOpenSeason(entry);
      return;
    }
    if (_reservingIds.contains(entry.seriesId)) return;
    // 已预约再点 = 取消预约（与预约对称，op_type=2 / 删本机账）。
    final cancelling = _reservedIds.contains(entry.seriesId);
    setState(() => _reservingIds.add(entry.seriesId));
    final message = cancelling
        ? await _reserve.cancel(entry)
        : await _reserve.reserve(entry);
    if (!mounted) return;
    setState(() {
      _reservingIds.remove(entry.seriesId);
      if (!cancelling && message.startsWith('已')) {
        _reservedIds.add(entry.seriesId);
      }
      if (cancelling && message.startsWith('已取消')) {
        _reservedIds.remove(entry.seriesId);
      }
    });
    ScaffoldMessenger.of(
      context,
    ).showSnackBar(SnackBar(content: Text(message)));
  }

  String _labelFor(HongguoSeasonEntry entry) {
    if (entry.upcoming && _reservedIds.contains(entry.seriesId)) {
      return '已预约';
    }
    return entry.label;
  }

  @override
  Widget build(BuildContext context) {
    if (!_done || _entries.length < 2) {
      return const SizedBox.shrink(
        key: ValueKey('series-detail-seasons-section'),
      );
    }
    final scaler = MediaQuery.textScalerOf(context);
    return SeriesSection(
      key: const ValueKey('series-detail-seasons-section'),
      bottom: 8,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SeriesSectionHeader(
            title: '全部季',
            action: Text(
              '共 ${_entries.length} 季',
              style: TextStyle(
                fontSize: 12,
                color: HomePalette.of(context).muted,
              ),
            ),
          ),
          LayoutBuilder(
            builder: (context, constraints) {
              final columns = (constraints.maxWidth / 85.0).floor().clamp(2, 6);
              final tileWidth =
                  (constraints.maxWidth - (columns - 1) * 10) / columns;
              return GridView.builder(
                shrinkWrap: true,
                physics: const NeverScrollableScrollPhysics(),
                gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                  crossAxisCount: columns,
                  crossAxisSpacing: 10,
                  mainAxisSpacing: 10,
                  mainAxisExtent: homeCardExtent(context, tileWidth, scaler),
                ),
                itemCount: _entries.length,
                itemBuilder: (_, index) {
                  final entry = _entries[index];
                  return HomeMediaCard(
                    key: ValueKey('season-card-${entry.seriesId}'),
                    item: MediaItem(
                      id: entry.seriesId,
                      title: entry.title,
                      cover: entry.cover,
                      author: '',
                      badge: entry.isCurrent ? '当前' : '',
                      ep: _labelFor(entry),
                      kind: 'film',
                    ),
                    coverWidth: tileWidth,
                    onTap: () => _onTap(entry),
                  );
                },
              );
            },
          ),
        ],
      ),
    );
  }
}
