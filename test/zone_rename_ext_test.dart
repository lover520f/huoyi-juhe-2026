import 'package:flutter_test/flutter_test.dart';
import 'package:fqapp/source_picker_sheet.dart';
import 'package:fqapp/widgets/site_grid_dialog.dart';

/// 分区改名验收（2026-12-05 用户定名）：站点库第三区显示名
/// 「插件区」改「扩展区」，只改显示名——内部登记键/存储键/
/// 枚举名一律不动，既有条目位置与顺序不变。
void main() {
  test('扩展区：分区标题已改名且内部键不变', () {
    // 显示名：第三区叫扩展区，前两区不变。
    expect(SiteGridZone.plugin.label, '扩展区');
    expect(SiteGridZone.builtin.label, '内置区');
    expect(SiteGridZone.import.label, '导入区');

    // 内部键不变：枚举名与选站弹窗的区登记键仍是 plugin。
    expect(SiteGridZone.plugin.name, 'plugin');
    expect(SourcePickerGroup.zonePlugin, 'plugin');
    expect(SourcePickerGroup.zoneBuiltin, 'builtin');
    expect(SourcePickerGroup.zoneImport, 'import');
  });
}
