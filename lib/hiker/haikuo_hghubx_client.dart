import 'dart:async';
import 'dart:convert';

import '../services/drama_playback.dart';
import '../services/drama_site_content.dart';
import '../services/drama_sites.dart';
import 'haikuo_js_prelude.dart';
import 'haikuo_program.dart';
import 'haikuo_site_client.dart'
    show HaikuoEvalFn, HaikuoSiteContentClient, HaikuoVarsStore;

/// HGhubX 形态的壳原生客户端：包体是 `{manifest, code}`，code
/// 是一支 host 协议脚本（`module.exports` 挂方法集、经
/// `host.fetch/storage/auth` 用宿主能力）。本客户端在壳内
/// QuickJS 垫片上补一个 `host` 垫片对象，把五面方法映射到
/// 壳的 [DramaSiteContentClient]，与其他海阔形态共用同一套
/// 分类/详情/播放面——不回落运行页。
///
/// 已知降级（如实记录，不冒充）：
/// - 封面 aes-128-cbc 解密要图片通道钩子，壳内未接：规则回的
///   加密封面地址可能显示不出，其余面可用；
/// - host.auth 未接登录：令牌回空串，需登录的规则只能用
///   公开面；
/// - 方法若返回 Promise（异步写法），壳内同步桥等不到结果，
///   该面会报「没有返回数据」；同步写法不受影响。
class HaikuoHghubxClient extends DramaSiteContentClient {
  HaikuoHghubxClient({
    required this.program,
    this.varsStore = const HaikuoVarsStore(),
    HaikuoEvalFn? evalFn,
  }) : _evalFn = evalFn ?? HaikuoSiteContentClient.defaultEval;

  final HaikuoProgram program;
  final HaikuoVarsStore varsStore;
  final HaikuoEvalFn _evalFn;

  /// host 垫片：fetch 同步取页（回 String 对象挂 status/body/
  /// text 三种读法，规则按哪种读都行）、storage 走变量仓、
  /// auth 令牌回空（未接登录，如实降级）。
  static const _hostPrelude = r'''
var host = {
  fetch: function (url, options) {
    var body = '';
    var status = 200;
    try { body = request(url, options || {}); } catch (e) { status = 0; body = ''; }
    var result = new String(body == null ? '' : String(body));
    result.status = status;
    result.body = result.toString();
    result.text = result.body;
    result.data = result.body;
    return result;
  },
  storage: {
    get: function (key) { var v = getItem(key); return v === null ? '' : v; },
    set: function (key, value) { setItem(key, value); },
    remove: function (key) { setItem(key, ''); }
  },
  auth: { token: '', getToken: function () { return ''; } },
  toast: function (text) { toast(text); },
  log: function () { try { log.apply(null, arguments); } catch (e) {} }
};
''';

  String get _code {
    final raw = program.rawJson.trim();
    if (raw.startsWith('{')) {
      try {
        final decoded = jsonDecode(raw);
        if (decoded is Map && decoded['code'] is String) {
          return decoded['code'] as String;
        }
      } catch (_) {
        // 落到 script 字段。
      }
    }
    return program.script;
  }

  /// 调一个 HGhubX 方法：组装「host 垫片＋规则 code＋驱动调用」
  /// 一支脚本，驱动把返回值经 setResult 进信封，拆封回原值。
  Future<dynamic> _invoke(
    String op,
    List<String> methodNames,
    List<dynamic> args,
  ) async {
    final vars = await varsStore.load(program.id);
    final driver =
        '''
;(function () {
  var names = ${jsonEncode(methodNames)};
  var fn = null;
  for (var i = 0; i < names.length; i++) {
    var candidate = null;
    if (typeof module !== 'undefined' && module.exports) candidate = module.exports[names[i]];
    if (typeof candidate !== 'function') {
      try { candidate = globalThis[names[i]]; } catch (e) { candidate = null; }
    }
    if (typeof candidate === 'function') { fn = candidate; break; }
  }
  if (typeof fn !== 'function') {
    throw new Error('「${program.name}」缺少 $op 方法');
  }
  var result = fn.apply(null, ${jsonEncode(args)});
  if (result && typeof result.then === 'function') {
    throw new Error('「${program.name}」的 $op 是异步写法，壳内暂不支持');
  }
  setResult(result === undefined ? null : result);
})();''';
    final assembled = buildHaikuoEvalScript(
      cryptoFactorySource: haikuoCryptoFactorySource(),
      vars: vars,
      myUrl: '',
      page: 1,
      cls: '',
      rule: const {},
      mainScript: '$_hostPrelude\n${stripHaikuoJsPrefix(_code)}\n$driver',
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
    final nextVars = map['vars'];
    if (nextVars is Map) {
      unawaited(varsStore.save(program.id, nextVars.cast<String, dynamic>()));
    }
    return map['items'];
  }

  List<DramaSiteItem> _itemsOf(dynamic value) {
    if (value is! List) return const [];
    final items = <DramaSiteItem>[];
    for (final raw in value) {
      if (raw is! Map) continue;
      final map = raw.cast<String, dynamic>();
      final title = (map['title'] ?? map['name'] ?? '').toString().trim();
      final id = (map['id'] ?? map['url'] ?? map['vod_id'] ?? '')
          .toString()
          .trim();
      if (title.isEmpty && id.isEmpty) continue;
      items.add(
        DramaSiteItem(
          id: id.isEmpty ? title : id,
          title: title.isEmpty ? id : title,
          cover: (map['cover'] ?? map['pic'] ?? map['pic_url'] ?? '')
              .toString()
              .trim(),
          remark: (map['remark'] ?? map['desc'] ?? map['remarks'] ?? '')
              .toString()
              .trim(),
        ),
      );
    }
    return items;
  }

  @override
  Future<List<DramaSiteCategory>> categories() async {
    try {
      final value = await _invoke('取分类', const [
        'categories',
        'category',
        'tags',
      ], const []);
      if (value is List) {
        final categories = <DramaSiteCategory>[];
        for (final raw in value) {
          if (raw is Map) {
            final map = raw.cast<String, dynamic>();
            final name = (map['name'] ?? map['title'] ?? '').toString().trim();
            final id = (map['id'] ?? map['value'] ?? name).toString().trim();
            if (name.isNotEmpty) categories.add(DramaSiteCategory(id, name));
          } else if (raw != null && raw.toString().trim().isNotEmpty) {
            final name = raw.toString().trim();
            categories.add(DramaSiteCategory(name, name));
          }
        }
        if (categories.isNotEmpty) return categories;
      }
    } catch (_) {
      // 没有分类方法的规则给「全部」一档，目录走 home 面。
    }
    return const [DramaSiteCategory('', '全部')];
  }

  @override
  Future<DramaSiteCatalogPage> catalog(String categoryId, int page) async {
    final value = categoryId.isEmpty
        ? await _invoke('加载列表', const ['home', 'index', 'main'], [page])
        : await _invoke('加载列表', const [
            'category',
            'catalog',
            'home',
          ], [categoryId, page]);
    final items = _itemsOf(value);
    return DramaSiteCatalogPage(items: items, hasMore: items.isNotEmpty);
  }

  @override
  Future<List<DramaSiteItem>> search(String keyword) async {
    final value = await _invoke('搜索', const ['search'], [keyword, 1]);
    return _itemsOf(value);
  }

  @override
  Future<DramaSiteDetail> detail(String seriesId) async {
    final value = await _invoke('加载详情', const [
      'detail',
      'getDetail',
      'info',
    ], [seriesId]);
    if (value is! Map) {
      throw StateError('「${program.name}」详情没有取到内容（地址：$seriesId）');
    }
    final map = value.cast<String, dynamic>();
    final title = (map['title'] ?? map['name'] ?? program.name)
        .toString()
        .trim();
    final cover = (map['cover'] ?? map['pic'] ?? map['pic_url'] ?? '')
        .toString()
        .trim();
    final synopsis = (map['synopsis'] ?? map['desc'] ?? map['content'] ?? '')
        .toString()
        .trim();
    final episodes = <DramaSiteEpisode>[];
    final rawEpisodes = map['episodes'] ?? map['episodes_list'] ?? map['urls'];
    if (rawEpisodes is List) {
      for (final raw in rawEpisodes) {
        if (raw is Map) {
          final ep = raw.cast<String, dynamic>();
          final playId = (ep['url'] ?? ep['id'] ?? ep['playId'] ?? '')
              .toString()
              .trim();
          if (playId.isEmpty) continue;
          final name = (ep['name'] ?? ep['title'] ?? '').toString().trim();
          episodes.add(
            DramaSiteEpisode(
              videoId: playId,
              title: name.isEmpty ? '播放' : name,
              seriesId: seriesId,
            ),
          );
        } else if (raw != null && raw.toString().trim().isNotEmpty) {
          episodes.add(
            DramaSiteEpisode(
              videoId: raw.toString().trim(),
              title: '第${episodes.length + 1}集',
              seriesId: seriesId,
            ),
          );
        }
      }
    }
    if (episodes.isEmpty) {
      final direct = (map['url'] ?? map['play_url'] ?? '').toString().trim();
      if (direct.isNotEmpty) {
        episodes.add(
          DramaSiteEpisode(videoId: direct, title: '播放', seriesId: seriesId),
        );
      }
    }
    if (episodes.isEmpty && synopsis.isEmpty && title == program.name) {
      throw StateError('「${program.name}」详情没有取到内容（地址：$seriesId）');
    }
    return DramaSiteDetail(
      id: seriesId,
      title: title.isEmpty ? program.name : title,
      cover: cover,
      synopsis: synopsis,
      episodes: episodes,
    );
  }

  @override
  Future<DramaPlaySource> playSource(DramaSiteEpisode episode) async {
    final raw = episode.videoId.trim();
    if (raw.isEmpty) {
      throw StateError('「${program.name}」这一集没有播放地址');
    }
    final lower = raw.toLowerCase();
    if (lower.startsWith('http://') ||
        lower.startsWith('https://') ||
        lower.startsWith('magnet:')) {
      return DramaPlaySource(url: raw);
    }
    final value = await _invoke('解析播放', const [
      'playback',
      'play',
      'getPlay',
    ], [raw]);
    if (value is String && value.trim().isNotEmpty) {
      return DramaPlaySource(url: value.trim());
    }
    if (value is Map) {
      final map = value.cast<String, dynamic>();
      final url = (map['video_url'] ?? map['url'] ?? '').toString().trim();
      if (url.isNotEmpty) {
        final variants = <DramaPlayVariant>[];
        final streams = map['streams'];
        if (streams is List) {
          for (final rawStream in streams) {
            if (rawStream is! Map) continue;
            final stream = rawStream.cast<String, dynamic>();
            final streamUrl = (stream['url'] ?? '').toString().trim();
            if (streamUrl.isEmpty || streamUrl == url) continue;
            variants.add(
              DramaPlayVariant(
                name: (stream['name'] ?? stream['quality'] ?? '线路')
                    .toString()
                    .trim(),
                url: streamUrl,
              ),
            );
          }
        }
        final headers = <String, String>{};
        final rawHeaders = map['headers'];
        if (rawHeaders is Map) {
          rawHeaders.forEach((key, value) {
            headers[key.toString()] = value.toString();
          });
        }
        return DramaPlaySource(url: url, variants: variants, headers: headers);
      }
    }
    throw StateError('「${program.name}」播放解析没有返回地址');
  }
}
