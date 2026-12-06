import 'package:flutter/material.dart';

/// 刷剧模式竖滑切集的判定结果（档2 批，三核共用一份，不许各页
/// 各写一套阈值——切核后刷剧变样就是从这种分叉开始的）。
enum BingeSwipe { none, next, previous }

/// 竖滑切集判定（纯函数）：上滑 = 下一集、下滑 = 上一集。触发要
/// 么有甩动速度（|velocity| ≥ 300 px/s），要么拖够距离（72dp）；
/// 到头/到尾不触发。EXO 页的竖滑走它自家 PageView 分页器（手势
/// 语义与此一致：整页吸附），本函数供 MPV/MDK 两页在单画面上补
/// 竖滑切集时共用。
BingeSwipe bingeSwipeDecision({
  required double velocity,
  required double totalDistance,
  required int index,
  required int episodeCount,
}) {
  if (episodeCount <= 1) return BingeSwipe.none;
  var direction = 0;
  if (velocity <= -300) {
    direction = 1;
  } else if (velocity >= 300) {
    direction = -1;
  } else if (totalDistance <= -72) {
    direction = 1;
  } else if (totalDistance >= 72) {
    direction = -1;
  }
  if (direction > 0 && index + 1 < episodeCount) return BingeSwipe.next;
  if (direction < 0 && index > 0) return BingeSwipe.previous;
  return BingeSwipe.none;
}

/// 进页即刷剧的生效判据（纯函数）：宿主请求进刷剧（详情页胶囊 /
/// startInBinge）且总开关开着才生效；总开关关着时请求一律落回
/// 普通播放页，不许偷偷进刷剧。
bool bingeStartActive({required bool startInBinge, required bool switchOn}) =>
    startInBinge && switchOn;

/// 刷剧模式的极简皮肤（三核共用同一棵组件，档2 批）：顶栏
/// （返回＋剧名/集数＋退出刷剧）、右侧动作列（选集/倍速/收藏）、
/// 底部（进度条＋全宽选集胶囊）。照 DS 刷剧 chrome 的形态：控制
/// 栏常显不自动隐藏。宿主只喂状态与回调，皮肤本身不持有播放器，
/// 三核长一个样。
class BingeChromeLayer extends StatelessWidget {
  const BingeChromeLayer({
    super.key,
    required this.title,
    required this.episodeLabel,
    required this.episodeCount,
    required this.position,
    required this.duration,
    required this.playing,
    required this.onBack,
    required this.onTogglePlay,
    required this.onSeekChanged,
    required this.onSeeked,
    required this.onOpenEpisodes,
    required this.onExitBinge,
    this.rateLabel,
    this.onCycleRate,
    this.onAddToShelf,
    this.shelfSaved = false,
  });

  final String title;

  /// 当前集标签（如「第 5 集」；单集内容为空串，顶栏只显剧名）。
  final String episodeLabel;
  final int episodeCount;
  final Duration position;
  final Duration duration;
  final bool playing;
  final VoidCallback onBack;
  final VoidCallback onTogglePlay;

  /// 进度条拖动中（值 = 目标位置）：宿主可拿来做本地预览。
  final ValueChanged<Duration> onSeekChanged;

  /// 进度条拖动收尾：宿主真正 seek 到该位置。
  final ValueChanged<Duration> onSeeked;
  final VoidCallback onOpenEpisodes;

  /// 退出刷剧模式（回本页普通形态，不退页）。
  final VoidCallback onExitBinge;

  /// 倍速档名（如「1.0x」）。为空时动作列不摆倍速钮。
  final String? rateLabel;
  final VoidCallback? onCycleRate;

  /// 收藏（追剧）动作。为空时动作列不摆收藏钮。
  final VoidCallback? onAddToShelf;
  final bool shelfSaved;

  String _fmt(Duration d) {
    final total = d.inSeconds < 0 ? 0 : d.inSeconds;
    final h = total ~/ 3600;
    final m = (total % 3600) ~/ 60;
    final s = total % 60;
    final mm = m.toString().padLeft(2, '0');
    final ss = s.toString().padLeft(2, '0');
    return h > 0 ? '$h:$mm:$ss' : '$mm:$ss';
  }

  @override
  Widget build(BuildContext context) {
    final maxMs = duration.inMilliseconds > 0
        ? duration.inMilliseconds.toDouble()
        : 1.0;
    final valueMs = position.inMilliseconds.clamp(0, duration.inMilliseconds).toDouble();
    return Stack(
      key: const ValueKey('binge-chrome-layer'),
      fit: StackFit.expand,
      children: [
        // 顶栏：返回＋剧名/集数＋退出刷剧。
        Positioned(
          top: 0,
          left: 0,
          right: 0,
          child: Container(
            decoration: const BoxDecoration(
              gradient: LinearGradient(
                begin: Alignment.topCenter,
                end: Alignment.bottomCenter,
                colors: [Color(0xB3000000), Colors.transparent],
              ),
            ),
            child: SafeArea(
              bottom: false,
              child: Row(
                children: [
                  IconButton(
                    key: const ValueKey('binge-back'),
                    icon: const Icon(Icons.arrow_back, color: Colors.white),
                    onPressed: onBack,
                  ),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text(
                          title,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                            color: Colors.white,
                            fontSize: 15,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                        if (episodeLabel.isNotEmpty)
                          Text(
                            episodeLabel,
                            key: const ValueKey('binge-episode-label'),
                            style: const TextStyle(
                              color: Colors.white70,
                              fontSize: 12,
                            ),
                          ),
                      ],
                    ),
                  ),
                  TextButton(
                    key: const ValueKey('binge-exit'),
                    onPressed: onExitBinge,
                    child: const Text(
                      '退出刷剧',
                      style: TextStyle(color: Colors.white, fontSize: 13),
                    ),
                  ),
                  const SizedBox(width: 4),
                ],
              ),
            ),
          ),
        ),
        // 暂停态中央大三角（纯视觉，点按走宿主画面手势）。
        if (!playing)
          const IgnorePointer(
            child: Center(
              child: Icon(
                Icons.play_circle_fill,
                color: Color(0xB3FFFFFF),
                size: 72,
              ),
            ),
          ),
        // 右侧动作列：选集／倍速／收藏（与 DS 刷剧动作列同位）。
        Positioned(
          right: 10,
          bottom: 150,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              _BingeActionButton(
                buttonKey: const ValueKey('binge-action-episodes'),
                icon: Icons.list,
                label: '选集',
                onTap: onOpenEpisodes,
              ),
              if (rateLabel != null && onCycleRate != null) ...[
                const SizedBox(height: 18),
                _BingeActionButton(
                  buttonKey: const ValueKey('binge-action-rate'),
                  icon: Icons.speed,
                  label: rateLabel!,
                  onTap: onCycleRate!,
                ),
              ],
              if (onAddToShelf != null) ...[
                const SizedBox(height: 18),
                _BingeActionButton(
                  buttonKey: const ValueKey('binge-action-shelf'),
                  icon: shelfSaved ? Icons.bookmark : Icons.bookmark_border,
                  label: shelfSaved ? '已追剧' : '追剧',
                  onTap: onAddToShelf!,
                ),
              ],
            ],
          ),
        ),
        // 底部：进度条＋全宽选集胶囊。
        Positioned(
          left: 0,
          right: 0,
          bottom: 0,
          child: Container(
            decoration: const BoxDecoration(
              gradient: LinearGradient(
                begin: Alignment.topCenter,
                end: Alignment.bottomCenter,
                colors: [Colors.transparent, Color(0xB3000000)],
              ),
            ),
            child: SafeArea(
              top: false,
              child: Padding(
                padding: const EdgeInsets.fromLTRB(12, 0, 12, 10),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Row(
                      children: [
                        Text(
                          _fmt(position),
                          style: const TextStyle(
                            color: Colors.white,
                            fontSize: 12,
                          ),
                        ),
                        Expanded(
                          child: SliderTheme(
                            data: SliderTheme.of(context).copyWith(
                              activeTrackColor: Colors.white,
                              inactiveTrackColor: const Color(0x55FFFFFF),
                              thumbColor: Colors.white,
                              trackHeight: 3,
                              thumbShape: const RoundSliderThumbShape(
                                enabledThumbRadius: 6,
                                disabledThumbRadius: 6,
                              ),
                            ),
                            child: Slider(
                              key: const ValueKey('binge-seek'),
                              value: valueMs,
                              max: maxMs,
                              onChanged: duration > Duration.zero
                                  ? (value) => onSeekChanged(
                                      Duration(milliseconds: value.round()),
                                    )
                                  : null,
                              onChangeEnd: duration > Duration.zero
                                  ? (value) => onSeeked(
                                      Duration(milliseconds: value.round()),
                                    )
                                  : null,
                            ),
                          ),
                        ),
                        Text(
                          _fmt(duration),
                          style: const TextStyle(
                            color: Color(0xB3FFFFFF),
                            fontSize: 12,
                          ),
                        ),
                      ],
                    ),
                    if (episodeCount > 1)
                      Material(
                        color: const Color(0x6B000000),
                        shape: StadiumBorder(
                          side: BorderSide(color: const Color(0x1FFFFFFF)),
                        ),
                        clipBehavior: Clip.antiAlias,
                        child: InkWell(
                          key: const ValueKey('binge-episode-capsule'),
                          onTap: onOpenEpisodes,
                          child: Container(
                            height: 38,
                            alignment: Alignment.center,
                            child: Text(
                              episodeLabel.isEmpty
                                  ? '选集 · 全 $episodeCount 集'
                                  : '$episodeLabel · 全 $episodeCount 集',
                              style: const TextStyle(
                                color: Colors.white,
                                fontSize: 13.5,
                              ),
                            ),
                          ),
                        ),
                      ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ],
    );
  }
}

class _BingeActionButton extends StatelessWidget {
  const _BingeActionButton({
    required this.buttonKey,
    required this.icon,
    required this.label,
    required this.onTap,
  });

  final Key buttonKey;
  final IconData icon;
  final String label;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return InkWell(
      key: buttonKey,
      onTap: onTap,
      customBorder: const CircleBorder(),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(
            width: 44,
            height: 44,
            decoration: const BoxDecoration(
              color: Color(0x59000000),
              shape: BoxShape.circle,
            ),
            child: Icon(icon, color: Colors.white, size: 22),
          ),
          const SizedBox(height: 3),
          Text(
            label,
            style: const TextStyle(color: Colors.white, fontSize: 11),
          ),
        ],
      ),
    );
  }
}
