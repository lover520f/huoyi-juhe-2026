import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'package:fqapp/widgets/xp/xp_dialog.dart';

import '../services/drama_site_content.dart';
import '../widgets/series_detail/moyi_detail_theme.dart';
import '../widgets/site_grid_dialog.dart';
import 'haikuo_clipboard.dart';
import 'haikuo_codec.dart';
import 'haikuo_program.dart';
import 'haikuo_runner_page.dart';
import 'haikuo_site_client.dart';
import 'haikuo_store.dart';

/// 海阔站接线（2026-12-05 海阔移植一期＋原生化二期）：
///
/// 海阔不建独立区域——规则仓库就是核心里的一个站源仓库，海阔站
/// 以普通条目形态进影视区站点列表的「插件区」，与 idj 插件站
/// 共用一个区（条目 id 带 `hiker:` 前缀作类型标记，长按走卸载/
/// 分享）。
///
/// 原生化二期（用户 2026-12-05 定版零回落）：点开海阔站不再进
/// 规则自带运行页——它就是影视区的当前站，分类/列表/搜索/详情/
/// 播放全走壳原生面（客户端由 SourceRegistry 的 `hiker:` 分支
/// 建，见 haikuo_site_client）。[openHikerSite] 只留作历史入口，
/// 选站路径已无调用点。
///
/// 本文件集中放：共用仓库实例、条目映射、站名缓存、长按卸载、
/// 长按分享（编口令）、剪切板口令检测弹窗。

/// 全 App 共用一份海阔规则仓库（文件落盘存储，多实例同文件，
/// 用一份只是省去重复装载）。
final HaikuoStore haikuoStore = HaikuoStore();

/// 海阔站在站点列表里的 id 前缀（类型标记）。
const String hikerSiteIdPrefix = 'hiker:';

String hikerSiteIdOf(HaikuoProgram program) =>
    '$hikerSiteIdPrefix${program.id}';

bool isHikerSiteId(String? id) =>
    id != null && id.startsWith(hikerSiteIdPrefix);

String hikerProgramIdOf(String siteId) =>
    siteId.substring(hikerSiteIdPrefix.length);

/// 海阔站名同步缓存：仓库是异步文件存储，页面渲染当前站名时
/// 要同步拿——条目装载（[hikerPluginZoneEntries]）时顺手焐热，
/// 冷启恢复时也先经它认站名。
final Map<String, String> _hikerSiteNames = {};

/// 同步取海阔站名（缓存未焐热时回 null，调用方走自己的兜底）。
String? hikerSiteNameSync(String siteId) => _hikerSiteNames[siteId];

/// 全部海阔站的站点 id：当前站合法性校正（删/藏回落）时，
/// 海阔站只要还在仓库里就是合法当前站，不许当野 id 清掉。
Future<List<String>> hikerShellSiteIds({HaikuoStore? store}) async {
  final programs = await (store ?? haikuoStore).list();
  return [for (final program in programs) hikerSiteIdOf(program)];
}

/// 海阔站 → 插件区条目（组沿影视区插件站老口径进「视频」组）。
Future<List<SiteGridEntry>> hikerPluginZoneEntries({HaikuoStore? store}) async {
  final programs = await (store ?? haikuoStore).list();
  for (final program in programs) {
    _hikerSiteNames[hikerSiteIdOf(program)] = program.name;
  }
  return [
    for (final program in programs)
      (
        id: hikerSiteIdOf(program),
        name: program.name,
        zone: SiteGridZone.plugin,
        group: SiteGridGroup.video,
      ),
  ];
}

/// 海阔站点 id → 壳原生内容客户端（SourceRegistry 的 `hiker:`
/// 分支用）：规则站变普通站，五面全走壳面。非海阔 id / 站已
/// 不在库里时回 null。
Future<DramaSiteContentClient?> haikuoClientForSiteId(
  String siteId, {
  HaikuoStore? store,
}) async {
  if (!isHikerSiteId(siteId)) return null;
  return haikuoClientForProgramId(
    store ?? haikuoStore,
    hikerProgramIdOf(siteId),
  );
}

Future<HaikuoProgram?> hikerProgramForSiteId(
  String siteId, {
  HaikuoStore? store,
}) async {
  if (!isHikerSiteId(siteId)) return null;
  final targetId = hikerProgramIdOf(siteId);
  final programs = await (store ?? haikuoStore).list();
  for (final program in programs) {
    if (program.id == targetId) return program;
  }
  return null;
}

/// 长按卸载：真删仓库里该条规则（programs.json 落盘删除，重启
/// 不复活）。删完回 true；条目本就不存在回 false。
Future<bool> uninstallHikerSite(String siteId, {HaikuoStore? store}) async {
  final s = store ?? haikuoStore;
  final program = await hikerProgramForSiteId(siteId, store: s);
  if (program == null) return false;
  await s.remove(program.id);
  return true;
}

/// 长按分享：把该条规则编成海阔官方口令（导入链认的同一种
/// ￥ 口令）。条目不存在回 null。
Future<String?> hikerShareCodeForSite(
  String siteId, {
  HaikuoStore? store,
}) async {
  final program = await hikerProgramForSiteId(siteId, store: store);
  if (program == null) return null;
  return HaikuoCodec.buildShareCode(program);
}

/// 【历史入口，原生化后选站路径已不调用】直达该站运行页
/// （规则作者排版的 WebView 页）。零回落定版后点开海阔站走
/// 壳原生面，本函数只留给个别调试入口，任何选站路径不许再
/// 调它——新增调用点前先看 haikuo_site_client 的原生化面。
Future<void> openHikerSite(
  BuildContext context,
  String siteId, {
  HaikuoStore? store,
}) async {
  final program = await hikerProgramForSiteId(siteId, store: store);
  if (program == null || !context.mounted) return;
  await Navigator.of(context).push<void>(
    MaterialPageRoute<void>(builder: (_) => HaikuoRunnerPage(program: program)),
  );
}

/// 剪切板口令检测（火蚁同款口径搬运）：读剪切板 → 识别候选 →
/// 摘要去重（同一内容只弹一次，取消也算处理过）→ 弹窗确认 →
/// 走仓库同一条导入链。一期触发点绑影视区（打开站点列表时）；
/// 全局检测走 [maybePromptHaikuoClipboardImportGlobally]。
/// 安卓只允许前台读剪切板，本函数也只在前台被调用。
///
/// 返回 true 表示本次有新站导入成功。
Future<bool> maybePromptHaikuoClipboardImport(
  BuildContext context, {
  HaikuoStore? store,
  HaikuoClipboardSeenStore? seenStore,
}) async {
  final seen = seenStore ?? SharedPrefsHaikuoClipboardSeenStore();
  String? text;
  try {
    final data = await Clipboard.getData(Clipboard.kTextPlain);
    text = data?.text;
  } catch (_) {
    return false;
  }
  if (text == null || text.trim().isEmpty) return false;
  final candidates = HaikuoClipboardScan.extract(text);
  final digest = HaikuoClipboardScan.digestOf(text);
  if (await seen.readDigest() == digest) return false;
  // 先落摘要：无论导入与否、含取消，本内容都不再重复弹。
  await seen.writeDigest(digest);
  if (candidates.isEmpty) return false;
  if (!context.mounted) return false;

  final outcome = await _promptAndImportCandidates(
    context,
    candidates,
    store: store ?? haikuoStore,
  );
  if (!context.mounted) return outcome.imported > 0;
  _showHikerImportOutcomeSnackBar(
    context,
    imported: outcome.imported,
    replacedNames: outcome.replacedNames,
    failure: outcome.failure,
  );
  return outcome.imported > 0;
}

/// 全局剪贴板口令检测（用户 2026-12-05 定版）：不绑任何页面，
/// 由全局守望（haikuo_clipboard_global）在 App 回前台与冷启动
/// 首帧时调用，用户停在哪个界面都弹。三条护栏：
/// 一、同一份剪贴板内容只弹一次——摘要按集合去重（不是只记
///     最后一份，A→B→A 不重弹）；
/// 二、App 自己复制出去的内容不回弹——分享复制时已把摘要记
///     进同一个集合（见 markHaikuoClipboardSelfCopy）；
/// 三、已导入过的同一口令不重复弹——候选全部能离线解析且
///     解析出的规则都已在仓库里时，按已处理记账、不弹窗
///     （云口令等离线解不出的不拦，照常弹）。
/// 弹窗与导入与一期触发点共用同一条链。
///
/// 返回 true 表示本次有新站导入成功。
Future<bool> maybePromptHaikuoClipboardImportGlobally(
  BuildContext context, {
  HaikuoStore? store,
  HaikuoClipboardSeenSetStore? seenSetStore,
}) async {
  final seen = seenSetStore ?? SharedPrefsHaikuoClipboardSeenSetStore();
  String? text;
  try {
    final data = await Clipboard.getData(Clipboard.kTextPlain);
    text = data?.text;
  } catch (_) {
    return false;
  }
  if (text == null || text.trim().isEmpty) return false;
  final candidates = HaikuoClipboardScan.extract(text);
  if (candidates.isEmpty) return false;
  final digest = HaikuoClipboardScan.digestOf(text);
  if ((await seen.readDigests()).contains(digest)) return false;

  final s = store ?? haikuoStore;
  // 护栏三：全部候选都能离线解析、且解析出的规则都已在库里
  // → 这份口令已经导入过，按已处理记账、不弹窗。
  final existingIds = (await s.list()).map((p) => p.id).toSet();
  var allImported = true;
  for (final candidate in candidates) {
    final programs = HaikuoClipboardScan.tryParseOffline(candidate.text);
    if (programs.isEmpty ||
        !programs.every((p) => existingIds.contains(p.id))) {
      allImported = false;
      break;
    }
  }
  if (allImported) {
    await seen.addDigest(digest);
    return false;
  }
  // 先落摘要：无论导入与否、含取消，本内容都不再重复弹。
  await seen.addDigest(digest);
  if (!context.mounted) return false;

  final outcome = await _promptAndImportCandidates(
    context,
    candidates,
    store: s,
  );
  if (!context.mounted) return outcome.imported > 0;
  _showHikerImportOutcomeSnackBar(
    context,
    imported: outcome.imported,
    replacedNames: outcome.replacedNames,
    failure: outcome.failure,
  );
  return outcome.imported > 0;
}

/// 弹窗确认 → 逐条导入 → 汇总（剪贴板两条检测路共用）：
/// 单条出确认窗；多条出批量名单窗（先把待导入名单全列出来，
/// 确认后一次全导，批量导入口径），逐条走仓库同一条导入链，
/// 同名替换逐条生效，一条失败只记账不中断整批。
Future<({int imported, List<String> replacedNames, String? failure})>
_promptAndImportCandidates(
  BuildContext context,
  List<HaikuoClipboardCandidate> candidates, {
  required HaikuoStore store,
}) async {
  const empty = (imported: 0, replacedNames: <String>[], failure: null);
  if (candidates.length == 1) {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => XpAlertDialog(
        key: const ValueKey('hiker-clipboard-confirm'),
        backgroundColor: moyiSheetFill,
        title: const Text(
          '温馨提示',
          style: TextStyle(
            fontSize: 16,
            fontWeight: FontWeight.w600,
            color: Colors.white,
          ),
        ),
        content: Text(
          '剪贴板检测到小程序规则「${candidates.first.label}」，是否立即导入？',
          style: const TextStyle(fontSize: 14, color: moyiBodyOnDark),
        ),
        actions: [
          TextButton(
            key: const ValueKey('hiker-clipboard-confirm-cancel'),
            onPressed: () => Navigator.pop(dialogContext, false),
            child: const Text('取消'),
          ),
          TextButton(
            key: const ValueKey('hiker-clipboard-confirm-ok'),
            onPressed: () => Navigator.pop(dialogContext, true),
            child: const Text('立即导入', style: TextStyle(color: moyiGold)),
          ),
        ],
      ),
    );
    if (confirmed != true) return empty;
  } else {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => XpAlertDialog(
        key: const ValueKey('hiker-clipboard-list'),
        backgroundColor: moyiSheetFill,
        title: const Text(
          '检测到多条小程序规则',
          style: TextStyle(
            fontSize: 16,
            fontWeight: FontWeight.w600,
            color: Colors.white,
          ),
        ),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text(
              '以下规则将一并导入：',
              style: TextStyle(color: moyiMutedOnDark, fontSize: 12),
            ),
            const SizedBox(height: 4),
            for (final candidate in candidates)
              Padding(
                key: ValueKey(
                  'hiker-clipboard-item-${candidate.text.hashCode}',
                ),
                padding: const EdgeInsets.symmetric(vertical: 3),
                child: Text(
                  candidate.label,
                  style: const TextStyle(color: Colors.white, fontSize: 14),
                ),
              ),
          ],
        ),
        actions: [
          TextButton(
            key: const ValueKey('hiker-clipboard-list-cancel'),
            onPressed: () => Navigator.pop(dialogContext, false),
            child: const Text('取消'),
          ),
          TextButton(
            key: const ValueKey('hiker-clipboard-list-all'),
            onPressed: () => Navigator.pop(dialogContext, true),
            child: const Text('全部导入', style: TextStyle(color: moyiGold)),
          ),
        ],
      ),
    );
    if (confirmed != true) return empty;
  }
  if (!context.mounted) return empty;

  var imported = 0;
  final replacedNames = <String>[];
  String? failure;
  for (final candidate in candidates) {
    try {
      final result = await store.importText(candidate.text, origin: '剪贴板');
      imported += result.total;
      replacedNames.addAll(result.replacedNames);
      if (result.total == 0 && failure == null) {
        failure = result.summary;
      }
    } catch (e) {
      failure ??= e is HaikuoFormatException ? e.message : '导入失败';
    }
  }
  return (imported: imported, replacedNames: replacedNames, failure: failure);
}

/// 导入结果提示：发生同名替换时先报替换（用户口径：一句
/// 「已替换同名规则「X」」），其次报导入计数，最后报失败。
void _showHikerImportOutcomeSnackBar(
  BuildContext context, {
  required int imported,
  required List<String> replacedNames,
  String? failure,
}) {
  final messenger = ScaffoldMessenger.maybeOf(context);
  if (messenger == null) return;
  if (replacedNames.isNotEmpty) {
    final extra = imported - replacedNames.length;
    messenger.showSnackBar(
      SnackBar(
        content: Text(
          '已替换同名规则「${replacedNames.join('」、「')}」'
          '${extra > 0 ? '，另导入 $extra 个海阔站' : ''}',
        ),
      ),
    );
  } else if (imported > 0) {
    messenger.showSnackBar(
      SnackBar(content: Text('已导入 $imported 个海阔站，在站点列表「插件区」里')),
    );
  } else if (failure != null) {
    messenger.showSnackBar(SnackBar(content: Text(failure)));
  }
}
