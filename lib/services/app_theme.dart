import 'dart:ui' show PlatformDispatcher;

import 'package:flutter/material.dart';

import 'app_theme_config.dart';

/// 选配色主题的统一入口：落盘＋即时生效，并把深浅通知器同步到该主题
/// 的亮度，让仍按 isDarkAppearance 取值的老读者与视觉一致。fanrenAuto
/// 不碰深浅（由主题模式选择器自己管）。
Future<bool> applyAppThemeMode(AppThemeMode mode) async {
  final saved = await AppThemeModeStore.instance.select(mode);
  if (!mode.isFanrenAuto) {
    final config = AppThemeConfig.forTheme(mode);
    themeModeNotifier.value = config.isDark ? ThemeMode.dark : ThemeMode.light;
  }
  return saved;
}

/// Persisted theme-mode preference key: 'theme_mode' = 'light'|'dark'|'system'.
/// 墨水屏是第四种外观，单独存 [einkModeKey]。
const themeModeKey = 'theme_mode';

/// Brand seed color for the whole app (also used by the player slider and
/// the detail page's accent text). 凡人修仙传主题：金 0xFF9C7C1C。
const appSeedColor = Color(0xFF9C7C1C);

/// Global theme-mode notifier; the settings page writes it, MaterialApp
/// rebuilds with the new mode.
final ValueNotifier<ThemeMode> themeModeNotifier = ValueNotifier(
  ThemeMode.system,
);

/// Persisted e-ink mode key: 'eink_mode' = bool.
/// #15/#9：墨水屏模式（设置 → 外观 → 主题模式的第四项）。开启时全应用
/// 纯黑白、无毛玻璃、无过渡动画，避免墨水屏量化灰阶 / 残影。切回其它
/// 主题即恢复。
const einkModeKey = 'eink_mode';

/// Global e-ink mode notifier; the settings page writes it, MaterialApp
/// rebuilds with the e-ink theme.
final ValueNotifier<bool> einkModeNotifier = ValueNotifier(false);

/// Persisted OLED pure-black key: 'oled_mode' = bool.
/// OLED 模式：大面积底色用纯黑省电；卡片 / 弹层等交互表面保持近黑 + 描边，
/// 避免纯黑把文字、图标和纯黑海报一起吞掉。只在深色外观下生效（跟随系统
/// 时看系统亮度），与墨水屏互斥。
const oledModeKey = 'oled_mode';

/// Global OLED mode notifier; the settings page writes it, MaterialApp
/// rebuilds with the pure-black palette.
final ValueNotifier<bool> oledModeNotifier = ValueNotifier(false);

/// Persisted background theme key: 'app_background' = preset id or 'custom'.
/// 'default' means follow the theme canvas (current behavior, no override).
const backgroundKey = 'app_background';

/// Persisted custom background image path key: 'app_background_image'.
/// Only used when [backgroundKey] is 'custom'; the picked image is copied
/// into the app documents dir so it survives gallery deletion.
const backgroundImageKey = 'app_background_image';

/// A background theme: a preset color, a custom image, or default.
/// Eink mode ignores it (pure black/white is a hardware constraint).
class AppBackground {
  const AppBackground({required this.id, this.imagePath});

  final String id;
  final String? imagePath;

  bool get isDefault => id == 'default';

  bool get isImage =>
      id == 'custom' && imagePath != null && imagePath!.isNotEmpty;

  Color? get presetColor {
    for (final preset in backgroundPresets) {
      if (preset.id == id) return preset.color;
    }
    return null;
  }

  static AppBackground decode(String? id, String? imagePath) {
    if (id == 'custom' && imagePath != null && imagePath.isNotEmpty) {
      return AppBackground(id: 'custom', imagePath: imagePath);
    }
    if (id != null && backgroundPresets.any((preset) => preset.id == id)) {
      return AppBackground(id: id);
    }
    return const AppBackground(id: 'default');
  }
}

/// A preset background color. [dark] marks presets meant for dark
/// appearance; the settings sheet only offers presets matching the current
/// brightness so a light color never lands under light-mode text.
class BackgroundPreset {
  const BackgroundPreset({
    required this.id,
    required this.name,
    required this.color,
    required this.dark,
  });

  final String id;
  final String name;
  final Color color;
  final bool dark;
}

const backgroundPresets = <BackgroundPreset>[
  BackgroundPreset(
    id: 'warm',
    name: '暖纸',
    color: Color(0xFFFCFAF7),
    dark: false,
  ),
  BackgroundPreset(
    id: 'cream',
    name: '米白',
    color: Color(0xFFF6F6F6),
    dark: false,
  ),
  BackgroundPreset(
    id: 'green',
    name: '浅绿',
    color: Color(0xFFEAF3EC),
    dark: false,
  ),
  BackgroundPreset(
    id: 'blue',
    name: '浅蓝',
    color: Color(0xFFEAF1F8),
    dark: false,
  ),
  BackgroundPreset(
    id: 'pink',
    name: '浅粉',
    color: Color(0xFFF9ECEC),
    dark: false,
  ),
  BackgroundPreset(
    id: 'charcoal',
    name: '炭黑',
    color: Color(0xFF1A1A1C),
    dark: true,
  ),
  BackgroundPreset(
    id: 'navy',
    name: '深蓝',
    color: Color(0xFF1B2233),
    dark: true,
  ),
  BackgroundPreset(
    id: 'plum',
    name: '深紫',
    color: Color(0xFF2A1E2E),
    dark: true,
  ),
];

/// Global background notifier; the settings page writes it, MaterialApp
/// rebuilds with the new background.
final ValueNotifier<AppBackground> backgroundNotifier = ValueNotifier(
  const AppBackground(id: 'default'),
);

/// 当前外观实际是不是深色：墨水屏恒为浅色（纯黑白），跟随系统时取系统亮度。
/// [systemBrightness] 供设置页传入 `MediaQuery.platformBrightnessOf(context)`，
/// 这样系统切换深浅色时页面会跟着重建；其余调用方省略即可。
bool isDarkAppearance({Brightness? systemBrightness}) {
  if (einkModeNotifier.value) return false;
  switch (themeModeNotifier.value) {
    case ThemeMode.light:
      return false;
    case ThemeMode.dark:
      return true;
    case ThemeMode.system:
      return (systemBrightness ??
              PlatformDispatcher.instance.platformBrightness) ==
          Brightness.dark;
  }
}

/// OLED 纯黑当前是否生效：开关打开并且外观确实处于深色。深色以外的外观
/// 忽略该开关，阅读页 / 首页色板都按它取纯黑白板。
bool oledActive({Brightness? systemBrightness}) =>
    oledModeNotifier.value &&
    isDarkAppearance(systemBrightness: systemBrightness);

/// No page transition: e-ink screens ghost on every animated frame, so
/// route changes must swap instantly instead of sliding / fading.
class _NoPageTransitionBuilder extends PageTransitionsBuilder {
  const _NoPageTransitionBuilder();

  @override
  Widget buildTransitions<T>(
    PageRoute<T> route,
    BuildContext context,
    Animation<double> animation,
    Animation<double> secondaryAnimation,
    Widget child,
  ) => child;
}

ThemeMode themeModeFromName(String? name) {
  switch (name) {
    case 'light':
      return ThemeMode.light;
    case 'dark':
      return ThemeMode.dark;
    default:
      return ThemeMode.system;
  }
}

/// Unified design system and theme factory for fqapp.
///
/// 凡人修仙传主题，三张参考图全融进来：①游戏主界面（深蓝底+金字金光）；
/// ②韩立官方图（蓝天+绿色灵气+金字）；③剑修职业页（浅蓝白雾气底+蓝色
/// 图标）。主色金（金光 / 金丹）与深蓝紫（夜空 / 仙山，取自启动图标背景
/// #323464），辅色青绿（灵气）与天蓝（蓝天 / 图标）。浅色走浅蓝白雾气底，
/// 深色用深蓝紫底 + 亮金字线。墨水屏纯黑白逻辑不动。
class AppTheme {
  /// 金：浅色主色（按钮 / 选中态 / 进度条 / 高亮）。
  static const Color accent = Color(0xFF9C7C1C);

  /// 深金：浅色下更深一档的主色。
  static const Color accentStrong = Color(0xFF7A5F14);

  /// 亮金：深色主色，在深蓝紫底上更亮。
  static const Color accentDark = Color(0xFFD4AF37);

  /// Pure black-on-white theme for e-ink (#15/#9). No tonal / seed palette,
  /// no grey scale except black-on-white, no ripple, no page transition.
  /// Dark mode is intentionally not honoured here: inverted e-ink pages
  /// ghost badly and the issue asks for #FFFFFF surface / #000000 text.
  static ThemeData _createEinkTheme() {
    const scheme = ColorScheme(
      brightness: Brightness.light,
      primary: Colors.black,
      onPrimary: Colors.white,
      primaryContainer: Colors.white,
      onPrimaryContainer: Colors.black,
      secondary: Colors.black,
      onSecondary: Colors.white,
      secondaryContainer: Colors.white,
      onSecondaryContainer: Colors.black,
      tertiary: Colors.black,
      onTertiary: Colors.white,
      surface: Colors.white,
      onSurface: Colors.black,
      surfaceContainerLowest: Colors.white,
      surfaceContainerLow: Colors.white,
      surfaceContainer: Colors.white,
      surfaceContainerHigh: Colors.white,
      surfaceContainerHighest: Colors.white,
      onSurfaceVariant: Colors.black,
      outline: Colors.black,
      outlineVariant: Colors.black,
      error: Colors.black,
      onError: Colors.white,
      errorContainer: Colors.white,
      onErrorContainer: Colors.black,
    );
    return ThemeData(
      colorScheme: scheme,
      useMaterial3: true,
      brightness: Brightness.light,
      scaffoldBackgroundColor: Colors.white,
      canvasColor: Colors.white,
      splashFactory: NoSplash.splashFactory,
      splashColor: Colors.transparent,
      highlightColor: Colors.transparent,
      hoverColor: Colors.transparent,
      focusColor: Colors.transparent,
      pageTransitionsTheme: const PageTransitionsTheme(
        builders: {
          TargetPlatform.android: _NoPageTransitionBuilder(),
          TargetPlatform.iOS: _NoPageTransitionBuilder(),
          TargetPlatform.macOS: _NoPageTransitionBuilder(),
          TargetPlatform.windows: _NoPageTransitionBuilder(),
          TargetPlatform.linux: _NoPageTransitionBuilder(),
          TargetPlatform.fuchsia: _NoPageTransitionBuilder(),
        },
      ),
      appBarTheme: const AppBarTheme(
        backgroundColor: Colors.white,
        surfaceTintColor: Colors.transparent,
        scrolledUnderElevation: 0,
        elevation: 0,
        centerTitle: true,
        titleTextStyle: TextStyle(
          fontSize: 17,
          fontWeight: FontWeight.w600,
          color: Colors.black,
          letterSpacing: -0.2,
        ),
        iconTheme: IconThemeData(size: 22, color: Colors.black),
      ),
      cardTheme: CardThemeData(
        color: Colors.white,
        elevation: 0,
        margin: EdgeInsets.zero,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(16),
          side: const BorderSide(color: Colors.black, width: 0.6),
        ),
        clipBehavior: Clip.antiAlias,
      ),
      dialogTheme: DialogThemeData(
        backgroundColor: Colors.white,
        surfaceTintColor: Colors.transparent,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(22),
          side: const BorderSide(color: Colors.black, width: 0.6),
        ),
        titleTextStyle: const TextStyle(
          fontSize: 18,
          fontWeight: FontWeight.w600,
          color: Colors.black,
        ),
        contentTextStyle: const TextStyle(
          fontSize: 14,
          color: Colors.black,
          height: 1.4,
        ),
      ),
      bottomSheetTheme: const BottomSheetThemeData(
        backgroundColor: Colors.white,
        modalBackgroundColor: Colors.white,
        surfaceTintColor: Colors.transparent,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.vertical(top: Radius.circular(22)),
        ),
        dragHandleColor: Colors.black,
        dragHandleSize: Size(36, 4),
      ),
      dividerTheme: const DividerThemeData(
        color: Colors.black,
        thickness: 0.6,
        space: 1,
      ),
      listTileTheme: const ListTileThemeData(
        contentPadding: EdgeInsets.symmetric(horizontal: 16, vertical: 2),
        dense: false,
        titleTextStyle: TextStyle(
          fontSize: 15,
          fontWeight: FontWeight.w500,
          color: Colors.black,
        ),
        subtitleTextStyle: TextStyle(fontSize: 12.5, color: Colors.black),
      ),
      snackBarTheme: SnackBarThemeData(
        behavior: SnackBarBehavior.floating,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
        backgroundColor: Colors.black,
        contentTextStyle: const TextStyle(fontSize: 13, color: Colors.white),
      ),
    );
  }

  static ThemeData createTheme(
    Brightness brightness, {
    bool einkMode = false,
    bool oledMode = false,
    AppBackground? background,
    AppThemeConfig? config,
    bool transparentScaffold = false,
  }) {
    if (einkMode) return _createEinkTheme();
    if (config != null) {
      return _createConfigTheme(
        config,
        oledMode: oledMode,
        background: background ?? const AppBackground(id: 'default'),
        transparentScaffold: transparentScaffold,
      );
    }
    final isDark = brightness == Brightness.dark;
    // OLED 纯黑只在深色下成立；浅色模式忽略该开关。
    final oled = oledMode && isDark;
    final primary = isDark ? accentDark : accent;
    // 浅色画布走浅蓝白雾气底（剑修页雾气 #EAF2F8），不再是中性灰 #F6F6F6；
    // 深色 / OLED / 墨水屏本来就与 HomePalette.canvas 一致。
    final normalCanvas = oled
        ? Colors.black
        : (isDark ? const Color(0xFF1E1D38) : const Color(0xFFEAF2F8));
    // 背景主题：预设色替换整套画布（与之前三处同取 canvas 一致）；图片
    // 时 body 透明（露出身后的图片层），对话框 / 顶栏保持不透明画布，
    // 否则标题与弹层文字会压在图片上读不清。默认跟以前一样。
    final bg = background ?? const AppBackground(id: 'default');
    final presetColor = bg.presetColor;
    final scaffoldBg = bg.isImage
        ? Colors.transparent
        : (presetColor ?? normalCanvas);
    final chromeBg = presetColor ?? normalCanvas;
    final surface = oled
        ? const Color(0xFF0C0C0E)
        : (isDark ? const Color(0xFF262543) : Colors.white);
    final surfaceContainerLow = oled
        ? const Color(0xFF121215)
        : (isDark ? const Color(0xFF1F1E3A) : const Color(0xFFF2F7FB));
    final surfaceContainer = oled
        ? const Color(0xFF17171A)
        : (isDark ? const Color(0xFF282744) : const Color(0xFFEAF2F8));
    final surfaceContainerHigh = oled
        ? const Color(0xFF1F1F23)
        : (isDark ? const Color(0xFF2F2E4E) : const Color(0xFFDCE9F2));
    final ink = isDark ? const Color(0xFFF5F1EB) : const Color(0xFF262522);
    final muted = isDark ? const Color(0xFFA7A39E) : const Color(0xFF706C66);
    final line = oled
        ? const Color(0xFF2E2E34)
        : (isDark ? const Color(0xFF3A3860) : const Color(0xFFD8E2EC));

    final scheme = ColorScheme(
      brightness: brightness,
      primary: primary,
      onPrimary: Colors.white,
      primaryContainer: isDark
          ? const Color(0xFF3D2F0A)
          : const Color(0xFFF5E9C8),
      onPrimaryContainer: isDark
          ? const Color(0xFFFFE9A8)
          : const Color(0xFF3D2F00),
      secondary: isDark ? const Color(0xFF5BD6A0) : const Color(0xFF1E9E6A),
      onSecondary: Colors.white,
      secondaryContainer: isDark
          ? const Color(0xFF14382C)
          : const Color(0xFFDDF3E8),
      onSecondaryContainer: isDark
          ? const Color(0xFFC2F0D8)
          : const Color(0xFF0A3D28),
      tertiary: isDark ? const Color(0xFF7DB3EC) : const Color(0xFF4A90D9),
      onTertiary: Colors.white,
      surface: surface,
      onSurface: ink,
      surfaceContainerLowest: oled
          ? Colors.black
          : (isDark ? const Color(0xFF14132B) : Colors.white),
      surfaceContainerLow: surfaceContainerLow,
      surfaceContainer: surfaceContainer,
      surfaceContainerHigh: surfaceContainerHigh,
      surfaceContainerHighest: oled
          ? const Color(0xFF27272C)
          : (isDark ? const Color(0xFF383759) : const Color(0xFFD2DEEB)),
      onSurfaceVariant: muted,
      outline: oled
          ? const Color(0xFF8A867F)
          : (isDark ? const Color(0xFF7A7670) : const Color(0xFF9E9A92)),
      // 描边比卡片底色亮一档：纯黑画布上仍能看出卡片 / 弹层边界。
      outlineVariant: oled ? const Color(0xFF3F3F47) : line,
      error: isDark ? const Color(0xFFFFB4AB) : const Color(0xFFBA1A1A),
      onError: isDark ? const Color(0xFF690005) : Colors.white,
      errorContainer: isDark
          ? const Color(0xFF93000A)
          : const Color(0xFFFFDAD6),
      onErrorContainer: isDark
          ? const Color(0xFFFFDAD6)
          : const Color(0xFF410002),
    );

    return ThemeData(
      colorScheme: scheme,
      useMaterial3: true,
      extensions: [
        AppThemeConfig.forTheme(
          isDark ? AppThemeMode.fanrenGold : AppThemeMode.fanrenGoldLight,
        ),
      ],
      scaffoldBackgroundColor: scaffoldBg,
      canvasColor: chromeBg,
      appBarTheme: AppBarTheme(
        backgroundColor: chromeBg,
        surfaceTintColor: Colors.transparent,
        scrolledUnderElevation: 0,
        elevation: 0,
        centerTitle: true,
        titleTextStyle: TextStyle(
          fontSize: 17,
          fontWeight: FontWeight.w600,
          color: ink,
          letterSpacing: -0.2,
        ),
        iconTheme: IconThemeData(size: 22, color: ink),
      ),
      cardTheme: CardThemeData(
        color: surface,
        elevation: 0,
        margin: EdgeInsets.zero,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(16),
          side: BorderSide(color: line, width: 0.6),
        ),
        clipBehavior: Clip.antiAlias,
      ),
      dialogTheme: DialogThemeData(
        backgroundColor: surface,
        surfaceTintColor: Colors.transparent,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(22),
          side: BorderSide(color: line, width: 0.6),
        ),
        titleTextStyle: TextStyle(
          fontSize: 18,
          fontWeight: FontWeight.w600,
          color: ink,
        ),
        contentTextStyle: TextStyle(fontSize: 14, color: muted, height: 1.4),
      ),
      bottomSheetTheme: BottomSheetThemeData(
        backgroundColor: surface,
        modalBackgroundColor: surface,
        surfaceTintColor: Colors.transparent,
        shape: const RoundedRectangleBorder(
          borderRadius: BorderRadius.vertical(top: Radius.circular(22)),
        ),
        dragHandleColor: line,
        dragHandleSize: const Size(36, 4),
      ),
      dividerTheme: DividerThemeData(color: line, thickness: 0.6, space: 1),
      listTileTheme: ListTileThemeData(
        contentPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 2),
        dense: false,
        titleTextStyle: TextStyle(
          fontSize: 15,
          fontWeight: FontWeight.w500,
          color: ink,
        ),
        subtitleTextStyle: TextStyle(fontSize: 12.5, color: muted),
      ),
      snackBarTheme: SnackBarThemeData(
        behavior: SnackBarBehavior.floating,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
        backgroundColor: isDark
            ? const Color(0xFF2C2C30)
            : const Color(0xFF2C2825),
        contentTextStyle: const TextStyle(fontSize: 13, color: Colors.white),
      ),
    );
  }

  /// 令牌路径：选了配色主题时整套 Material 按源头 §2.2 派生映射从
  /// [config] 生成。组件形状（圆角/字号）沿凡人自家体系，颜色全走令牌。
  static ThemeData _createConfigTheme(
    AppThemeConfig config, {
    required bool oledMode,
    required AppBackground background,
    required bool transparentScaffold,
  }) {
    final isDark = config.isDark;
    // OLED 纯黑只在深色主题下成立（与老路同规矩）。
    final oled = oledMode && isDark;
    final surface = oled ? const Color(0xFF0C0C0E) : config.surfaceColor;
    final bgBase = config.backgroundColor;
    final presetColor = background.presetColor;
    final scaffoldBg = background.isImage || transparentScaffold
        ? Colors.transparent
        : (presetColor ?? bgBase);
    final chromeBg = presetColor ?? bgBase;
    final ink = config.textPrimary;
    final muted = config.textSecondary;

    var scheme = ColorScheme.fromSeed(
      seedColor: config.primaryColor,
      brightness: config.brightness,
    );
    scheme = scheme.copyWith(
      primary: config.primaryColor,
      onPrimary: config.selectedText,
      secondary: config.secondaryColor,
      tertiary: config.secondaryColor,
      surface: surface,
      onSurface: ink,
      onSurfaceVariant: muted,
      outline: config.dividerColor,
      outlineVariant: config.dividerColor,
      primaryContainer: Color.lerp(
        config.primaryColor,
        bgBase,
        isDark ? 0.72 : 0.82,
      ),
      onPrimaryContainer: ink,
      surfaceContainerLowest: oled ? Colors.black : bgBase,
      surfaceContainerLow: oled
          ? const Color(0xFF121215)
          : Color.lerp(surface, bgBase, 0.35),
      surfaceContainer: oled
          ? const Color(0xFF17171A)
          : Color.lerp(surface, bgBase, 0.55),
      surfaceContainerHigh: oled
          ? const Color(0xFF1F1F23)
          : Color.lerp(surface, bgBase, 0.7),
      surfaceContainerHighest: oled
          ? const Color(0xFF27272C)
          : Color.lerp(surface, bgBase, 0.8),
    );

    return ThemeData(
      colorScheme: scheme,
      useMaterial3: true,
      brightness: config.brightness,
      extensions: [config],
      scaffoldBackgroundColor: scaffoldBg,
      canvasColor: chromeBg,
      appBarTheme: AppBarTheme(
        backgroundColor: chromeBg,
        surfaceTintColor: Colors.transparent,
        scrolledUnderElevation: 0,
        elevation: 0,
        centerTitle: true,
        titleTextStyle: TextStyle(
          fontSize: 17,
          fontWeight: FontWeight.w600,
          color: ink,
          letterSpacing: -0.2,
        ),
        iconTheme: IconThemeData(size: 22, color: ink),
      ),
      cardTheme: CardThemeData(
        color: surface,
        elevation: 0,
        margin: EdgeInsets.zero,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(16),
          side: BorderSide(color: config.cardBorderColor, width: 0.6),
        ),
        clipBehavior: Clip.antiAlias,
      ),
      dialogTheme: DialogThemeData(
        backgroundColor: surface,
        surfaceTintColor: Colors.transparent,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(22),
          side: BorderSide(color: config.dividerColor, width: 0.6),
        ),
        titleTextStyle: TextStyle(
          fontSize: 18,
          fontWeight: FontWeight.w600,
          color: ink,
        ),
        contentTextStyle: TextStyle(fontSize: 14, color: muted, height: 1.4),
      ),
      popupMenuTheme: PopupMenuThemeData(
        color: surface,
        elevation: 12,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(18)),
        textStyle: TextStyle(fontSize: 14, color: ink),
      ),
      bottomSheetTheme: BottomSheetThemeData(
        backgroundColor: surface,
        modalBackgroundColor: surface,
        surfaceTintColor: Colors.transparent,
        shape: const RoundedRectangleBorder(
          borderRadius: BorderRadius.vertical(top: Radius.circular(22)),
        ),
        dragHandleColor: config.dividerColor,
        dragHandleSize: const Size(36, 4),
      ),
      dividerTheme: DividerThemeData(
        color: config.dividerColor,
        thickness: 0.6,
        space: 1,
      ),
      listTileTheme: ListTileThemeData(
        contentPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 2),
        dense: false,
        iconColor: muted,
        titleTextStyle: TextStyle(
          fontSize: 15,
          fontWeight: FontWeight.w500,
          color: ink,
        ),
        subtitleTextStyle: TextStyle(fontSize: 12.5, color: muted),
      ),
      chipTheme: ChipThemeData(
        backgroundColor: config.unselectedBg,
        selectedColor: config.selectedBg,
        checkmarkColor: config.selectedText,
        labelStyle: TextStyle(
          fontSize: 12,
          fontWeight: FontWeight.w600,
          color: ink,
        ),
        secondaryLabelStyle: TextStyle(
          fontSize: 12,
          fontWeight: FontWeight.w600,
          color: config.selectedText,
        ),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
        side: BorderSide.none,
      ),
      inputDecorationTheme: InputDecorationTheme(
        filled: true,
        fillColor: config.unselectedBg,
        hintStyle: TextStyle(color: muted),
        prefixIconColor: muted,
        suffixIconColor: muted,
        contentPadding: const EdgeInsets.symmetric(
          horizontal: 12,
          vertical: 11,
        ),
        border: OutlineInputBorder(
          borderRadius: BorderRadius.circular(14),
          borderSide: BorderSide.none,
        ),
        enabledBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(14),
          borderSide: BorderSide.none,
        ),
        focusedBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(14),
          borderSide: BorderSide(color: config.primaryColor, width: 0.8),
        ),
      ),
      filledButtonTheme: FilledButtonThemeData(
        style: FilledButton.styleFrom(
          backgroundColor: config.primaryColor,
          foregroundColor: config.selectedText,
          shape: const StadiumBorder(),
          minimumSize: const Size(64, 50),
          textStyle: const TextStyle(fontSize: 13, fontWeight: FontWeight.w600),
        ),
      ),
      outlinedButtonTheme: OutlinedButtonThemeData(
        style: OutlinedButton.styleFrom(
          foregroundColor: ink,
          side: BorderSide(color: config.dividerColor),
          shape: const StadiumBorder(),
          minimumSize: const Size(64, 44),
        ),
      ),
      textButtonTheme: TextButtonThemeData(
        style: TextButton.styleFrom(
          foregroundColor: config.primaryColor,
          shape: const StadiumBorder(),
        ),
      ),
      progressIndicatorTheme: ProgressIndicatorThemeData(
        color: config.primaryColor,
        linearTrackColor: Colors.transparent,
        circularTrackColor: Colors.transparent,
      ),
      navigationRailTheme: NavigationRailThemeData(
        backgroundColor: bgBase,
        selectedIconTheme: IconThemeData(color: config.primaryColor),
        unselectedIconTheme: IconThemeData(color: muted),
        selectedLabelTextStyle: TextStyle(color: config.primaryColor),
        unselectedLabelTextStyle: TextStyle(color: muted),
        indicatorColor: Colors.transparent,
      ),
      snackBarTheme: SnackBarThemeData(
        behavior: SnackBarBehavior.floating,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
        backgroundColor: isDark
            ? const Color(0xFF2C2C2E)
            : const Color(0xFF1C1C1E),
        contentTextStyle: const TextStyle(fontSize: 13, color: Colors.white),
      ),
    );
  }
}
