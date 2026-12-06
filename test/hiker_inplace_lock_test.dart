import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

/// 海阔原地显示定版·源码锁（用户 2026-12-06 令：海阔站不许点站
/// 跳页面，要在影视区当前界面原地显示分类与列表、条目进详情页
/// 内播放器能播）：
/// 推页入口与运行页本体已整摘除——全仓锁死，防回潮；选站两页
/// 仍走选站弹窗原地设站路；网格条目点开只走全站共用详情路。
/// 行为面验收在 hiker_inplace_presentation_test.dart（分文件跑，
/// 缩小单次编译图）。
void main() {
  group('推页摘除（源码级全仓锁）', () {
    test('运行页本体文件已不存在', () {
      expect(
        File('lib/hiker/haikuo_runner_page.dart').existsSync(),
        isFalse,
        reason: '海阔运行页本体应已摘除，不许以任何形态回到源码树',
      );
    });

    test('lib 全仓无推页入口与运行页引用', () {
      final offenders = <String>[];
      for (final entity in Directory('lib').listSync(recursive: true)) {
        if (entity is! File || !entity.path.endsWith('.dart')) continue;
        final source = entity.readAsStringSync();
        for (final token in [
          'openHikerSite',
          'HaikuoRunnerPage',
          'haikuo_runner_page',
        ]) {
          if (source.contains(token)) {
            offenders.add('${entity.path} 含 $token');
          }
        }
      }
      expect(offenders, isEmpty, reason: '推页形态不许回潮：$offenders');
    });

    test('选站两页仍走选站弹窗原地设站（海阔站进扩展区）', () {
      for (final path in [
        'lib/pages/video_page.dart',
        'lib/pages/home_page.dart',
      ]) {
        final source = File(path).readAsStringSync();
        expect(
          source.contains('enableHikerInPluginZone: true'),
          isTrue,
          reason: '$path 应把海阔站并入选站弹窗扩展区、点选设为当前站',
        );
        expect(
          source.contains('hikerPluginZoneEntries'),
          isTrue,
          reason: '$path 的选站条目表应含海阔站条目',
        );
      }
    });

    test('网格条目点开只走全站共用详情路', () {
      final source = File(
        'lib/widgets/home/drama_site_grid.dart',
      ).readAsStringSync();
      expect(
        source.contains('openDramaSiteItem(context, widget.siteId, item)'),
        isTrue,
        reason: '海阔条目与普通站条目同一行代码进标准详情页',
      );
    });
  });
}
