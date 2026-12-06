import 'package:flutter_test/flutter_test.dart';

import 'package:fqapp/pages/video_page.dart';
import 'package:fqapp/services/source_registry.dart';
import 'package:fqapp/widgets/site_grid_dialog.dart';

/// 事故二复查的回归账（2026-11-29 本批）：真机截图 15609 弹窗
/// 内置 0 / 导入 0 / 插件 8。原版用站点库行（SiteLibraryStation /
/// buildSqlSiteEntries）与 SourceRegistry.syncSqlSites 对账钉分账。
///
/// R15/R16 收口（2026-12-04）：站点库行与 syncSqlSites 已随内置站库
/// 一并摘除，原分账组与对账组整组删除；只保留不依赖站点库行的
/// 独立用例——登记表里只有插件行 / 自定义导入行时的分区口径
/// （插件行只进扩展区、自定义导入行只进导入区、内置区不冒认）。
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  Map<SiteGridZone, List<String>> zoneIds(List<SourceEntry> rows, int xp) {
    final out = <SiteGridZone, List<String>>{};
    for (final entry in videoZoneSiteEntries(rows)) {
      out.putIfAbsent(entry.zone, () => []).add(entry.id);
    }
    return out;
  }

  group('分账：无站点库行时插件/导入行各归其区', () {
    test('登记表里只有插件行时内置/导入为 0（真机事故态的成因面）', () {
      final plugin = SourceEntry(
        id: 'plug_1',
        name: '插件站',
        kind: SourceKind.idjPlugin,
        extra: const {'contentType': 'video'},
      );
      // 只剩插件行（= 截图 15609 的登记表形态）：内置/导入恒 0，
      // 与 xp 无关——问题在行没进来，不在分类。
      final at0 = zoneIds([plugin], 0);
      expect(at0[SiteGridZone.builtin] ?? const [], isEmpty);
      expect(at0[SiteGridZone.import] ?? const [], isEmpty);
      expect(at0[SiteGridZone.plugin], ['plug_1']);
      expect(videoZoneSiteEntries(const []), isEmpty);
    });

    test('自定义导入行进导入区，不冒进内置区、也不吞插件行', () {
      final imported = SourceEntry(
        id: 'my_py_1',
        name: '自导站',
        kind: SourceKind.pyImport,
        extra: const {'contentType': 'video'},
      );
      final plugin = SourceEntry(
        id: 'plug_1',
        name: '插件站',
        kind: SourceKind.idjPlugin,
        extra: const {'contentType': 'video'},
      );
      final at0 = zoneIds([imported, plugin], 0);
      expect(at0[SiteGridZone.import], contains('my_py_1'));
      expect(at0[SiteGridZone.builtin] ?? const [], isNot(contains('my_py_1')));
      expect(at0[SiteGridZone.plugin], ['plug_1']);
    });
  });
}
