import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../cloud_drive/cloud_multimedia_body.dart';
import '../hiker/hiker_sites.dart';
import '../models/home_cell.dart';
import '../models/media_item.dart';
import '../services/api_client.dart';
import '../services/app_log.dart';
import '../services/app_update.dart';
import '../services/book_open_preferences.dart';
import '../services/chapter_cache_store.dart';
import '../services/core_novel_categories.dart';
import '../services/desktop_platform.dart';
import '../services/drama_site_content.dart';
import '../services/drama_site_play.dart';
import '../services/drama_sites.dart';
import '../services/site_thumb_cache.dart';
import '../services/source_registry.dart';
import '../services/home_continue_preferences.dart';
import '../services/home_page_affinity.dart';
import '../services/library_store.dart';
import '../services/reading_zone_sites.dart';
import '../services/video_category_tags.dart';
import '../services/zone_source_gate.dart';
import '../widgets/home/drama_site_grid.dart';
import '../widgets/home/reading_site_grid.dart';
import '../widgets/home/home_film_zone.dart';
import '../widgets/home/home_moyi_card.dart';
import '../widgets/home/home_moyi_carousel.dart';
import '../widgets/home/home_moyi_style.dart';
import '../widgets/site_grid_dialog.dart';
import '../widgets/home/home_cell_blocks.dart';
import '../widgets/app_update_prompt.dart';
import '../widgets/home/home_cell_renderers.dart';
import '../widgets/home/home_design.dart';
import '../widgets/series_detail/moyi_detail_theme.dart';
import '../widgets/home/home_feed_states.dart';
import '../widgets/home/home_hero.dart';
import '../widgets/home/home_media_card.dart';
import '../widgets/home/home_reading_row.dart';
import '../widgets/home/home_shelf.dart';
import '../widgets/home/home_skeleton.dart';
import '../widgets/home/home_tab_bar.dart';
import '../widgets/home/ugc_story_feed.dart';
import '../widgets/tab_swipe_area.dart';
import 'adult_novels_page.dart';
import 'cached_book_reader.dart';
import 'category_page.dart';
import 'core_novel_category_page.dart';
import 'detail_page.dart';
import 'rank_page.dart';
import 'search_page.dart';
import 'home_provider.dart';
import 'home_tab_switch.dart';
import 'video_page.dart';
import '../widgets/site_import_flow.dart';

/// 书城首页：以书为主的书架。
///
/// 版式（用户 2026-10-26 起的设计方向）：
///
/// ```
/// 品牌行（头像 + 标题 + 搜索/刷新/分类圆钮）
/// 分类条（吸顶）
/// 继续阅读          ← 只有「推荐」且有阅读史：一行字，无封面无卡面
/// 排行榜            ← 上游 RankCellV3，横滑大封面 + 名次
/// 为你推荐 / 分类名  ← 统一的书籍网格
/// 流尾 / 加载中 / 重试
/// ```
///
/// 「推荐」只画书：上游的卡片流是混排（短剧、漫剧、听书都夹在里面），这里按
/// 当前分类的种类过滤，其余媒介留在各自分类里。上游的其余区块仍然按
/// `show_type` 分发（见 [HomeCellRenderers]），没登记的类型不会让页面变空。
///
/// 推荐页版式按魔蚁box首页重做：顶部品牌行 + 大轮播 + 「热播推荐 / 猜你想看」
/// 两段 3 列卡片（见 [_moyiSections]、[MoyiHeroCarousel]）；其它分类仍是
/// 原来的书架网格。
class HomePage extends ConsumerStatefulWidget {
  const HomePage({
    super.key,
    this.cacheStore,
    this.readerStore,
    this.scrollController,
  });

  final ChapterCache? cacheStore;
  final ReaderStore? readerStore;

  /// 首页 feed 的滚动控制器，由壳层持有。
  ///
  /// 官方「重复点击底部书城 tab 回顶部」发生在底部栏
  /// （`onBottomTabRepeatClick` → `scrollToPosition(0)`），不在首页内部，
  /// 所以控制器要能被外面拿到。为 null 时首页自建并自行释放，测试与独立
  /// 使用不受影响。
  final ScrollController? scrollController;

  @override
  ConsumerState<HomePage> createState() => _HomePageState();
}

class _HomePageState extends ConsumerState<HomePage> {
  late final ScrollController _scroll =
      widget.scrollController ?? ScrollController();

  /// 分类条吸顶的位置靠它量：品牌行的高度就是内容区的第一行。
  final GlobalKey _heroKey = GlobalKey();
  late final _homeTabs = HomeTabSwitch(_scroll, ref, _heroKey);

  /// 当前短剧站点：只在短剧分类下显示为品牌行副标题，头像点按切站。
  /// 有取数客户端的站切站即换内容，未接通的站照旧走原站流。
  String _dramaSiteId = DramaSitePreferences.selectedId;

  /// 当前短剧站点的分类：随站点变化，换站时回到该站第一个分类。
  String _dramaCategoryId = dramaSiteById(
    DramaSitePreferences.selectedId,
  ).categories.first.id;

  /// 当前影视站点：只在影视分类下显示为品牌行副标题，头像点按切站。
  /// 与底部导航影视区共用同一把选择（`video_zone_site_id`），
  /// 两边切站互相记得；短剧的选择另记（`drama_site_id`），各记各的。
  String? _filmSiteId;
  bool _filmSiteLoading = true;

  /// 当前影视站点的分类：随站点变化，换站时回到该站第一个真实分类。
  String _filmCategoryId = 'all';

  /// 影视站的真实分类：客户端分类优先（导入站的
  /// 真实分类都在这里），取不到时退回站点登记的分类；取到后分类条
  /// 用它，不再只显示全部。
  List<DramaSiteCategory>? _filmCategories;
  String _filmCategoriesSiteId = '';

  /// 引擎导入站的真实分类：从蜘蛛 homeContent 的 class 列表取，
  /// 取到后分类条用它，不再只显示全部；取不到时退回站点登记的分类。
  List<DramaSiteCategory>? _engineCategories;
  String _engineCategoriesSiteId = '';

  /// 小说区合并分类：一般小说核心站（去成人站）的分类按名合并，
  /// 只在小说分类下取一次，取到后分类条用它；取不到时分类条不出现。
  List<MergedNovelCategory>? _novelCategories;
  var _loadingNovelCategories = false;

  /// 小说 / 听书 / 漫画三区的「当前源」（2026-12-02 补源切换，漫画
  /// 同日续补）：null = 多源合并默认态（合并分类、番茄流、成人
  /// 轨道照旧）；非 null = 单源态，本区 tab 改画该源自己的分类
  /// 与目录（ReadingSiteGrid）。选择一区一把持久化
  /// （ReadingZone.preferenceKey），与影视 / 短剧各记各的、互不
  /// 干扰。
  String? _novelSiteId;
  String? _audioSiteId;
  String? _comicSiteId;

  /// 单源态下该源的真实分类与当前分类：随源变，换源时回到第一个
  /// 真实分类；取法与影视站同款（客户端分类优先，取不到回落
  /// 「全部」）。'author' 是主播索引、不是作品分类，不进条（与
  /// 成人聚合取数同款跳过）。
  List<DramaSiteCategory>? _novelSiteCategories;
  String _novelSiteCategoriesSiteId = '';
  String _novelSiteCategoryId = 'all';
  List<DramaSiteCategory>? _audioSiteCategories;
  String _audioSiteCategoriesSiteId = '';
  String _audioSiteCategoryId = 'all';
  List<DramaSiteCategory>? _comicSiteCategories;
  String _comicSiteCategoriesSiteId = '';
  String _comicSiteCategoryId = 'all';

  Future<void> _refreshEngineCategories(String siteId) async {
    final custom = SourceRegistry.instance.customById(siteId);
    if (custom == null ||
        (custom.kind != SourceKind.pyImport &&
            custom.kind != SourceKind.jarImport &&
            custom.kind != SourceKind.jsImport)) {
      if (mounted && _engineCategories != null) {
        setState(() {
          _engineCategories = null;
          _engineCategoriesSiteId = '';
        });
      }
      return;
    }
    if (_engineCategoriesSiteId == siteId) return;
    _engineCategoriesSiteId = siteId;
    try {
      final client = await SourceRegistry.instance.clientFor(siteId);
      if (!mounted || _dramaSiteId != siteId || client == null) return;
      final categories = await client.categories();
      if (!mounted || _dramaSiteId != siteId) return;
      setState(() {
        _engineCategories = categories;
        _dramaCategoryId = categories.first.id;
      });
    } catch (_) {}
  }

  Future<void> _refreshNovelCategories() async {
    if (_novelCategories != null || _loadingNovelCategories) return;
    _loadingNovelCategories = true;
    try {
      final categories = await loadCoreNovelCategories();
      if (!mounted) return;
      setState(() {
        _novelCategories = categories;
        _loadingNovelCategories = false;
      });
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _loadingNovelCategories = false;
      });
    }
  }

  /// 影视站选择：与底部导航影视区同一把选择（`video_zone_site_id`），
  /// 站表走影视区现有的统一表（`visibleVideoZoneSites`，含午夜区站，
  /// 全量直通）。保存过的选择若不在表里，回落到第一个站；一个站都
  /// 没有时保持空，影视 tab 显示空态。登记表读不到也不让首页崩：
  /// 失败就当没有站。
  Future<void> _loadFilmSite() async {
    String? picked;
    try {
      await SourceRegistry.instance.load();
      final saved = await currentVideoZoneSiteId();
      final sites = visibleVideoZoneSites(SourceRegistry.instance.custom);
      picked = sites.any((site) => site.id == saved)
          ? saved
          : (sites.isEmpty ? null : sites.first.id);
      // 冷启恢复认海阔站：海阔站不在统一表里（在海阔仓库里），
      // 上次选的海阔站只要规则还在库里就照旧恢复成当前站。
      if (picked != saved && isHikerSiteId(saved)) {
        final program = await hikerProgramForSiteId(saved!);
        if (program != null) {
          picked = saved;
          await hikerPluginZoneEntries();
        }
      }
    } catch (_) {
      picked = null;
    }
    if (!mounted) return;
    setState(() {
      _filmSiteId = picked;
      _filmSiteLoading = false;
    });
    if (picked != null) _refreshFilmCategories(picked);
  }

  /// 当前影视站的显示名：导入站读登记名，核心站读站表名。
  String? get _filmSiteName {
    final id = _filmSiteId;
    if (id == null) return null;
    return SourceRegistry.instance.customById(id)?.name ??
        hikerSiteNameSync(id) ??
        dramaSiteById(id).name;
  }

  String? _readingSiteIdOf(ReadingZone zone) => switch (zone) {
    ReadingZone.novel => _novelSiteId,
    ReadingZone.audio => _audioSiteId,
    ReadingZone.comic => _comicSiteId,
  };

  String _readingSiteCategoryIdOf(ReadingZone zone) => switch (zone) {
    ReadingZone.novel => _novelSiteCategoryId,
    ReadingZone.audio => _audioSiteCategoryId,
    ReadingZone.comic => _comicSiteCategoryId,
  };

  /// 小说 / 听书 / 漫画三区当前源的启动装载：读持久化选择，存过的
  /// 源若已不在当前可见站表里（被删 / 被关）就清掉、
  /// 回多源合并默认态，不留野 id。登记表读不到也不让首页崩：
  /// 失败就当没选过。
  Future<void> _loadReadingZoneSelections() async {
    for (final zone in ReadingZone.values) {
      String? picked;
      try {
        await SourceRegistry.instance.load();
        final saved = await savedReadingZoneSiteId(zone);
        if (saved != null) {
          final entries = readingZoneSiteEntries(
            zone,
            SourceRegistry.instance.custom,
          );
          if (entries.any((entry) => entry.id == saved)) {
            picked = saved;
          } else {
            await saveReadingZoneSiteId(zone, null);
          }
        }
      } catch (_) {
        picked = null;
      }
      if (!mounted) return;
      setState(() {
        switch (zone) {
          case ReadingZone.novel:
            _novelSiteId = picked;
          case ReadingZone.audio:
            _audioSiteId = picked;
          case ReadingZone.comic:
            _comicSiteId = picked;
        }
      });
      if (picked != null) _refreshReadingSiteCategories(zone, picked);
    }
  }

  /// 单源态该源的真实分类：客户端分类优先（核心阅读站走核心阅读
  /// 工厂、导入源走登记表，与网格取数同一路），取不到时回落只有
  /// 「全部」；换源后旧源的结果不落地（站号守）。
  Future<void> _refreshReadingSiteCategories(
    ReadingZone zone,
    String siteId,
  ) async {
    final cachedSiteId = switch (zone) {
      ReadingZone.novel => _novelSiteCategoriesSiteId,
      ReadingZone.audio => _audioSiteCategoriesSiteId,
      ReadingZone.comic => _comicSiteCategoriesSiteId,
    };
    final cachedCategories = switch (zone) {
      ReadingZone.novel => _novelSiteCategories,
      ReadingZone.audio => _audioSiteCategories,
      ReadingZone.comic => _comicSiteCategories,
    };
    if (cachedSiteId == siteId && cachedCategories != null) return;
    switch (zone) {
      case ReadingZone.novel:
        _novelSiteCategoriesSiteId = siteId;
      case ReadingZone.audio:
        _audioSiteCategoriesSiteId = siteId;
      case ReadingZone.comic:
        _comicSiteCategoriesSiteId = siteId;
    }
    List<DramaSiteCategory>? categories;
    try {
      final client =
          readingSiteContentClient(siteId) ??
          await SourceRegistry.instance.clientFor(siteId);
      if (client != null) {
        final fetched = await client.categories();
        if (fetched.isNotEmpty) categories = fetched;
      }
    } catch (_) {}
    if (!mounted || _readingSiteIdOf(zone) != siteId) return;
    final usable = (categories ?? const <DramaSiteCategory>[])
        .where((c) => c.id.isNotEmpty && c.id != 'author')
        .toList();
    final firstReal = usable.where((c) => c.id != 'all').firstOrNull;
    setState(() {
      switch (zone) {
        case ReadingZone.novel:
          _novelSiteCategories = usable.isEmpty ? null : usable;
          _novelSiteCategoryId = usable.isEmpty
              ? 'all'
              : (firstReal ?? usable.first).id;
        case ReadingZone.audio:
          _audioSiteCategories = usable.isEmpty ? null : usable;
          _audioSiteCategoryId = usable.isEmpty
              ? 'all'
              : (firstReal ?? usable.first).id;
        case ReadingZone.comic:
          _comicSiteCategories = usable.isEmpty ? null : usable;
          _comicSiteCategoryId = usable.isEmpty
              ? 'all'
              : (firstReal ?? usable.first).id;
      }
    });
  }

  /// 小说 / 听书 / 漫画区源切换：点头像弹与影视 / 短剧同一个切换弹窗，
  /// 只列本区源（站表走 readingZoneSiteEntries，区判据在
  /// zone_source_gate 单点，切换名单与本区站点列表同一份表）。
  /// 点一项即切换并持久化；选「多源合并（默认）」回合并态；
  /// 弹窗里删 / 藏了当前源就回落合并态。
  Future<void> _openReadingSiteList(
    ReadingZone zone, {
    List<String> landOnSiteIds = const [],
  }) async {
    // 同影视弹窗：先装载就绪＋对账，再算本区站表。
    await SourceRegistry.instance.load();
    if (!mounted) return;
    final entries = readingZoneSiteEntries(
      zone,
      SourceRegistry.instance.custom,
    );
    // 装载失败原因直接上弹窗空态（同影视口径）。
    final loadFailureHint = null;
    if (!mounted) return;
    SiteGridEntry? landing;
    for (final id in landOnSiteIds) {
      landing = entries.where((entry) => entry.id == id).firstOrNull;
      if (landing != null) break;
    }
    // 源分区定版：可选项只有「多源合并」一个（本区一个真源都
    // 没有）时不弹。阅读区核心站常驻、真源恒 ≥1，此闸主要防站表
    // 异常全空时弹个只有默认项的空弹窗。
    if (!shouldOpenZoneSourcePicker(entries.length)) {
      await _fallBackReadingSiteIfHidden(zone);
      return;
    }
    final currentId = _readingSiteIdOf(zone);
    final picked = await showSiteGridDialog(
      context: context,
      sites: entries,
      selectedId: currentId ?? readingZoneMergedSiteId,
      builtinEmptyHint: loadFailureHint,
      initialZone:
          landing?.zone ??
          entries
              .where(
                (entry) => entry.id == (currentId ?? readingZoneMergedSiteId),
              )
              .firstOrNull
              ?.zone ??
          SiteGridZone.builtin,
      focusSiteId: landing?.id,
      // 「多源合并」是默认态伪项、不是真站，不挂长按删/藏。
      onDeleteSite: (entry) => entry.id == readingZoneMergedSiteId
          ? Future<bool>.value(false)
          : deleteSiteGridEntry(entry),
      onImport: () => _importSitesThenReopenReadingList(zone),
    );
    if (!mounted) return;
    if (picked == null) {
      // 弹窗里删/藏了当前源：不在可见表里就回落合并态，别留野 id。
      await _fallBackReadingSiteIfHidden(zone);
      return;
    }
    await _applyReadingSitePick(zone, picked);
  }

  /// 落地一次阅读区选源结果（选「多源合并」= 清选择回默认态）。
  Future<void> _applyReadingSitePick(ReadingZone zone, String picked) async {
    final siteId = picked == readingZoneMergedSiteId ? null : picked;
    await saveReadingZoneSiteId(zone, siteId);
    if (!mounted) return;
    setState(() {
      switch (zone) {
        case ReadingZone.novel:
          _novelSiteId = siteId;
          _novelSiteCategoryId = 'all';
          _novelSiteCategories = null;
          _novelSiteCategoriesSiteId = '';
        case ReadingZone.audio:
          _audioSiteId = siteId;
          _audioSiteCategoryId = 'all';
          _audioSiteCategories = null;
          _audioSiteCategoriesSiteId = '';
        case ReadingZone.comic:
          _comicSiteId = siteId;
          _comicSiteCategoryId = 'all';
          _comicSiteCategories = null;
          _comicSiteCategoriesSiteId = '';
      }
    });
    if (siteId != null) _refreshReadingSiteCategories(zone, siteId);
  }

  /// 当前源已不在可见表里（弹窗里删 / 藏、或表已变）时清掉选择、
  /// 回多源合并默认态；还在表里就不动。
  Future<void> _fallBackReadingSiteIfHidden(ReadingZone zone) async {
    final currentId = _readingSiteIdOf(zone);
    if (currentId == null) return;
    final entries = readingZoneSiteEntries(
      zone,
      SourceRegistry.instance.custom,
    );
    if (entries.any((entry) => entry.id == currentId)) return;
    await saveReadingZoneSiteId(zone, null);
    if (!mounted) return;
    setState(() {
      switch (zone) {
        case ReadingZone.novel:
          _novelSiteId = null;
          _novelSiteCategoryId = 'all';
          _novelSiteCategories = null;
          _novelSiteCategoriesSiteId = '';
        case ReadingZone.audio:
          _audioSiteId = null;
          _audioSiteCategoryId = 'all';
          _audioSiteCategories = null;
          _audioSiteCategoriesSiteId = '';
        case ReadingZone.comic:
          _comicSiteId = null;
          _comicSiteCategoryId = 'all';
          _comicSiteCategories = null;
          _comicSiteCategoriesSiteId = '';
      }
    });
  }

  /// 阅读区切换弹窗的导入钮回调：导完重开本区弹窗、落到新源上。
  Future<void> _importSitesThenReopenReadingList(ReadingZone zone) async {
    final result = await runSiteImportFlow(context);
    if (!mounted) return;
    await _openReadingSiteList(zone, landOnSiteIds: result.importedSiteIds);
  }

  /// 单源态下品牌行副标题用的源名：核心站读核心站名表、导入源读
  /// 登记名；合并态回 null（副标题用分类名）。
  String? _readingSiteNameOf(ReadingZone zone) {
    final id = _readingSiteIdOf(zone);
    if (id == null) return null;
    return coreReadingSiteNames[id] ??
        SourceRegistry.instance.customById(id)?.name ??
        id;
  }

  /// 切站弹窗右上角导入钮（2026-11-29 用户令，照魔蚁站点列表
  /// 同位钮）：弹窗已由 + 钮关掉，这里走导入分流框（本地多选 /
  /// 远程配置，见 site_import_flow.dart），不跳站源管理页；
  /// 导完重开对应弹窗、落到新站所在区并滚动定位。
  Future<void> _importSitesThenReopenFilmList() async {
    final result = await runSiteImportFlow(context, includeHikerRoute: true);
    if (!mounted) return;
    await _openFilmSiteList(landOnSiteIds: result.importedSiteIds);
  }

  Future<void> _importSitesThenReopenDramaList() async {
    final result = await runSiteImportFlow(context);
    if (!mounted) return;
    await _openSiteList(landOnSiteIds: result.importedSiteIds);
  }

  /// 影视站切换：点头像弹居中弹窗，站点四列网格，点一项即切换并持久化
  /// （与影视区共用同一把选择，两边互相记得）。
  /// [landOnSiteIds] 是刚导入的新站 id（导入流重开时传）：表里
  /// 第一个命中的新站决定打开的区与滚动定位；平时不传。
  Future<void> _openFilmSiteList({
    List<String> landOnSiteIds = const [],
  }) async {
    // 算计数前先走装载就绪口＋对账（2026-11-29 复盘）：冷启
    // 那程没装上时在这里补装，不再整场全 0。
    // 装载最多等 3 秒（2026-11-30 站点打不开）：包内站点库要解析
    // 45MB 转储再落 588 份代码，真机首启几十秒；干等会让「站源」
    // 弹窗看着像点不开。超时先拿名单（roster 直读兜底）出弹窗，
    // 装载在后台继续，点站时由登记表那侧再等一程。
    await SourceRegistry.instance.load();
    if (!mounted) return;
    // 打开站点列表时查一次剪切板海阔口令（与全局守望同一条
    // 全局检测路、同一套护栏）：有新口令先弹窗导入。
    await maybePromptHaikuoClipboardImportGlobally(context);
    if (!mounted) return;
    // 站点库行缺席（静默装库失败）时用包内资产直读兜底组表：
    // 内置站显示不押在装库成败上（2026-11-29 考古定案）。
    final entries = videoZoneSiteEntries(SourceRegistry.instance.custom);
    // 装载失败原因直接上弹窗空态（同批修法）：真空时用户截
    // 图即可定案，不再无声全 0。
    final loadFailureHint = null;
    if (!mounted) return;
    // 海阔站并入插件区（与 idj 插件站共用一个区），口径同影视页。
    final entriesWithHiker = [...entries, ...await hikerPluginZoneEntries()];
    if (!mounted) return;
    SiteGridEntry? landing;
    for (final id in landOnSiteIds) {
      landing = entriesWithHiker.where((entry) => entry.id == id).firstOrNull;
      if (landing != null) break;
    }
    // 源分区定版（2026-12-01）：可切换的影视站为 0、或只有当前
    // 在用这一个时不弹列表——只做一次当前站回落校正（刚导入唯一
    // 新站时它在这里成为当前站）就返回，点按不弹空列表。
    if (!shouldOpenZoneSourcePicker(entriesWithHiker.length)) {
      await _fallBackFilmSiteIfHidden();
      return;
    }
    final picked = await showSiteGridDialog(
      context: context,
      sites: entriesWithHiker,
      selectedId: _filmSiteId,
      builtinEmptyHint: loadFailureHint,
      initialZone:
          landing?.zone ??
          entries.where((entry) => entry.id == _filmSiteId).firstOrNull?.zone ??
          SiteGridZone.builtin,
      focusSiteId: landing?.id,
      enablePluginZone: true,
      enableHikerInPluginZone: true,
      onUninstallHiker: (entry) => uninstallHikerSite(entry.id),
      onShareHiker: (entry) => hikerShareCodeForSite(entry.id),
      onDeleteSite: deleteSiteGridEntry,
      onImport: _importSitesThenReopenFilmList,
      // 站点透视（C1）：片库 / 影视 / 短剧选站弹窗启用站内封面。
      thumbCache: SiteThumbCache.instance,
      thumbFetcher: fetchSiteHomeCover,
    );
    if (!mounted) return;
    // 海阔站原生化后与普通站同路：点开就是设为当前站、落选择
    // 键，下面统一处理（不再直达规则运行页——零回落定版）。
    if (picked == null) {
      // 弹窗里删/藏了当前站：当前站不在可见表里就回落到首站，别留野 id。
      await _fallBackFilmSiteIfHidden();
      return;
    }
    try {
      final preferences = await SharedPreferences.getInstance();
      await preferences.setString(videoZoneSitePreferenceKey, picked);
    } catch (_) {}
    if (mounted) {
      setState(() {
        _filmSiteId = picked;
        _filmCategoryId = 'all';
        _filmCategories = null;
        _filmCategoriesSiteId = '';
      });
      _refreshFilmCategories(picked);
    }
  }

  /// 弹窗里删/藏了当前影视站：当前站不在可见表里就回落到首站（或空）。
  Future<void> _fallBackFilmSiteIfHidden() async {
    final entries = videoZoneSiteEntries(SourceRegistry.instance.custom);
    final resolved = resolveCurrentSiteId(_filmSiteId, [
      for (final entry in entries) entry.id,
      // 海阔站是合法当前站：在库里就不算「被藏」，不许回落掉。
      ...await hikerShellSiteIds(),
    ]);
    if (resolved == _filmSiteId) return;
    try {
      final preferences = await SharedPreferences.getInstance();
      if (resolved == null) {
        await preferences.remove(videoZoneSitePreferenceKey);
      } else {
        await preferences.setString(videoZoneSitePreferenceKey, resolved);
      }
    } catch (_) {}
    if (!mounted) return;
    setState(() {
      _filmSiteId = resolved;
      _filmCategoryId = 'all';
      _filmCategories = null;
      _filmCategoriesSiteId = '';
    });
    if (resolved != null) _refreshFilmCategories(resolved);
  }

  /// 影视站的真实分类：客户端分类优先，取不到退回站点登记的分类。
  /// 核心站登记里只有「全部」兜底，`catalog('all')` 对多数站是空的，
  /// 所以初始分类取第一个真实分类（非 'all'），取不到才回落 'all'。
  /// 换站后旧站的结果不落地（站号守）。
  Future<void> _refreshFilmCategories(String siteId) async {
    if (_filmCategoriesSiteId == siteId && _filmCategories != null) return;
    _filmCategoriesSiteId = siteId;
    List<DramaSiteCategory>? categories;
    if (allDramaSites.any((site) => site.id == siteId)) {
      categories = dramaSiteById(siteId).categories;
    }
    try {
      final client =
          dramaSiteContentClient(siteId) ??
          await SourceRegistry.instance.clientFor(siteId);
      if (client != null) {
        final fetched = await client.categories();
        if (fetched.isNotEmpty) categories = fetched;
      }
    } catch (_) {}
    if (!mounted || _filmSiteId != siteId) return;
    final usable = (categories ?? const <DramaSiteCategory>[])
        .where((c) => c.id.isNotEmpty)
        .toList();
    final firstReal = usable.where((c) => c.id != 'all').firstOrNull;
    setState(() {
      _filmCategories = usable.isEmpty ? null : usable;
      _filmCategoryId = usable.isEmpty ? 'all' : (firstReal ?? usable.first).id;
    });
  }

  /// 进过一次内容之后就是「切分类」，不再是冷启动：前者不能铺整页骨架。
  bool _hadContent = false;

  /// 各分类上一次渲染出的内容 slivers：横滑时直接拿它铺「正在进来」那一侧。
  ///
  /// 只缓存进过的分类；没进过的退回骨架。宽度或字号变了就整份丢掉——这些
  /// sliver 是按当时的栅格宽度建好的，换个尺寸复用会把旧版式画进新窗口。
  final Map<int, List<Widget>> _previewBodies = {};
  double? _previewGridWidth;
  double? _previewTextScale;

  Timer? _loadMoreTimer;
  bool _visible = false;

  /// Item keys whose entrance animation already played. A sliver disposes the
  /// children that leave its cache extent, so without this each scroll back up
  /// the feed replays a fade layer for every card it re-mounts.
  final _entered = <String>{};

  /// The fallback grid, reused while it still describes the same feed.
  Widget? _gridSliver;
  List<MediaItem>? _gridItems;
  int? _gridTabIndex;
  double? _gridWidth;
  double? _gridTitleScale;
  double? _gridMetaScale;

  /// The block pipeline's content slivers, given the same reuse contract.
  ///
  /// Without this cache, every state publish during pagination — `isLoadMore`
  /// turning on and back off — rebuilt the whole block list with fresh grid
  /// slivers and child delegates, and `SliverChildBuilderDelegate
  /// .shouldRebuild` is always true, so every mounted card rebuilt twice per
  /// page load. `cellsForView()` mints a new list whenever a page appends, so
  /// the identity check below is also exactly the invalidation signal.
  List<Widget>? _blocksBody;
  List<HomeCell>? _blocksCells;
  int? _blocksTabIndex;
  String? _blocksLeadKey;
  double? _blocksWidth;
  double? _blocksTitleScale;
  double? _blocksMetaScale;

  /// 魔蚁式两段网格（热播推荐 / 猜你想看）的缓存，与 [_gridSliver] 同一规矩：
  /// 只在同一份推荐流、同一 tab、同一宽度与字号下复用。
  List<Widget>? _moyiSlivers;

  /// Last logged render shape; keeps the diagnostic to one line per change.
  String? _loggedShape;

  /// 阅读史存在 Hive 里，不经过 provider；「继续阅读」那一行要跟着阅读
  /// 进度换书，所以页面自己订阅盒子的变更。
  Listenable? _historyListenable;

  @override
  void initState() {
    super.initState();
    _scroll.addListener(_onScroll);
    final store = LibraryStore.instance;
    if (store.isInitialized) {
      _historyListenable = store.historyListenable
        ..addListener(_onLocalDataChanged);
    }
    // 关闭「继续阅读」是个持久化开关，加载完成后要重画这一行。
    HomeContinuePreferences.instance.dismissedId.addListener(
      _onLocalDataChanged,
    );
    unawaited(HomeContinuePreferences.instance.load());
    unawaited(
      DramaSitePreferences.load().then((_) async {
        if (!mounted) return;
        // 以前短剧站表里混着影视站，存过的选择可能是影视站：不在
        // 短剧表里就回落到第一个短剧站并持久化，短剧区不再接着
        // 播影视站的内容。
        await SourceRegistry.instance.load();
        if (!mounted) return;
        final sites = SourceRegistry.instance.visibleShortDramaSites(
          types: {ContentType.video, ContentType.mixed},
        );
        final picked = DramaSitePreferences.selectedId;
        if (sites.any((site) => site.id == picked)) {
          setState(() => _dramaSiteId = picked);
          return;
        }
        final fallback = sites.isEmpty ? 'original' : sites.first.id;
        // 短剧表空了（全部被关掉/删掉）时只在内存里回落到 original
        // 当展示兜底，不持久化：否则每次启动都会把一个不在可见表里
        // 的站写回偏好，禁用的站照样显示、回落逻辑下次还得再跑一遍。
        if (sites.isNotEmpty) await DramaSitePreferences.save(fallback);
        if (!mounted) return;
        setState(() {
          _dramaSiteId = fallback;
          _dramaCategoryId = dramaSiteById(fallback).categories.first.id;
          _engineCategories = null;
          _engineCategoriesSiteId = '';
        });
      }),
    );
    unawaited(_loadFilmSite());
    unawaited(_loadReadingZoneSelections());
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) ref.read(homeProvider.notifier).load();
    });
    // 软件更新启动弹窗（B8）：首帧后异步查一次，一次启动最多弹
    // 一次、24 小时节流、「稍后再说」只跳本版，都在检查器里管；
    // 这里只负责有结果时把弹窗端出来，全程不挡首页。
    WidgetsBinding.instance.addPostFrameCallback((_) async {
      final pending = await AppUpdateChecker.instance.pendingUpdatePrompt();
      if (pending == null || !mounted) return;
      await showAppUpdatePrompt(
        context,
        current: pending.current,
        latest: pending.latest,
      );
    });
  }

  void _onLocalDataChanged() {
    if (mounted) setState(() {});
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final visible = TickerMode.valuesOf(context).enabled;
    if (_visible == visible) return;
    _visible = visible;
    // Muting tickers does not stop this page's pagination timer.
    // Note: .agents/notes/implemented/bug-fix/2026-09-17-persistent-data-and-web-cancellation.md
    if (!_visible) {
      _loadMoreTimer?.cancel();
      _loadMoreTimer = null;
    } else {
      WidgetsBinding.instance.addPostFrameCallback((_) => _onScroll());
    }
  }

  @override
  void dispose() {
    _loadMoreTimer?.cancel();
    _historyListenable?.removeListener(_onLocalDataChanged);
    HomeContinuePreferences.instance.dismissedId.removeListener(
      _onLocalDataChanged,
    );
    // 外部传入的控制器归壳层所有，这里不能释放。
    if (widget.scrollController == null) _scroll.dispose();
    super.dispose();
  }

  void _onScroll() {
    if (!mounted || !_visible) return;
    if (!_scroll.hasClients) {
      final state = ref.read(homeProvider);
      if (state.error == null && _visibleItems(state).isEmpty) _maybeLoadMore();
      return;
    }
    final position = _scroll.position;
    if (position.pixels >= position.maxScrollExtent - 600) _maybeLoadMore();
  }

  /// Short and empty pages must continue even without a user scroll event.
  void _maybeLoadMore() {
    if (!mounted || !_visible || _loadMoreTimer != null) return;
    final state = ref.read(homeProvider);
    if (state.isLoading || state.isLoadMore || !state.hasMore) return;
    _loadMoreTimer = Timer(const Duration(milliseconds: 500), () {
      _loadMoreTimer = null;
      if (mounted) _onScroll();
    });
    ref.read(homeProvider.notifier).loadMore();
  }

  /// 下拉与冷启动错误里的「重试」都走手动刷新：手动刷新会跳过续接快照，
  /// 用服务端的第一页整体替换列表（官方 `SaasClientReqType.Refresh`）。
  Future<void> _refresh() =>
      ref.read(homeProvider.notifier).load(manualRefresh: true);

  /// 追加失败后 footer 的重试：`loadMore` 失败会把 `hasMore` 置 false，必须
  /// 让 notifier 先把游标恢复，否则重试会被「已经没有下一页」挡住。
  Future<void> _retryLoadMore() =>
      ref.read(homeProvider.notifier).retryLoadMore();

  /// 当前分类的种类：「推荐」与「全部」都会落到 `book`。
  String _kindOf(HomeState state) =>
      ref.read(homeProvider.notifier).identityOf(state.tabIndex).kind;

  List<MediaItem> _visibleItems(HomeState state) {
    final kind = _kindOf(state);
    return [
      for (final item in state.items)
        if (item.kind == kind) item,
    ];
  }

  /// 当前分类的区块，或空表示这份 `cells` 不属于这里。
  ///
  /// 归属由数据自己声明（[HomeState.cellsTabIndex]），不再靠页面猜：上游曾把
  /// `tab_index` 写死成 0 返回推荐流，于是「听书」里画出了推荐榜。请求侧已经
  /// 修好，这里再兜一道——不属于当前分类的区块一律不画，别把别人的内容
  /// 当成自己这份。
  List<HomeCell> _cellsOfCurrentTab(HomeState state) {
    final cells = state.cells;
    if (cells.isEmpty) return const [];
    final owner = state.cellsTabIndex;
    if (owner == null) return cells;
    return owner == state.tabIndex ? cells : const [];
  }

  /// 顶栏分类：固定用本地七分类（推荐/小说/短剧/影视/漫剧/漫画/听书）。
  ///
  /// 2026-10-24 用户决定回退服务端 11 项方案——服务端表没有「短剧/漫剧」，
  /// 跨媒介入口只能本地给；点击身份由 `homeProvider` 的 `usesLocalTabs`
  /// 本地表驱动，与这里的下标一一对应。
  List<HomeCategory> _categoriesOf(HomeState state) => homeCategories;

  @override
  Widget build(BuildContext context) {
    final state = ref.watch(homeProvider);
    final palette = HomePalette.of(context);
    final categories = _categoriesOf(state);
    final textScale = MediaQuery.textScalerOf(context).scale(16) / 16;
    // 全页强制深紫蓝渐变底（魔蚁主题）：内层组件靠深色主题取浅色字（与
    // 影视详情魔蚁区同款做法），墨水屏不强制、保持黑白。
    final darkPage = !palette.eink;
    return Scaffold(
      backgroundColor: Colors.transparent,
      body: MoyiPageBackground(
        child: Theme(
          data: Theme.of(
            context,
          ).copyWith(brightness: darkPage ? Brightness.dark : Brightness.light),
          child: Align(
            alignment: Alignment.topCenter,
            // 阅读宽度：手机/平板压 840（一屏三到五列，再宽眼睛就散）。
            //
            // 桌面不吃固定 1440：2560 的窗口里只占一半多，两侧各空 560dp。
            // 宽度交给窗口后，列数由 homeShelfColumns 按「一格 190dp，钳 6–9 列」
            // 反推（见 `widgets/home/home_shelf.dart`）：默认六列、全屏九列，
            // 窗口再宽只把卡片放大，不会往格子里塞更多小封面。
            child: ConstrainedBox(
              constraints: BoxConstraints(
                maxWidth:
                    isWindowsDesktop || MediaQuery.sizeOf(context).width >= 840
                    ? double.infinity
                    : 840,
              ),
              child: SafeArea(
                bottom: false,
                // 冷启动失败不再整页替换：品牌行与分类条留在原位，错误信息进
                // feed 里滚动，用户换个分类或下拉都能继续用。
                child: RefreshIndicator(
                  color: HomePalette.accent,
                  backgroundColor: moyiSheetFill,
                  onRefresh: _refresh,
                  // The grid is measured once here, outside the sliver: a sliver's
                  // constraints carry the scroll offset, so measuring inside one
                  // re-ran the builder and rebuilt every visible card per frame.
                  child: LayoutBuilder(
                    builder: (context, constraints) {
                      final gridWidth = constraints.maxWidth - homeGutter * 2;
                      final content = _contentSlivers(state, gridWidth);
                      // 魔蚁式大轮播的片源：推荐页取推荐流前 6 张有封面的，
                      // 其它分类不出现（那几页画自己的站目录/书架）。
                      final carouselItems = state.tabIndex == 0
                          ? moyiCarouselItems(_visibleItems(state))
                          : const <MediaItem>[];
                      _rememberPreviewBody(
                        state.tabIndex,
                        content,
                        gridWidth,
                        textScale,
                      );
                      return TabSwipeArea(
                        index: state.tabIndex,
                        count: categories.length,
                        onSelect: _homeTabs.select,
                        // 拖动时把邻页真正画出来：缓存过的分类直接复用上次的
                        // sliver 树，没进过的铺骨架。没有它，移开的那一侧只能
                        // 露页面底色——深色主题下就是一块黑面板。
                        previewBuilder: (target) =>
                            _buildTabPreview(target, textScale: textScale),
                        // 顶栏靠反向位移钉住，重绘边界会把它的右半截裁掉。
                        isolateChild: false,
                        child: CustomScrollView(
                          key: const Key('home_feed'),
                          controller: _scroll,
                          // 顶栏用反向位移钉在屏幕上（SwipeStationary），会被画到
                          // 视口之外。视口默认 Clip.hardEdge 只认自己的 bounds，会把
                          // 品牌行右半截和末位标签裁掉；裁剪统一交给 TabSwipeArea
                          // 外层的 ClipRect。
                          clipBehavior: Clip.none,
                          physics: const BouncingScrollPhysics(
                            parent: AlwaysScrollableScrollPhysics(),
                          ),
                          slivers: [
                            _heroSliver(state.tabIndex),
                            SliverPersistentHeader(
                              pinned: true,
                              delegate: HomeTabBarDelegate(
                                selectedIndex: state.tabIndex,
                                onSelect: _homeTabs.select,
                                categories: categories,
                                extent: HomeTabBarDelegate.extentFor(textScale),
                                dark: true,
                                eink: palette.eink,
                                oled: palette.oled,
                              ),
                            ),
                            if (state.tabIndex >= 0 &&
                                state.tabIndex < homeCategories.length &&
                                homeCategories[state.tabIndex].label == '短剧')
                              _dramaCategoryStrip(),
                            if (state.tabIndex >= 0 &&
                                state.tabIndex < homeCategories.length &&
                                homeCategories[state.tabIndex].label == '影视')
                              _filmCategoryStrip(),
                            if (state.tabIndex >= 0 &&
                                state.tabIndex < homeCategories.length &&
                                homeCategories[state.tabIndex].label == '小说')
                              // 单源态画当前源的分类条，合并态画合并
                              // 分类条（点一项进混排目录页）。
                              _novelSiteId != null
                                  ? _readingSiteCategoryStrip(ReadingZone.novel)
                                  : _novelCategoryStrip(),
                            if (state.tabIndex >= 0 &&
                                state.tabIndex < homeCategories.length &&
                                homeCategories[state.tabIndex].label == '听书' &&
                                _audioSiteId != null)
                              _readingSiteCategoryStrip(ReadingZone.audio),
                            if (state.tabIndex >= 0 &&
                                state.tabIndex < homeCategories.length &&
                                homeCategories[state.tabIndex].label == '漫画' &&
                                _comicSiteId != null)
                              _readingSiteCategoryStrip(ReadingZone.comic),
                            // 第 20 轮改版：原来三 tab 顶部那张「成人小说 / 漫画 /
                            // 听书」大卡片已删，改成排行榜式卡片轨道（封面 +
                            // TOP 角标 + 标题 + 热度行，点卡直达、右端「更多」
                            // 进聚合页）。聚合页本身保留。成人轨道是多源
                            // 合并态的内容，小说 / 听书 / 漫画切到单源态时
                            // 不出现（单源态只画该源自己的目录）。
                            if (state.tabIndex >= 0 &&
                                state.tabIndex < homeCategories.length &&
                                homeCategories[state.tabIndex].label == '小说' &&
                                _novelSiteId == null)
                              const AdultCardRailSliver(),
                            if (state.tabIndex >= 0 &&
                                state.tabIndex < homeCategories.length &&
                                homeCategories[state.tabIndex].label == '漫画' &&
                                _comicSiteId == null)
                              const AdultCardRailSliver(
                                type: ContentType.comic,
                              ),
                            if (state.tabIndex >= 0 &&
                                state.tabIndex < homeCategories.length &&
                                homeCategories[state.tabIndex].label == '听书' &&
                                _audioSiteId == null)
                              const AdultCardRailSliver(
                                type: ContentType.audio,
                              ),
                            // 魔蚁式大轮播：推荐页分类条下方、内容区上方，
                            // 点卡片或「马上看」都进当前 hero 的详情/播放。
                            if (state.tabIndex == 0 && carouselItems.isNotEmpty)
                              SliverToBoxAdapter(
                                child: MoyiHeroCarousel(
                                  items: carouselItems,
                                  onOpen: _openItem,
                                ),
                              ),
                            // 全局「影视」区（用户 2026-11-05 令）：只在推荐页
                            // 顶部出现，核心里所有站点的视频、小说、漫画、听书
                            // 都在这里；成人站全量显示。
                            // 放在内容区之外（不进 _contentSlivers 的缓存），
                            // 跟品牌行、分类条一样属于页面级区块。
                            if (state.tabIndex == 0)
                              HomeFilmZone(gridWidth: gridWidth),
                            ...content,
                          ],
                        ),
                      );
                    },
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  /// 品牌行。横滑切分类时它不跟着走：它属于「页面」，不属于「内容」。
  /// 短剧分类下品牌行副标题是短剧站点名，影视分类下是影视站点名
  /// （走影视区站表，点头像切影视站）；小说 / 听书 / 漫画分类下是
  /// 本区当前源名（单源态显示源名、合并态显示分类名，点头像切
  /// 本区源）。头像点按按源分区定版分流（决策在
  /// services/zone_source_gate.dart）：影视切影视站、短剧/推荐/
  /// 漫剧切短剧站、小说切小说源、听书切听书源、漫画切漫画源，
  /// 网盘头像不可点、不弹列表（旧实现除影视外一律弹短剧站表，
  /// 在小说/听书分类下点头像弹出短剧源，是混列根源，已摘除）。
  SliverToBoxAdapter _heroSliver(int tabIndex) {
    final label = tabIndex >= 0 && tabIndex < homeCategories.length
        ? homeCategories[tabIndex].label
        : null;
    return SliverToBoxAdapter(
      child: SwipeStationary(
        child: HomeHero(
          key: _heroKey,
          onSearch: _openSearch,
          onRefresh: _refresh,
          onCategory: _openCategory,
          brandSubtitle: label == '短剧'
              ? dramaSiteById(_dramaSiteId).name
              : label == '影视'
              ? _filmSiteName
              : label == '小说'
              ? (_readingSiteNameOf(ReadingZone.novel) ?? label)
              : label == '听书'
              ? (_readingSiteNameOf(ReadingZone.audio) ?? label)
              : label == '漫画'
              ? (_readingSiteNameOf(ReadingZone.comic) ?? label)
              : label,
          onSiteTap: switch (homeAvatarSiteActionForTabLabel(label)) {
            HomeAvatarSiteAction.film => _openFilmSiteList,
            HomeAvatarSiteAction.drama => _openSiteList,
            HomeAvatarSiteAction.novel => () => _openReadingSiteList(
              ReadingZone.novel,
            ),
            HomeAvatarSiteAction.audio => () => _openReadingSiteList(
              ReadingZone.audio,
            ),
            HomeAvatarSiteAction.comic => () => _openReadingSiteList(
              ReadingZone.comic,
            ),
            HomeAvatarSiteAction.none => null,
          },
        ),
      ),
    );
  }

  /// 短剧站点列表：只列短剧站，影视站不进（`visibleShortDramaSites`）。
  /// 点头像弹居中弹窗，站点四列网格，点一项即切换并持久化。
  /// 弹窗内分内置区 / 导入区两区（修仙版不要插件系统），区内全是短剧组；
  /// 长按删/藏（导入站真删、内置站隐藏），删/藏了当前站就回落到首站。
  /// [landOnSiteIds] 是刚导入的新站 id（导入流重开时传）：表里
  /// 第一个命中的新站决定打开的区与滚动定位；平时不传。
  Future<void> _openSiteList({List<String> landOnSiteIds = const []}) async {
    // 同影视弹窗：先装载就绪＋对账，再算短剧站表。
    // 装载最多等 3 秒（2026-11-30 站点打不开）：包内站点库要解析
    // 45MB 转储再落 588 份代码，真机首启几十秒；干等会让「站源」
    // 弹窗看着像点不开。超时先拿名单（roster 直读兜底）出弹窗，
    // 装载在后台继续，点站时由登记表那侧再等一程。
    await SourceRegistry.instance.load();
    if (!mounted) return;
    final sites = _shortDramaPickerSites();
    final builtinIds = {for (final site in allDramaSites) site.id};
    SiteGridZone zoneFor(String siteId) {
      // 插件站登记进了短剧站表（allDramaSites），按登记 kind 改判
      // 插件区，不能跟着站表误判内置区。
      if (SourceRegistry.instance.customById(siteId)?.kind ==
          SourceKind.idjPlugin) {
        return SiteGridZone.plugin;
      }
      return builtinIds.contains(siteId)
          ? SiteGridZone.builtin
          : SiteGridZone.import;
    }

    final entries = <SiteGridEntry>[
      for (final site in sites)
        (
          id: site.id,
          name: site.name,
          zone: zoneFor(site.id),
          group: SiteGridGroup.shortDrama,
        ),
    ];
    SiteGridEntry? landing;
    for (final id in landOnSiteIds) {
      landing = entries.where((entry) => entry.id == id).firstOrNull;
      if (landing != null) break;
    }
    // 源分区定版（2026-12-01）：可切换的短剧站为 0、或只有当前
    // 在用这一个时不弹列表——只做一次当前站回落校正就返回。
    if (!shouldOpenZoneSourcePicker(entries.length)) {
      await _fallBackDramaSiteIfHidden();
      return;
    }
    final picked = await showSiteGridDialog(
      context: context,
      sites: entries,
      selectedId: _dramaSiteId,
      initialZone: landing?.zone ?? zoneFor(_dramaSiteId),
      focusSiteId: landing?.id,
      enablePluginZone: true,
      onDeleteSite: deleteSiteGridEntry,
      onImport: _importSitesThenReopenDramaList,
      // 站点透视（C1）：片库 / 影视 / 短剧选站弹窗启用站内封面。
      thumbCache: SiteThumbCache.instance,
      thumbFetcher: fetchSiteHomeCover,
    );
    if (!mounted) return;
    if (picked == null) {
      // 弹窗里删/藏了当前站：当前站不在可见表里就回落到首站，别留野 id。
      await _fallBackDramaSiteIfHidden();
      return;
    }
    await DramaSitePreferences.save(picked);
    if (mounted) {
      setState(() {
        _dramaSiteId = picked;
        _dramaCategoryId = dramaSiteById(picked).categories.first.id;
        _engineCategories = null;
        _engineCategoriesSiteId = '';
      });
    }
  }

  /// 当前短剧站已不在可见表里（弹窗里删/藏、或没弹列表前表已变）
  /// 时回落到可见表首站并持久化；还在表里就不动。
  Future<void> _fallBackDramaSiteIfHidden() async {
    final fresh = _shortDramaPickerSites();
    final resolved = resolveCurrentSiteId(_dramaSiteId, [
      for (final site in fresh) site.id,
    ]);
    if (resolved == null || resolved == _dramaSiteId) return;
    await DramaSitePreferences.save(resolved);
    if (!mounted) return;
    setState(() {
      _dramaSiteId = resolved;
      _dramaCategoryId = dramaSiteById(resolved).categories.first.id;
      _engineCategories = null;
      _engineCategoriesSiteId = '';
    });
  }

  /// 短剧区切换弹窗的站表（与 [_openSiteList] 同一份过滤）：只列短剧站，
  /// legado 导入站须有探索页（`hasExplore`）才进。
  List<DramaSite> _shortDramaPickerSites() {
    return SourceRegistry.instance
        .visibleShortDramaSites(types: {ContentType.video, ContentType.mixed})
        .where((site) {
          final entry = SourceRegistry.instance.customById(site.id);
          if (entry?.kind != SourceKind.legadoImport) return true;
          return entry!.extra['hasExplore'] == true;
        })
        .toList();
  }

  /// 短剧站点的分类条：放在分类条下方、内容上方，只在短剧分类下出现。
  /// 分类随站点变化：原站是番茄频道，红果、HGTV、红果镜像用各自的实测分类，
  /// 其余站的分类尚未实测映射前只显示全部，不编造。
  /// 引擎导入站的分类从蜘蛛 class 列表动态取，取到后替换全部。
  Widget _dramaCategoryStrip() {
    final site = dramaSiteById(_dramaSiteId);
    if (_engineCategoriesSiteId != _dramaSiteId) {
      _refreshEngineCategories(_dramaSiteId);
    }
    final categories =
        (_engineCategories != null && _engineCategoriesSiteId == _dramaSiteId)
        ? _engineCategories!
        : site.categories;
    return SliverToBoxAdapter(
      child: SizedBox(
        height: 36,
        child: ListView(
          scrollDirection: Axis.horizontal,
          padding: const EdgeInsets.symmetric(horizontal: 16),
          children: [
            for (final category in categories)
              Padding(
                padding: const EdgeInsets.only(right: 8),
                child: GestureDetector(
                  onTap: () => setState(() => _dramaCategoryId = category.id),
                  child: Container(
                    alignment: Alignment.center,
                    padding: const EdgeInsets.symmetric(horizontal: 10),
                    decoration: BoxDecoration(
                      gradient: category.id == _dramaCategoryId
                          ? moyiSelectedGradient
                          : null,
                      color: category.id == _dramaCategoryId
                          ? null
                          : moyiDarkCardFill,
                      borderRadius: BorderRadius.circular(20),
                    ),
                    child: Text(
                      category.displayName,
                      style: TextStyle(
                        fontSize: 12,
                        color: category.id == _dramaCategoryId
                            ? Colors.white
                            : moyiBodyOnDark,
                      ),
                    ),
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }

  /// 影视站点的分类条：放在分类条下方、内容上方，只在影视分类下出现。
  /// 分类随站点变化（客户端分类优先，取不到退回站点登记的分类）；
  /// 点一项切分类，网格即换内容。分类还在取时先占 36 高防版式跳动。
  Widget _filmCategoryStrip() {
    final siteId = _filmSiteId;
    if (siteId == null) return const SliverToBoxAdapter();
    if (_filmCategoriesSiteId != siteId) {
      _refreshFilmCategories(siteId);
    }
    final categories = _filmCategories;
    if (categories == null) {
      return const SliverToBoxAdapter(child: SizedBox(height: 36));
    }
    if (categories.isEmpty) return const SliverToBoxAdapter();
    return SliverToBoxAdapter(
      child: SizedBox(
        height: 36,
        child: ListView(
          scrollDirection: Axis.horizontal,
          padding: const EdgeInsets.symmetric(horizontal: 16),
          children: [
            for (final category in categories)
              Padding(
                padding: const EdgeInsets.only(right: 8),
                child: GestureDetector(
                  onTap: () => setState(() => _filmCategoryId = category.id),
                  child: Container(
                    alignment: Alignment.center,
                    padding: const EdgeInsets.symmetric(horizontal: 10),
                    decoration: BoxDecoration(
                      gradient: category.id == _filmCategoryId
                          ? moyiSelectedGradient
                          : null,
                      color: category.id == _filmCategoryId
                          ? null
                          : moyiDarkCardFill,
                      borderRadius: BorderRadius.circular(20),
                    ),
                    child: Text(
                      category.displayName,
                      style: TextStyle(
                        fontSize: 12,
                        color: category.id == _filmCategoryId
                            ? Colors.white
                            : moyiBodyOnDark,
                      ),
                    ),
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }

  /// 小说区合并分类条：放在分类条下方、内容上方，只在小说分类下出现。
  /// 分类是一般小说核心站按名合并的（与短剧条同款式，点一项进混排目录页，
  /// 不在原地过滤）；取不到时不出现，加载中先占 36 高防版式跳动。
  Widget _novelCategoryStrip() {
    if (_novelCategories == null) {
      unawaited(_refreshNovelCategories());
      return const SliverToBoxAdapter(child: SizedBox(height: 36));
    }
    final categories = _novelCategories!;
    if (categories.isEmpty) return const SliverToBoxAdapter();
    return SliverToBoxAdapter(
      child: SizedBox(
        height: 36,
        child: ListView(
          scrollDirection: Axis.horizontal,
          padding: const EdgeInsets.symmetric(horizontal: 16),
          children: [
            for (final category in categories)
              Padding(
                padding: const EdgeInsets.only(right: 8),
                child: GestureDetector(
                  onTap: () => Navigator.of(context).push(
                    MaterialPageRoute(
                      builder: (_) => CoreNovelCategoryPage(category: category),
                    ),
                  ),
                  child: Container(
                    alignment: Alignment.center,
                    padding: const EdgeInsets.symmetric(horizontal: 10),
                    decoration: BoxDecoration(
                      color: moyiDarkCardFill,
                      borderRadius: BorderRadius.circular(20),
                    ),
                    child: Text(
                      category.name,
                      style: const TextStyle(
                        fontSize: 12,
                        color: moyiBodyOnDark,
                      ),
                    ),
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }

  /// 单源态的分类条：小说 / 听书 / 漫画分类切到单源态时出现，画
  /// 当前源自己的分类（与影视站分类条同款式、同交互：点一项原地
  /// 过滤，不跳页）；取不到分类时先占 36 高防版式跳动。
  Widget _readingSiteCategoryStrip(ReadingZone zone) {
    final siteId = _readingSiteIdOf(zone);
    if (siteId == null) return const SliverToBoxAdapter();
    final categoriesSiteId = switch (zone) {
      ReadingZone.novel => _novelSiteCategoriesSiteId,
      ReadingZone.audio => _audioSiteCategoriesSiteId,
      ReadingZone.comic => _comicSiteCategoriesSiteId,
    };
    if (categoriesSiteId != siteId) {
      _refreshReadingSiteCategories(zone, siteId);
    }
    final categories = switch (zone) {
      ReadingZone.novel => _novelSiteCategories,
      ReadingZone.audio => _audioSiteCategories,
      ReadingZone.comic => _comicSiteCategories,
    };
    if (categories == null) {
      return const SliverToBoxAdapter(child: SizedBox(height: 36));
    }
    if (categories.isEmpty) return const SliverToBoxAdapter();
    final selectedId = _readingSiteCategoryIdOf(zone);
    return SliverToBoxAdapter(
      child: SizedBox(
        height: 36,
        child: ListView(
          scrollDirection: Axis.horizontal,
          padding: const EdgeInsets.symmetric(horizontal: 16),
          children: [
            for (final category in categories)
              Padding(
                padding: const EdgeInsets.only(right: 8),
                child: GestureDetector(
                  onTap: () => setState(() {
                    switch (zone) {
                      case ReadingZone.novel:
                        _novelSiteCategoryId = category.id;
                      case ReadingZone.audio:
                        _audioSiteCategoryId = category.id;
                      case ReadingZone.comic:
                        _comicSiteCategoryId = category.id;
                    }
                  }),
                  child: Container(
                    alignment: Alignment.center,
                    padding: const EdgeInsets.symmetric(horizontal: 10),
                    decoration: BoxDecoration(
                      gradient: category.id == selectedId
                          ? moyiSelectedGradient
                          : null,
                      color: category.id == selectedId
                          ? null
                          : moyiDarkCardFill,
                      borderRadius: BorderRadius.circular(20),
                    ),
                    child: Text(
                      category.displayName,
                      style: TextStyle(
                        fontSize: 12,
                        color: category.id == selectedId
                            ? Colors.white
                            : moyiBodyOnDark,
                      ),
                    ),
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }

  /// 记下当前分类这一帧的内容 slivers，供横滑时预渲染邻页。
  void _rememberPreviewBody(
    int tabIndex,
    List<Widget> slivers,
    double gridWidth,
    double textScale,
  ) {
    if (_previewGridWidth != gridWidth || _previewTextScale != textScale) {
      _previewBodies.clear();
      _previewGridWidth = gridWidth;
      _previewTextScale = textScale;
    }
    _previewBodies[tabIndex] = slivers;
  }

  /// 横滑时「正在进来」的那一页。
  ///
  /// 只铺内容区（品牌行、分类条由当前页的 [SwipeStationary] 钉住），并用
  /// [_previewContentTop] 对齐到切换后内容所在的第一行——新分类从自己的
  /// 第一行开始显示，与 [HomeTabSwitch] 的落点一致。没进过的分类铺骨架，
  /// 至少不是一块底色。
  Widget _buildTabPreview(int target, {required double textScale}) {
    if (target < 0 || target >= homeCategories.length) {
      return const SizedBox.shrink();
    }
    final body = _previewBodies[target];
    return MoyiPageBackground(
      child: CustomScrollView(
        physics: const NeverScrollableScrollPhysics(),
        slivers: [
          SliverToBoxAdapter(
            child: SizedBox(height: _previewContentTop(textScale)),
          ),
          if (body != null)
            ...body
          else
            const SliverToBoxAdapter(child: HomeSkeleton()),
        ],
      ),
    );
  }

  /// 切到邻页后，内容区第一行在屏幕上的 y。
  ///
  /// 顶栏高度 + 分类条高度 - 落点。落点与 [HomeTabSwitch] 一致：滚过顶栏
  /// 就停在顶栏高度（分类条吸顶），否则原地不动。
  double _previewContentTop(double textScale) {
    final hero = _heroKey.currentContext?.size?.height ?? 0;
    final bar = HomeTabBarDelegate.extentFor(textScale);
    final pixels = _scroll.hasClients ? _scroll.position.pixels : 0.0;
    final landing = pixels > hero ? hero : pixels;
    return math.max(bar, hero + bar - landing);
  }

  List<Widget> _contentSlivers(HomeState state, double gridWidth) {
    // 短篇档（番茄 UGC 短故事，2026-12-03 接入）：不画书城流，内容区
    // 直接渲染短故事流（与网盘档同一挂法：SliverFillRemaining 给它
    // 剩余视口高度，组件自带滚动与下拉刷新；数据走 ugcStoriesProvider，
    // homeProvider 对这一格只置空闲态，见 isUgcTab）。
    if (state.tabIndex >= 0 &&
        state.tabIndex < homeCategories.length &&
        homeCategories[state.tabIndex].label == ugcHomeCategoryLabel) {
      return const [
        SliverFillRemaining(
          hasScrollBody: true,
          child: UgcStoryFeed(active: true),
        ),
      ];
    }
    // 网盘档：不画书城流与其余分类的内容，内容区直接渲染网盘
    // 多媒体主体（海报墙浏览已登录网盘，对齐主聊魔蚁多媒体网盘；
    // 登录/凭证/上传/离线管理仍在 CloudDriveScreen，从主体里的
    // 「管理」按钮与未登录空态进入）。主体自带内部滚动（网格），
    // 用 SliverFillRemaining 给它剩余视口高度，不套娃滚动。
    if (state.tabIndex >= 0 &&
        state.tabIndex < homeCategories.length &&
        homeCategories[state.tabIndex].label == panHomeCategoryLabel) {
      return const [
        SliverFillRemaining(hasScrollBody: true, child: CloudMultimediaBody()),
      ];
    }
    // 小说 / 听书 / 漫画单源态：本区选了具体源时不画书城流，改画
    // 该源自己的目录网格（分类条在上方按源切换），与影视页画当前
    // 影视站目录同一路；合并态（没选源）照旧走下面的书城流。
    if (state.tabIndex >= 0 &&
        state.tabIndex < homeCategories.length &&
        homeCategories[state.tabIndex].label == '小说' &&
        _novelSiteId != null) {
      return [
        ReadingSiteGrid(
          key: ValueKey('novel-site-$_novelSiteId-$_novelSiteCategoryId'),
          siteId: _novelSiteId!,
          zone: ReadingZone.novel,
          categoryId: _novelSiteCategoryId,
          gridWidth: gridWidth,
        ),
        _bottomSpacer(context),
      ];
    }
    if (state.tabIndex >= 0 &&
        state.tabIndex < homeCategories.length &&
        homeCategories[state.tabIndex].label == '听书' &&
        _audioSiteId != null) {
      return [
        ReadingSiteGrid(
          key: ValueKey('audio-site-$_audioSiteId-$_audioSiteCategoryId'),
          siteId: _audioSiteId!,
          zone: ReadingZone.audio,
          categoryId: _audioSiteCategoryId,
          gridWidth: gridWidth,
        ),
        _bottomSpacer(context),
      ];
    }
    if (state.tabIndex >= 0 &&
        state.tabIndex < homeCategories.length &&
        homeCategories[state.tabIndex].label == '漫画' &&
        _comicSiteId != null) {
      return [
        ReadingSiteGrid(
          key: ValueKey('comic-site-$_comicSiteId-$_comicSiteCategoryId'),
          siteId: _comicSiteId!,
          zone: ReadingZone.comic,
          categoryId: _comicSiteCategoryId,
          gridWidth: gridWidth,
        ),
        _bottomSpacer(context),
      ];
    }
    // 选了有取数客户端的外站时，短剧页不再画原站首页流，改画该站列表；
    // 原站与未接通的站照旧走下面的原站流。
    if (state.tabIndex >= 0 &&
        state.tabIndex < homeCategories.length &&
        homeCategories[state.tabIndex].label == '短剧' &&
        SourceRegistry.instance.hasDramaContentClient(_dramaSiteId)) {
      return [
        DramaSiteGrid(
          key: ValueKey('drama-site-$_dramaSiteId-$_dramaCategoryId'),
          siteId: _dramaSiteId,
          categoryId: _dramaCategoryId,
          gridWidth: gridWidth,
        ),
        _bottomSpacer(context),
      ];
    }
    // 影视页：不画书城流，改画当前影视站的目录网格（与底部导航影视区
    // 同一路：站表、分类、卡片点开都走现有影视详情链路）。站选择还在
    // 读时先给加载态；一个已解锁站都没有时给空态（去站源管理加站）。
    if (state.tabIndex >= 0 &&
        state.tabIndex < homeCategories.length &&
        homeCategories[state.tabIndex].label == '影视') {
      if (_filmSiteLoading) {
        return const [SliverToBoxAdapter(child: HomeFeedLoading())];
      }
      final filmSiteId = _filmSiteId;
      if (filmSiteId == null) {
        return [
          SliverFillRemaining(
            hasScrollBody: false,
            child: HomeFeedEmpty(
              title: '暂无影视站源',
              message:
                  '核心影视站见影视区；要加站去站源管理添加 MacCMS 站点，'
                  '或导入 Python / Jar / JS 蜘蛛。',
              actionLabel: '重新加载',
              onRefresh: () => _loadFilmSite(),
            ),
          ),
        ];
      }
      return [
        DramaSiteGrid(
          key: ValueKey('film-site-$filmSiteId-$_filmCategoryId'),
          siteId: filmSiteId,
          categoryId: _filmCategoryId,
          gridWidth: gridWidth,
        ),
        _bottomSpacer(context),
      ];
    }
    if (state.error != null &&
        state.items.isEmpty &&
        _cellsOfCurrentTab(state).isEmpty) {
      return [
        SliverToBoxAdapter(
          child: HomeFeedError(
            headline: '故事还在路上',
            message: '暂时无法加载推荐，稍后再试一次。',
            detail: state.error!,
            onRetry: _refresh,
          ),
        ),
      ];
    }

    final items = _visibleItems(state);
    if (items.isNotEmpty) _hadContent = true;
    final now = _readingNow(state);
    final lead = now?.item;
    final blockBody = _blockBodySlivers(
      state,
      gridWidth,
      kind: _kindOf(state),
      lead: lead,
    );
    _logShape(state, blockBody != null);

    // 短页要能自己续上：没有滚动事件时，也让页面在布局后检查一次是否
    // 已经到底（内容不足一屏时 `maxScrollExtent` 为 0）。
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _onScroll();
    });
    if (blockBody != null) {
      return [
        if (now != null) _continueRow(now),
        ...blockBody,
        _footer(state),
        _bottomSpacer(context),
      ];
    }
    if (items.isNotEmpty) {
      return [
        if (now != null) _continueRow(now),
        ..._fallbackGrid(state, items, gridWidth, lead: lead),
        _footer(state),
        _bottomSpacer(context),
      ];
    }
    if (state.isLoading || state.hasMore) {
      if (!state.isLoading) {
        WidgetsBinding.instance.addPostFrameCallback((_) => _maybeLoadMore());
      }
      // `alx.xml` points its `SkeletonLayout` at `cmc`, so a cold first load
      // paints the skeleton rather than a spinner. 切分类不是冷启动：满屏脉冲
      // 骨架 + 顶栏被带回来，正是「整页重新加载」的观感，用轻量提示代替。
      if (_hadContent) {
        return const [SliverToBoxAdapter(child: HomeFeedLoading())];
      }
      return const [SliverToBoxAdapter(child: HomeSkeleton())];
    }
    return [
      SliverFillRemaining(
        hasScrollBody: false,
        child: HomeFeedEmpty(
          title: '暂无内容',
          message: '换个分类，或刷新发现新故事',
          actionLabel: '刷新推荐',
          onRefresh: _refresh,
        ),
      ),
    ];
  }

  /// 「继续阅读」显示哪一本：只在推荐页、有阅读史、且这一本没被关掉时出现。
  ReadingNow? _readingNow(HomeState state) {
    if (state.tabIndex != 0) return null;
    final now = latestReadingNow();
    if (now == null) return null;
    return HomeContinuePreferences.instance.isDismissed(now.item) ? null : now;
  }

  Widget _continueRow(ReadingNow now) => SliverToBoxAdapter(
    child: HomeContinueRow(
      now: now,
      onOpen: () => _resumeItem(now.item),
      onDismiss: () => HomeContinuePreferences.instance.dismiss(now.item),
    ),
  );

  void _logShape(HomeState state, bool blocks) {
    // 设备日志：分类页到底画的是区块还是卡片网格、画了多少张。听书出问题时
    // 这一行直接说明它被画成了哪一种版式。
    final shape = blocks
        ? 'blocks tab=${state.tabIndex} '
              'cells=${describeHomeCells(_cellsOfCurrentTab(state))}'
        : 'grid tab=${state.tabIndex} items=${_visibleItems(state).length}';
    if (shape == _loggedShape) return;
    _loggedShape = shape;
    AppLog.d('home', '渲染 $shape');
  }

  /// The block pipeline's content slivers, reused verbatim while they still
  /// describe the same cells, width, text scale and lead book.
  List<Widget>? _blockBodySlivers(
    HomeState state,
    double gridWidth, {
    required String kind,
    required MediaItem? lead,
  }) {
    // 每个书城分类都渲染自己那份 `cell_data`（官方 `m0` 对 `tab_type` 一视
    // 同仁地建区块），所以这里不再只放行「推荐」。没带区块的分类照旧落到
    // 下面的兜底网格，不会被空掉。
    final cells = _cellsOfCurrentTab(state);
    if (cells.isEmpty) return null;
    registerDefaultHomeCells(
      onOpenRankBoard: _openRanks,
      loadBoard: _loadRankPreview,
    );

    final scaler = MediaQuery.textScalerOf(context);
    final titleScale = scaler.scale(15);
    final metaScale = scaler.scale(11);
    final leadKey = lead == null ? null : '${lead.kind}:${lead.id}';
    final cached = _blocksBody;
    if (cached != null &&
        identical(_blocksCells, cells) &&
        _blocksTabIndex == state.tabIndex &&
        _blocksLeadKey == leadKey &&
        _blocksWidth == gridWidth &&
        _blocksTitleScale == titleScale &&
        _blocksMetaScale == metaScale) {
      return cached;
    }
    _blocksCells = cells;
    _blocksTabIndex = state.tabIndex;
    _blocksLeadKey = leadKey;
    _blocksWidth = gridWidth;
    _blocksTitleScale = titleScale;
    _blocksMetaScale = metaScale;

    final slivers = <Widget>[];
    final entries = <MediaItem>[];
    final seen = <String>{};
    var rendered = false;
    for (final cell in cells) {
      // 只有真拿到 widget 才算处理过。handles() 为真但 build() 返回 null 时
      // 要落到 card 分支，否则这个块会被静默跳过。
      final custom = HomeCellRenderers.handles(cell.showType)
          ? HomeCellRenderers.build(context, cell, onOpen: _openItem)
          : null;
      if (custom != null) {
        slivers.add(SliverToBoxAdapter(child: custom));
        rendered = true;
        continue;
      }
      if (!isHomeGridBlock(cell)) continue;
      for (final item in homeCellEntries(cell)) {
        // 以书为主：推荐页的卡片流里混着短剧、漫画和听书，这里只留当前
        // 分类的书；其余媒介在自己的分类里出现。
        if (item.kind != kind) continue;
        final key = '${item.kind}:${item.id}';
        // 主视觉已经在上面独占一张卡，网格里不再重复。
        if (key == leadKey || !seen.add(key)) continue;
        entries.add(item);
      }
    }
    if (entries.isNotEmpty) {
      // 多个卡片流合并成一个网格：推荐页按魔蚁式拆成「热播推荐 / 猜你想看」
      // 两段（前 6 张热播、其余猜你想看），其它分类仍是一个以分类名命名的
      // 段落；块与块之间的边界对读书的人没有意义。
      if (state.tabIndex == 0) {
        slivers.addAll(_moyiSections(entries, gridWidth));
      } else {
        slivers.add(
          SliverToBoxAdapter(
            child: HomeSectionHeader(title: _gridTitle(state)),
          ),
        );
        slivers.add(_gridBody(entries, gridWidth));
      }
      rendered = true;
    }
    if (!rendered) {
      // 这份 `cells` 一个块都没画出来（听书的 337、老后端的未知类型…）：
      // **必须把缓存清掉**。`_blocksCells` 已经在上面改成了这份列表，
      // 若把 `_blocksBody`（上上个分类建的那套 widget）留着，下一次带着
      // **同一份列表实例**的重建就会命中缓存、把上一个分类的排行榜画到
      // 当前分类上——真机上「听书第二次加载变成推荐」就是这么来的。
      _blocksBody = null;
      _blocksCells = null;
      _blocksTabIndex = null;
      _blocksLeadKey = null;
      _blocksWidth = null;
      _blocksTitleScale = null;
      _blocksMetaScale = null;
      return null;
    }
    return _blocksBody = slivers;
  }

  /// 兜底：上游没给区块时，把当前分类的条目排成同一个书架网格。
  List<Widget> _fallbackGrid(
    HomeState state,
    List<MediaItem> items,
    double gridWidth, {
    required MediaItem? lead,
  }) {
    final leadKey = lead == null ? null : '${lead.kind}:${lead.id}';
    final entries = [
      for (final item in items)
        if ('${item.kind}:${item.id}' != leadKey) item,
    ];
    if (entries.isEmpty) return const [];
    final scaler = MediaQuery.textScalerOf(context);
    final titleScale = scaler.scale(15);
    final metaScale = scaler.scale(11);
    // 推荐页的兜底网格同样走魔蚁式两段（热播推荐 / 猜你想看），
    // 缓存与普通网格同一套失效条件。
    if (state.tabIndex == 0) {
      final cached = _moyiSlivers;
      if (cached != null &&
          identical(_gridItems, state.items) &&
          _gridTabIndex == state.tabIndex &&
          _gridWidth == gridWidth &&
          _gridTitleScale == titleScale &&
          _gridMetaScale == metaScale) {
        return cached;
      }
      _gridItems = state.items;
      _gridTabIndex = state.tabIndex;
      _gridWidth = gridWidth;
      _gridTitleScale = titleScale;
      _gridMetaScale = metaScale;
      return _moyiSlivers = _moyiSections(entries, gridWidth);
    }
    final cached = _gridSliver;
    if (cached != null &&
        identical(_gridItems, state.items) &&
        _gridTabIndex == state.tabIndex &&
        _gridWidth == gridWidth &&
        _gridTitleScale == titleScale &&
        _gridMetaScale == metaScale) {
      return [
        SliverToBoxAdapter(child: HomeSectionHeader(title: _gridTitle(state))),
        cached,
      ];
    }
    _gridItems = state.items;
    _gridTabIndex = state.tabIndex;
    _gridWidth = gridWidth;
    _gridTitleScale = titleScale;
    _gridMetaScale = metaScale;
    final sliver = _gridBody(entries, gridWidth);
    return [
      SliverToBoxAdapter(child: HomeSectionHeader(title: _gridTitle(state))),
      _gridSliver = sliver,
    ];
  }

  /// One book grid: cover, title, one meta line, nothing else.
  Widget _gridBody(List<MediaItem> entries, double gridWidth) {
    final cardWidth = homeShelfCardWidth(context, gridWidth);
    return SliverPadding(
      padding: const EdgeInsets.symmetric(horizontal: homeGutter),
      sliver: SliverGrid(
        gridDelegate: homeShelfDelegate(context, gridWidth),
        delegate: SliverChildBuilderDelegate((context, index) {
          final item = entries[index];
          final key = '${item.kind}:${item.id}';
          return HomeEntrance(
            key: ValueKey(key),
            index: index,
            // Only the first appearance of an item animates; see HomeEntrance.
            animate: _entered.add(key),
            child: HomeMediaCard(
              item: item,
              coverWidth: cardWidth,
              onTap: () => _openItem(item),
            ),
          );
        }, childCount: entries.length),
      ),
    );
  }

  /// 魔蚁式两段网格（推荐页专用）：「热播推荐」取推荐流前
  /// [moyiHotSectionCount] 张、段头右端「全部 >」进频道分类页；
  /// 「猜你想看」取其余，余下不足一张时该段不出现。
  /// 数据仍是推荐流本身，不编假数据、不换一批乱序。
  List<Widget> _moyiSections(List<MediaItem> entries, double gridWidth) {
    final hot = entries.take(moyiHotSectionCount).toList();
    final rest = entries.skip(moyiHotSectionCount).toList();
    return [
      SliverToBoxAdapter(
        child: MoyiSectionHeader(
          title: '热播推荐',
          actionLabel: '全部',
          onAction: _openCategory,
        ),
      ),
      _moyiGrid(hot, gridWidth),
      if (rest.isNotEmpty) ...[
        const SliverToBoxAdapter(child: MoyiSectionHeader(title: '猜你想看')),
        _moyiGrid(rest, gridWidth),
      ],
    ];
  }

  /// 魔蚁式 3 列卡片网格：圆角 + 紫色描边 + 有 HD 才标的角标
  /// （见 [MoyiMediaCard]），标题叠在封面底部。
  Widget _moyiGrid(List<MediaItem> entries, double gridWidth) {
    final cardWidth = homeShelfCardWidth(context, gridWidth);
    return SliverPadding(
      padding: const EdgeInsets.symmetric(horizontal: homeGutter),
      sliver: SliverGrid(
        gridDelegate: moyiGridDelegate(context, gridWidth),
        delegate: SliverChildBuilderDelegate((context, index) {
          final item = entries[index];
          final key = '${item.kind}:${item.id}';
          return HomeEntrance(
            key: ValueKey(key),
            index: index,
            // Only the first appearance of an item animates; see HomeEntrance.
            animate: _entered.add(key),
            child: MoyiMediaCard(
              item: item,
              coverWidth: cardWidth,
              onTap: () => _openItem(item),
            ),
          );
        }, childCount: entries.length),
      ),
    );
  }

  /// 非推荐页的段落名就是分类名；推荐页不用它，推荐页是魔蚁式
  /// 「热播推荐 / 猜你想看」两段（见 [_moyiSections]）。
  String _gridTitle(HomeState state) {
    return ref.read(homeProvider.notifier).identityOf(state.tabIndex).name;
  }

  /// 流尾三态：加载中 / 追加失败可重试 / 已到底。
  Widget _footer(HomeState state) {
    if (state.isLoadMore) {
      return SliverToBoxAdapter(
        child: HomeStreamFooter.loading(onRetry: _retryLoadMore),
      );
    }
    if (state.error != null) {
      return SliverToBoxAdapter(
        child: HomeStreamFooter.retry(onRetry: _retryLoadMore),
      );
    }
    if (!state.hasMore) {
      return const SliverToBoxAdapter(child: HomeStreamFooter.done());
    }
    return const SliverToBoxAdapter(child: SizedBox.shrink());
  }

  SliverToBoxAdapter _bottomSpacer(BuildContext context) =>
      SliverToBoxAdapter(child: SizedBox(height: homeBottomClearance(context)));

  /// 官方搜索行右上角的「分类」入口（`alx.xml` `i_y`）。官方点它走
  /// `turnToCategoryTab` → `//category` 路由（`BookCategoryActivity` →
  /// `KmpCategoryFragment`）；这里打开同结构的分类页。
  void _openCategory() {
    Navigator.push(
      context,
      MaterialPageRoute(builder: (_) => const CategoryPage()),
    );
  }

  void _openSearch() {
    Navigator.push(
      context,
      MaterialPageRoute(builder: (_) => const SearchPage()),
    );
  }

  /// The rank board. Its catalogue (and the rank id the entries endpoint needs)
  /// only exist inside the novel homepage response the app already fetches.
  ///
  /// Note: 榜单目录与 rank_id 的来源 — 见
  /// .agents/notes/implemented/feature/2026-09-11-discovery-pages.md
  void _openRanks() {
    Navigator.push(
      context,
      MaterialPageRoute(builder: (_) => const RankPage()),
    );
  }

  /// Reloads the homepage rank preview for one board.
  ///
  /// Official flow: `RankMixContentHolder.K7` fetches the picked board through
  /// the same rank endpoint and swaps the preview in place, so the page stays
  /// put. Only the first page is needed — the rail scrolls the rest.
  Future<List<MediaItem>> _loadRankPreview(String rankId, int algo) async {
    final board = await ApiClient.instance.rankBoard(
      rankId: rankId,
      algo: algo,
    );
    return [
      for (final entry in board.entries)
        if (entry.id.isNotEmpty) entry.toMediaItem(),
    ];
  }

  void _openItem(MediaItem item) {
    // 成人推荐卡（source 带 engine: 前缀）：走站内详情链路，不进番茄详情页
    //（番茄详情拿这个 id 查不到书）；番茄与书旗卡保持原路由。
    if (item.source.startsWith('engine:')) {
      final siteId = item.source.substring('engine:'.length);
      unawaited(
        openDramaSiteItem(
          context,
          siteId,
          DramaSiteItem(
            id: item.seriesId ?? item.id,
            title: item.title,
            cover: item.cover,
            remark: item.ep,
          ),
        ),
      );
      return;
    }
    openBookDetail(context, item);
  }

  Future<void> _resumeItem(MediaItem item) async {
    if (await openRecentBook(
      context,
      item,
      cache: widget.cacheStore,
      readerStore: widget.readerStore,
    )) {
      return;
    }
    if (!mounted) return;
    await openBookDetail(context, item, entry: BookOpenEntry.shelf);
  }
}
