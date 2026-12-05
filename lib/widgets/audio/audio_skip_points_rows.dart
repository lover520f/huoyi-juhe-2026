import 'package:flutter/material.dart';
import 'package:flutter_lucide/flutter_lucide.dart';

import '../../services/audio_playback_choice.dart';
import '../home/home_design.dart';

/// 更多面板里的「跳过片头 / 跳过片尾」两行。
///
/// 官方 `du`/`dq` 是「跳过片头 / 跳过片尾」，`e8`/`e9`/`e_` 是设置成功的提示，
/// 说明这是**按书**保存的偏好。默认 0 秒（不跳）。
class AudioSkipPointsRows extends StatelessWidget {
  final AudioSkipPoints points;
  final ValueChanged<AudioSkipPoints> onChanged;

  /// 宿主接管「点行选秒数」时传入：点行走这两个回调，组件不再自行
  /// 弹选择面。在底部面板里用时必须传——面板内直接叠开第二层 sheet，
  /// 第二层会被错位布局到屏幕外（选项落在屏幕底边之下、点不到），
  /// 这正是「跳过片头片尾无法设置」的断点；面板的既有口径是先关面板、
  /// 再用页面 context 开子面（语速 / 定时 / 音色三行都这样）。
  final VoidCallback? onPickIntro;
  final VoidCallback? onPickOutro;

  const AudioSkipPointsRows({
    super.key,
    required this.points,
    required this.onChanged,
    this.onPickIntro,
    this.onPickOutro,
  });

  /// 可选秒数档位。
  static const options = <int>[0, 10, 15, 20, 30];

  /// 秒数选择面（全 App 一份实现）：在 [context] 上打开底部选择面，
  /// 返回选中的秒数；取消返回 null。调用方负责保证 [context] 不在
  /// 另一层底部 sheet 里（见 [onPickIntro] 的说明）。
  static Future<int?> pickSeconds(
    BuildContext context, {
    required String title,
    required int current,
  }) {
    return showModalBottomSheet<int>(
      context: context,
      showDragHandle: true,
      builder: (context) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            ListTile(title: Text(title)),
            for (final value in options)
              ListTile(
                title: Text(value == 0 ? '关闭（不跳过）' : '$value 秒'),
                trailing: value == current
                    ? Icon(LucideIcons.check, color: HomePalette.accent)
                    : null,
                onTap: () => Navigator.pop(context, value),
              ),
            const SizedBox(height: 8),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final palette = HomePalette.of(context);
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        _row(
          context: context,
          palette: palette,
          key: const Key('audio_skip_intro'),
          icon: LucideIcons.skip_forward,
          title: '跳过片头',
          seconds: points.introSeconds,
          subtitle: points.introSeconds == 0
              ? '不跳过'
              : '开章跳 ${points.introSeconds} 秒',
          onTapRow: onPickIntro,
          onPicked: (value) => onChanged(
            AudioSkipPoints(
              introSeconds: value,
              outroSeconds: points.outroSeconds,
            ),
          ),
        ),
        _row(
          context: context,
          palette: palette,
          key: const Key('audio_skip_outro'),
          icon: LucideIcons.skip_back,
          title: '跳过片尾',
          seconds: points.outroSeconds,
          subtitle: points.outroSeconds == 0
              ? '不跳过'
              : '剩 ${points.outroSeconds} 秒切下一章',
          onTapRow: onPickOutro,
          onPicked: (value) => onChanged(
            AudioSkipPoints(
              introSeconds: points.introSeconds,
              outroSeconds: value,
            ),
          ),
        ),
      ],
    );
  }

  Widget _row({
    required BuildContext context,
    required HomePalette palette,
    required Key key,
    required IconData icon,
    required String title,
    required int seconds,
    required String subtitle,
    required VoidCallback? onTapRow,
    required ValueChanged<int> onPicked,
  }) {
    return ListTile(
      key: key,
      contentPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 2),
      leading: Container(
        width: 38,
        height: 38,
        decoration: BoxDecoration(
          color: palette.ink.withValues(alpha: 0.06),
          borderRadius: BorderRadius.circular(10),
        ),
        child: Icon(icon, size: 20, color: palette.ink),
      ),
      title: Text(
        title,
        style: TextStyle(
          fontWeight: FontWeight.w600,
          fontSize: 15,
          color: palette.ink,
        ),
      ),
      subtitle: Text(
        subtitle,
        style: TextStyle(fontSize: 12.5, color: palette.muted),
      ),
      trailing: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(
            seconds == 0 ? '关闭' : '$seconds 秒',
            style: TextStyle(fontSize: 13, color: palette.muted),
          ),
          const SizedBox(width: 2),
          Icon(LucideIcons.chevron_right, size: 14, color: palette.muted),
        ],
      ),
      onTap: onTapRow ?? () => _pick(context, title, seconds, onPicked),
    );
  }

  Future<void> _pick(
    BuildContext context,
    String title,
    int current,
    ValueChanged<int> onPicked,
  ) async {
    final picked = await pickSeconds(context, title: title, current: current);
    if (picked == null) return;
    onPicked(picked);
  }
}
