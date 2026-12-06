/// 红果设备身份页（运维三件批件一）：设置 → 账号 → 红果设备身份。
///
/// 治的是「播放信息为空 / 200 但 0 字节」这类被上游按设备限流的
/// 情形：页面展示当前身份与真实链检测状态，并提供一键重置。
/// 重置只换匿名设备身份——收藏、观看记录、红果账号登录都不受
/// 影响（与唐三果同名功能的口径一致，文案如实写明）。
library;

import 'package:flutter/material.dart';

import '../services/hongguo_device_ops.dart';
import '../widgets/xp/xp_dialog.dart';

class HongguoDevicePage extends StatefulWidget {
  const HongguoDevicePage({super.key, this.ops});

  /// 注入的运维服务（单测用）；为空时用生产单例。
  final HongguoDeviceOpsService? ops;

  @override
  State<HongguoDevicePage> createState() => _HongguoDevicePageState();
}

class _HongguoDevicePageState extends State<HongguoDevicePage> {
  late final HongguoDeviceOpsService _ops =
      widget.ops ?? HongguoDeviceOpsService.shared;

  HongguoHealthResult? _health;
  String _resetNote = '';
  bool _checking = false;
  bool _resetting = false;

  @override
  void initState() {
    super.initState();
    _loadEcho();
  }

  Future<void> _loadEcho() async {
    final health = await _ops.lastHealth();
    final note = await _ops.resetNote();
    if (!mounted) return;
    setState(() {
      _health = health;
      _resetNote = note;
    });
  }

  Future<void> _runCheck() async {
    if (_checking) return;
    setState(() => _checking = true);
    final result = await _ops.runHealthCheck();
    if (!mounted) return;
    setState(() {
      _checking = false;
      _health = result;
      _resetNote = '';
    });
  }

  Future<void> _confirmReset() async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => XpAlertDialog(
        title: const Text('重置设备身份？'),
        content: const Text(
          '遇到「播放信息为空 / 200 但 0 字节」时用这里。重置会清掉'
          '本机的匿名设备身份与播放预取缓存，下次播放时重新建立'
          '一套新身份，只建立一次、不再自动换号。\n'
          '收藏、观看记录、红果账号登录都不受影响。\n'
          '如果整台设备或当前网络已被上游限流，单独重置可能仍为'
          '空，需要同时更换网络或设备指纹。',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('重置'),
          ),
        ],
      ),
    );
    if (confirmed != true || _resetting) return;
    setState(() => _resetting = true);
    final note = await _ops.resetDeviceIdentity();
    if (!mounted) return;
    setState(() {
      _resetting = false;
      _health = null;
      _resetNote = note;
    });
    ScaffoldMessenger.of(
      context,
    ).showSnackBar(SnackBar(content: Text(note)));
  }

  String _healthTimeText(int atMs) {
    if (atMs <= 0) return '';
    final at = DateTime.fromMillisecondsSinceEpoch(atMs);
    String two(int value) => value.toString().padLeft(2, '0');
    return '${at.month}-${at.day} ${two(at.hour)}:${two(at.minute)}';
  }

  @override
  Widget build(BuildContext context) {
    final identity = _ops.currentIdentity();
    final tail = identity.deviceId.length > 4
        ? identity.deviceId.substring(identity.deviceId.length - 4)
        : identity.deviceId;
    final health = _health;
    return Scaffold(
      backgroundColor: Colors.transparent,
      appBar: AppBar(
        title: const Text('红果设备身份'),
        backgroundColor: Colors.transparent,
        elevation: 0,
      ),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(16, 8, 16, 32),
        children: [
          const _SectionTitle('设备身份'),
          Text(
            '遇到「播放信息为空 / 200 但 0 字节」时用这里。身份建立'
            '后会钉死复用，不会每次打开都换一套；被上游按设备限流'
            '时，重置一次即可。',
            style: Theme.of(context).textTheme.bodyMedium,
          ),
          const SizedBox(height: 8),
          Text(
            '当前设备号尾号 $tail · 建立于 ${identity.dateStamp}'
            '${_ops.resetEpoch > 0 ? ' · 已重置 ${_ops.resetEpoch} 次' : ''}',
            style: Theme.of(context).textTheme.bodySmall,
          ),
          if (_resetNote.isNotEmpty) ...[
            const SizedBox(height: 8),
            Text(
              _resetNote,
              style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                color: Theme.of(context).colorScheme.primary,
              ),
            ),
          ],
          const SizedBox(height: 16),
          const _SectionTitle('检测状态'),
          if (_checking)
            const Text('正在走真实播放链检测…')
          else if (health != null) ...[
            Text(
              health.headline,
              style: Theme.of(context).textTheme.bodyLarge?.copyWith(
                color: health.ok
                    ? Colors.green
                    : Theme.of(context).colorScheme.error,
              ),
            ),
            if (health.detail.isNotEmpty)
              Text(
                health.detail,
                style: Theme.of(context).textTheme.bodySmall,
              ),
            Text(
              '上次检测：${_healthTimeText(health.atMs)}',
              style: Theme.of(context).textTheme.bodySmall,
            ),
          ] else
            const Text('尚未检测（正常播放时不会主动检测）'),
          const SizedBox(height: 12),
          FilledButton.tonal(
            onPressed: _checking ? null : _runCheck,
            child: const Text('检测连接与播放'),
          ),
          const SizedBox(height: 24),
          const _SectionTitle('重置'),
          const Text(
            '重置会清掉本机的匿名设备身份与播放预取缓存，下次播放'
            '重新建立一套新身份。收藏、观看记录、账号登录都不受'
            '影响。',
          ),
          const SizedBox(height: 12),
          FilledButton(
            onPressed: _resetting ? null : _confirmReset,
            child: const Text('重置设备身份（被限流时用）'),
          ),
        ],
      ),
    );
  }
}

class _SectionTitle extends StatelessWidget {
  const _SectionTitle(this.text);

  final String text;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Text(
        text,
        style: Theme.of(
          context,
        ).textTheme.titleMedium?.copyWith(fontWeight: FontWeight.bold),
      ),
    );
  }
}
