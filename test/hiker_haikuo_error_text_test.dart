import 'package:flutter_test/flutter_test.dart';

import 'package:fqapp/hiker/haikuo_program.dart';
import 'package:fqapp/hiker/haikuo_runtime_html.dart';

/// 海阔同病自查（2026-12-05，鸿蒙 DS 线真机实报触发）：凡人消费层三查——
/// ①分类不入视频列表、计数不算分类；②详情 id 解析与中文降级；
/// ③错误面不许露英文异常原文。本文件锁③的 Dart 净化函数与运行时
/// 源码不变量；①②由 Node 模拟实证（报告附证据），此处以源码断言
/// 锁住渲染分段契约不被改坏。
void main() {
  group('haikuoUserErrorText 错误文案净化', () {
    test('HaikuoFormatException 的中文文案原样保留', () {
      expect(
        haikuoUserErrorText(const HaikuoFormatException('解析ID失败')),
        '解析ID失败',
      );
      expect(
        haikuoUserErrorText(const HaikuoFormatException('云剪贴板 6 上传超时，请稍后重试')),
        '云剪贴板 6 上传超时，请稍后重试',
      );
    });

    test('Exception 前缀剥掉后是中文人话则保留', () {
      expect(
        haikuoUserErrorText(Exception('云剪贴板取回地址未公开')),
        '云剪贴板取回地址未公开',
      );
    });

    test('英文异常原文一律换中文兜底', () {
      expect(
        haikuoUserErrorText(
          const FormatException('Unexpected character (at character 1)'),
        ),
        '操作失败，请稍后重试',
      );
      expect(
        haikuoUserErrorText(Exception('SocketException: 连接超时')),
        '操作失败，请稍后重试',
      );
      expect(
        haikuoUserErrorText('TypeError: Cannot read properties of undefined'),
        '操作失败，请稍后重试',
      );
    });

    test('Bad state 类原文即便带中文也兜底（不许露英文异常原文）', () {
      expect(
        haikuoUserErrorText(StateError('详情为空')),
        '操作失败，请稍后重试',
      );
    });

    test('带堆栈的多行文本兜底', () {
      expect(
        haikuoUserErrorText('出错了\n#0 main (file:///app.dart:1:1)'),
        '操作失败，请稍后重试',
      );
    });

    test('自定义兜底文案生效', () {
      expect(
        haikuoUserErrorText(
          const FormatException('bad'),
          fallback: '请稍后重试',
        ),
        '请稍后重试',
      );
    });
  });

  group('运行时错误出口不变量（源码断言）', () {
    test('运行时带 hkErrText 净化助手且各失败出口都过净化', () {
      expect(haikuoRuntimeHtml, contains('function hkErrText'));
      expect(
        haikuoRuntimeHtml,
        contains("say('执行失败：' + hkErrText(e))"),
      );
      expect(
        haikuoRuntimeHtml,
        contains("say('执行失败：' + hkErrText(error))"),
      );
    });

    test('运行时不再把 JS 堆栈渲染进页面', () {
      expect(haikuoRuntimeHtml, isNot(contains('error.stack')));
    });

    test('运行时不再有未净化的失败拼接', () {
      expect(haikuoRuntimeHtml, isNot(contains("执行失败：' + e)")));
      expect(haikuoRuntimeHtml, isNot(contains("执行失败：' + error)")));
      expect(haikuoRuntimeHtml, isNot(contains("远程模块执行失败：' + e)")));
      expect(
        haikuoRuntimeHtml,
        isNot(contains('error.message ? error.message : error')),
      );
      expect(
        haikuoRuntimeHtml,
        contains("say('prerule 执行失败：' + hkErrText(error))"),
      );
    });
  });

  group('分类渲染分段契约（病①不变量）', () {
    test('scroll_button 走 chips 按钮段，与 movie 卡片段分开', () {
      // render() 按 col_type 分段：scroll_button/flex_button 进
      // .chips 按钮排，movie_* 才进卡片网格——分类永远变不成视频卡。
      expect(
        haikuoRuntimeHtml,
        contains("col === 'flex_button' || col === 'scroll_button'"),
      );
      expect(haikuoRuntimeHtml, contains('class="chipbtn'));
    });

    test('列表渲染路径没有「共 N 部内容」式计数页头', () {
      expect(haikuoRuntimeHtml, isNot(contains('部内容')));
    });
  });
}
