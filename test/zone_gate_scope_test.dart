import 'package:flutter_test/flutter_test.dart';

import 'package:fqapp/pages/video_page.dart';
import 'package:fqapp/services/drama_site_search.dart';
import 'package:fqapp/services/drama_sites.dart';
import 'package:fqapp/services/idj_plugin_store.dart';
import 'package:fqapp/services/source_registry.dart';
import 'package:fqapp/widgets/plugin_zone_view.dart';
import 'package:fqapp/widgets/site_grid_dialog.dart';

/// 分区可见性范围：2026-12-05 修仙体系整套摘除后无任何境界门禁，
/// 内置区、导入区、扩展区的站一律全数可见，分区只按来源归区。
/// 本文件逐条钉死各条可见性路径：①切站弹窗统一表
/// （visibleVideoZoneSites / videoZoneSiteEntries）；②VideoPage
/// 用户网格（visibleVideoPagePlayableSites）；③全局搜索目标；
/// ④扩展区条目。历史背景：此前只有内置区受境界分档控制、其余
/// 路径曾漏挂过滤，本文件的断言由「分档范围」改为「全量直通」。
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  SourceEntry entry({
    required String id,
    required String name,
    required SourceKind kind,
    Map<String, Object?> extra = const {},
  }) {
    return SourceEntry(
      id: id,
      name: name,
      kind: kind,
      address: '$id.addr',
      detail: '',
      extra: extra,
    );
  }

  group('切站弹窗：导入/插件站不受境界控制，内置站仍分档', () {
    // 用户导入的 jar 站，类名归一化后撞第 4 档末尾钉位 javrate。
    final userJarTier4 = entry(
      id: 'jar:user_jar:ZakaJavrate',
      name: '用户导入的 jar 站',
      kind: SourceKind.jarImport,
    );
    // 用户自导站点库行（sqlManaged、无 bundled）：canon 是第 3 档
    // 的 rouvideo，分区归导入区。
    final userLibTier3 = entry(
      id: 'seed_rouvideo',
      name: '用户库里的肉视频站',
      kind: SourceKind.pyImport,
      extra: const {'sqlManaged': true, 'sqlCanon': 'rouvideo'},
    );
    // 插件站行（统一表里 kind=idjPlugin 的行由插件同步产生）。
    final pluginRow = entry(
      id: 'idj:com.idj.ext.demo',
      name: '插件站',
      kind: SourceKind.idjPlugin,
    );
    // 包内打包站点库行：missav——内置区对照组（原钉最高档）。
    final bundledTier4 = entry(
      id: 'seed_missav',
      name: '🔞MissAV',
      kind: SourceKind.pyImport,
      extra: const {'sqlManaged': true, 'sqlCanon': 'missav', 'bundled': true},
    );
    final rows = [userJarTier4, userLibTier3, pluginRow, bundledTier4];

    test('无门禁：导入区/扩展区/打包内置四站全数可见并按来源分区', () {
      final visibleIds = visibleVideoZoneSites(
        rows,
      ).map((site) => site.id).toSet();
      expect(visibleIds.length, 4);
      expect(visibleIds, contains('jar:user_jar:ZakaJavrate'));
      expect(visibleIds, contains('seed_rouvideo'));
      expect(visibleIds, contains('idj:com.idj.ext.demo'));
      expect(visibleIds, contains('seed_missav'));

      final zoned = videoZoneSiteEntries(rows);
      final byId = {for (final e in zoned) e.id: e.zone};
      expect(byId['jar:user_jar:ZakaJavrate'], SiteGridZone.import);
      expect(byId['seed_rouvideo'], SiteGridZone.import);
      expect(byId['idj:com.idj.ext.demo'], SiteGridZone.plugin);
      expect(byId['seed_missav'], SiteGridZone.builtin);
    });
  });

  test('VideoPage 用户网格：撞序表的用户自导站全数可见', () {
    final visible = visibleVideoPagePlayableSites([
      entry(
        id: 'jar:user_jar:ZakaJavrate',
        name: '用户导入的 jar 站',
        kind: SourceKind.jarImport,
      ),
      entry(
        id: 'jar:user_jar:ZakaMjv011',
        name: '用户导入的 jar 站 2',
        kind: SourceKind.jarImport,
      ),
    ]);
    expect(visible.length, 2);
  });

  test('全局搜索：用户导入条目与内置打包行撞序表也可搜', () {
    List<String> targetIdsAt() => globalSearchTargets(
      dramaSiteRows: const <DramaSite>[],
      customEntries: [
        // 用户 py 导入，id 直接用分档第 4 档的种子形态也不许拦。
        entry(id: 'seed_missav', name: '用户导入的同名站', kind: SourceKind.pyImport),
        // 内置打包行（同名对照）：sqlManaged + bundled。
        entry(
          id: 'seed_aiwu',
          name: '打包库爱污站',
          kind: SourceKind.pyImport,
          extra: const {
            'sqlManaged': true,
            'sqlCanon': 'aiwu',
            'bundled': true,
          },
        ),
      ],
      isBuiltinEnabled: (_) => true,
      includeReadingCore: false,
    ).map((t) => t.id).toList();

    expect(targetIdsAt(), contains('seed_missav'));
    expect(targetIdsAt(), contains('seed_aiwu'));
  });

  test('扩展区条目：成人插件也入列', () {
    final manifest = IdjPluginManifest.fromJson({
      'schema': 1,
      'id': 'com.idj.ext.adult',
      'name': '成人插件',
      'version': '1.0.0',
      'entry': 'main.js',
      'type': 'video',
      'adult': true,
      'capabilities': ['home', 'category', 'detail', 'play'],
      'permissions': {
        'http': ['example.com'],
        'media': ['example.com'],
        'cloudflare': false,
        'storage': false,
        'login': false,
      },
    });
    final installed = IdjInstalledPlugin(
      entry: IdjPluginIndexEntry(
        pluginId: 'com.idj.ext.adult',
        name: '成人插件',
        version: '1.0.0',
        type: 'video',
        adult: true,
        enabled: true,
        origin: 'import',
        fileHash: '',
        siteKey: 'idj:com.idj.ext.adult',
        installedAt: 0,
      ),
      manifest: manifest,
      damaged: false,
    );
    final entries = pluginZoneEntriesFromInstalled([installed]);
    expect(entries.map((e) => e.id), contains('idj:com.idj.ext.adult'));
  });
}
