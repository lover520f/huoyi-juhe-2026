// 嗅探结论弹窗（2026-12-06 数据库嗅探批）：手动选库挂载前
// 的统一确认面——先跑嗅探（带中文阶段进度，不许转圈无结
// 论），再把结论摆给用户：识别为什么格式、多少作品 / 演
// 员、播放域名概要，确认了才登记挂载；文件本体不过关（不
// 是数据库 / 已损坏 / 压缩件）只给中文实因、不挂载；认不
// 出的格式带实际表名，用户可仍然挂载（打开时通用读取器与
// 手动映射还可能读得出，失败原因在打开面继续兜）。
//
// 已打开过的库不重复嗅探：打开档案在、文件戳（大小＋修改
// 时间）没变，直接放行不弹窗——与挂载读取器的档案直连同
// 一口径（mounted_open_profile.dart）。

import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:path/path.dart' as p;

import 'actress_db_sniff.dart';
import 'mounted_open_profile.dart';

/// 嗅探执行器（测试注入假件；默认真嗅探）。
typedef ActressDbSniffRunner =
    Future<ActressDbSniffResult> Function(
      String path, {
      ActressDbSniffProgress? onProgress,
    });

/// 挂载前嗅探确认（页面注入点；默认 [confirmActressDbMountWithSniff]）。
typedef ActressDbSniffConfirmer =
    Future<bool> Function(BuildContext context, String path);

/// 这份库是不是已经打开过、且文件没变过：打开档案在、文
/// 件戳对得上 = 是。任何一步读不到都按「没打开过」处理
/// （退回正常嗅探，不挡挂载）。
Future<bool> actressDbAlreadyOpened(
  String path, {
  MountedOpenProfileStore? profileStore,
}) async {
  try {
    final store = profileStore ?? MountedOpenProfileStore.instance;
    final profile = await store.read(path);
    if (profile == null) return false;
    final file = File(path);
    if (!await file.exists()) return false;
    final size = await file.length();
    final mtimeMs = (await file.lastModified()).millisecondsSinceEpoch;
    return profile.stampMatches(sizeBytes: size, mtimeMs: mtimeMs);
  } catch (_) {
    return false;
  }
}

/// 选库挂载前的嗅探确认：打开过的库直接放行；其余先嗅探
/// 后弹窗，确认回 true、取消 / 不过关回 false。
Future<bool> confirmActressDbMountWithSniff(
  BuildContext context,
  String path, {
  ActressDbSniffRunner? runner,
  MountedOpenProfileStore? profileStore,
}) async {
  if (await actressDbAlreadyOpened(path, profileStore: profileStore)) {
    return true;
  }
  if (!context.mounted) return false;
  final confirmed = await showDialog<bool>(
    context: context,
    barrierDismissible: false,
    builder: (_) => _ActressDbSniffDialog(path: path, runner: runner),
  );
  return confirmed ?? false;
}

class _ActressDbSniffDialog extends StatefulWidget {
  const _ActressDbSniffDialog({required this.path, this.runner});

  final String path;
  final ActressDbSniffRunner? runner;

  @override
  State<_ActressDbSniffDialog> createState() => _ActressDbSniffDialogState();
}

class _ActressDbSniffDialogState extends State<_ActressDbSniffDialog> {
  String _phase = '正在检查文件';
  ActressDbSniffResult? _result;

  @override
  void initState() {
    super.initState();
    unawaited(_run());
  }

  Future<void> _run() async {
    final runner = widget.runner ?? sniffActressDbFile;
    try {
      final result = await runner(
        widget.path,
        onProgress: (phase, _) {
          if (mounted && _result == null) setState(() => _phase = phase);
        },
      );
      if (!mounted) return;
      setState(() => _result = result);
    } catch (_) {
      if (!mounted) return;
      setState(
        () => _result = ActressDbSniffResult(
          path: widget.path,
          fileState: ActressDbFileState.corrupt,
          sizeBytes: 0,
          errorZh: '数据库读不出来，文件可能已损坏',
        ),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final result = _result;
    return AlertDialog(
      title: Text('数据库嗅探 · ${p.basename(widget.path)}'),
      content: result == null
          ? Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                const SizedBox(
                  width: 20,
                  height: 20,
                  child: CircularProgressIndicator(strokeWidth: 2),
                ),
                const SizedBox(width: 14),
                Flexible(child: Text(_phase)),
              ],
            )
          : Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                for (final line in result.summaryLinesZh)
                  Padding(
                    padding: const EdgeInsets.only(bottom: 4),
                    child: Text(line),
                  ),
                if (result.format == ActressDbSniffFormat.unknown)
                  const Padding(
                    padding: EdgeInsets.only(top: 6),
                    child: Text('这个库的格式认不出来，可以先挂载，打开时再看能不能读。'),
                  ),
              ],
            ),
      actions: result == null
          ? const []
          : result.isOpenable
          ? [
              TextButton(
                onPressed: () => Navigator.of(context).pop(false),
                child: const Text('不挂载'),
              ),
              FilledButton(
                onPressed: () => Navigator.of(context).pop(true),
                child: Text(
                  result.format == ActressDbSniffFormat.unknown
                      ? '仍然挂载'
                      : '挂载打开',
                ),
              ),
            ]
          : [
              FilledButton(
                onPressed: () => Navigator.of(context).pop(false),
                child: const Text('知道了'),
              ),
            ],
    );
  }
}
