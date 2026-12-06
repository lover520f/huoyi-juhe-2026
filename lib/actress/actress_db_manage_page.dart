import 'dart:async';
import 'dart:io';

import 'package:path/path.dart' as path;
import 'package:path_provider/path_provider.dart';
import 'package:flutter/material.dart';
import 'package:sqflite/sqflite.dart';

import '../services/fxp/plugin_market_store.dart';
import '../services/import_debug_log.dart';
import '../services/import_failure_record.dart';
import '../services/sql_text_stream.dart';
import 'actress_database.dart';
import 'actress_db_import.dart';
import 'actress_db_market.dart';
import 'actress_db_sniff_dialog.dart';
import 'actress_db_source.dart';
import 'actress_adapter_repository.dart';
import 'actress_adapter_store.dart';
import 'actress_magnet_library.dart';
import 'import_job_service.dart';
import 'mounted_library.dart';
import 'mounted_library_page.dart';
import 'actress_host_swap_dialog.dart';
import 'actress_mytv_bind.dart';
import 'actress_neon.dart';
import 'all_files_access_prompt.dart';
import 'actress_storage_access.dart';
import 'unified_import_page.dart';
import 'whos_crawl.dart';
import 'whos_crawl_service.dart';
import '../widgets/whos_crawl_face.dart';

import 'package:fqapp/widgets/xp/xp_dialog.dart';
import 'package:fqapp/widgets/xp/xp_import_progress_dialog.dart';

/// 「开启所有文件访问权限」点击后的反馈文案（决策级，单测覆盖）：
/// [ActressMytvBind.requestPermission] 回 true 只代表系统设置页
/// 打开了，给引导文案；回 false（容器无承接方等）给手动路径
/// 文案——两种情况都必须有中文反馈，不许点了没反应。
String allFilesAccessFeedback({required bool opened}) => opened
    ? '已打开系统设置页：在那里打开本应用的「所有文件访问权限」，'
          '返回后会重新读取目录'
    : '系统设置页打不开，请手动前往：系统设置 → 应用 → '
          '凡人影视 → 权限，开启「所有文件访问权限」后返回本页';

/// 统一数据库管理页（2026-11-27 双库批，全树唯一一份）：两个
/// 入口共用——「我的」页的「数据库导入」行、演员库顶栏数据库
/// 管理弹层里的「数据库管理页（导入/激活）」项。
///
/// 激活制（2026-11-27 演员库激活批）：演员库必须经导入激活
/// 才出数据。页内：导入按钮（.db / .sql / .sql.gz，导入成功
/// 即激活，流程见 [ActressDbImportService]）+ 两张库卡：
/// - 外置库卡 = **导入来源**：MYTV/db/女优库.db 放着不生效，
///   卡上能看状态、能授权，点「导入激活」才走结构校验
///   拷进导入库；外置库永不给删、本页不写它一字。
/// - 导入库卡 = 已激活的库：显激活状态、作品数、
///   大小、修改时间；可删除（删完演员库回到未激活）。
/// 没激活时页顶有引导文案；导入失败原因在本页红字区原样
/// 呈现（服务层给的中文原因）。
///
/// 站点已随包内置直显（2026-11-28 取消激活令）：本页不再有
/// 站点卡，导入数据库只管演员库＋磁力，与站点脱钩；用户单独
/// 拿一份站点文件来导，只给「站点已经内置」的中文提示。
///
/// 红线：本页不写外置库；导入失败不毁任何现有可用库（服务层
/// 保证）；读库层靠路径+文件戳机制失效旧连接（见
/// actress_db_source.dart 类注释）。
class ActressDbManagePage extends StatefulWidget {
  const ActressDbManagePage({
    super.key,
    this.source,
    this.importService,
    this.importJobService,
    this.dbOnlineEntryLoader,
    this.dbOnlineImportStarter,
    this.onLibraryChanged,
    this.magnetLibrariesLoader,
    this.repository,
    this.store,
    this.mountStore,
    this.mountFilePicker,
    this.mountSniffConfirmer,
  });

  /// 来源层（测试注入假件；默认单例）。
  final ActressDbSource? source;

  /// 导入服务（测试注入假件；默认真服务，校验走真探测）。
  final ActressDbImportService? importService;

  /// 磁力分类库列表加载（测试/预览注入假件；默认只读开导入
  /// 库走数据层 listLibraries——flutter test 里 sqflite 跑不
  /// 起来，列表类断言靠这个缝注入）。
  final Future<List<MagnetLibraryRecord>> Function()? magnetLibrariesLoader;

  /// 导入任务服务（测试/预览注入假件；默认进程级单例——任务
  /// 与页面解绑，离开页面照常跑）。
  final ImportJobService? importJobService;

  /// 在线数据库条目装载（测试注入；默认走市场索引同一条目，
  /// 见 [ActressDbMarketImport.loadOnlineEntry]）。
  final Future<MarketPluginEntry?> Function()? dbOnlineEntryLoader;

  /// 在线导入发起（测试注入；默认走市场一键路同一台任务机，
  /// 见 [ActressDbMarketImport.start]）。回任务机接没接。
  final bool Function(MarketPluginEntry entry)? dbOnlineImportStarter;

  /// 库发生变化（导入成功/切换/删除）后调：默认关主库连接并
  /// 强制重读一次，让演员库各读库入口立刻换到新库。测试可注入
  /// 空实现。
  final Future<void> Function()? onLibraryChanged;

  // —— 挂载库区接缝（整搬批切片 4 graft）——
  /// 挂载库浏览/详情打开时透传（播放与磁力离线要用）；为空
  /// 时挂载条目只做登记管理、点开给中文提示。
  final AppRepository? repository;
  final LocalStore? store;

  /// 挂载登记存储（测试注入假件；默认真存储）。
  final MountedLibraryStore? mountStore;

  /// 挂载选文件（测试注入；默认 SAF 原生选文件＋流式拷贝，
  /// 回本地路径）。
  final Future<String?> Function()? mountFilePicker;

  /// 挂载前嗅探确认（测试注入；默认真嗅探弹窗——先出嗅探
  /// 结论、确认才挂载，见 actress_db_sniff_dialog.dart）。
  final ActressDbSniffConfirmer? mountSniffConfirmer;

  @override
  State<ActressDbManagePage> createState() => _ActressDbManagePageState();
}

class _ActressDbManagePageState extends State<ActressDbManagePage> {
  ActressDbSource get _source => widget.source ?? ActressDbSource.instance;

  late final ActressDbImportService _importService =
      widget.importService ?? ActressDbImportService(source: _source);

  ActressDbSourceStatus? _status;

  // ── 在线数据库（换底段3 R5 回贴）：插件仓库里的官方数据
  // 库包条目，进页装载一次；点「在线导入」与市场点装走同一
  // 台后台任务机，本地导入不受其成败影响。
  MarketPluginEntry? _onlineEntry;
  var _onlineLoading = true;
  var _onlineFailed = false;
  final _works = <ActressDbSlot, int?>{};
  var _loading = true;

  /// 最近一次导入/装库失败的落盘记录（2026-11-29 失败可见
  /// 化批）：进页/刷新时读，进页就展示，重启后仍在——用户
  /// 截图即可报障，不再依赖翻日志文件。
  ImportFailureRecord? _lastFailure;

  // 本页自有动作（外置导入激活/删除/授权）的结果行；统一口
  // 的结果行由导入服务持有（见 _message/_error 合并读法）。
  String? _localMessage;
  String? _localError;
  String? _localUnifiedError;
  var _externalImporting = false;

  // 一键处理（2026-12-13 用户令，12-15 改格式分流）：点一次扫
  // /storage/emulated/0/MYTV/db，.sql 逐份认库导入，.db 只挂载
  // 直读。这两行只放当前第几份、处理完的汇总。
  String? _oneTapLabel;
  String? _oneTapResult;

  /// 外置导入按钮已经按 externalLibrary 场景弹过权限提醒时，
  /// 紧随其后的状态刷新不要再按 mytvBind 场景补弹第二张。
  var _suppressNextBindPermissionPrompt = false;

  /// 挂载库登记（整搬批切片 4 graft）：与女优库严格分开
  /// （裁决：挂载独立）——只取分类/标题/封面/播放链接四样，
  /// 不进演员库名单/分类/搜索。
  MountedLibraryStore get _mountStore =>
      widget.mountStore ?? MountedLibraryStore();
  var _mountEntries = const <MountedLibraryEntry>[];
  var _mountBusy = false;

  /// 已并存导入的磁力分类库登记（在导入库里）：只供状态行
  /// 跟随数据库带出计数（见 _magnetMergedStatus），不再有
  /// 独立区块与逐库删除（2026-11-28 令：磁力绑定数据库）。
  var _magnetLibraries = const <MagnetLibraryRecord>[];

  // ── 后台导入（2026-11-28 批）：任务本体在 [ImportJobService]
  // 单例里，页面只是订阅者＋发起者。dispose 只退订，绝不取消
  // 任务；进度/结果都从服务状态读，回到页面即见实时状态。
  ImportJobService get _jobService =>
      widget.importJobService ?? ImportJobService.instance;
  ImportJobState get _job => _jobService.state.value;
  ImportJobPhase _lastJobPhase = ImportJobPhase.idle;

  /// 自动弹出的进度窗是否已经开着（防重入）。任务 running 期间
  /// 一直开着，任务进终局由窗自己退场。
  bool _importDialogOpen = false;

  String? get _message => _localMessage ?? _job.detailMessage;
  String? get _error => _localError ?? _job.detailError;
  String? get _unifiedMessage => _cancelNotice ?? _job.message;
  String? get _unifiedError =>
      _cancelNotice != null ? null : (_localUnifiedError ?? _job.error);

  /// 用户自己按了取消：不当报错显示（原来走红字「失败」，看着像
  /// 导入坏了），改一行普通提示，说清原库没动。
  String? get _cancelNotice {
    final text = '${_job.error ?? ''}${_job.detailError ?? ''}';
    if (!text.contains('已取消') && !text.contains('已中断')) return null;
    return text.contains('已中断') ? '上次导入被中断，原数据库没有改动' : '已取消，原数据库没有改动';
  }

  bool get _anyImporting => _job.running || _externalImporting;

  @override
  void initState() {
    super.initState();
    _source.revision.addListener(_onRevision);
    _jobService.state.addListener(_onJobState);
    _lastJobPhase = _job.phase;
    // 启动识别：上次导入被中断（标记残留）时给中文提示。
    _jobService.ensureStartupChecked();
    _refresh();
    unawaited(_loadOnlineEntry());
  }

  @override
  void dispose() {
    _source.revision.removeListener(_onRevision);
    // 只退订导入服务：任务在服务里继续跑，页面销毁不取消。
    _jobService.state.removeListener(_onJobState);
    super.dispose();
  }

  void _onJobState() {
    if (!mounted) return;
    final wasRunning = _lastJobPhase == ImportJobPhase.running;
    setState(() {});
    // 导入一开跑就把进度窗弹出来（XP 皮，按用户给的设计图）：用户
    // 不用再往下翻页找那根进度条，进度/已处理条数/剩余时间全在窗上。
    // 例外（2026-12-05 用户令）：爬取任务与导入共用同一台任务机，
    // 但爬取有自己的窗口（日志＋进度都在那边）——爬取开跑绝不许
    // 在这儿再弹一个「正在导入数据库」窗压在爬取窗上头。
    if (_job.running &&
        !_importDialogOpen &&
        _job.sourceName != whosCrawlJobName) {
      _showImportDialog();
    }
    // 任务刚成功收尾：刷新本页库状态（作品数/激活态）。
    if (_job.phase == ImportJobPhase.succeeded && wasRunning) {
      _refresh();
    }
    // 统一导入明确以读文件权限被拒收尾时，错误红字之外再主动
    // 提醒一次；普通损坏/空间不足等失败不弹，避免乱打扰。
    if (_job.phase == ImportJobPhase.failed &&
        wasRunning &&
        (isAllFilesAccessDeniedText(_job.error) ||
            isAllFilesAccessDeniedText(_job.detailError))) {
      unawaited(
        AllFilesAccessPromptCoordinator.instance.maybeShow(
          context,
          scene: AllFilesAccessPromptScene.databaseImport,
        ),
      );
    }
    _lastJobPhase = _job.phase;
  }

  void _showImportDialog() {
    if (!mounted || _importDialogOpen) return;
    _importDialogOpen = true;
    unawaited(
      showDialog<void>(
        context: context,
        barrierDismissible: false,
        builder: (_) => XpImportProgressDialog(
          job: _jobService.state,
          onCancel: _jobService.cancel,
          fileName: _job.sourceName,
        ),
      ).whenComplete(() => _importDialogOpen = false),
    );
  }

  void _onRevision() {
    if (mounted) _refresh();
  }

  Future<void> _refresh() async {
    final failure = await ImportFailureStore.read();
    if (!mounted) return;
    setState(() => _lastFailure = failure);
    final status = await _source.status();
    if (!mounted) return;
    setState(() {
      _status = status;
      _loading = false;
    });
    if (status.externalNeedsPermission) {
      if (_suppressNextBindPermissionPrompt) {
        _suppressNextBindPermissionPrompt = false;
      } else {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (!mounted) return;
          unawaited(
            AllFilesAccessPromptCoordinator.instance.maybeShow(
              context,
              scene: AllFilesAccessPromptScene.mytvBind,
            ),
          );
        });
      }
    }
    for (final slot in ActressDbSlot.values) {
      final count = await _source.countWorks(status.infoOf(slot));
      if (!mounted) return;
      setState(() => _works[slot] = count);
    }
    final libraries = await _loadMagnetLibraries();
    if (!mounted) return;
    setState(() => _magnetLibraries = libraries);
    await _refreshMounts();
  }

  Future<void> _refreshMounts() async {
    try {
      // 默认文件夹自动挂载（2026-12-05 用户令）：MYTV/db 里
      // 新放进来的 .db 进页即自动登记（用户亲手卸下且文件没
      // 换过的，自动挂载不捞回来，见 MountedLibraryStore 的
      // 跳过记录）。自动挂载失败不挡挂载区显示。
      await autoMountDefaultFolderDbs(store: _mountStore);
      final entries = await _mountStore.load();
      if (!mounted) return;
      setState(() => _mountEntries = entries);
    } catch (_) {
      // 挂载登记读不到按没有处理，不挡管理页。
    }
  }

  Future<void> _pickAndMount() async {
    if (_mountBusy) return;
    String? picked;
    final picker = widget.mountFilePicker;
    if (picker != null) {
      picked = await picker();
    } else {
      // SAF 原生选文件＋流式拷贝（导入加固批）：file_selector
      // 的 openFile 在安卓上选文件时就把整份文件读进内存再过
      // 通道，GB 级 .db 点选即爆。改走 ActressStoragePlugin
      // 的 pickFile 拿授权、copyDocument 原生分块拷进挂载区
      // （选择器路径在容器里不一定耐久，拷进私有目录登记路
      // 径长期有效），临时授权拷完即释放。
      final access = ActressStorageAccess.instance;
      final pickedMap = await access.pickFile();
      final uri = pickedMap?['uri']?.toString() ?? '';
      if (uri.isEmpty) return; // 没选/选择器打不开：按没选处理。
      final name = pickedMap?['name']?.toString() ?? '';
      if (!name.toLowerCase().endsWith('.db')) {
        await ActressMytvBind.instance.releaseTemporaryGrants();
        if (!mounted) return;
        ScaffoldMessenger.of(context)
            .showSnackBar(const SnackBar(content: Text('挂载只认 .db 数据库文件，请重新选')));
        return;
      }
      try {
        final support = await getApplicationSupportDirectory();
        final dir = Directory(path.join(support.path, 'mounted_dbs'));
        await dir.create(recursive: true);
        final dest = File(path.join(dir.path, name));
        await access.copyDocument(uri, dest.path);
        picked = dest.path;
      } catch (e) {
        if (!mounted) return;
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('没能读取所选文件：${importFailureZh(e)}')),
        );
        return;
      } finally {
        await ActressMytvBind.instance.releaseTemporaryGrants();
      }
    }
    if (picked == null || !mounted) return;
    if (!picked.toLowerCase().endsWith('.db')) {
      ScaffoldMessenger.of(context)
          .showSnackBar(const SnackBar(content: Text('挂载只认 .db 数据库文件，请重新选')));
      return;
    }
    // 挂载前先嗅探（2026-12-06 嗅探批）：结论（格式 / 作品
    // 数 / 域名概要）先给用户看，确认才登记；文件本体不过
    // 关直接拦下给中文实因。已打开过的库（档案在、文件戳
    // 没变）不重复嗅探、直接放行（确认器内部判定）。
    final confirmer = widget.mountSniffConfirmer ??
        confirmActressDbMountWithSniff;
    final confirmed = await confirmer(context, picked);
    if (!confirmed || !mounted) return;
    setState(() => _mountBusy = true);
    try {
      await _mountStore.mount(picked);
    } finally {
      if (mounted) setState(() => _mountBusy = false);
    }
    await _refreshMounts();
  }

  Future<void> _unmountEntry(MountedLibraryEntry entry) async {
    if (_mountBusy) return;
    setState(() => _mountBusy = true);
    try {
      await _mountStore.unmount(entry.path);
    } finally {
      if (mounted) setState(() => _mountBusy = false);
    }
    await _refreshMounts();
  }

  /// 挂载库「更换播放源码链接」：挂载库本来只读直读，换域名
  /// 是受控写路（改前自动备份、只换 who's 老域名、其余域名
  /// 只展示不给换），走统一对话框（actress_host_swap.dart）。
  /// 换完文件戳变了，挂载读取器下次打开自动重探，不用这里刷。
  Future<void> _swapMountedHost(MountedLibraryEntry entry) async {
    await showHostSwapDialog(
      context,
      dbPath: entry.path,
      libraryName: entry.name,
    );
  }

  void _openMounted(MountedLibraryEntry entry) {
    final repository = widget.repository;
    final store = widget.store;
    if (repository == null || store == null) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('这个入口暂时打不开挂载库，请从演员库设置里的数据库管理进入')),
      );
      return;
    }
    unawaited(
      Navigator.of(context).push(
        MaterialPageRoute<void>(
          builder: (_) => MountedLibraryPage(
            entry: entry,
            repository: repository,
            store: store,
          ),
        ),
      ),
    );
  }

  /// 挂载库区（整搬批切片 4 graft，口径见 2026-11-29 挂载
  /// 库定版）：另挂的 .db 走简易模式——只取分类/标题/封面/
  /// 播放链接，点开能播；与女优库严格分开呈现。
  Widget _mountSection() {
    String sizeText(int bytes) {
      if (bytes <= 0) return '';
      final mb = bytes / (1024 * 1024);
      return '（${mb.toStringAsFixed(mb >= 100 ? 0 : 1)} MB）';
    }

    return Container(
      key: const ValueKey('mount-section'),
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: Neon.surface,
        borderRadius: BorderRadius.circular(12),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Text(
            '挂载库',
            style: TextStyle(
              color: Neon.text,
              fontSize: 14,
              fontWeight: FontWeight.w600,
            ),
          ),
          const SizedBox(height: 4),
          const Text(
            '另外挂一个 .db 数据库：只按分类看标题、封面，点开能播；'
            '和女优库分开，不进女优名单与搜索。',
            style: TextStyle(color: Neon.textDim, fontSize: 12),
          ),
          for (final entry in _mountEntries) ...[
            const SizedBox(height: 8),
            Row(
              children: [
                Expanded(
                  child: InkWell(
                    onTap: () => _openMounted(entry),
                    child: Text(
                      '${entry.name}${sizeText(entry.sizeBytes)}',
                      style: const TextStyle(color: Neon.cyan, fontSize: 13),
                    ),
                  ),
                ),
                TextButton(
                  onPressed: _mountBusy
                      ? null
                      : () => unawaited(_unmountEntry(entry)),
                  child: const Text('取消挂载', style: TextStyle(fontSize: 12)),
                ),
              ],
            ),
            Align(
              alignment: Alignment.centerLeft,
              child: TextButton(
                key: ValueKey('mount-hostswap-${entry.path}'),
                onPressed: _mountBusy
                    ? null
                    : () => unawaited(_swapMountedHost(entry)),
                child: const Text(
                  '更换播放源码链接',
                  style: TextStyle(fontSize: 12, color: Neon.cyan),
                ),
              ),
            ),
          ],
          const SizedBox(height: 8),
          OutlinedButton(
            key: const ValueKey('mount-add'),
            onPressed: _mountBusy ? null : () => unawaited(_pickAndMount()),
            child: const Text('添加挂载库（选 .db 文件）'),
          ),
        ],
      ),
    );
  }

  /// 磁力登记列表：只读开导入库取登记；导入库文件不存在就不
  /// 开（开库会把空文件建出来）、读失败按没有处理，不挡管理页。
  Future<List<MagnetLibraryRecord>> _loadMagnetLibraries() async {
    final loader = widget.magnetLibrariesLoader;
    if (loader != null) {
      try {
        return await loader();
      } catch (_) {
        return const [];
      }
    }
    try {
      final importedPath = await _source.importedDbPath();
      if (importedPath.isEmpty) return const [];
      final file = File(importedPath);
      if (!file.existsSync() || file.lengthSync() == 0) return const [];
      final db = await openDatabase(
        importedPath,
        readOnly: true,
        singleInstance: false,
      );
      try {
        return await SqfliteMagnetLibraryStore(db).listLibraries();
      } finally {
        await db.close();
      }
    } catch (_) {
      return const [];
    }
  }

  Future<void> _notifyLibraryChanged() async {
    final hook = widget.onLibraryChanged;
    if (hook != null) {
      await hook();
      return;
    }
    try {
      await SqfliteActressDatabase.instance.reloadIfChanged(force: true);
    } catch (_) {
      // 重读失败不挡管理页：读库层下次打开会按生效路径再试。
    }
  }

  /// 外置文件导入激活：走导入服务的 .db 同一条链（结构校验
  /// ＋拷入导入库＋落激活记录），外置文件只读不写。
  Future<void> _importExternal() async {
    if (_externalImporting) return;
    setState(() {
      _externalImporting = true;
      _localMessage = null;
      _localError = null;
    });
    try {
      final outcome = await _importService.importExternalFile(
        closeDatabase: () => SqfliteActressDatabase.instance.close(),
      );
      if (!mounted) return;
      setState(() {
        _externalImporting = false;
        if (outcome.ok) {
          _localMessage = outcome.videos > 0
              ? '外置库导入成功，已激活：${outcome.videos} 部作品'
              : '外置库导入成功，已激活';
          _localError = null;
        } else {
          _localError = outcome.error ?? '导入失败';
        }
      });
      if (outcome.needsReload) await _notifyLibraryChanged();
      if (!outcome.ok &&
          (_status?.externalNeedsPermission == true ||
              ActressMytvBind.instance.current?.needsPermission == true)) {
        _suppressNextBindPermissionPrompt = true;
        await AllFilesAccessPromptCoordinator.instance.maybeShow(
          context,
          scene: AllFilesAccessPromptScene.externalLibrary,
        );
        if (!mounted) return;
      }
      await _refresh();
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _externalImporting = false;
        _localError = '导入失败：${importFailureZh(e)}';
      });
      if (isAllFilesAccessDeniedError(e)) {
        await AllFilesAccessPromptCoordinator.instance.maybeShow(
          context,
          scene: AllFilesAccessPromptScene.externalLibrary,
        );
      }
    }
  }

  Future<void> _deleteImported() async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => XpAlertDialog(
        backgroundColor: Neon.surface,
        title: const Text('删除导入库', style: TextStyle(color: Neon.text)),
        content: const Text(
          '删除后演员库回到未激活状态，要重新导入才能用。外置库不受影响（它只是导入来源）。',
          style: TextStyle(color: Neon.textDim),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: const Text('取消'),
          ),
          TextButton(
            key: const ValueKey('dual-delete-confirm'),
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: const Text('删除', style: TextStyle(color: Neon.pink)),
          ),
        ],
      ),
    );
    if (confirmed != true) return;
    await _source.deleteImported();
    await _notifyLibraryChanged();
    if (!mounted) return;
    setState(() {
      _localMessage = '导入库已删除，演员库已回到未激活状态';
      _localError = null;
    });
    await _refresh();
  }

  /// 统一导入口（2026-11-28 统一导入口批）：全页唯一的导入
  /// 入口。点开选文件页（MYTV/db 全部可导文件＋页尾「选择其他
  /// 文件」），选定后由 [UnifiedImportSniffer] 按内容认库，再
  /// 分发到各自原有的导入尾段（女优/磁力走原导入链；合并文件
  /// 走整库导入；单独的站点文件不再导入——站点已内置，只给
  /// 提示）。原先散在三个区的六个导入按钮已全撤。
  Future<void> _startUnifiedImport() async {
    if (_anyImporting) return;
    final List<({String name, String path, int sizeBytes})> files;
    try {
      files = await _importService.listMytvDbImportFiles();
    } catch (e) {
      if (!mounted) return;
      if (isAllFilesAccessDeniedError(e)) {
        await AllFilesAccessPromptCoordinator.instance.maybeShow(
          context,
          scene: AllFilesAccessPromptScene.mytvBind,
        );
        return;
      }
      setState(() {
        _localUnifiedError = '导入失败：${importFailureZh(e)}';
      });
      return;
    }
    if (!mounted) return;
    // 目录能打开但列表为空、且绑定已明确说是权限问题时，不再
    // 只把用户送进空列表猜原因：先主动提醒，授权后重新点导入。
    if (files.isEmpty && _status?.externalNeedsPermission == true) {
      await AllFilesAccessPromptCoordinator.instance.maybeShow(
        context,
        scene: AllFilesAccessPromptScene.mytvBind,
      );
      return;
    }
    final result = await Navigator.of(context).push<Object?>(
      MaterialPageRoute<Object?>(
        builder: (_) => UnifiedImportListPage(files: files),
      ),
    );
    if (!mounted || result == null) return;
    if (result == UnifiedImportListPage.pickOtherFile) {
      await _pickOtherFileForUnifiedImport();
      return;
    }
    final file = result as ({String name, String path, int sizeBytes});
    await _runUnifiedImport(
      path: file.path,
      sourceName: file.name,
      deleteAfter: false,
    );
  }

  /// 统一口里的次要方式：系统选择器选其他位置的文件。选中先
  /// 拷进收件文件再认库分发，导完删收件副本。
  ///
  /// 导入加固批（2026-12-01）：原先走 file_selector 的
  /// openFile——安卓实现选文件时整本读进内存，只适合小文件、
  /// GB 级点选即爆；改走 SAF 原生 pickFile＋copyDocument 流
  /// 式拷贝，大文件与 MYTV/db 直读同级，临时授权拷完即放。
  /// 选择器不再按扩展名预筛（.sql 没有公认 MIME、按类型筛
  /// 会把文件藏掉），认库本来就按内容嗅探，选错当场给中文
  /// 结果。
  Future<void> _pickOtherFileForUnifiedImport() async {
    if (_anyImporting) return;
    final access = ActressStorageAccess.instance;
    final pickedMap = await access.pickFile();
    final uri = pickedMap?['uri']?.toString() ?? '';
    if (uri.isEmpty) return; // 没选/选择器打不开：按没选处理。
    final name = pickedMap?['name']?.toString() ?? '';
    File inbox;
    try {
      inbox = await _importService.inboxFileFor(
        name.isEmpty ? 'picked_file' : name,
      );
      await access.copyDocument(uri, inbox.path);
    } catch (e) {
      await ActressMytvBind.instance.releaseTemporaryGrants();
      if (!mounted) return;
      setState(() {
        _localUnifiedError = '导入失败：${importFailureZh(e)}';
      });
      return;
    }
    await ActressMytvBind.instance.releaseTemporaryGrants();
    if (!mounted) return;
    await _runUnifiedImport(
      path: inbox.path,
      sourceName: name,
      deleteAfter: true,
    );
  }

  /// 装载在线数据库条目：拉仓库索引找数据库包。失败/仓库
  /// 里没这一条只置失败态给中文提示，本地导入照常可用。
  Future<void> _loadOnlineEntry() async {
    setState(() {
      _onlineLoading = true;
      _onlineFailed = false;
    });
    try {
      final entry =
          await (widget.dbOnlineEntryLoader ??
                  ActressDbMarketImport.loadOnlineEntry)
              .call();
      if (!mounted) return;
      setState(() {
        _onlineEntry = entry;
        _onlineLoading = false;
        _onlineFailed = entry == null;
      });
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _onlineLoading = false;
        _onlineFailed = true;
      });
    }
  }

  /// 在线导入：与市场点装同一台后台导入引擎（下载→验包
  /// →抽库→统一导入分发→回读验收，全在 [ImportJobService]
  /// 里跑），本页只发起＋订阅状态——切页、退后台都不中断，
  /// 导完演员库直接用新库。已有导入在跑时不重复发起，给
  /// 中文互斥提示。
  void _startOnlineDbImport() {
    final entry = _onlineEntry;
    if (entry == null) return;
    if (_job.running) {
      setState(() {
        _localUnifiedError = '已经有导入在进行了，等它导完再导入（进度就在上面，现有数据库不受影响）';
      });
      return;
    }
    setState(() {
      _localUnifiedError = null;
      _localMessage = null;
      _localError = null;
    });
    final starter = widget.dbOnlineImportStarter;
    final bool started;
    if (starter != null) {
      started = starter(entry);
    } else {
      // 与管理页本地导入同一个分发器装配（同源/同服务/同
      // 重读通知），只是字节来源换成仓库下载。
      unawaited(
        ActressDbMarketImport.start(
          entry: entry,
          jobService: _jobService,
          dispatch: UnifiedImportDispatch(
            source: _source,
            importService: _importService,
            onLibraryChanged: _notifyLibraryChanged,
          ),
        ),
      );
      // 任务机的互斥判定是同步前缀：发起调用返回时状态已
      // 落位，接没接直接看状态，不等任务终局。
      started = _job.running;
    }
    if (!started && mounted) {
      setState(() {
        _localUnifiedError = '已经有导入在进行了，等它导完再导入（进度就在上面，现有数据库不受影响）';
      });
    }
  }

  /// 发起统一导入：认库＋分发整体在 [UnifiedImportDispatch]
  /// 里、由 [ImportJobService] 驱动（与页面解绑）。页面只把
  /// 本页注入的服务依赖交给分发器，进度与结果订阅服务状态。
  Future<void> _runUnifiedImport({
    required String path,
    required String sourceName,
    required bool deleteAfter,
  }) async {
    if (_job.running) return;
    setState(() {
      _localUnifiedError = null;
      _localMessage = null;
      _localError = null;
    });
    final dispatch = UnifiedImportDispatch(
      source: _source,
      importService: _importService,
      onLibraryChanged: _notifyLibraryChanged,
    );
    // 新一轮导入：上一轮按过的取消不许带到这一次来。
    _jobService.clearCancel();
    await _jobService.start(
      sourceName: sourceName,
      runner: (onProgress, isCancelled) => dispatch.run(
        path: path,
        sourceName: sourceName,
        deleteAfter: deleteAfter,
        onProgress: onProgress,
        isCancelled: isCancelled,
      ),
    );
  }

  /// 一键处理 MYTV/db（2026-12-13 用户令，2026-12-15 改格式分流）：
  /// 自动挂载目录、自动扫文件，然后按后缀分两路走——
  /// `.sql` / `.sql.gz` 才是导入件，逐份认库导入；
  /// `.db` / `.db.gz` 是现成库，只登记路径挂载直读，不搬数据。
  /// 成功失败都逐份记账，一份失败不挡后面。文件路径固定走手机根的
  /// MYTV/db，不经系统选择器，GB 级文件一字节不先进内存。
  Future<void> _startOneTapImportAll() async {
    if (_anyImporting) return;
    setState(() {
      _localUnifiedError = null;
      _localMessage = null;
      _localError = null;
      _oneTapResult = null;
      _oneTapLabel = '正在挂载 MYTV/db…';
    });
    // ① 自动挂载：建目录＋拿目录读授权（没授权会弹一次系统提示，
    //    授权回来再点一次即可）。
    var needsPermission = false;
    try {
      final bind = await ActressMytvBind.instance.ensureBound(refresh: true);
      needsPermission = bind.needsPermission;
    } catch (_) {
      // 绑定失败也继续试一次列目录：有权限的话照样能导。
    }
    if (!mounted) return;
    // ② 自动扫目录：按后缀分成两组——.sql 是「导入件」，.db 是
    //    「现成库」，只挂载直读，不再当导入件搬一遍数据
    //    （2026-12-15 用户令：格式按 sql / db 分开，db 别当导入）。
    List<({String name, String path, int sizeBytes})> sqlFiles;
    List<({String name, String path, int sizeBytes})> dbFiles;
    try {
      sqlFiles = await _importService.listMytvDbImportFiles();
      dbFiles = await _importService.listMytvDbMountFiles();
    } catch (e) {
      if (!mounted) return;
      setState(() => _oneTapLabel = null);
      if (isAllFilesAccessDeniedError(e)) {
        await AllFilesAccessPromptCoordinator.instance.maybeShow(
          context,
          scene: AllFilesAccessPromptScene.mytvBind,
        );
        return;
      }
      setState(() => _localUnifiedError = '导入失败：${importFailureZh(e)}');
      return;
    }
    if (!mounted) return;
    if (sqlFiles.isEmpty && dbFiles.isEmpty) {
      setState(() => _oneTapLabel = null);
      if (needsPermission) {
        await AllFilesAccessPromptCoordinator.instance.maybeShow(
          context,
          scene: AllFilesAccessPromptScene.mytvBind,
        );
        return;
      }
      setState(
        () => _oneTapResult =
            'MYTV/db 里没有可处理的文件：'
            '放 .sql(或 .sql.gz)会导入，放 .db 会挂载直读',
      );
      return;
    }
    // 整批开头清一次取消痕迹：上一轮按过的取消不许带到这一轮。
    _jobService.clearCancel();

    // ③ 先挂载 .db：只登记路径、直读原库，一字节不拷、一秒不搬。
    var mountedCount = 0;
    var alreadyMounted = 0;
    final mountFailed = <String>[];
    for (var i = 0; i < dbFiles.length; i++) {
      if (!mounted) return;
      final f = dbFiles[i];
      setState(
        () => _oneTapLabel = '正在挂载 ${i + 1}/${dbFiles.length}：${f.name}',
      );
      try {
        final before = _mountEntries.length;
        final next = await _mountStore.mount(f.path);
        if (next.length > before) {
          mountedCount++;
        } else {
          alreadyMounted++;
        }
      } catch (e) {
        mountFailed.add('${f.name}（${importFailureZh(e)}）');
      }
    }
    await _refreshMounts();
    if (!mounted) return;

    // ④ 再导 .sql：逐份认库导入，合并库 / 女优库 / 磁力库按内容
    //    自动分路，站点库按原口径跳过（已内置）。
    var ok = 0;
    var skipped = 0;
    var cancelled = false;
    final failed = <String>[];
    for (var i = 0; i < sqlFiles.length; i++) {
      final f = sqlFiles[i];
      if (!mounted) return;
      if (_jobService.cancelRequested) {
        cancelled = true;
        break;
      }
      setState(
        () => _oneTapLabel = '正在导入 ${i + 1}/${sqlFiles.length}：${f.name}',
      );
      final dispatch = UnifiedImportDispatch(
        source: _source,
        importService: _importService,
        onLibraryChanged: _notifyLibraryChanged,
      );
      await _jobService.start(
        sourceName: f.name,
        runner: (onProgress, isCancelled) => dispatch.run(
          path: f.path,
          sourceName: f.name,
          deleteAfter: false,
          onProgress: onProgress,
          isCancelled: isCancelled,
        ),
      );
      if (_jobService.cancelRequested) {
        cancelled = true;
        break;
      }
      final st = _jobService.state.value;
      if (st.phase == ImportJobPhase.succeeded) {
        if ((st.message ?? '').contains('不用单独导入')) {
          skipped++;
        } else {
          ok++;
        }
      } else {
        failed.add('${f.name}（${st.error ?? '未知原因'}）');
      }
      if (mounted) await _refresh();
    }
    if (!mounted) return;
    // 汇总：挂载与导入分开报，用户一眼看得出 db 没被当导入件搬。
    final head = StringBuffer('一键处理完成：');
    head.write(sqlFiles.isEmpty ? '' : '导入 SQL $ok 个');
    if (dbFiles.isNotEmpty) {
      if (sqlFiles.isNotEmpty) head.write('，');
      head.write('挂载库 $mountedCount 个（直读原库，没搬数据）');
    }
    if (alreadyMounted > 0) head.write('，$alreadyMounted 个库本来就在挂载里');
    if (skipped > 0) head.write('，跳过 $skipped 个（站点库已内置）');
    final problems = <String>[...failed, ...mountFailed];
    if (cancelled) {
      final remaining = sqlFiles.length - ok - skipped - failed.length;
      setState(() {
        _oneTapLabel = null;
        _oneTapResult =
            '已取消：$head'
            '${remaining > 0 ? '，剩 $remaining 份 SQL 没导' : ''}'
            '（没导的原数据库没有改动，随时可以再点一次）';
      });
      return;
    }
    if (problems.isNotEmpty) {
      head.write('，失败 ${problems.length} 个：${problems.join('；')}');
    }
    setState(() {
      _oneTapLabel = null;
      _oneTapResult = head.toString();
    });
  }

  @override
  Widget build(BuildContext context) {
    final status = _status;
    return Scaffold(
      backgroundColor: Neon.bg,
      appBar: AppBar(
        backgroundColor: Neon.bg,
        foregroundColor: Neon.text,
        title: const Text('数据库管理', style: TextStyle(fontSize: 17)),
      ),
      body: SafeArea(
        child: Stack(
          children: [
            ListView(
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 24),
          children: [
            _importSection(),
            _onlineDbBlock(),
            const SizedBox(height: 10),
            _whosCrawlEntry(),
            if (_lastFailure != null) ...[
              const SizedBox(height: 10),
              _failureCard(_lastFailure!),
            ],
            if (_message != null) ...[
              const SizedBox(height: 10),
              Text(
                _message!,
                key: const ValueKey('dual-message'),
                style: const TextStyle(color: Neon.cyan, fontSize: 13),
              ),
            ],
            if (_error != null) ...[
              const SizedBox(height: 10),
              Text(
                _error!,
                key: const ValueKey('dual-error'),
                style: const TextStyle(color: Neon.pink, fontSize: 13),
              ),
              const SizedBox(height: 4),
              const Text(
                '详细原因已存到 ${ImportDebugLog.pathHintZh}。',
                style: TextStyle(color: Neon.textDim, fontSize: 12),
              ),
            ],
            const SizedBox(height: 16),
            if (_loading || status == null)
              const Padding(
                padding: EdgeInsets.only(top: 24),
                child: Center(
                  child: Text(
                    '正在读取数据库状态…',
                    style: TextStyle(color: Neon.textDim),
                  ),
                ),
              )
            else ...[
              if (!status.activated) ...[
                Container(
                  key: const ValueKey('activation-guide'),
                  padding: const EdgeInsets.all(14),
                  decoration: BoxDecoration(
                    color: Neon.surface,
                    borderRadius: BorderRadius.circular(12),
                    border: Border.all(color: Neon.pink.withValues(alpha: .55)),
                  ),
                  child: Text(
                    status.fallbackActive
                        ? '导入未成功，当前使用外置库兜底（只读）：'
                              '演员库数据来自 MYTV/db/女优库.db，列表、'
                              '详情、播放照常可用；导入成功后导入库会'
                              '自动接管，兜底退场。'
                        : '演员库还没激活：导入一个女优库'
                              '（.db / .sql）完成激活后才能用；也可以在'
                              '下面外置库卡上点「导入激活」。',
                    style: const TextStyle(color: Neon.textDim, fontSize: 12),
                  ),
                ),
                const SizedBox(height: 12),
              ],
              _slotCard(
                slot: ActressDbSlot.external,
                title: '外置库（导入来源）',
                subtitle:
                    'MYTV/db/女优库.db（导入来源；未激活时结构过关会自动兜底出数据，点导入激活可正式收编；只读，不会被改动）',
                status: status,
              ),
              const SizedBox(height: 12),
              _slotCard(
                slot: ActressDbSlot.imported,
                title: '导入库（已激活）',
                subtitle: '通过本页导入激活的 .db / .sql 落成的库',
                status: status,
              ),
            ],
            _magnetMergedStatus(),
            const SizedBox(height: 12),
            _mountSection(),
          ],
            ),
            // 爬取最小化小条（2026-12-05 件5）：主页壳里也挂
            // 着同一条，但爬取窗是从本页开的、最小化后人落
            // 回本页——壳里那条被本页路由盖住看不见，等于没
            // 小化。本页正文再挂一条同款：路由不透明，两处
            // 永不同时可见；未最小化时它自收零尺寸。
            const Positioned(
              left: 16,
              right: 16,
              bottom: 12,
              child: WhosCrawlStrip(),
            ),
          ],
        ),
      ),
    );
  }

  /// 最近一次失败卡（2026-11-29 失败可见化批）：范围 + 时间
  /// + 中文原因，重启后仍显示；用户确认无碍后可手动清除。
  /// 原因在写入时已清洗，绝不含英文异常原文。
  Widget _failureCard(ImportFailureRecord failure) {
    final at = failure.at;
    String two(int v) => v.toString().padLeft(2, '0');
    final when =
        '${at.year}-${two(at.month)}-${two(at.day)} '
        '${two(at.hour)}:${two(at.minute)}';
    return Container(
      key: const ValueKey('last-import-failure'),
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: Neon.surface,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: Neon.pink.withValues(alpha: .55)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  '上次${failure.scopeZh}失败（$when）',
                  style: const TextStyle(
                    color: Neon.text,
                    fontSize: 13,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
              TextButton(
                key: const ValueKey('last-import-failure-clear'),
                onPressed: () async {
                  await ImportFailureStore.clear();
                  if (mounted) setState(() => _lastFailure = null);
                },
                child: const Text('清除', style: TextStyle(fontSize: 12)),
              ),
            ],
          ),
          Text(
            failure.reasonZh,
            style: const TextStyle(color: Neon.textDim, fontSize: 12),
          ),
        ],
      ),
    );
  }

  /// 磁力状态行（2026-11-28 用户令：磁力不单独显示、绑定
  /// 数据库激活）：不再有独立的「磁力分类库」区块——磁力是
  /// 作品的属性，随这本数据库一起生效，状态只在这里跟随导
  /// 入库一行带出（分类数 + 登记作品数）；磁力链接本体在演
  /// 员库作品详情里看。没有磁力登记时整行不出。
  Widget _magnetMergedStatus() {
    if (_magnetLibraries.isEmpty) return const SizedBox.shrink();
    final works = _magnetLibraries.fold<int>(
      0,
      (sum, record) => sum + record.works,
    );
    return Padding(
      key: const ValueKey('magnet-merged-status'),
      padding: const EdgeInsets.only(top: 10, left: 4, right: 4),
      child: Text(
        '磁力已随数据库生效：${_magnetLibraries.length} 个分类 · '
        '登记作品 $works 部（磁力链接在演员库作品详情里看）',
        style: const TextStyle(color: Neon.textDim, fontSize: 12),
      ),
    );
  }

  /// 统一导入区（2026-11-28 统一导入口批）：全页唯一的导入
  /// 入口区块。一个按钮点开选文件页，认库分发在软件里完成；
  /// 三个库的导入进度与汇总结果都显示在这一个口里。
  /// whos 一键爬取入口（2026-12-03 用户令）：点开就是 XP
  /// 爬取窗口（设置/进度/日志全在窗里），本页只摆入口与当
  /// 前保存路径（与窗口里同一个持久化值、两处同账）。
  Widget _whosCrawlEntry() {
    return Container(
      key: const ValueKey('whos-oneclick-section'),
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: Neon.surface,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: Neon.violet.withValues(alpha: .45)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Text(
            '一键爬取',
            style: TextStyle(
              color: Neon.text,
              fontSize: 15,
              fontWeight: FontWeight.w700,
            ),
          ),
          const SizedBox(height: 4),
          const Text(
            '在窗口里选一家已有爬法的站（whos 全站，或苹果CMS 资源站），'
            '爬下来攒进同一个越爬越全的库文件。whos 是翻墙线，爬的时候要开梯子。',
            style: TextStyle(color: Neon.textDim, fontSize: 12),
          ),
          FutureBuilder<WhosCrawlSettings>(
            future: WhosCrawlSettingsStore.load(),
            builder: (context, snapshot) {
              final settings = snapshot.data;
              if (settings == null) return const SizedBox.shrink();
              return FutureBuilder<String>(
                future: WhosCrawlSettingsStore.effectiveSaveDir(settings),
                builder: (context, dirSnapshot) {
                  final dir = dirSnapshot.data;
                  if (dir == null) return const SizedBox.shrink();
                  return Padding(
                    padding: const EdgeInsets.only(top: 4),
                    child: Text(
                      '保存到：$dir',
                      style: const TextStyle(color: Neon.textDim, fontSize: 12),
                    ),
                  );
                },
              );
            },
          ),
          Align(
            alignment: Alignment.centerRight,
            child: TextButton.icon(
              key: const ValueKey('whos-oneclick-button'),
              onPressed: () => showWhosCrawlWindow(context),
              icon: const Icon(Icons.cloud_download_rounded, size: 18),
              label: const Text('一键爬取'),
            ),
          ),
        ],
      ),
    );
  }

  Widget _importSection() {
    return Container(
      key: const ValueKey('unified-import-section'),
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: Neon.surface,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: Neon.violet.withValues(alpha: .45)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Text(
            '导入数据库',
            style: TextStyle(
              color: Neon.text,
              fontSize: 15,
              fontWeight: FontWeight.w700,
            ),
          ),
          const SizedBox(height: 4),
          const Text(
            '所有数据都从这一个口导入：把文件放进 MYTV/db，点下面按钮选文件，'
            '软件会按文件内容自动认库。三库合并文件就是一整份数据库，'
            '一次导入、一次激活，演员库、磁力一起生效'
            '（会先做结构校验，导入失败时现有库原样不动）。'
            '站点已经内置在软件里，不用单独导入。'
            '文件不在 MYTV/db 里的小文件，在选文件页里点「选择其他文件」。',
            style: TextStyle(color: Neon.textDim, fontSize: 12),
          ),
          if (_unifiedMessage != null) ...[
            const SizedBox(height: 8),
            Text(
              _unifiedMessage!,
              key: const ValueKey('unified-import-result'),
              style: const TextStyle(color: Neon.cyan, fontSize: 13),
            ),
          ],
          if (_unifiedError != null &&
              _job.phase != ImportJobPhase.interrupted) ...[
            const SizedBox(height: 8),
            Text(
              _unifiedError!,
              key: const ValueKey('unified-import-error'),
              style: const TextStyle(color: Neon.pink, fontSize: 13),
            ),
            const SizedBox(height: 4),
            const Text(
              '详细原因已存到 ${ImportDebugLog.pathHintZh}，把这个文件发给开发者就能定点。',
              key: ValueKey('unified-import-debug-hint'),
              style: TextStyle(color: Neon.textDim, fontSize: 12),
            ),
          ],
          if (_job.phase == ImportJobPhase.interrupted) ...[
            const SizedBox(height: 8),
            Text(
              // 中断时若有进度检查点（2026-11-29 后台导入修
              // 复批：检查点随进行中标记落盘），把停在哪报出
              // 来，用户不用猜上次导到哪了。
              _job.progress == null
                  ? ImportJobService.interruptedHintZh
                  : '${ImportJobService.interruptedHintZh}'
                        '（上次停在约 '
                        '${(_job.progress!.fraction * 100).round()}%，'
                        '已处理 ${_job.progress!.statements} 条）',
              key: const ValueKey('unified-import-interrupted'),
              style: const TextStyle(color: Neon.pink, fontSize: 13),
            ),
          ],
          if (_job.running) ...[
            const SizedBox(height: 10),
            LinearProgressIndicator(
              value: _job.progress == null || _job.progress!.kind == 'sniff'
                  ? null
                  : (_job.progress!.fraction).clamp(0, 1),
              color: Neon.cyan,
              backgroundColor: Neon.surfaceHigh,
            ),
            const SizedBox(height: 6),
            if (_job.progress == null || _job.progress!.kind == 'sniff') ...[
              const Text(
                '正在认这份文件是什么库…',
                key: ValueKey('unified-import-sniffing'),
                style: TextStyle(color: Neon.textDim, fontSize: 12),
              ),
            ] else if (_job.progress!.kind == 'magnet') ...[
              Text(
                '正在导入磁力库…已处理 '
                '${_job.progress!.statements} 条'
                '（${(_job.progress!.fraction * 100).toStringAsFixed(0)}%）',
                key: const ValueKey('magnet-import-progress'),
                style: const TextStyle(color: Neon.textDim, fontSize: 12),
              ),
            ] else ...[
              Row(
                children: [
                  Expanded(
                    child: Text(
                      _job.progress!.kind == 'site' &&
                              _job.progress!.statements == 0
                          ? '正在导入数据库…'
                          : '${_job.progress!.phaseLabel}…已处理 ${_job.progress!.statements} 条',
                      style: const TextStyle(color: Neon.textDim, fontSize: 12),
                    ),
                  ),
                  TextButton(
                    key: ValueKey(
                      _job.progress!.kind == 'site'
                          ? 'site-import-cancel'
                          : 'dual-import-cancel',
                    ),
                    onPressed: () => _jobService.cancel(),
                    child: const Text('取消'),
                  ),
                ],
              ),
            ],
            Align(
              alignment: Alignment.centerRight,
              child: TextButton.icon(
                key: const ValueKey('dual-import-button'),
                onPressed: null,
                icon: const Icon(Icons.folder_open_rounded, size: 18),
                label: const Text('导入进行中…'),
              ),
            ),
          ] else ...[
            if (_job.phase == ImportJobPhase.succeeded ||
                _job.phase == ImportJobPhase.failed ||
                _job.phase == ImportJobPhase.interrupted)
              Align(
                alignment: Alignment.centerRight,
                child: TextButton(
                  key: const ValueKey('unified-import-dismiss'),
                  onPressed: () => _jobService.dismissResult(),
                  child: const Text('关闭提示'),
                ),
              ),
            if (_oneTapLabel != null) ...[
              const SizedBox(height: 6),
              Row(
                children: [
                  const SizedBox(
                    width: 12,
                    height: 12,
                    child: CircularProgressIndicator(
                      strokeWidth: 2,
                      color: Neon.cyan,
                    ),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      _oneTapLabel!,
                      key: const ValueKey('one-tap-import-label'),
                      style: const TextStyle(color: Neon.cyan, fontSize: 12),
                    ),
                  ),
                ],
              ),
            ],
            if (_oneTapResult != null) ...[
              const SizedBox(height: 6),
              Text(
                _oneTapResult!,
                key: const ValueKey('one-tap-import-result'),
                style: const TextStyle(color: Neon.cyan, fontSize: 13),
              ),
            ],
            const SizedBox(height: 4),
            SizedBox(
              width: double.infinity,
              child: FilledButton.icon(
                key: const ValueKey('one-tap-import-button'),
                onPressed: _anyImporting ? null : _startOneTapImportAll,
                icon: const Icon(Icons.flash_on_rounded, size: 18),
                label: const Text('一键导入 SQL（.db 自动挂载直读）'),
                style: FilledButton.styleFrom(
                  backgroundColor: Neon.cyan.withValues(alpha: .22),
                  foregroundColor: Neon.cyan,
                ),
              ),
            ),
            Align(
              alignment: Alignment.centerRight,
              child: Wrap(
                alignment: WrapAlignment.end,
                spacing: 4,
                children: [
                  TextButton.icon(
                    key: const ValueKey('db-online-import-button'),
                    onPressed: _onlineEntry == null
                        ? null
                        : _startOnlineDbImport,
                    icon: const Icon(Icons.cloud_download_rounded, size: 18),
                    label: const Text('在线导入'),
                  ),
                  TextButton.icon(
                    key: const ValueKey('dual-import-button'),
                    onPressed: _startUnifiedImport,
                    icon: const Icon(Icons.folder_open_rounded, size: 18),
                    label: const Text('从 MYTV/db 导入'),
                  ),
                ],
              ),
            ),
          ],
        ],
      ),
    );
  }

  /// 在线数据库行（换底段3 R5 回贴）：仓库里官方数据库包的
  /// 版本与大小，进页装载；装载失败只禁在线这一路、给中文
  /// 原因，本地导入照常。当前已导入版本与仓库一致时明示
  /// 不用重复导入。
  Widget _onlineDbBlock() {
    final entry = _onlineEntry;
    final importedVersion = _status?.activation?.libraryVersion ?? '';
    return Container(
      key: const ValueKey('db-online-section'),
      margin: const EdgeInsets.only(top: 10),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: Neon.surfaceHigh,
        borderRadius: BorderRadius.circular(10),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Text(
            '在线数据库（插件仓库）',
            style: TextStyle(
              color: Neon.text,
              fontSize: 13,
              fontWeight: FontWeight.w600,
            ),
          ),
          const SizedBox(height: 4),
          if (_onlineLoading)
            const Text(
              '正在读取仓库里的数据库…',
              style: TextStyle(color: Neon.textDim, fontSize: 12),
            )
          else if (_onlineFailed || entry == null) ...[
            const Text(
              '仓库暂时连不上，在线导入不可用（本地导入照常可用）。',
              style: TextStyle(color: Neon.textDim, fontSize: 12),
            ),
            Align(
              alignment: Alignment.centerRight,
              child: TextButton(
                key: const ValueKey('db-online-retry'),
                onPressed: () => unawaited(_loadOnlineEntry()),
                child: const Text('重试'),
              ),
            ),
          ] else ...[
            Text(
              '官方数据库包 ${entry.version} · 大小 ${_formatSize(entry.size)}',
              key: const ValueKey('db-online-entry-info'),
              style: const TextStyle(color: Neon.textDim, fontSize: 12),
            ),
            if (entry.version.isNotEmpty &&
                importedVersion == entry.version) ...[
              const SizedBox(height: 2),
              const Text(
                '当前导入的就是这一版，不用重复导入。',
                style: TextStyle(color: Neon.cyan, fontSize: 12),
              ),
            ],
          ],
        ],
      ),
    );
  }

  Widget _slotCard({
    required ActressDbSlot slot,
    required String title,
    required String subtitle,
    required ActressDbSourceStatus status,
  }) {
    final info = status.infoOf(slot);
    final isCurrent = status.isEffective(slot);
    final works = _works[slot];
    return Container(
      key: ValueKey('dual-card-${slot.wire}'),
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: Neon.surface,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(
          color: isCurrent
              ? Neon.cyan.withValues(alpha: .7)
              : Neon.violet.withValues(alpha: .45),
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              const Icon(Icons.storage_rounded, color: Neon.textDim, size: 20),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  title,
                  style: const TextStyle(
                    color: Neon.text,
                    fontSize: 15,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
              if (isCurrent)
                Container(
                  key: ValueKey('dual-current-${slot.wire}'),
                  padding: const EdgeInsets.symmetric(
                    horizontal: 8,
                    vertical: 3,
                  ),
                  decoration: BoxDecoration(
                    color: Neon.cyan.withValues(alpha: .18),
                    borderRadius: BorderRadius.circular(8),
                  ),
                  child: const Text(
                    '当前使用中',
                    style: TextStyle(color: Neon.cyan, fontSize: 11),
                  ),
                ),
            ],
          ),
          const SizedBox(height: 2),
          Text(
            subtitle,
            style: const TextStyle(color: Neon.textFaint, fontSize: 11),
          ),
          const SizedBox(height: 8),
          Text(
            '状态：${info.statusText}'
            ' · 作品数：${works ?? '—'}'
            ' · 大小：${info.exists ? _formatSize(info.sizeBytes) : '—'}'
            ' · 修改时间：${info.modified == null ? '—' : _formatTime(info.modified!)}',
            style: const TextStyle(color: Neon.textDim, fontSize: 12),
          ),
          if (slot == ActressDbSlot.imported) ...[
            const SizedBox(height: 4),
            Text(
              status.activated
                  ? '激活：已激活 · ${status.activation!.describe}'
                  : status.fallbackActive
                  ? '激活：未激活（当前由外置库兜底出数据，导入成功后自动接管）'
                  : '激活：未激活（导入成功后自动激活）',
              key: const ValueKey('dual-activation-line'),
              style: TextStyle(
                color: status.activated ? Neon.cyan : Neon.textDim,
                fontSize: 12,
              ),
            ),
          ],
          if (slot == ActressDbSlot.external && info.exists) ...[
            const SizedBox(height: 4),
            const Text(
              '这个文件是导入来源：点下面「导入激活」会校验结构并拷进导入库正式生效；'
              '未激活时只要它结构过关，演员库会自动拿它只读兜底出数据。'
              '它显示的作品数和修改时间是这份文件本身的；'
              '老库也能直接导入，不用换文件。',
              style: TextStyle(color: Neon.textFaint, fontSize: 11),
            ),
          ],
          if (info.dbPath.isNotEmpty) ...[
            const SizedBox(height: 4),
            Text(
              info.dbPath,
              style: const TextStyle(color: Neon.textFaint, fontSize: 11),
            ),
          ],
          const SizedBox(height: 8),
          Wrap(
            spacing: 8,
            children: [
              if (slot == ActressDbSlot.external && info.exists)
                OutlinedButton(
                  key: const ValueKey('dual-import-external'),
                  onPressed: _anyImporting ? null : _importExternal,
                  child: const Text('导入激活'),
                ),
              if (slot == ActressDbSlot.imported && info.exists)
                OutlinedButton(
                  key: const ValueKey('dual-delete-imported'),
                  onPressed: _deleteImported,
                  child: const Text(
                    '删除导入库',
                    style: TextStyle(color: Neon.pink),
                  ),
                ),
              if (slot == ActressDbSlot.external && Platform.isAndroid) ...[
                OutlinedButton(
                  key: const ValueKey('dual-grant-folder'),
                  onPressed: () async {
                    final granted = await ActressMytvBind.instance
                        .grantFolderAccess();
                    if (!mounted) return;
                    setState(() {
                      _localMessage = granted
                          ? '已取得文件夹授权，正在重新读取'
                          : '没有选择文件夹，或系统选择器打不开';
                      _localError = null;
                    });
                    if (granted) {
                      await ActressMytvBind.instance.ensureBound(refresh: true);
                      await _notifyLibraryChanged();
                    }
                    await _refresh();
                  },
                  child: const Text('授权文件夹读取'),
                ),
                OutlinedButton(
                  key: const ValueKey('dual-grant-file'),
                  onPressed: () async {
                    final granted = await ActressMytvBind.instance
                        .grantFileAccess();
                    if (!mounted) return;
                    setState(() {
                      _localMessage = granted
                          ? '已取得文件授权，正在重新读取'
                          : '没有选择文件，或系统选择器打不开';
                      _localError = null;
                    });
                    if (granted) {
                      await ActressMytvBind.instance.ensureBound(refresh: true);
                      await _notifyLibraryChanged();
                    }
                    await _refresh();
                  },
                  child: const Text('授权单个数据库文件'),
                ),
                OutlinedButton(
                  key: const ValueKey('dual-grant-all-files'),
                  onPressed: () async {
                    final opened = await ActressMytvBind.instance
                        .requestPermission();
                    if (!mounted) return;
                    setState(() {
                      _localMessage = allFilesAccessFeedback(opened: opened);
                      _localError = null;
                    });
                    if (opened) {
                      await ActressMytvBind.instance.ensureBound(refresh: true);
                      await _notifyLibraryChanged();
                    }
                    await _refresh();
                  },
                  child: const Text('开启所有文件访问权限'),
                ),
              ],
            ],
          ),
        ],
      ),
    );
  }

  static String _formatSize(int bytes) {
    if (bytes < 1024) return '$bytes B';
    if (bytes < 1024 * 1024) return '${(bytes / 1024).toStringAsFixed(1)} KB';
    if (bytes < 1024 * 1024 * 1024) {
      return '${(bytes / (1024 * 1024)).toStringAsFixed(1)} MB';
    }
    return '${(bytes / (1024 * 1024 * 1024)).toStringAsFixed(2)} GB';
  }

  static String _formatTime(DateTime time) {
    String two(int v) => v.toString().padLeft(2, '0');
    return '${time.year}-${two(time.month)}-${two(time.day)} '
        '${two(time.hour)}:${two(time.minute)}';
  }
}
