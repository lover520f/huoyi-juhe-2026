import 'dart:async';
import 'dart:convert';

import 'package:shared_preferences/shared_preferences.dart';

import '../services/drama_playback.dart';
import '../services/drama_site_content.dart';
import '../services/drama_sites.dart';
import '../services/js_bridge.dart';
import 'haikuo_hghubx_client.dart';
import 'haikuo_js_prelude.dart';
import 'haikuo_program.dart';
import 'haikuo_store.dart';

/// 海阔原生化（壳内一体化）：把海阔规则翻译成壳原生站点的
/// [DramaSiteContentClient]——分类/列表/搜索走规则脚本（壳内
/// QuickJS 垫片直跑），详情进壳的标准详情页，起播解析
/// lazyRule 后交给壳播放器。选站路径不再开规则自带运行页。
///
/// 凡人批口径（对番茄二期的三点扩容）：
/// - **零回落**：番茄二期有探针把 link 型/pages 型/子页框架/
///   选择器链等形态挡回运行页；本批按用户定版删掉整站回落——
///   工厂对任何在库海阔站都建客户端，各形态的适配在垫片与
///   本客户端里扩容（JS 驱动/模块式/pages 委托/声明式/link/
///   HGhubX），单项能力降级只作记录（[haikuoCapabilityNotes]），
///   不作门。
/// - **筛选数据驱动**：规则的 area/year/sort 三对声明进壳面
///   筛选行（[SiteFilterCapable]），选择回灌 MY_URL 分段与
///   fyarea/fyyear/fysort 全局，列表随选择真变。
/// - **声明式**：非 JS 形态的 find_rule/搜索/详情脚本走垫片
///   的选择器链求值（一期 evalDeclarative 镜像子集），不再
///   整面判死。

typedef HaikuoEvalFn = Future<String> Function(String script);

/// 从规则 JSON 里解出壳面要用的字段（一期规则格式）。
class HaikuoRuleData {
  const HaikuoRuleData({
    required this.title,
    required this.host,
    required this.url,
    required this.searchUrl,
    required this.categories,
    required this.homeRule,
    required this.findRule,
    required this.searchFindRule,
    required this.detailFindRule,
    required this.sdetailFindRule,
    required this.detailColType,
    required this.preRule,
    required this.filterGroups,
    required this.modules,
    required this.entryPagePath,
  });

  final String title;
  final String host;
  final String url;
  final String searchUrl;
  final List<DramaSiteCategory> categories;
  final String homeRule;
  final String findRule;
  final String searchFindRule;

  /// detail_find_rule（详情脚本）与 sdetail_find_rule（二级
  /// 详情脚本）是两个字段，详情面按「JS 形态优先、detail 在
  /// 前」的候选序选（见客户端 _detailScript）。
  final String detailFindRule;
  final String sdetailFindRule;
  final String detailColType;

  /// 规则的 preRule（公共前置脚本），每次求值先跑。
  final String preRule;

  /// 规则声明的筛选组（地区/年份/排序），呈现与回灌都由它
  /// 驱动；没有声明就没有筛选行，不编造。
  final List<SiteFilterGroup> filterGroups;

  /// 规则自带子页表（pages 框架）：path → 已剥 `js:` 的源码。
  /// `$.require('path')` 在垫片里先查这张表。
  final Map<String, String> modules;

  /// pages 小程序型的入口页 path：url 是 `hiker://page/<path>`
  /// 且该页在子页表里时取它，否则取子页表第一页；无子页时
  /// 为空串。
  final String entryPagePath;

  /// 从已导入的海阔站解规则；解不出（纯脚本站等）回 null——
  /// 调用方按「脚本即 find_rule」兜底。
  static HaikuoRuleData? tryParse(HaikuoProgram program) {
    Map<String, dynamic>? map;
    final raw = program.rawJson.trim();
    if (raw.startsWith('{')) {
      try {
        final decoded = jsonDecode(raw);
        if (decoded is Map) map = decoded.cast<String, dynamic>();
      } catch (_) {
        map = null;
      }
    }
    if (map == null && program.kind != HaikuoKind.rule) return null;
    map ??= const {};
    String field(String key) => (map![key] ?? '').toString().trim();

    final categories = <DramaSiteCategory>[];
    final classNames = field('class_name').split('&');
    final classUrls = field('class_url').split('&');
    for (var i = 0; i < classNames.length; i++) {
      final name = classNames[i].trim();
      final value = i < classUrls.length ? classUrls[i].trim() : '';
      if (name.isEmpty && value.isEmpty) continue;
      // 「父/子」路径式分类声明映射成层级分类（parentId/path），
      // 与壳分类的层级口径一致；平铺声明就是平铺，不编造层级。
      if (name.contains('/')) {
        final parts = name
            .split('/')
            .map((part) => part.trim())
            .where((part) => part.isNotEmpty)
            .toList();
        if (parts.length >= 2) {
          categories.add(
            DramaSiteCategory(
              value.isEmpty ? name : value,
              parts.last,
              parentId: parts.sublist(0, parts.length - 1).join('/'),
              path: parts.join('/'),
            ),
          );
          continue;
        }
      }
      categories.add(
        DramaSiteCategory(value.isEmpty ? name : value, name.isEmpty ? value : name),
      );
    }

    final filterGroups = <SiteFilterGroup>[];
    void addFilterGroup(String key, String label) {
      final names = field('${key}_name').split('&');
      final values = field('${key}_url').split('&');
      final options = <SiteFilterOption>[const SiteFilterOption('全部', '')];
      var any = false;
      for (var i = 0; i < names.length; i++) {
        final name = names[i].trim();
        final value = i < values.length ? values[i].trim() : '';
        if (name.isEmpty && value.isEmpty) continue;
        if (value.isEmpty && name == '全部') continue;
        options.add(SiteFilterOption(name.isEmpty ? value : name, value));
        any = true;
      }
      if (any) filterGroups.add(SiteFilterGroup(key, label, options));
    }

    addFilterGroup('area', '地区');
    addFilterGroup('year', '年份');
    addFilterGroup('sort', '排序');

    // pages 框架子页表：pages 可能是 JSON 字符串或数组两种
    // 写法（一期 resolvePage 同口径），每页取 path＋rule。
    final modules = <String, String>{};
    dynamic pagesRaw = map['pages'];
    if (pagesRaw is String && pagesRaw.trim().startsWith('[')) {
      try {
        pagesRaw = jsonDecode(pagesRaw);
      } catch (_) {
        pagesRaw = null;
      }
    }
    if (pagesRaw is List) {
      for (final entry in pagesRaw) {
        if (entry is! Map) continue;
        final path = (entry['path'] ?? '').toString().trim();
        if (path.isEmpty) continue;
        final ruleText = stripHaikuoJsPrefix((entry['rule'] ?? '').toString());
        if (ruleText.isNotEmpty) modules[path] = ruleText;
      }
    }

    var entryPagePath = '';
    const pagePrefix = 'hiker://page/';
    final ruleUrl = field('url');
    if (ruleUrl.startsWith(pagePrefix) &&
        modules.containsKey(ruleUrl.substring(pagePrefix.length))) {
      entryPagePath = ruleUrl.substring(pagePrefix.length);
    } else if (modules.isNotEmpty) {
      entryPagePath = modules.keys.first;
    }

    return HaikuoRuleData(
      title: field('title').isEmpty ? program.name : field('title'),
      host: field('host'),
      url: ruleUrl,
      searchUrl: field('search_url'),
      categories: categories,
      homeRule: field('home_rule'),
      findRule: field('find_rule'),
      searchFindRule: field('searchFind').isNotEmpty
          ? field('searchFind')
          : field('searchFind_rule'),
      detailFindRule: field('detail_find_rule'),
      sdetailFindRule: field('sdetail_find_rule'),
      detailColType: field('col_type'),
      preRule: field('preRule'),
      filterGroups: filterGroups,
      modules: modules,
      entryPagePath: entryPagePath,
    );
  }
}

/// 规则变量的持久化（getVar/putVar/getItem/setItem）：按站存
/// 一份 JSON 进 SharedPreferences，键 `hiker_vars_<站id>`。
class HaikuoVarsStore {
  const HaikuoVarsStore();

  String _key(String programId) => 'hiker_vars_$programId';

  Future<Map<String, dynamic>> load(String programId) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final raw = prefs.getString(_key(programId));
      if (raw == null || raw.isEmpty) return {};
      final decoded = jsonDecode(raw);
      if (decoded is Map) return decoded.cast<String, dynamic>();
    } catch (_) {
      // 存量损坏按空仓处理，不挡规则求值。
    }
    return {};
  }

  Future<void> save(String programId, Map<String, dynamic> vars) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(_key(programId), jsonEncode(vars));
    } catch (_) {
      // 落盘失败不挡本次求值结果（进程内缓存还在）。
    }
  }
}

/// 同一进程里多个客户端实例（站名解析、详情页等各持一份）
/// 共享变量缓存：规则在列表面 putVar 的值，详情面要能读到。
final Map<String, Map<String, dynamic>> _haikuoVarsCache = {};

/// 拼规则目录地址（一期 MY_URL 分段口径）：模板型地址（含
/// fypage/fyclass 占位）原样用，垫片 fetch 时代入；分段型
/// 地址（无占位符）按 `##分类##页##排序##地区##年份` 依次
/// 挂段——非空才挂、顺序固定（一期 reloadHome 同口径）。
String haikuoCatalogUrl({
  required String template,
  required String cls,
  required int page,
  String sort = '',
  String area = '',
  String year = '',
}) {
  var base = template.trim();
  // pages 小程序型入口地址就是当前页地址，整址原样作 MY_URL。
  if (base.startsWith('hiker://page/')) return base;
  if (base.startsWith('hiker://')) {
    final rest = base.substring('hiker://'.length);
    final hash = rest.indexOf('#');
    if (hash >= 0) base = rest.substring(0, hash);
    if (base == 'empty') {
      // hiker://empty##https://站/… 是「地址本体嵌在分段里」
      // 的形态：一期 resolveRuleUrl 同口径剥壳取本体。
      final full = template.trim();
      final idx = full.indexOf('##');
      if (idx >= 0 && full.substring(idx + 2).startsWith('http')) {
        return full.substring(idx + 2);
      }
      // 裸 hiker://empty：规则自备接口地址、只借 MY_URL 传
      // 分段（分类/页/筛选），宿主名原样保留、照常挂段。
      base = 'hiker://empty';
    }
  }
  if (base.contains('fypage') ||
      base.contains('fyclass') ||
      base.contains('fyAll')) {
    return base;
  }
  final segments = <String>[base, cls, '$page'];
  if (sort.isNotEmpty || area.isNotEmpty || year.isNotEmpty) {
    segments.add(sort);
    if (area.isNotEmpty || year.isNotEmpty) segments.add(area);
    if (year.isNotEmpty) segments.add(year);
  }
  return segments.join('##');
}

/// 海阔规则 → 壳原生站点客户端。
class HaikuoSiteContentClient extends DramaSiteContentClient
    implements SiteFilterCapable {
  HaikuoSiteContentClient({
    required this.program,
    this.varsStore = const HaikuoVarsStore(),
    HaikuoEvalFn? evalFn,
  }) : _evalFn = evalFn ?? defaultEval,
       rule = HaikuoRuleData.tryParse(program);

  final HaikuoProgram program;
  final HaikuoVarsStore varsStore;
  final HaikuoEvalFn _evalFn;
  final HaikuoRuleData? rule;

  /// 当前筛选选择（组 key → 选项值），由 [catalogFiltered]
  /// 写入、后续目录/搜索共用同一份（一期筛选是站级状态）。
  final Map<String, String> _filters = {};

  /// 默认求值器：走安卓 QuickJS 桥（[JsBridge.evalRaw]），
  /// 返回值归一成信封 JSON 文本。HGhubX 客户端共用同一份。
  static Future<String> defaultEval(String script) async {
    final value = await JsBridge.evalRaw(script);
    if (value == null) return '';
    if (value is String) return value;
    if (value is Map || value is List) return jsonEncode(value);
    return value.toString();
  }

  /// pages 小程序型：没有 find_rule、靠 pages 入口页模块出
  /// 五面（codec 会把这类条目判成 link 型，这里按数据形态
  /// 纠正——有子页表且入口页在表里就不算链接站）。
  bool get _isPagesForm =>
      _findRule.trim().isEmpty &&
      (rule?.modules.isNotEmpty ?? false) &&
      (rule?.entryPagePath.isNotEmpty ?? false);

  bool get _isLink =>
      !_isPagesForm &&
      program.kind == HaikuoKind.link &&
      _findRule.trim().isEmpty;

  String get _findRule =>
      rule?.findRule.isNotEmpty == true ? rule!.findRule : program.script;

  String get _searchFindRule {
    final fromRule = rule?.searchFindRule ?? '';
    if (fromRule.isNotEmpty) return fromRule;
    return _findRule;
  }

  String get _homeRule => rule?.homeRule ?? '';

  Map<String, dynamic> _ruleJsonForScript() {
    final raw = program.rawJson.trim();
    if (raw.startsWith('{')) {
      try {
        final decoded = jsonDecode(raw);
        if (decoded is Map) return decoded.cast<String, dynamic>();
      } catch (_) {
        // 落到合成表。
      }
    }
    return {
      'title': program.name,
      'host': rule?.host ?? '',
      'url': rule?.url ?? '',
    };
  }

  /// 模块形态脚本的入口候选（按面给）：一期运行时 runSource
  /// 的派发同形态——脚本定义了入口函数时驱动在主脚本后调它。
  static const _catalogEntries = ['home', 'main', 'init', 'category'];
  static const _searchEntries = ['search', 'main'];
  static const _detailEntries = ['detail', 'main'];

  /// pages 小程序型的入口页脚本：入口页是模块（写了
  /// `$.exports`）时经 `$.require` 取对应面方法跑；是纯脚本
  /// 页时整页直跑（与番茄 native3 的入口页口径一致）。
  String _entryScript(String method) {
    final path = rule?.entryPagePath ?? '';
    final code = rule?.modules[path] ?? '';
    if (code.contains(r'$.exports')) {
      return '(function(){ var m = \$.require(${jsonEncode(path)}); '
          'if (m && typeof m.$method === "function") { m.$method(); } '
          'else { setResult([]); } })()';
    }
    return code;
  }

  /// 详情脚本选择：候选序 detail_find_rule → sdetail_find_rule
  /// → find_rule，JS 形态优先；没有 JS 候选时用第一条非 `*`
  /// 的选择器链走声明式；都没有才用列表脚本以详情地址重跑
  /// （一期运行时对无二级脚本的规则同此形态）。
  String _detailScript() {
    final candidates = [
      rule?.detailFindRule ?? '',
      rule?.sdetailFindRule ?? '',
      _findRule,
    ];
    for (final candidate in candidates) {
      if (haikuoIsJsScript(candidate)) return candidate;
    }
    for (final candidate in candidates) {
      final chain = candidate.trim();
      if (chain.isNotEmpty && chain != '*') return candidate;
    }
    return _findRule;
  }

  /// 排序缺省（一期运行时口径）：规则声明了排序组时，当前没
  /// 选择就取声明的第一个值——分段 MY_URL 的排序段恒有值。
  void _ensureSortDefault() {
    if (_filters.containsKey('sort')) return;
    for (final group in rule?.filterGroups ?? const <SiteFilterGroup>[]) {
      if (group.key != 'sort') continue;
      for (final option in group.options) {
        if (option.value.isNotEmpty) {
          _filters['sort'] = option.value;
          return;
        }
      }
    }
  }

  /// 跑一支规则脚本并拆信封：回条目列表，并把信封里的变量
  /// 落盘。
  Future<List<dynamic>> _runScript({
    required String op,
    required String script,
    required String myUrl,
    required int page,
    required String cls,
    String keyword = '',
    List<String> entryPoints = const [],
  }) async {
    final vars =
        _haikuoVarsCache[program.id] ?? await varsStore.load(program.id);
    _haikuoVarsCache[program.id] = vars;
    final r = rule;
    final isJs = haikuoIsJsScript(script);
    final isDeclarative = !isJs && haikuoLooksDeclarative(script);
    final assembled = buildHaikuoEvalScript(
      cryptoFactorySource: haikuoCryptoFactorySource(),
      vars: vars,
      myUrl: myUrl,
      page: page,
      cls: cls,
      keyword: keyword,
      rule: _ruleJsonForScript(),
      preRule: r?.preRule ?? '',
      mainScript: isJs ? script : '',
      declarativeRule: isDeclarative ? script.trim() : '',
      area: _filters['area'] ?? '',
      year: _filters['year'] ?? '',
      sort: _filters['sort'] ?? '',
      modules: r?.modules ?? const {},
      entryPoints: entryPoints,
    );
    final raw = await _evalFn(assembled);
    if (raw.isEmpty) {
      throw StateError('「${program.name}」$op没有返回数据');
    }
    dynamic decoded;
    try {
      decoded = jsonDecode(raw);
    } catch (_) {
      throw StateError('「${program.name}」$op返回的数据格式不对');
    }
    if (decoded is! Map) {
      throw StateError('「${program.name}」$op返回的数据格式不对');
    }
    final map = decoded.cast<String, dynamic>();
    _absorbVars(map);
    final items = map['items'];
    if (items is List) return items;
    if (items is Map) return [items];
    return const [];
  }

  void _absorbVars(Map<String, dynamic> envelope) {
    final nextVars = envelope['vars'];
    if (nextVars is Map) {
      final merged = nextVars.cast<String, dynamic>();
      _haikuoVarsCache[program.id] = merged;
      unawaited(varsStore.save(program.id, merged));
    }
  }

  /// 解析 lazyRule：以条目地址为 MY_URL、条目 url 为 input
  /// 跑 lazy 段，结果取信封的 lazy 字段。声明式选择器链形态
  /// 的 lazy（纯链、无 JS）改走垫片的声明式取文本求值。
  Future<String> _runLazy({
    required String code,
    required String input,
    required String base,
  }) async {
    final vars =
        _haikuoVarsCache[program.id] ?? await varsStore.load(program.id);
    _haikuoVarsCache[program.id] = vars;
    final trimmed = code.trim();
    final declarativeText =
        !haikuoIsJsScript(trimmed) &&
        trimmed.contains('&&') &&
        !trimmed.contains('=');
    final assembled = buildHaikuoEvalScript(
      cryptoFactorySource: haikuoCryptoFactorySource(),
      vars: vars,
      myUrl: base,
      page: 1,
      cls: '',
      rule: _ruleJsonForScript(),
      preRule: rule?.preRule ?? '',
      lazyCode: declarativeText
          ? '__hkEvalDeclarativeText(__hkFetchPageHtml(), '
                '${jsonEncode(trimmed)})'
          : trimmed,
      lazyInput: input,
      modules: rule?.modules ?? const {},
    );
    final raw = await _evalFn(assembled);
    if (raw.isEmpty) return '';
    try {
      final decoded = jsonDecode(raw);
      if (decoded is Map) {
        final map = decoded.cast<String, dynamic>();
        _absorbVars(map);
        final lazy = map['lazy'];
        if (lazy != null) return lazy.toString();
      }
    } catch (_) {
      // 信封坏了按无结果处理，调用方给中文报错。
    }
    return '';
  }

  @override
  Future<List<DramaSiteCategory>> categories() async {
    if (_isLink) return const [DramaSiteCategory('', '全部')];
    final fromRule = rule?.categories ?? const <DramaSiteCategory>[];
    if (fromRule.isNotEmpty) return fromRule;
    // 规则没声明分类时跑 home_rule 动态取分类（一期同形态）；
    // home_rule 为空/声明式时没有分类面，给「全部」一档。
    final homeRule = _homeRule;
    if (homeRule.isNotEmpty && haikuoIsJsScript(homeRule)) {
      final base = (rule?.url.isNotEmpty == true
          ? rule!.url
          : (rule?.host ?? ''));
      final items = await _runScript(
        op: '取分类',
        script: homeRule,
        myUrl: base,
        page: 1,
        cls: '',
        entryPoints: _catalogEntries,
      );
      final dynamicCats = <DramaSiteCategory>[];
      for (final item in items) {
        if (item is! Map) continue;
        final map = item.cast<String, dynamic>();
        final colType = (map['col_type'] ?? '').toString();
        if (colType != 'scroll_button' && colType != 'text_3') continue;
        final title = (map['title'] ?? '').toString().trim();
        if (title.isEmpty) continue;
        final extra = map['extra'];
        var clsValue = '';
        if (extra is Map) clsValue = (extra['id'] ?? '').toString();
        final url = (map['url'] ?? '').toString();
        dynamicCats.add(
          DramaSiteCategory(clsValue.isNotEmpty ? clsValue : url, title),
        );
      }
      if (dynamicCats.isNotEmpty) return dynamicCats;
    }
    return const [DramaSiteCategory('', '全部')];
  }

  @override
  List<SiteFilterGroup> filterGroups(String categoryId) =>
      rule?.filterGroups ?? const [];

  @override
  Future<DramaSiteCatalogPage> catalog(String categoryId, int page) =>
      _catalog(categoryId, page, const {});

  @override
  Future<DramaSiteCatalogPage> catalogFiltered(
    String categoryId,
    int page,
    Map<String, String> filters,
  ) => _catalog(categoryId, page, filters);

  Future<DramaSiteCatalogPage> _catalog(
    String categoryId,
    int page,
    Map<String, String> filters,
  ) async {
    if (_isLink) {
      return DramaSiteCatalogPage(
        items: [
          DramaSiteItem(
            id: program.url,
            title: program.name,
            cover: '',
            remark: '链接',
          ),
        ],
        hasMore: false,
      );
    }
    if (filters.isNotEmpty) {
      _filters
        ..removeWhere((key, _) => !filters.containsKey(key))
        ..addAll(filters);
    }
    _ensureSortDefault();
    final template = rule?.url ?? '';
    final myUrl = haikuoCatalogUrl(
      template: template,
      cls: categoryId,
      page: page,
      sort: _filters['sort'] ?? '',
      area: _filters['area'] ?? '',
      year: _filters['year'] ?? '',
    );
    final items = await _runScript(
      op: '加载列表',
      script: _isPagesForm ? _entryScript('home') : _findRule,
      myUrl: myUrl,
      page: page,
      cls: categoryId,
      entryPoints: _catalogEntries,
    );
    final mapped = items
        .whereType<Map>()
        .map((item) => _toSiteItem(item.cast<String, dynamic>()))
        .where((item) => item.title.isNotEmpty || item.id.isNotEmpty)
        .toList();
    return DramaSiteCatalogPage(items: mapped, hasMore: mapped.isNotEmpty);
  }

  @override
  Future<List<DramaSiteItem>> search(String keyword) async {
    if (_isLink) return const [];
    final searchUrl = rule?.searchUrl ?? '';
    if (searchUrl.isEmpty && !_isPagesForm) {
      throw StateError('「${program.name}」没有声明搜索地址，暂时不能搜索');
    }
    _ensureSortDefault();
    final myUrl = haikuoCatalogUrl(
      template: searchUrl.isEmpty ? (rule?.url ?? '') : searchUrl,
      cls: '',
      page: 1,
      sort: _filters['sort'] ?? '',
      area: _filters['area'] ?? '',
      year: _filters['year'] ?? '',
    );
    final searchScript = _searchFindRule;
    final items = await _runScript(
      op: '搜索',
      script: searchScript.trim().isEmpty && _isPagesForm
          ? _entryScript('search')
          : searchScript,
      myUrl: myUrl,
      page: 1,
      cls: '',
      keyword: keyword,
      entryPoints: _searchEntries,
    );
    return items
        .whereType<Map>()
        .map((item) => _toSiteItem(item.cast<String, dynamic>()))
        .where((item) => item.title.isNotEmpty || item.id.isNotEmpty)
        .toList();
  }

  /// 规则条目 → 壳条目：id 就是详情地址（壳详情面按 id 取数）。
  DramaSiteItem _toSiteItem(Map<String, dynamic> item) {
    final title = (item['title'] ?? '').toString().trim();
    final pic = (item['pic_url'] ?? item['img'] ?? item['pic'] ?? '')
        .toString()
        .trim();
    final desc = (item['desc'] ?? '').toString().trim();
    final url = (item['url'] ?? '').toString().trim();
    return DramaSiteItem(
      id: url.isNotEmpty ? url : title,
      title: title,
      cover: pic,
      remark: desc,
    );
  }

  @override
  Future<DramaSiteDetail> detail(String seriesId) async {
    if (_isLink) {
      final url = program.url.trim();
      if (_looksLikeDirectMedia(url)) {
        return DramaSiteDetail(
          id: seriesId,
          title: program.name,
          cover: '',
          episodes: [
            DramaSiteEpisode(videoId: url, title: '播放', seriesId: seriesId),
          ],
        );
      }
      throw StateError('「${program.name}」只是一个链接条目，没有详情数据');
    }
    final items = await _runScript(
      op: '加载详情',
      script: _isPagesForm ? _entryScript('detail') : _detailScript(),
      myUrl: seriesId,
      page: 1,
      cls: '',
      entryPoints: _detailEntries,
    );
    return _detailFromItems(seriesId, items);
  }

  DramaSiteDetail _detailFromItems(String seriesId, List<dynamic> items) {
    var title = program.name;
    var cover = '';
    var synopsis = '';
    final episodes = <DramaSiteEpisode>[];
    final actors = <String>[];
    void addEpisode(String name, String playId) {
      episodes.add(
        DramaSiteEpisode(
          videoId: playId,
          title: name.isEmpty ? '播放' : name,
          seriesId: seriesId,
        ),
      );
    }

    for (final raw in items) {
      if (raw is! Map) continue;
      final item = raw.cast<String, dynamic>();
      final colType = (item['col_type'] ?? '').toString();
      final itemTitle = (item['title'] ?? '').toString().trim();
      final itemUrl = (item['url'] ?? '').toString().trim();
      final itemPic = (item['pic_url'] ?? item['img'] ?? item['pic'] ?? '')
          .toString()
          .trim();
      final itemDesc = (item['desc'] ?? '').toString().trim();
      final itemContent = (item['content'] ?? '').toString().trim();
      switch (colType) {
        case 'movie_3':
        case 'movie_2':
        case 'movie_1':
        case 'movie_1_vertical_pic':
        case 'movie_1_vertical_pic_blur':
        case 'movie_3_marquee':
          if (itemTitle.isNotEmpty) title = itemTitle;
          if (itemPic.isNotEmpty) cover = itemPic;
          if (itemDesc.isNotEmpty) synopsis = itemDesc;
          if (itemContent.isNotEmpty) synopsis = itemContent;
        case 'text_1':
        case 'text_center_1':
          // text_1 带 lazyRule/媒体直链是播放键；带普通地址的
          // 多是「播放线路：X」线路标头（壳详情面无线路分组，
          // 标头不作选集也不作简介）；无地址的作简介文本。
          if (itemUrl.contains('@lazyRule') ||
              _looksLikeDirectMedia(itemUrl)) {
            addEpisode(itemTitle, itemUrl);
          } else if (itemUrl.isEmpty) {
            if (itemContent.isNotEmpty) {
              synopsis = itemContent;
            } else if (itemDesc.isNotEmpty) {
              synopsis = itemDesc;
            } else if (itemTitle.isNotEmpty &&
                !itemTitle.contains('简介') &&
                !itemTitle.contains('播放线路') &&
                itemTitle != title) {
              synopsis = itemTitle;
            }
          }
        case 'rich_text':
          if (itemContent.isNotEmpty) {
            synopsis = itemContent;
          } else if (itemDesc.isNotEmpty) {
            synopsis = itemDesc;
          } else if (itemTitle.isNotEmpty) {
            synopsis = itemTitle;
          }
        case 'avatar':
          if (itemTitle.isNotEmpty) actors.add(itemTitle);
          if (itemUrl.isNotEmpty && itemTitle.isNotEmpty) {
            // 演员条目本身也可点（跳演员作品页）：在壳详情面里
            // 没有演员页落点时不作选集，避免误点进播放。
          }
        case 'icon_small_3':
        case 'icon_small_4':
        case 'icon_2':
        case 'icon_2_round':
        case 'card_pic_1':
        case 'card_pic_2':
        case 'card_pic_2_1':
        case 'card_pic_3':
        case 'scroll_button':
        case 'text_2':
        case 'text_3':
        case 'text_4':
        case 'text_5':
        case 'flex_button':
        case 'x5_webview_single':
        case '':
          if (itemUrl.isNotEmpty &&
              itemTitle.isNotEmpty &&
              !itemUrl.startsWith('hiker://empty')) {
            addEpisode(itemTitle, itemUrl);
          } else if (itemContent.isNotEmpty && synopsis.isEmpty) {
            synopsis = itemContent;
          }
        default:
          if (itemUrl.isNotEmpty &&
              itemTitle.isNotEmpty &&
              !itemUrl.startsWith('hiker://empty')) {
            addEpisode(itemTitle, itemUrl);
          }
      }
    }

    if (episodes.isEmpty && synopsis.trim().isEmpty && title == program.name) {
      throw StateError('「${program.name}」详情没有取到内容（地址：$seriesId）');
    }
    if (episodes.isEmpty) {
      // 有简介没选集时给一个直达集：详情地址本身作播放入口，
      // 起播时再走 lazy/直链判定——标准详情页有按钮可点。
      addEpisode('播放', seriesId);
    }
    return DramaSiteDetail(
      id: seriesId,
      title: title,
      cover: cover,
      synopsis: synopsis,
      extra: {if (actors.isNotEmpty) 'actor': actors.join('、')},
      episodes: episodes,
    );
  }

  @override
  Future<DramaPlaySource> playSource(DramaSiteEpisode episode) async {
    final raw = episode.videoId.trim();
    if (raw.isEmpty) {
      throw StateError('「${program.name}」这一集没有播放地址');
    }
    final payload = await _resolvePlayPayload(raw);
    return _playSourceFromPayload(payload);
  }

  /// 播放地址的 lazy 解析链：lazyRule 段求值、结果再分流
  /// （直链/JSON/嵌套 lazy），最多两跳。
  Future<String> _resolvePlayPayload(String raw) async {
    var current = raw;
    for (var hop = 0; hop < 2; hop++) {
      final lazy = _splitLazyRule(current);
      if (lazy == null) return current;
      final value = await _runLazy(code: lazy.$2, input: lazy.$1, base: lazy.$1);
      if (value.trim().isEmpty) {
        throw StateError('「${program.name}」播放解析没有返回地址');
      }
      current = value.trim();
    }
    if (_splitLazyRule(current) != null) {
      throw StateError('「${program.name}」播放解析层数太多，已停下');
    }
    return current;
  }

  (String, String)? _splitLazyRule(String raw) {
    const marker = '@lazyRule=.js:';
    final idx = raw.indexOf(marker);
    if (idx < 0) return null;
    final base = raw.substring(0, idx).trim();
    final code = raw.substring(idx + marker.length).trim();
    if (code.isEmpty) return null;
    return (base, code);
  }

  DramaPlaySource _playSourceFromPayload(String payload) {
    final text = payload.trim();
    if (text.startsWith('{')) {
      try {
        final decoded = jsonDecode(text);
        if (decoded is Map) {
          final map = decoded.cast<String, dynamic>();
          final url = (map['url'] ?? '').toString().trim();
          if (url.isNotEmpty) {
            final headers = <String, String>{};
            final rawHeaders = map['headers'];
            if (rawHeaders is Map) {
              rawHeaders.forEach((key, value) {
                headers[key.toString()] = value.toString();
              });
            }
            return DramaPlaySource(url: url, headers: headers);
          }
        }
      } catch (_) {
        // 不是 JSON 就按直链走下面的判定。
      }
    }
    if (_looksLikeMediaUrl(text)) {
      return DramaPlaySource(url: text);
    }
    throw StateError(
      '「${program.name}」播放解析结果不是可播放地址：'
      '${text.length > 80 ? '${text.substring(0, 80)}…' : text}',
    );
  }

  static bool _looksLikeMediaUrl(String url) {
    final lower = url.toLowerCase();
    return lower.startsWith('http://') ||
        lower.startsWith('https://') ||
        lower.startsWith('magnet:') ||
        lower.contains('.m3u8') ||
        lower.contains('.mp4');
  }

  /// link 型的详情判定要严：只有带媒体扩展名/磁力的链接才
  /// 算「直链可播」，普通网页链接如实报「没有详情数据」，
  /// 不拿网页地址冒充播放源。
  static bool _looksLikeDirectMedia(String url) {
    final lower = url.toLowerCase();
    return lower.startsWith('magnet:') ||
        lower.contains('.m3u8') ||
        lower.contains('.mp4') ||
        lower.contains('.mp3') ||
        lower.contains('.flv');
  }
}

/// 海阔站 → 壳原生客户端的工厂：**任何在库海阔站都建客户端**
/// （零回落定版：不再有探针把整站挡回运行页）。HGhubX 形态
/// 走它自己的协议客户端，其余走规则客户端。站不存在回 null。
Future<DramaSiteContentClient?> haikuoClientForProgramId(
  HaikuoStore store,
  String programId, {
  HaikuoEvalFn? evalFn,
}) async {
  final programs = await store.list();
  HaikuoProgram? program;
  for (final candidate in programs) {
    if (candidate.id == programId) {
      program = candidate;
      break;
    }
  }
  if (program == null) return null;
  return haikuoClientForProgram(program, evalFn: evalFn);
}

/// 已知 program 直接建客户端（测试与站名解析共用）。
DramaSiteContentClient haikuoClientForProgram(
  HaikuoProgram program, {
  HaikuoEvalFn? evalFn,
}) {
  if (program.ruleType == 'hghubX') {
    return HaikuoHghubxClient(program: program, evalFn: evalFn);
  }
  return HaikuoSiteContentClient(program: program, evalFn: evalFn);
}

/// 形态能力记录（只记录、不作门）：逐形态点名单项降级，供
/// 报告与真机排查用——整站回落已删，这里列的都是「面在、
/// 某项能力打折」的条目。
List<String> haikuoCapabilityNotes(HaikuoProgram program) {
  final notes = <String>[];
  if (program.ruleType == 'hghubX') {
    notes.add(
      'HGhubX 形态：五面走 host 协议客户端；封面解密（aes-128-cbc 图片钩子）未接图片通道，封面可能不显示',
    );
    notes.add('HGhubX 形态：host.auth 登录面未接（令牌回空），需登录的规则只能用公开面');
    return notes;
  }
  final parsed = HaikuoRuleData.tryParse(program);
  final findRule0 = parsed?.findRule.isNotEmpty == true
      ? parsed!.findRule
      : program.script;
  if ((parsed?.modules.isNotEmpty ?? false) && findRule0.trim().isEmpty) {
    notes.add('pages 小程序型：入口页模块摊平为数据面（目录/搜索/详情走模块方法），分类面给「全部」');
    return notes;
  }
  if (program.kind == HaikuoKind.link && findRule0.trim().isEmpty) {
    notes.add('link 形态：只有链接本体，分类给「全部」、搜索为空面，详情仅媒体直链可播');
    return notes;
  }
  final rule = parsed;
  if (rule != null && rule.modules.isNotEmpty) {
    notes.add('pages/子页框架：子页源码已进 \$.require 本地表，委托型 find_rule 可进壳面');
  }
  final findRule = rule?.findRule.isNotEmpty == true
      ? rule!.findRule
      : program.script;
  if (findRule.isNotEmpty && !haikuoIsJsScript(findRule)) {
    if (haikuoLooksDeclarative(findRule)) {
      notes.add('声明式形态：走垫片选择器链子集（列表链＋字段段＋.js: 变换）；一期 DOM 伪类后过滤等边角不在子集内');
    } else {
      notes.add('find_rule 既非 JS 也非声明式链：列表面可能为空，已按原样交给垫片求值');
    }
  }
  if (rule != null && rule.filterGroups.isEmpty) {
    notes.add('规则未声明地区/年份/排序筛选：壳面不显示筛选行（数据驱动，不编造）');
  }
  return notes;
}
