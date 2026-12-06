import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:fqapp/hiker/haikuo_codec.dart';
import 'package:fqapp/hiker/haikuo_hghubx_client.dart';
import 'package:fqapp/hiker/haikuo_program.dart';
import 'package:fqapp/hiker/haikuo_site_client.dart';
import 'package:fqapp/hiker/haikuo_store.dart';

/// 海阔原生化（凡人批）验收：
/// - 零回落普查：逐形态（JS 驱动/JS 驱动带筛选/pages 小程序型/
///   声明式选择器链/link/HGhubX）断言工厂都建得出壳原生客户端、
///   五面（分类/列表/搜索/详情/播放）都可达——任何一面不许再
///   回落规则运行页（选站路径源码级锁定见最后一组）。
/// - 筛选数据驱动：筛选组随规则声明变、选择回灌 MY_URL 分段
///   与 fyarea 等全局、列表随选择真变，用例锁死。
///
/// 求值走注入的假桥（按脚本标记回放罐头信封，不真连网）；
/// 垫片 JS 本体的真跑验证（$.require 本地模块/声明式/RSA）
/// 另有 Node 侧验证记录在案（报告），本文件只锁 Dart 侧契约。
class FakeHkEval {
  final List<String> scripts = [];
  String lastMyUrl = '';

  String _envelope({dynamic items, String? lazy}) => jsonEncode({
    '__hkEnvelope': 1,
    'vars': <String, dynamic>{},
    if (items != null) 'items': items,
    if (lazy != null) 'lazy': lazy,
  });

  String _extractMyUrl(String script) {
    final match = RegExp(
      r'var MY_URL = ("(?:[^"\\]|\\.)*");',
    ).firstMatch(script);
    if (match == null) return '';
    return jsonDecode(match.group(1)!) as String;
  }

  /// 本次求值的「主脚本区」：组装脚本里 MY_RULE 是整份规则
  /// JSON（含全部面的脚本原文），按标记路由必须只看主脚本区
  /// （fyclass 全局行之后），否则各面标记互相串扰。
  String _active(String script) {
    final idx = script.indexOf('var fyclass');
    return idx < 0 ? script : script.substring(idx);
  }

  Future<String> call(String script) async {
    scripts.add(script);
    lastMyUrl = _extractMyUrl(script);
    final active = _active(script);
    // lazy 形态（组装脚本的 lazy 记账段）。
    if (script.contains('var __HK_LAZY_SET = false;')) {
      return _envelope(lazy: 'https://cdn.example.com/play/lazy-1.m3u8');
    }
    // HGhubX 驱动（fn.apply 调用段）：按方法名回放。
    if (script.contains('fn.apply(null,')) {
      if (script.contains('"detail"')) {
        return _envelope(
          items: {
            'title': 'HG作品一',
            'cover': 'https://hg.example.com/c1.jpg',
            'synopsis': 'HG简介',
            'episodes': [
              {'name': '第1集', 'url': 'ep-1'},
              {'name': '第2集', 'url': 'https://cdn.example.com/hg/ep2.m3u8'},
            ],
          },
        );
      }
      if (script.contains('"playback"')) {
        return _envelope(
          items: {
            'video_url': 'https://cdn.example.com/hg/ep1.m3u8',
            'streams': [
              {'name': '备用', 'url': 'https://cdn.example.com/hg/ep1-bak.m3u8'},
            ],
          },
        );
      }
      if (script.contains('"search"')) {
        return _envelope(
          items: [
            {'id': 'hg-3', 'title': 'HG搜索结果'},
          ],
        );
      }
      if (script.contains('"categories"')) {
        return _envelope(
          items: [
            {'id': 'movie', 'name': '电影'},
            {'id': 'tv', 'name': '剧集'},
          ],
        );
      }
      if (script.contains('"category"')) {
        return _envelope(
          items: [
            {'id': 'hg-2', 'title': 'HG作品二'},
          ],
        );
      }
      return _envelope(
        items: [
          {'id': 'hg-1', 'title': 'HG作品一'},
        ],
      );
    }
    // 小汤圆（三期）/红果（二期）JS 标记。
    if (active.contains('HK3_CATALOG') || active.contains('HKFIX_CATALOG')) {
      final seg = lastMyUrl.split('##');
      String at(int i) => seg.length > i ? seg[i] : '';
      return _envelope(
        items: [
          {
            'title': '剧|${at(1)}|${at(3)}|${at(4)}|${at(5)}',
            'pic': 'https://img.example.com/p.jpg',
            'desc': '备注',
            'url': 'https://api.example.com/detail/1',
            'col_type': 'movie_3',
          },
        ],
      );
    }
    if (active.contains('HK3_DETAIL') || active.contains('HKFIX_DETAIL')) {
      return _envelope(
        items: [
          {
            'title': '详情剧名',
            'pic': 'https://img.example.com/big.jpg',
            'desc': '详情备注',
            'url': lastMyUrl,
            'col_type': 'movie_1_vertical_pic_blur',
          },
          {'title': '这是简介正文', 'col_type': 'rich_text'},
          {'title': '播放线路：主线', 'col_type': 'text_1'},
          {
            'title': '第1集',
            'url': 'https://cdn.example.com/play/1.m3u8',
            'col_type': 'text_2',
          },
          {
            'title': '第2集',
            'url': 'https://api.example.com/play/2@lazyRule=.js:return input;',
            'col_type': 'text_2',
          },
        ],
      );
    }
    if (active.contains('HK3_SEARCH') || active.contains('HKFIX_SEARCH')) {
      return _envelope(
        items: [
          {
            'title': '搜索命中',
            'pic': '',
            'desc': '',
            'url': 'https://api.example.com/detail/9',
            'col_type': 'movie_3',
          },
        ],
      );
    }
    // pages 小程序型委托（入口页模块的面方法调用）。
    if (active.contains('m.home()')) {
      return _envelope(
        items: [
          {
            'title': '小程序剧一',
            'pic': 'https://mini.example.com/c.jpg',
            'desc': '',
            'url': 'https://mini.example.com/detail/1',
            'col_type': 'movie_3',
          },
        ],
      );
    }
    if (active.contains('m.search()')) {
      return _envelope(
        items: [
          {
            'title': '小程序搜索命中',
            'pic': '',
            'desc': '',
            'url': 'https://mini.example.com/detail/2',
            'col_type': 'movie_3',
          },
        ],
      );
    }
    if (active.contains('m.detail()')) {
      return _envelope(
        items: [
          {
            'title': '小程序剧一',
            'pic': 'https://mini.example.com/c.jpg',
            'desc': '小程序简介',
            'url': lastMyUrl,
            'col_type': 'movie_3',
          },
          {
            'title': '第1集',
            'url': 'https://cdn.example.com/mini/1.m3u8',
            'col_type': 'text_2',
          },
        ],
      );
    }
    // 声明式形态（驱动行走 __hkEvalDeclarative 求值当前页）。
    if (active.contains('__hkFetchPageHtml(),')) {
      if (active.contains('.play-list')) {
        return _envelope(
          items: [
            {
              'title': '第1集',
              'url': 'https://sel.example.com/play/1.m3u8',
              'col_type': '',
            },
          ],
        );
      }
      return _envelope(
        items: [
          {
            'title': '选择器剧一',
            'pic_url': 'https://sel.example.com/p1.jpg',
            'desc': '备注一',
            'url': 'https://sel.example.com/detail/1',
            'col_type': 'movie_3',
          },
        ],
      );
    }
    return _envelope(items: const []);
  }
}

HaikuoProgram programFromFixture(String file) {
  final text = File('test/fixtures/$file').readAsStringSync();
  final programs = HaikuoCodec.parseText(text, origin: '测试');
  if (programs.isEmpty) throw StateError('夹具 $file 没解出条目');
  return programs.first;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUpAll(() {
    SharedPreferences.setMockInitialValues({});
  });

  group('零回落普查：逐形态五面', () {
    test('小汤圆型（JS 驱动＋筛选＋层级分类）五面全达', () async {
      final program = programFromFixture('hiker_phase3_tangyuan.json');
      final fake = FakeHkEval();
      final client = haikuoClientForProgram(program, evalFn: fake.call);
      expect(client, isA<HaikuoSiteContentClient>());

      final categories = await client.categories();
      expect(categories, hasLength(3));
      expect(categories.first.name, '都市');
      expect(categories.first.parentId, '短剧');
      expect(categories.first.path, '短剧/都市');

      final page = await client.catalog(categories.first.id, 1);
      expect(page.items, hasLength(1));
      expect(page.items.first.title, startsWith('剧|duanju/dushi|'));

      final found = await client.search('汤圆');
      expect(found, hasLength(1));
      expect(found.first.title, '搜索命中');

      final detail = await client.detail(page.items.first.id);
      expect(detail.title, '详情剧名');
      expect(detail.synopsis, '这是简介正文');
      expect(detail.episodes, hasLength(2));

      final direct = await client.playSource(detail.episodes.first);
      expect(direct.url, 'https://cdn.example.com/play/1.m3u8');
      final lazy = await client.playSource(detail.episodes[1]);
      expect(lazy.url, 'https://cdn.example.com/play/lazy-1.m3u8');
    });

    test('红果型（JS 驱动）五面全达', () async {
      final program = programFromFixture('hiker_phase2_hongguo.json');
      final fake = FakeHkEval();
      final client = haikuoClientForProgram(program, evalFn: fake.call);
      final categories = await client.categories();
      expect(categories, isNotEmpty);
      final page = await client.catalog(categories.first.id, 1);
      expect(page.items, hasLength(1));
      final found = await client.search('红果');
      expect(found, hasLength(1));
      final detail = await client.detail(page.items.first.id);
      expect(detail.episodes, hasLength(2));
      final source = await client.playSource(detail.episodes[1]);
      expect(source.url, 'https://cdn.example.com/play/lazy-1.m3u8');
    });

    test('pages 小程序型（无 find_rule、入口页模块）五面全达', () async {
      final program = programFromFixture('hiker_phase3_pages.json');
      final fake = FakeHkEval();
      final client = haikuoClientForProgram(program, evalFn: fake.call);
      // codec 把这类判成 link 型也无妨：客户端按数据形态走
      // pages 面，不许落到 link 的空面处理。
      expect(client, isA<HaikuoSiteContentClient>());
      final page = await client.catalog('', 1);
      expect(page.items, hasLength(1));
      expect(page.items.first.title, '小程序剧一');
      // 入口页经 $.require 本地表委托（组装脚本里带子页表）。
      expect(fake.scripts.last, contains('__HK_MODULES'));
      expect(fake.scripts.last, contains('m.home()'));

      final found = await client.search('小程序');
      expect(found, hasLength(1));
      expect(found.first.title, '小程序搜索命中');

      final detail = await client.detail(page.items.first.id);
      expect(detail.episodes, hasLength(1));
      final source = await client.playSource(detail.episodes.first);
      expect(source.url, 'https://cdn.example.com/mini/1.m3u8');
    });

    test('声明式选择器链型五面全达', () async {
      final program = programFromFixture('hiker_phase3_selector.json');
      final fake = FakeHkEval();
      final client = haikuoClientForProgram(program, evalFn: fake.call);
      final categories = await client.categories();
      expect(categories.map((c) => c.name), ['电影', '电视剧']);

      final page = await client.catalog('movie', 1);
      expect(page.items, hasLength(1));
      expect(page.items.first.title, '选择器剧一');
      // 列表走声明式驱动（不是 JS 主脚本）。
      expect(fake.scripts.last, contains('__hkEvalDeclarative('));

      final found = await client.search('选择器');
      expect(found, hasLength(1));

      final detail = await client.detail(page.items.first.id);
      expect(detail.episodes, hasLength(1));
      final source = await client.playSource(detail.episodes.first);
      expect(source.url, 'https://sel.example.com/play/1.m3u8');
    });

    test('link 型：面在、如实降级，不回落运行页', () async {
      final program = programFromFixture('hiker_phase3_link.json');
      expect(program.kind, HaikuoKind.link);
      final fake = FakeHkEval();
      final client = haikuoClientForProgram(program, evalFn: fake.call);
      final categories = await client.categories();
      expect(categories, hasLength(1));
      expect(categories.first.name, '全部');
      final page = await client.catalog('', 1);
      expect(page.items, hasLength(1));
      expect(page.items.first.remark, '链接');
      expect(await client.search('x'), isEmpty);
      // 网页链接不是媒体直链：详情面如实中文报错，不冒充可播。
      await expectLater(
        client.detail(page.items.first.id),
        throwsA(
          isA<StateError>().having(
            (e) => e.message,
            'message',
            contains('链接条目'),
          ),
        ),
      );
      expect(
        haikuoCapabilityNotes(program).join(),
        contains('link 形态'),
      );
    });

    test('HGhubX 型五面全达（codec 合成＋协议客户端）', () async {
      final program = programFromFixture('hiker_hghubx_sample.json');
      expect(program.ruleType, 'hghubX');
      expect(program.name, 'HG仓·原生化夹具');
      final fake = FakeHkEval();
      final client = haikuoClientForProgram(program, evalFn: fake.call);
      expect(client, isA<HaikuoHghubxClient>());

      final categories = await client.categories();
      expect(categories.map((c) => c.name), ['电影', '剧集']);
      final home = await client.catalog('', 1);
      expect(home.items.first.title, 'HG作品一');
      final byCategory = await client.catalog('movie', 1);
      expect(byCategory.items.first.title, 'HG作品二');
      final found = await client.search('HG');
      expect(found.first.title, 'HG搜索结果');

      final detail = await client.detail('hg-1');
      expect(detail.title, 'HG作品一');
      expect(detail.episodes, hasLength(2));
      // 不透明 id 集走 playback 方法解析出主线＋备用线。
      final source = await client.playSource(detail.episodes.first);
      expect(source.url, 'https://cdn.example.com/hg/ep1.m3u8');
      expect(source.variants, hasLength(1));
      expect(source.variants.first.name, '备用');
      // 直链集不经解析直接播。
      final direct = await client.playSource(detail.episodes[1]);
      expect(direct.url, 'https://cdn.example.com/hg/ep2.m3u8');
    });

    test('工厂普查：在库海阔站逐个都建得出原生客户端', () async {
      final rootDir = await Directory.systemTemp.createTemp('hk_native_');
      addTearDown(() => rootDir.delete(recursive: true));
      final store = HaikuoStore(rootOverride: rootDir);
      final programs = [
        programFromFixture('hiker_phase3_tangyuan.json'),
        programFromFixture('hiker_phase3_pages.json'),
        programFromFixture('hiker_phase3_selector.json'),
        programFromFixture('hiker_phase3_link.json'),
        programFromFixture('hiker_phase2_hongguo.json'),
        programFromFixture('hiker_hghubx_sample.json'),
      ];
      await store.addAll(programs, origin: '测试');
      for (final program in programs) {
        final byId = await haikuoClientForProgramId(store, program.id);
        expect(byId, isNotNull, reason: '${program.name} 工厂应建得出客户端');
      }
      expect(await haikuoClientForProgramId(store, 'not-exist'), isNull);
    });
  });

  group('筛选数据驱动（小汤圆规则）', () {
    test('筛选组随规则声明呈现：地区/年份/排序与选项值全按规则', () async {
      final program = programFromFixture('hiker_phase3_tangyuan.json');
      final client =
          haikuoClientForProgram(program, evalFn: FakeHkEval().call)
              as HaikuoSiteContentClient;
      final groups = client.filterGroups('duanju/dushi');
      expect(groups.map((g) => g.key), ['area', 'year', 'sort']);
      expect(groups.map((g) => g.label), ['地区', '年份', '排序']);
      expect(groups[0].options.map((o) => o.value), [
        '',
        'dalu',
        'gangtai',
        'rihan',
      ]);
      expect(groups[0].options.map((o) => o.name), [
        '全部',
        '大陆',
        '港台',
        '日韩',
      ]);
      expect(groups[2].options.map((o) => o.value), ['', 'new', 'hot']);
    });

    test('没声明筛选的规则不出筛选组（不编造）', () async {
      final program = programFromFixture('hiker_phase2_hongguo.json');
      final client =
          haikuoClientForProgram(program, evalFn: FakeHkEval().call)
              as HaikuoSiteContentClient;
      expect(client.filterGroups(''), isEmpty);
    });

    test('默认目录：排序取声明首值，MY_URL 分段口径锁死', () async {
      final program = programFromFixture('hiker_phase3_tangyuan.json');
      final fake = FakeHkEval();
      final client = haikuoClientForProgram(program, evalFn: fake.call);
      final page = await client.catalog('duanju/dushi', 1);
      expect(fake.lastMyUrl, 'hiker://empty##duanju/dushi##1##new');
      expect(page.items.first.title, '剧|duanju/dushi|new||');
    });

    test('选择回灌：分段与全局同源、列表随选择真变', () async {
      final program = programFromFixture('hiker_phase3_tangyuan.json');
      final fake = FakeHkEval();
      final client =
          haikuoClientForProgram(program, evalFn: fake.call)
              as HaikuoSiteContentClient;
      final before = await client.catalog('duanju/dushi', 1);
      final after = await client.catalogFiltered('duanju/dushi', 1, {
        'area': 'gangtai',
        'year': '2025',
        'sort': 'hot',
      });
      // 分段序：##分类##页##排序##地区##年份，一期口径锁死。
      expect(
        fake.lastMyUrl,
        'hiker://empty##duanju/dushi##1##hot##gangtai##2025',
      );
      // 全局与分段同源（fyarea/fysort/fyyear 进组装脚本）。
      expect(fake.scripts.last, contains('var fyarea = "gangtai";'));
      expect(fake.scripts.last, contains('var fysort = "hot";'));
      expect(fake.scripts.last, contains('var fyyear = "2025";'));
      // 列表真变：回放按 MY_URL 分段出条目，标题随选择变。
      expect(after.items.first.title, '剧|duanju/dushi|hot|gangtai|2025');
      expect(after.items.first.title, isNot(before.items.first.title));
    });
  });

}
