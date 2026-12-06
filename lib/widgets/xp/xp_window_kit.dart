import 'dart:math' as math;

import 'package:flutter/material.dart';

/// Windows XP 拟物窗口共用件：市场 XP 下载弹窗（2026-12-01）先行
/// 落地、演员库导入 XP 弹窗（2026-12-02）复用——全 App 只有这一
/// 套 XP 皮，标题栏/窗框/分段绿条/银色按钮/文件图标都在这里，
/// 各弹窗只拼自己的内容，不各画一套。
///
/// 色板是 XP 拟物复刻专用常量，不走 AppColors 主题令牌（主题
/// 令牌表达不了拟物渐变与 XP 专有色，与 .exe 安装向导的 XP
/// 样式口径一致）。
///
/// 白边纪律（2026-12-01 用户令，凡人线安装向导同坑）：用本套件
/// 的弹窗不套 AlertDialog/Material 等带默认底色的外层容器，根
/// 节点只有 XP 窗体本体——米色底＋蓝色边框＋圆角＋阴影全部自绘
/// 画满自身边界；圆角之外透出的是 SmartDialog 半透明遮罩，深
/// 色/浅色主题下都不会漏出默认白底一圈。
abstract final class XpPalette {
  static const frameBlue = Color(0xFF0053E5);
  static const beige = Color(0xFFECE9D8);
  static const panel = Color(0xFFF3F1E7);
  static const panelBorder = Color(0xFFACA899);
  static const buttonBorder = Color(0xFF716F64);

  /// 标题栏蓝渐变（XP 原味四段）。
  static const titleGradient = LinearGradient(
    begin: Alignment.topCenter,
    end: Alignment.bottomCenter,
    colors: [
      Color(0xFF3C8DFF),
      Color(0xFF2B7FFF),
      Color(0xFF0053E5),
      Color(0xFF0053E5),
    ],
    stops: [0, 0.45, 0.85, 1],
  );
}

/// XP 窗框：居中＋米色本体＋蓝框＋圆角＋阴影，画满自身边界。
class XpWindowFrame extends StatelessWidget {
  final Widget child;
  final double maxWidth;

  const XpWindowFrame({super.key, required this.child, this.maxWidth = 430});

  @override
  Widget build(BuildContext context) {
    // 不给自己留外边距：窗体在父级可用宽度里画满（父级给多少就用多少，
    // 上限 maxWidth）。之前这里写死 horizontal: 20，套进 Dialog 后外面
    // 已经有一层 insetPadding，两圈叠起来在浅色页面上就是一圈「白边」，
    // 用户连着提了两次。边距统一交给调用方（Dialog 的 insetPadding）。
    //
    // 高度纪律（2026-12-03 用户令，截图里那个「白色透明框」）：这里原来
    // 是 Center——Center 在有界父约束下会想尽办法撑满，窗框自己虽然只
    // 占内容高，外层那层底板（Dialog 的 Material）却被撑到整屏，于是主题
    // 给 Dialog 配的那圈描边就在米色窗外面画出一个小半个屏幕的空框。
    // 改成 heightFactor:1，高度严格跟内容走，底板跟着窗体走。
    return Align(
      alignment: Alignment.center,
      heightFactor: 1,
      child: SizedBox(
        width: double.infinity,
        child: Container(
          constraints: BoxConstraints(maxWidth: maxWidth),
          decoration: BoxDecoration(
            color: XpPalette.beige,
            borderRadius: BorderRadius.circular(9),
            border: Border.all(color: XpPalette.frameBlue, width: 2),
            boxShadow: const [
              BoxShadow(
                color: Color(0x66000000),
                blurRadius: 18,
                offset: Offset(0, 6),
              ),
            ],
          ),
          // 透明 Material：输入框、水波纹这些 Material 组件要求祖先里有
          // 一块「纸」，弹窗壳走的是裸 showDialog（没有 Dialog/Scaffold），
          // 缺了它在调试包里直接红屏（选源弹窗的搜索框就是这样）。透明
          // 类型不画任何底色，不会给窗框添白边；文本样式沿用外层，米色
          // 底上的深色字不会被主题改成白字。
          child: Material(
            type: MaterialType.transparency,
            textStyle: DefaultTextStyle.of(context).style,
            child: ClipRRect(
              borderRadius: BorderRadius.circular(7),
              child: child,
            ),
          ),
        ),
      ),
    );
  }
}

/// XP 弹窗的宿主底板：透明、无描边、无阴影、不裁切。
///
/// 全局 `dialogTheme` 给所有 Dialog 都配了圆角 22＋一条描边（深色主题
/// 下是 #3A3860，落在紫底上就是一圈淡淡的白边）。XP 窗体自带蓝框，
/// 再套主题默认 Dialog，外面就多出一圈边框；底板高度又被撑到整屏，
/// 看起来就是一个「白色透明大框」罩在弹窗和页面内容上（用户 2026-12-03
/// 截图）。所有 XP 弹窗一律用这个宿主，把主题壳按死，只剩窗体本身。
class XpDialogHost extends StatelessWidget {
  final Widget child;
  final EdgeInsets? insetPadding;

  const XpDialogHost({super.key, required this.child, this.insetPadding});

  @override
  Widget build(BuildContext context) {
    return Dialog(
      backgroundColor: Colors.transparent,
      surfaceTintColor: Colors.transparent,
      shadowColor: Colors.transparent,
      elevation: 0,
      clipBehavior: Clip.none,
      insetPadding:
          insetPadding ??
          const EdgeInsets.symmetric(horizontal: 24, vertical: 24),
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.zero,
        side: BorderSide.none,
      ),
      child: child,
    );
  }
}

/// XP 标题栏：蓝渐变＋白色粗体标题＋右上三键。最小化键给
/// [onMinimize] 就是真动作、不给是样式键（XP 原框同位）；最大化
/// 恒为样式键；红色关闭键接 [onClose]（各弹窗自定语义：下载＝
/// 取消下载、导入＝取消导入）。
///
/// 2026-12-05 同类清点收口（用户报 whos 窗按钮重复后全树清
/// 点）：对话框类窗口不许摆点了没反应的死键——没有真最小化
/// 动作的窗传 [showMinimize] = false 把 — 键隐藏、▢ 键同理
/// 传 [showMaximize] = false，只留真 ✕。两个开关缺省都是
/// 「显示」，真窗框（带后台任务＋小条、最小化是真动作的）
/// 不受影响。
class XpTitleBar extends StatelessWidget {
  final String title;
  final VoidCallback? onClose;
  final VoidCallback? onMinimize;
  final bool showMinimize;
  final bool showMaximize;
  final Key? minimizeButtonKey;
  final Key? closeButtonKey;

  const XpTitleBar({
    super.key,
    required this.title,
    this.onClose,
    this.onMinimize,
    this.showMinimize = true,
    this.showMaximize = true,
    this.minimizeButtonKey,
    this.closeButtonKey,
  });

  @override
  Widget build(BuildContext context) {
    return Container(
      height: 34,
      decoration: const BoxDecoration(gradient: XpPalette.titleGradient),
      child: Row(
        children: [
          const SizedBox(width: 10),
          Expanded(
            child: Text(
              title,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(
                color: Colors.white,
                fontSize: 14.5,
                fontWeight: FontWeight.bold,
                shadows: [
                  Shadow(color: Color(0x80000000), offset: Offset(1, 1)),
                ],
              ),
            ),
          ),
          if (showMinimize)
            XpCaptionButton(
              glyph: XpCaptionGlyph.minimize,
              buttonKey: minimizeButtonKey,
              onTap: onMinimize,
            ),
          if (showMaximize)
            const XpCaptionButton(glyph: XpCaptionGlyph.maximize),
          XpCaptionButton(
            glyph: XpCaptionGlyph.close,
            isClose: true,
            buttonKey: closeButtonKey,
            onTap: onClose,
          ),
          const SizedBox(width: 4),
        ],
      ),
    );
  }
}

enum XpCaptionGlyph { minimize, maximize, close }

/// 标题栏键位：统一 27px 槽宽、视觉键面 21px 居中；可点键热区
/// 占满槽宽与栏高（手机触控下限）。
class XpCaptionButton extends StatelessWidget {
  final XpCaptionGlyph glyph;
  final bool isClose;
  final VoidCallback? onTap;
  final Key? buttonKey;

  const XpCaptionButton({
    super.key,
    required this.glyph,
    this.isClose = false,
    this.onTap,
    this.buttonKey,
  });

  @override
  Widget build(BuildContext context) {
    final box = Container(
      width: 21,
      height: 21,
      decoration: BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: isClose
              ? const [Color(0xFFF2A18E), Color(0xFFE2705A), Color(0xFFD3543F)]
              : const [Color(0xFF6FA8FF), Color(0xFF3B78F0), Color(0xFF2456D6)],
        ),
        borderRadius: BorderRadius.circular(3),
        border: Border.all(color: const Color(0xCCFFFFFF), width: 1),
      ),
      child: CustomPaint(painter: XpCaptionGlyphPainter(glyph)),
    );
    final slot = SizedBox(width: 27, height: 34, child: Center(child: box));
    if (onTap == null) return slot;
    return GestureDetector(
      key: buttonKey,
      behavior: HitTestBehavior.opaque,
      onTap: onTap,
      child: slot,
    );
  }
}

/// 标题栏三键字形（白线自绘，避免字体缺字形）。
class XpCaptionGlyphPainter extends CustomPainter {
  final XpCaptionGlyph glyph;
  const XpCaptionGlyphPainter(this.glyph);

  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint()
      ..color = Colors.white
      ..strokeWidth = 1.7
      ..strokeCap = StrokeCap.square;
    final cx = size.width / 2;
    final cy = size.height / 2;
    switch (glyph) {
      case XpCaptionGlyph.minimize:
        canvas.drawRect(
          Rect.fromLTWH(cx - 4, size.height - 7, 8, 2.4),
          Paint()..color = Colors.white,
        );
      case XpCaptionGlyph.maximize:
        final r = Rect.fromCenter(center: Offset(cx, cy), width: 9, height: 9);
        canvas.drawRect(r, paint..style = PaintingStyle.stroke);
        canvas.drawLine(
          Offset(r.left, r.top + 2.4),
          Offset(r.right, r.top + 2.4),
          paint,
        );
      case XpCaptionGlyph.close:
        canvas.drawLine(
          Offset(cx - 4.4, cy - 4.4),
          Offset(cx + 4.4, cy + 4.4),
          paint,
        );
        canvas.drawLine(
          Offset(cx + 4.4, cy - 4.4),
          Offset(cx - 4.4, cy + 4.4),
          paint,
        );
    }
  }

  @override
  bool shouldRepaint(XpCaptionGlyphPainter old) => old.glyph != glyph;
}

/// 内嵌凹面板（状态文字与进度条的托盘）：米白底＋灰边＋底部
/// 一道白色高光（凹感）。
class XpInsetPanel extends StatelessWidget {
  final Widget child;

  const XpInsetPanel({super.key, required this.child});

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.fromLTRB(14, 12, 14, 14),
      decoration: BoxDecoration(
        color: XpPalette.panel,
        borderRadius: BorderRadius.circular(2),
        border: Border.all(color: XpPalette.panelBorder),
        boxShadow: const [
          BoxShadow(color: Color(0xFFFFFFFF), offset: Offset(0, 1)),
        ],
      ),
      child: child,
    );
  }
}

/// 银色 XP 按钮（底部「取消」同款）。
class XpSilverButton extends StatelessWidget {
  final String label;
  final VoidCallback onTap;
  final double width;

  /// 高度与字号（插件卡片这类窄格子用小的，默认值给弹窗底部大按钮）。
  final double height;
  final double fontSize;

  /// 置灰不可点（已经按过的按钮用，文字变灰、点击不响应）。
  final bool enabled;
  final Key? buttonKey;

  const XpSilverButton({
    super.key,
    required this.label,
    required this.onTap,
    this.width = 116,
    this.height = 34,
    this.fontSize = 14,
    this.buttonKey,
    this.enabled = true,
  });

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      key: buttonKey,
      behavior: HitTestBehavior.opaque,
      onTap: enabled ? onTap : null,
      child: Opacity(
        opacity: enabled ? 1 : 0.62,
        child: Container(
          width: width,
          height: height,
          alignment: Alignment.center,
          padding: const EdgeInsets.symmetric(horizontal: 4),
          decoration: BoxDecoration(
            gradient: const LinearGradient(
              begin: Alignment.topCenter,
              end: Alignment.bottomCenter,
              colors: [Color(0xFFFCFCF9), Color(0xFFF1EEE3), Color(0xFFDFDACB)],
            ),
            borderRadius: BorderRadius.circular(3),
            border: Border.all(color: XpPalette.buttonBorder),
          ),
          child: Text(
            label,
            maxLines: 1,
            softWrap: false,
            overflow: TextOverflow.ellipsis,
            textAlign: TextAlign.center,
            style: TextStyle(
              color: enabled ? Colors.black : const Color(0xFF6B6B6B),
              fontSize: fontSize,
            ),
          ),
        ),
      ),
    );
  }
}

/// XP 分段绿进度条：凹轨＋等宽绿块（块数按真实比例）；
/// fraction 为 null（总量未知）只画空轨——不做跑马灯假动画。
class XpSegmentedProgress extends StatelessWidget {
  final double? fraction;
  final double height;

  const XpSegmentedProgress({
    super.key,
    required this.fraction,
    this.height = 17,
  });

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      height: height,
      width: double.infinity,
      child: CustomPaint(painter: XpSegmentedProgressPainter(fraction)),
    );
  }
}

class XpSegmentedProgressPainter extends CustomPainter {
  final double? fraction;
  const XpSegmentedProgressPainter(this.fraction);

  @override
  void paint(Canvas canvas, Size size) {
    final rect = Offset.zero & size;
    // 凹轨：白底＋灰边
    canvas.drawRect(rect, Paint()..color = const Color(0xFFFFFFFF));
    canvas.drawRect(
      rect.deflate(0.5),
      Paint()
        ..color = const Color(0xFF8F8A7A)
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1,
    );
    final f = fraction;
    if (f == null || f <= 0) return;
    const inset = 2.0;
    const blockW = 9.0;
    const gap = 2.0;
    final innerW = size.width - inset * 2;
    final innerH = size.height - inset * 2;
    if (innerH <= 0) return;
    final maxBlocks = (innerW + gap) ~/ (blockW + gap);
    if (maxBlocks <= 0) return;
    var blocks = (f.clamp(0, 1) * maxBlocks).floor();
    if (f > 0 && blocks == 0) blocks = 1;
    if (blocks > maxBlocks) blocks = maxBlocks;
    final shader = const LinearGradient(
      begin: Alignment.topCenter,
      end: Alignment.bottomCenter,
      colors: [
        Color(0xFFC4F0A8),
        Color(0xFF8FE06B),
        Color(0xFF54C84A),
        Color(0xFF8FE06B),
      ],
      stops: [0, 0.45, 0.55, 1],
    ).createShader(Rect.fromLTWH(0, inset, size.width, innerH));
    final paint = Paint()..shader = shader;
    for (var i = 0; i < blocks; i++) {
      final x = inset + i * (blockW + gap);
      canvas.drawRect(Rect.fromLTWH(x, inset, blockW, innerH), paint);
    }
  }

  @override
  bool shouldRepaint(XpSegmentedProgressPainter old) =>
      old.fraction != fraction;
}

/// 文件夹＋纸页图标（XP 复制框左上同款构图，自绘矢量）。
class XpFileIconPainter extends CustomPainter {
  const XpFileIconPainter();

  @override
  void paint(Canvas canvas, Size size) {
    final w = size.width;
    final h = size.height;
    // 纸页（左后）：白纸＋灰线＋折角
    final paper = Path()
      ..moveTo(w * 0.06, h * 0.30)
      ..lineTo(w * 0.34, h * 0.14)
      ..lineTo(w * 0.50, h * 0.30)
      ..lineTo(w * 0.44, h * 0.78)
      ..lineTo(w * 0.12, h * 0.86)
      ..close();
    canvas.drawPath(paper, Paint()..color = const Color(0xFFFDFDFD));
    canvas.drawPath(
      paper,
      Paint()
        ..color = const Color(0xFF8A94A6)
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.2,
    );
    final linePaint = Paint()
      ..color = const Color(0xFFB9C2CE)
      ..strokeWidth = 1.4;
    for (var i = 0; i < 3; i++) {
      final y = h * (0.42 + i * 0.12);
      canvas.drawLine(Offset(w * 0.16, y), Offset(w * 0.40, y), linePaint);
    }
    // 文件夹（右前）：后板＋前板（金黄渐变近似为双色）
    final back = RRect.fromRectAndRadius(
      Rect.fromLTWH(w * 0.30, h * 0.22, w * 0.62, h * 0.58),
      const Radius.circular(3),
    );
    canvas.drawRRect(back, Paint()..color = const Color(0xFFEFC26B));
    // 文件夹背板凸耳
    final tab = RRect.fromRectAndRadius(
      Rect.fromLTWH(w * 0.30, h * 0.14, w * 0.26, h * 0.12),
      const Radius.circular(3),
    );
    canvas.drawRRect(tab, Paint()..color = const Color(0xFFEFC26B));
    final front = RRect.fromRectAndRadius(
      Rect.fromLTWH(w * 0.26, h * 0.34, w * 0.66, h * 0.52),
      const Radius.circular(3),
    );
    canvas.drawRRect(front, Paint()..color = const Color(0xFFF7D774));
    canvas.drawRRect(
      front,
      Paint()
        ..color = const Color(0xFFC79A3B)
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.2,
    );
  }

  @override
  bool shouldRepaint(XpFileIconPainter old) => false;
}

/// 单张纸页（飞文件动画用）：把纸页画进 [rect]（白纸＋折角＋
/// 灰色文字线，与 [XpFileIconPainter] 里的纸页同一画法）。
void paintXpPaperIcon(Canvas canvas, Rect rect) {
  final w = rect.width;
  final h = rect.height;
  final paper = Path()
    ..moveTo(rect.left + w * 0.10, rect.top + h * 0.06)
    ..lineTo(rect.left + w * 0.66, rect.top + h * 0.06)
    ..lineTo(rect.left + w * 0.90, rect.top + h * 0.26)
    ..lineTo(rect.left + w * 0.90, rect.top + h * 0.94)
    ..lineTo(rect.left + w * 0.10, rect.top + h * 0.94)
    ..close();
  canvas.drawPath(paper, Paint()..color = const Color(0xFFFDFDFD));
  canvas.drawPath(
    paper,
    Paint()
      ..color = const Color(0xFF8A94A6)
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.2,
  );
  // 折角
  final fold = Path()
    ..moveTo(rect.left + w * 0.66, rect.top + h * 0.06)
    ..lineTo(rect.left + w * 0.66, rect.top + h * 0.26)
    ..lineTo(rect.left + w * 0.90, rect.top + h * 0.26)
    ..close();
  canvas.drawPath(fold, Paint()..color = const Color(0xFFD9E2EC));
  final linePaint = Paint()
    ..color = const Color(0xFFB9C2CE)
    ..strokeWidth = 1.4;
  for (var i = 0; i < 3; i++) {
    final y = rect.top + h * (0.42 + i * 0.14);
    canvas.drawLine(
      Offset(rect.left + w * 0.24, y),
      Offset(rect.left + w * 0.76, y),
      linePaint,
    );
  }
}

/// 地球图标（自绘矢量：蓝球＋经纬线＋绿色陆地块），飞文件的
/// 落点与最小化小条共用。
void paintXpGlobeIcon(Canvas canvas, Rect rect) {
  final center = rect.center;
  final radius = rect.shortestSide / 2 - 1;
  if (radius <= 2) return;
  final circle = Rect.fromCircle(center: center, radius: radius);
  // 海洋：浅蓝球体＋左上高光
  canvas.drawCircle(center, radius, Paint()..color = const Color(0xFF7EC3F2));
  canvas.save();
  canvas.clipPath(Path()..addOval(circle));
  // 陆地：几块绿色椭圆（示意，不求地理准确）
  final land = Paint()..color = const Color(0xFF58B368);
  canvas.drawOval(
    Rect.fromCenter(
      center: center + Offset(-radius * 0.38, -radius * 0.30),
      width: radius * 0.85,
      height: radius * 0.55,
    ),
    land,
  );
  canvas.drawOval(
    Rect.fromCenter(
      center: center + Offset(radius * 0.42, -radius * 0.05),
      width: radius * 0.7,
      height: radius * 0.5,
    ),
    land,
  );
  canvas.drawOval(
    Rect.fromCenter(
      center: center + Offset(radius * 0.05, radius * 0.48),
      width: radius * 0.8,
      height: radius * 0.5,
    ),
    land,
  );
  canvas.drawOval(
    Rect.fromCenter(
      center: center + Offset(-radius * 0.45, -radius * 0.52),
      width: radius * 0.7,
      height: radius * 0.45,
    ),
    Paint()..color = const Color(0xFFBFE6FF),
  );
  canvas.restore();
  // 经线（两条椭圆弧）＋纬线（两条弦）
  final grid = Paint()
    ..color = const Color(0xFF2B6CB0)
    ..style = PaintingStyle.stroke
    ..strokeWidth = 1.1;
  canvas.drawOval(
    Rect.fromCenter(center: center, width: radius * 0.9, height: radius * 2),
    grid,
  );
  canvas.drawOval(
    Rect.fromCenter(center: center, width: radius * 1.5, height: radius * 2),
    grid,
  );
  for (final dy in [-0.45, 0.45]) {
    final y = center.dy + radius * dy;
    final halfChord = radius * math.sqrt(1 - dy * dy);
    canvas.drawLine(
      Offset(center.dx - halfChord, y),
      Offset(center.dx + halfChord, y),
      grid,
    );
  }
  // 球体描边
  canvas.drawCircle(
    center,
    radius,
    Paint()
      ..color = const Color(0xFF1D5FA8)
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.4,
  );
}

/// 地球图标画笔（小条/动画区静态落点用）。
class XpGlobeIconPainter extends CustomPainter {
  const XpGlobeIconPainter();

  @override
  void paint(Canvas canvas, Size size) {
    paintXpGlobeIcon(canvas, Offset.zero & size);
  }

  @override
  bool shouldRepaint(XpGlobeIconPainter old) => false;
}

/// 电脑硬盘图标（自绘矢量：横置圆角机身＋盘片圆＋磁头臂＋
/// 指示灯），飞文件的落点用——2026-12-05 用户令：导入窗右
/// 边那个圆圈（地球/◎）换成电脑硬盘。画进 [rect]（按宽高
/// 自适应，机身横置 4:3 近似）。[active] 为真时指示灯亮绿
/// （文件落盘那一刻），平时灰。
void paintXpHardDiskIcon(
  Canvas canvas,
  Rect rect, {
  bool active = false,
  double alpha = 1,
}) {
  if (rect.width <= 4 || rect.height <= 4 || alpha <= 0) return;
  final w = rect.width;
  final h = rect.height;
  Color c(Color color) => color.withValues(alpha: alpha.clamp(0, 1));
  // 机身：银灰圆角盒＋深灰描边
  final body = RRect.fromRectAndRadius(
    Rect.fromLTWH(
      rect.left + w * 0.04,
      rect.top + h * 0.16,
      w * 0.92,
      h * 0.68,
    ),
    Radius.circular(w * 0.08),
  );
  canvas.drawRRect(body, Paint()..color = c(const Color(0xFFD8DCE2)));
  canvas.drawRRect(
    body,
    Paint()
      ..color = c(const Color(0xFF5A6270))
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.3,
  );
  // 盘片：左中一只圆（盘面＋轴心）
  final platterCenter = Offset(rect.left + w * 0.34, rect.top + h * 0.50);
  final platterRadius = h * 0.24;
  canvas.drawCircle(
    platterCenter,
    platterRadius,
    Paint()..color = c(const Color(0xFF9FB2C8)),
  );
  canvas.drawCircle(
    platterCenter,
    platterRadius,
    Paint()
      ..color = c(const Color(0xFF5A6270))
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.1,
  );
  canvas.drawCircle(
    platterCenter,
    platterRadius * 0.30,
    Paint()..color = c(const Color(0xFF5A6270)),
  );
  // 磁头臂：从右下支点斜指盘面
  final arm = Paint()
    ..color = c(const Color(0xFF5A6270))
    ..strokeWidth = 1.6
    ..strokeCap = StrokeCap.round;
  canvas.drawLine(
    Offset(rect.left + w * 0.86, rect.top + h * 0.76),
    Offset(platterCenter.dx + platterRadius * 0.45, platterCenter.dy),
    arm,
  );
  canvas.drawCircle(
    Offset(rect.left + w * 0.86, rect.top + h * 0.76),
    1.8,
    Paint()..color = c(const Color(0xFF5A6270)),
  );
  // 指示灯：右上小点，落盘时亮绿
  canvas.drawCircle(
    Offset(rect.left + w * 0.86, rect.top + h * 0.30),
    2.2,
    Paint()
      ..color = c(active ? const Color(0xFF35C759) : const Color(0xFF8A94A6)),
  );
}

/// 电脑硬盘图标画笔（静态落点用）。
class XpHardDiskIconPainter extends CustomPainter {
  const XpHardDiskIconPainter({this.active = false});

  final bool active;

  @override
  void paint(Canvas canvas, Size size) {
    paintXpHardDiskIcon(canvas, Offset.zero & size, active: active);
  }

  @override
  bool shouldRepaint(XpHardDiskIconPainter old) => old.active != active;
}
