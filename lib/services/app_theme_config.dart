import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// 配色主题（火蚁 XP 主题＋主题切换的源头对位件，规格见
/// ~/workspace/huoyi_xp_theme_share_20261205/SHARE.md）。
///
/// 14 套火蚁主题的令牌逐字抄自源头文档 §2.1/§2.4；另登记凡人自家现行
/// 配色为「凡人金」深/浅两套。`fanrenAuto` 不是一套令牌，而是「未选
/// 主题」的存量状态：走原有 createTheme 老路（凡人金＋深浅模式），
/// 现行用户升级后观感不变；任选一套主题后整套界面按令牌换色。
enum AppThemeMode {
  fanrenAuto,
  xpWindows,
  purpleNeon,
  lightClean,
  goldVip,
  cyberBlue,
  kidFamily,
  minimalCard,
  retroFilm,
  tvBigScreen,
  leftCategories,
  cyanCyberNeon,
  redBlackNeon,
  pinkPurpleNeon,
  win7,
  fanrenGold,
  fanrenGoldLight;

  String get storageValue => name;

  bool get isFanrenAuto => this == AppThemeMode.fanrenAuto;

  /// 存量值解析：认得出的枚举名照用；存了非法值回落 XP（源头规格）；
  /// 键缺失由 store 按 fanrenAuto 处理（见 [AppThemeModeStore]）。
  static AppThemeMode fromStorage(Object? value) {
    if (value is String) {
      for (final mode in AppThemeMode.values) {
        if (mode.name == value) return mode;
      }
    }
    return AppThemeMode.xpWindows;
  }
}

/// 主题选择页的卡片顺序：XP 打头（本令的主角），凡人金两套次之，
/// 其余按火蚁枚举序。
const List<AppThemeMode> appThemeCardOrder = [
  AppThemeMode.xpWindows,
  AppThemeMode.fanrenGold,
  AppThemeMode.fanrenGoldLight,
  AppThemeMode.purpleNeon,
  AppThemeMode.lightClean,
  AppThemeMode.goldVip,
  AppThemeMode.cyberBlue,
  AppThemeMode.kidFamily,
  AppThemeMode.minimalCard,
  AppThemeMode.retroFilm,
  AppThemeMode.tvBigScreen,
  AppThemeMode.leftCategories,
  AppThemeMode.cyanCyberNeon,
  AppThemeMode.redBlackNeon,
  AppThemeMode.pinkPurpleNeon,
  AppThemeMode.win7,
];

/// 一套主题的全部配色令牌（20 字段，与火蚁 AppThemeConfig 同构）。
/// 作为 ThemeExtension 挂在 ThemeData 上，组件用 [AppThemeConfig.of]
/// 取当前令牌，不写死颜色。
@immutable
class AppThemeConfig extends ThemeExtension<AppThemeConfig> {
  const AppThemeConfig({
    required this.mode,
    required this.themeName,
    required this.primaryColor,
    required this.secondaryColor,
    required this.backgroundColor,
    required this.surfaceColor,
    required this.textPrimary,
    required this.textSecondary,
    required this.dividerColor,
    required this.selectedBg,
    required this.selectedText,
    required this.unselectedBg,
    required this.unselectedText,
    required this.backgroundGradientColors,
    required this.backgroundGradientDirection,
    required this.selectedGradientColors,
    required this.sidebarStyleName,
    required this.accentColor,
    required this.cardBorderColor,
    required this.glowColor,
    required this.glowBlur,
    required this.titleShadows,
    required this.subtitleShadows,
    required this.brightness,
  });

  final AppThemeMode mode;

  /// 设置页卡片名（火蚁 themeName）。
  final String themeName;
  final Color primaryColor;
  final Color secondaryColor;
  final Color backgroundColor;
  final Color surfaceColor;
  final Color textPrimary;
  final Color textSecondary;
  final Color dividerColor;
  final Color selectedBg;
  final Color selectedText;
  final Color unselectedBg;
  final Color unselectedText;

  /// 背景渐变色列；null = 无渐变（铺纯 backgroundColor）。
  final List<Color>? backgroundGradientColors;

  /// 0 = 左→右水平，1 = 上→下竖直，2 = 左上→右下对角。
  final int backgroundGradientDirection;
  final List<Color>? selectedGradientColors;

  /// 绑定的分类侧边栏样式名（火蚁口径）。凡人的分类页暂未按此分画法，
  /// 先登记数据、选择页展示用；消费端接入另行立项。
  final String sidebarStyleName;
  final Color accentColor;
  final Color cardBorderColor;
  final Color glowColor;
  final double glowBlur;
  final List<Shadow> titleShadows;
  final List<Shadow> subtitleShadows;
  final Brightness brightness;

  bool get isDark => brightness == Brightness.dark;

  LinearGradient? get backgroundGradient {
    final colors = backgroundGradientColors;
    if (colors == null || colors.length < 2) return null;
    return switch (backgroundGradientDirection) {
      1 => LinearGradient(
        begin: Alignment.topCenter,
        end: Alignment.bottomCenter,
        colors: colors,
      ),
      2 => LinearGradient(
        begin: Alignment.topLeft,
        end: Alignment.bottomRight,
        colors: colors,
      ),
      _ => LinearGradient(colors: colors),
    };
  }

  LinearGradient? get selectedGradient {
    final colors = selectedGradientColors;
    if (colors == null || colors.length < 2) return null;
    return LinearGradient(colors: colors);
  }

  static AppThemeConfig of(BuildContext context) =>
      Theme.of(context).extension<AppThemeConfig>() ??
      AppThemeConfig.forTheme(
        AppThemeModeStore.instance.value.isFanrenAuto
            ? AppThemeMode.fanrenGold
            : AppThemeModeStore.instance.value,
      );

  static AppThemeConfig forTheme(AppThemeMode mode) => switch (mode) {
    AppThemeMode.xpWindows => _xp,
    AppThemeMode.purpleNeon => _purpleNeon,
    AppThemeMode.lightClean => _lightClean,
    AppThemeMode.goldVip => _goldVip,
    AppThemeMode.cyberBlue => _cyberBlue,
    AppThemeMode.kidFamily => _kidFamily,
    AppThemeMode.minimalCard => _minimalCard,
    AppThemeMode.retroFilm => _retroFilm,
    AppThemeMode.tvBigScreen => _tvBigScreen,
    AppThemeMode.leftCategories => _leftCategories,
    AppThemeMode.cyanCyberNeon => _cyanCyberNeon,
    AppThemeMode.redBlackNeon => _redBlackNeon,
    AppThemeMode.pinkPurpleNeon => _pinkPurpleNeon,
    AppThemeMode.win7 => _win7,
    AppThemeMode.fanrenGold => _fanrenGold,
    AppThemeMode.fanrenGoldLight => _fanrenGoldLight,
    // fanrenAuto 没有自己的令牌（走老路）；问到时回凡人金深，永不喂给
    // createTheme 的令牌路径（main 接线以 isFanrenAuto 分流）。
    AppThemeMode.fanrenAuto => _fanrenGold,
  };

  // ── XP（源头 §2.1 全表逐字） ─────────────────────────────────────
  static const _xp = AppThemeConfig(
    mode: AppThemeMode.xpWindows,
    themeName: 'XP',
    primaryColor: Color(0xFF245EDC),
    secondaryColor: Color(0xFF3F8CF3),
    backgroundColor: Color(0xFFECE9D8),
    surfaceColor: Color(0xFFFFFFFF),
    textPrimary: Color(0xFF1A1A1A),
    textSecondary: Color(0xFF4A4A4A),
    dividerColor: Color(0xFFD4D0C8),
    selectedBg: Color(0xFF245EDC),
    selectedText: Color(0xFFFFFFFF),
    unselectedBg: Color(0xFFF1F1EA),
    unselectedText: Color(0xFF4A4A4A),
    backgroundGradientColors: [Color(0xFF5A7EDC), Color(0xFF245EDC)],
    backgroundGradientDirection: 1,
    selectedGradientColors: [Color(0xFF3F8CF3), Color(0xFF245EDC)],
    sidebarStyleName: 'lightSidebar',
    accentColor: Color(0xFF3D9E3D),
    cardBorderColor: Color(0xFFD4D0C8),
    glowColor: Color(0xFF245EDC),
    glowBlur: 0,
    titleShadows: [],
    subtitleShadows: [],
    brightness: Brightness.light,
  );

  // ── 其余 13 套（源头 §2.4 速览逐字，方向/阴影按表注） ───────────
  static const _purpleNeon = AppThemeConfig(
    mode: AppThemeMode.purpleNeon,
    themeName: '紫蓝霓虹',
    primaryColor: Color(0xFFE040FB),
    secondaryColor: Color(0xFF00BCD4),
    backgroundColor: Color(0xFF14102A),
    surfaceColor: Color(0xFF1F1A3C),
    textPrimary: Color(0xFFFFFFFF),
    textSecondary: Color(0xFFB3E5FC),
    dividerColor: Color(0x1FFFFFFF),
    selectedBg: Color(0xFFE040FB),
    selectedText: Color(0xFFFFFFFF),
    unselectedBg: Color(0x1FFFFFFF),
    unselectedText: Color(0xB3FFFFFF),
    backgroundGradientColors: [
      Color(0xFF6A0572),
      Color(0xFF1A2980),
      Color(0xFF000000),
    ],
    backgroundGradientDirection: 2,
    selectedGradientColors: [Color(0xFFE040FB), Color(0xFF00BCD4)],
    sidebarStyleName: 'darkSidebar',
    accentColor: Color(0xFFFF2EC6),
    cardBorderColor: Color(0xFF00E5FF),
    glowColor: Color(0xFF00BCD4),
    glowBlur: 18,
    titleShadows: [
      Shadow(color: Color(0xFFE040FB), blurRadius: 12),
      Shadow(color: Color(0xFF00BCD4), blurRadius: 12),
    ],
    subtitleShadows: [Shadow(color: Color(0xFF00BCD4), blurRadius: 8)],
    brightness: Brightness.dark,
  );

  static const _lightClean = AppThemeConfig(
    mode: AppThemeMode.lightClean,
    themeName: '浅色清爽',
    primaryColor: Color(0xFF2196F3),
    secondaryColor: Color(0xFF64B5F6),
    backgroundColor: Color(0xFFF7F9FC),
    surfaceColor: Color(0xFFFFFFFF),
    textPrimary: Color(0xFF1A1A1A),
    textSecondary: Color(0xFF757575),
    dividerColor: Color(0xFFEEEEEE),
    selectedBg: Color(0xFF2196F3),
    selectedText: Color(0xFFFFFFFF),
    unselectedBg: Color(0xFFF1F5F9),
    unselectedText: Color(0xFF616161),
    backgroundGradientColors: null,
    backgroundGradientDirection: 0,
    selectedGradientColors: null,
    sidebarStyleName: 'lightSidebar',
    accentColor: Color(0xFF2196F3),
    cardBorderColor: Color(0xFFEEEEEE),
    glowColor: Color(0xFF2196F3),
    glowBlur: 0,
    titleShadows: [],
    subtitleShadows: [],
    brightness: Brightness.light,
  );

  static const _goldVip = AppThemeConfig(
    mode: AppThemeMode.goldVip,
    themeName: '黑金VIP',
    primaryColor: Color(0xFFFFC107),
    secondaryColor: Color(0xFF8D6E00),
    backgroundColor: Color(0xFF121212),
    surfaceColor: Color(0xFF1E1E1E),
    textPrimary: Color(0xFFFFF8E1),
    textSecondary: Color(0xFFBFA570),
    dividerColor: Color(0x1FFFFFFF),
    selectedBg: Color(0xFFFFC107),
    selectedText: Color(0xFF000000),
    unselectedBg: Color(0xFF2C2C2C),
    unselectedText: Color(0xFFBFA570),
    backgroundGradientColors: [Color(0xFF121212), Color(0xFF2C2416)],
    backgroundGradientDirection: 0,
    selectedGradientColors: [Color(0xFFFFC107), Color(0xFF8D6E00)],
    sidebarStyleName: 'goldSidebar',
    accentColor: Color(0xFFFFC107),
    cardBorderColor: Color(0x1FFFFFFF),
    glowColor: Color(0xFFFFC107),
    glowBlur: 0,
    titleShadows: [],
    subtitleShadows: [],
    brightness: Brightness.dark,
  );

  static const _cyberBlue = AppThemeConfig(
    mode: AppThemeMode.cyberBlue,
    themeName: '赛博蓝绿',
    primaryColor: Color(0xFF00FFD5),
    secondaryColor: Color(0xFF00B4D8),
    backgroundColor: Color(0xFF051428),
    surfaceColor: Color(0xFF0B2545),
    textPrimary: Color(0xFFFFFFFF),
    textSecondary: Color(0xB3FFFFFF),
    dividerColor: Color(0x3300FFD5),
    selectedBg: Color(0xFF00FFD5),
    selectedText: Color(0xFF000000),
    unselectedBg: Color(0xFF0B2545),
    unselectedText: Color(0xB3FFFFFF),
    backgroundGradientColors: [Color(0xFF051428), Color(0xFF003566)],
    backgroundGradientDirection: 0,
    selectedGradientColors: [Color(0xFF00FFD5), Color(0xFF00B4D8)],
    sidebarStyleName: 'cyberSidebar',
    accentColor: Color(0xFF00FFD5),
    cardBorderColor: Color(0x3300FFD5),
    glowColor: Color(0xFF00FFD5),
    glowBlur: 0,
    titleShadows: [],
    subtitleShadows: [],
    brightness: Brightness.dark,
  );

  static const _kidFamily = AppThemeConfig(
    mode: AppThemeMode.kidFamily,
    themeName: '亲子儿童',
    primaryColor: Color(0xFFFF7096),
    secondaryColor: Color(0xFFFFD166),
    backgroundColor: Color(0xFFFFF4F8),
    surfaceColor: Color(0xFFFFFFFF),
    textPrimary: Color(0xFF333333),
    textSecondary: Color(0xFF777777),
    dividerColor: Color(0xFFFFE4F0),
    selectedBg: Color(0xFFFF7096),
    selectedText: Color(0xFFFFFFFF),
    unselectedBg: Color(0xFFFFE4F0),
    unselectedText: Color(0xFF777777),
    backgroundGradientColors: [Color(0xFFFFF4F8), Color(0xFFE4F7FF)],
    backgroundGradientDirection: 0,
    selectedGradientColors: [Color(0xFFFF7096), Color(0xFFFFD166)],
    sidebarStyleName: 'colorBlockSidebar',
    accentColor: Color(0xFFFF7096),
    cardBorderColor: Color(0xFFFFE4F0),
    glowColor: Color(0xFFFF7096),
    glowBlur: 0,
    titleShadows: [],
    subtitleShadows: [],
    brightness: Brightness.light,
  );

  static const _minimalCard = AppThemeConfig(
    mode: AppThemeMode.minimalCard,
    themeName: '极简卡片',
    primaryColor: Color(0xFF000000),
    secondaryColor: Color(0xFFB00020),
    backgroundColor: Color(0xFFF5F5F5),
    surfaceColor: Color(0xFFFFFFFF),
    textPrimary: Color(0xDD000000),
    textSecondary: Color(0x8A000000),
    dividerColor: Color(0xFFEEEEEE),
    selectedBg: Color(0xFF000000),
    selectedText: Color(0xFFFFFFFF),
    unselectedBg: Color(0xFFFAFAFA),
    unselectedText: Color(0x8A000000),
    backgroundGradientColors: null,
    backgroundGradientDirection: 0,
    selectedGradientColors: null,
    sidebarStyleName: 'miniIconSidebar',
    accentColor: Color(0xFF000000),
    cardBorderColor: Color(0xFFEEEEEE),
    glowColor: Color(0xFF000000),
    glowBlur: 0,
    titleShadows: [],
    subtitleShadows: [],
    brightness: Brightness.light,
  );

  static const _retroFilm = AppThemeConfig(
    mode: AppThemeMode.retroFilm,
    themeName: '复古胶片',
    primaryColor: Color(0xFFC8894B),
    secondaryColor: Color(0xFF6F4E37),
    backgroundColor: Color(0xFF2B1F14),
    surfaceColor: Color(0xFF3A2A1C),
    textPrimary: Color(0xFFF5E6D3),
    textSecondary: Color(0xFFC9B896),
    dividerColor: Color(0xFF6F4E37),
    selectedBg: Color(0xFFC8894B),
    selectedText: Color(0xFF000000),
    unselectedBg: Color(0xFF3A2A1C),
    unselectedText: Color(0xFFC9B896),
    backgroundGradientColors: [Color(0xFF2B1F14), Color(0xFF4A3520)],
    backgroundGradientDirection: 0,
    selectedGradientColors: [Color(0xFFC8894B), Color(0xFF6F4E37)],
    sidebarStyleName: 'foldFilterSidebar',
    accentColor: Color(0xFFC8894B),
    cardBorderColor: Color(0xFF6F4E37),
    glowColor: Color(0xFFC8894B),
    glowBlur: 0,
    titleShadows: [],
    subtitleShadows: [],
    brightness: Brightness.dark,
  );

  static const _tvBigScreen = AppThemeConfig(
    mode: AppThemeMode.tvBigScreen,
    themeName: '大屏TV',
    primaryColor: Color(0xFF40C9FF),
    secondaryColor: Color(0xFF7B66FF),
    backgroundColor: Color(0xFF0A0E27),
    surfaceColor: Color(0xFF141A3A),
    textPrimary: Color(0xFFFFFFFF),
    textSecondary: Color(0xB3FFFFFF),
    dividerColor: Color(0x1FFFFFFF),
    selectedBg: Color(0xFF40C9FF),
    selectedText: Color(0xFF000000),
    unselectedBg: Color(0xFF141A3A),
    unselectedText: Color(0xB3FFFFFF),
    backgroundGradientColors: [Color(0xFF0A0E27), Color(0xFF141A3A)],
    backgroundGradientDirection: 0,
    selectedGradientColors: [Color(0xFF40C9FF), Color(0xFF7B66FF)],
    sidebarStyleName: 'tvWideSidebar',
    accentColor: Color(0xFF40C9FF),
    cardBorderColor: Color(0x1FFFFFFF),
    glowColor: Color(0xFF40C9FF),
    glowBlur: 0,
    titleShadows: [],
    subtitleShadows: [],
    brightness: Brightness.dark,
  );

  static const _leftCategories = AppThemeConfig(
    mode: AppThemeMode.leftCategories,
    themeName: '左侧分类',
    primaryColor: Color(0xFF22D3EE),
    secondaryColor: Color(0xFFE847A2),
    backgroundColor: Color(0xFF120E2B),
    surfaceColor: Color(0xFF1E1838),
    textPrimary: Color(0xFFFFFFFF),
    textSecondary: Color(0xB3FFFFFF),
    dividerColor: Color(0x1FFFFFFF),
    selectedBg: Color(0xFF22D3EE),
    selectedText: Color(0xFF000000),
    unselectedBg: Color(0x1FFFFFFF),
    unselectedText: Color(0xB3FFFFFF),
    backgroundGradientColors: [Color(0xFF2A1B5E), Color(0xFF0E3A5C)],
    backgroundGradientDirection: 2,
    selectedGradientColors: [Color(0xFF22D3EE), Color(0xFFE847A2)],
    sidebarStyleName: 'leftCategorySidebar',
    accentColor: Color(0xFF22D3EE),
    cardBorderColor: Color(0x1FFFFFFF),
    glowColor: Color(0xFF22D3EE),
    glowBlur: 0,
    titleShadows: [],
    subtitleShadows: [],
    brightness: Brightness.dark,
  );

  static const _cyanCyberNeon = AppThemeConfig(
    mode: AppThemeMode.cyanCyberNeon,
    themeName: '青绿赛博',
    primaryColor: Color(0xFF1DE9B6),
    secondaryColor: Color(0xFF00E676),
    backgroundColor: Color(0xFF001A1A),
    surfaceColor: Color(0xFF0B2B25),
    textPrimary: Color(0xFFFFFFFF),
    textSecondary: Color(0xFFB9F6CA),
    dividerColor: Color(0x1FFFFFFF),
    selectedBg: Color(0xFF1DE9B6),
    selectedText: Color(0xFF000000),
    unselectedBg: Color(0x1FFFFFFF),
    unselectedText: Color(0xFFB9F6CA),
    backgroundGradientColors: [
      Color(0xFF004D40),
      Color(0xFF001A1A),
      Color(0xFF000000),
    ],
    backgroundGradientDirection: 2,
    selectedGradientColors: [Color(0xFF1DE9B6), Color(0xFF00E676)],
    sidebarStyleName: 'cyberSidebar',
    accentColor: Color(0xFF76FF03),
    cardBorderColor: Color(0xFF1DE9B6),
    glowColor: Color(0xFF1DE9B6),
    glowBlur: 22,
    titleShadows: [
      Shadow(color: Color(0xFF1DE9B6), blurRadius: 14),
      Shadow(color: Color(0xFF00E676), blurRadius: 10),
    ],
    subtitleShadows: [Shadow(color: Color(0xFF1DE9B6), blurRadius: 8)],
    brightness: Brightness.dark,
  );

  static const _redBlackNeon = AppThemeConfig(
    mode: AppThemeMode.redBlackNeon,
    themeName: '红黑霓虹',
    primaryColor: Color(0xFFFF1744),
    secondaryColor: Color(0xFFFF5252),
    backgroundColor: Color(0xFF1A0000),
    surfaceColor: Color(0xFF2B0B0B),
    textPrimary: Color(0xFFFFFFFF),
    textSecondary: Color(0xFFFFCDD2),
    dividerColor: Color(0x1FFFFFFF),
    selectedBg: Color(0xFFFF1744),
    selectedText: Color(0xFFFFFFFF),
    unselectedBg: Color(0x1FFFFFFF),
    unselectedText: Color(0xFFFFCDD2),
    backgroundGradientColors: [
      Color(0xFF4A0000),
      Color(0xFF1A0000),
      Color(0xFF000000),
    ],
    backgroundGradientDirection: 2,
    selectedGradientColors: [Color(0xFFFF1744), Color(0xFFFF5252)],
    sidebarStyleName: 'darkSidebar',
    accentColor: Color(0xFFFF8A80),
    cardBorderColor: Color(0xFFFF1744),
    glowColor: Color(0xFFFF1744),
    glowBlur: 20,
    titleShadows: [
      Shadow(color: Color(0xFFFF1744), blurRadius: 14),
      Shadow(color: Color(0xFFFF5252), blurRadius: 10),
    ],
    subtitleShadows: [Shadow(color: Color(0xFFFF1744), blurRadius: 8)],
    brightness: Brightness.dark,
  );

  static const _pinkPurpleNeon = AppThemeConfig(
    mode: AppThemeMode.pinkPurpleNeon,
    themeName: '粉紫霓虹',
    primaryColor: Color(0xFFFF4081),
    secondaryColor: Color(0xFFE040FB),
    backgroundColor: Color(0xFF1A0033),
    surfaceColor: Color(0xFF2A0A4A),
    textPrimary: Color(0xFFFFFFFF),
    textSecondary: Color(0xFFF8BBD0),
    dividerColor: Color(0x1FFFFFFF),
    selectedBg: Color(0xFFFF4081),
    selectedText: Color(0xFFFFFFFF),
    unselectedBg: Color(0x1FFFFFFF),
    unselectedText: Color(0xFFF8BBD0),
    backgroundGradientColors: [
      Color(0xFFF06292),
      Color(0xFF4A148C),
      Color(0xFF1A0033),
    ],
    backgroundGradientDirection: 0,
    selectedGradientColors: [Color(0xFFFF4081), Color(0xFFE040FB)],
    sidebarStyleName: 'colorBlockSidebar',
    accentColor: Color(0xFFD500F9),
    cardBorderColor: Color(0xFFFF4081),
    glowColor: Color(0xFFE040FB),
    glowBlur: 16,
    titleShadows: [
      Shadow(color: Color(0xFFFF4081), blurRadius: 12),
      Shadow(color: Color(0xFFE040FB), blurRadius: 12),
    ],
    subtitleShadows: [Shadow(color: Color(0xFFFF4081), blurRadius: 8)],
    brightness: Brightness.dark,
  );

  static const _win7 = AppThemeConfig(
    mode: AppThemeMode.win7,
    themeName: 'Win7',
    primaryColor: Color(0xFF0078D4),
    secondaryColor: Color(0xFF1E88E5),
    backgroundColor: Color(0xFF002147),
    surfaceColor: Color(0xFF202020),
    textPrimary: Color(0xFFFFFFFF),
    textSecondary: Color(0xB3FFFFFF),
    dividerColor: Color(0x1FFFFFFF),
    selectedBg: Color(0xFF0078D4),
    selectedText: Color(0xFFFFFFFF),
    unselectedBg: Color(0x1FFFFFFF),
    unselectedText: Color(0xB3FFFFFF),
    backgroundGradientColors: [
      Color(0xFF0F4C81),
      Color(0xFF1E88E5),
      Color(0xFF002147),
    ],
    backgroundGradientDirection: 1,
    selectedGradientColors: [Color(0xFF0078D4), Color(0xFF1E88E5)],
    sidebarStyleName: 'darkSidebar',
    accentColor: Color(0xFF0078D4),
    cardBorderColor: Color(0x1FFFFFFF),
    glowColor: Color(0xFF0078D4),
    glowBlur: 0,
    titleShadows: [],
    subtitleShadows: [],
    brightness: Brightness.dark,
  );

  // ── 凡人金（自家现行配色登记成主题，值提炼自 AppTheme/HomePalette） ──
  static const _fanrenGold = AppThemeConfig(
    mode: AppThemeMode.fanrenGold,
    themeName: '凡人金 · 深',
    primaryColor: Color(0xFFD4AF37),
    secondaryColor: Color(0xFF5BD6A0),
    backgroundColor: Color(0xFF1E1D38),
    surfaceColor: Color(0xFF262543),
    textPrimary: Color(0xFFF5F1EB),
    textSecondary: Color(0xFFA7A39E),
    dividerColor: Color(0xFF3A3860),
    selectedBg: Color(0xFFD4AF37),
    selectedText: Color(0xFFFFFFFF),
    unselectedBg: Color(0xFF232240),
    unselectedText: Color(0xFFA7A39E),
    backgroundGradientColors: null,
    backgroundGradientDirection: 0,
    selectedGradientColors: null,
    sidebarStyleName: 'darkSidebar',
    accentColor: Color(0xFFD4AF37),
    cardBorderColor: Color(0xFF3A3860),
    glowColor: Color(0xFFD4AF37),
    glowBlur: 0,
    titleShadows: [],
    subtitleShadows: [],
    brightness: Brightness.dark,
  );

  static const _fanrenGoldLight = AppThemeConfig(
    mode: AppThemeMode.fanrenGoldLight,
    themeName: '凡人金 · 浅',
    primaryColor: Color(0xFF9C7C1C),
    secondaryColor: Color(0xFF1E9E6A),
    backgroundColor: Color(0xFFEAF2F8),
    surfaceColor: Color(0xFFFFFFFF),
    textPrimary: Color(0xFF262522),
    textSecondary: Color(0xFF706C66),
    dividerColor: Color(0xFFD8E2EC),
    selectedBg: Color(0xFF9C7C1C),
    selectedText: Color(0xFFFFFFFF),
    unselectedBg: Color(0xFFEAF2F8),
    unselectedText: Color(0xFF706C66),
    backgroundGradientColors: null,
    backgroundGradientDirection: 0,
    selectedGradientColors: null,
    sidebarStyleName: 'lightSidebar',
    accentColor: Color(0xFF4A90D9),
    cardBorderColor: Color(0xFFD8E2EC),
    glowColor: Color(0xFF9C7C1C),
    glowBlur: 0,
    titleShadows: [],
    subtitleShadows: [],
    brightness: Brightness.light,
  );

  @override
  AppThemeConfig copyWith({
    AppThemeMode? mode,
    String? themeName,
    Color? primaryColor,
    Color? secondaryColor,
    Color? backgroundColor,
    Color? surfaceColor,
    Color? textPrimary,
    Color? textSecondary,
    Color? dividerColor,
    Color? selectedBg,
    Color? selectedText,
    Color? unselectedBg,
    Color? unselectedText,
    List<Color>? backgroundGradientColors,
    int? backgroundGradientDirection,
    List<Color>? selectedGradientColors,
    String? sidebarStyleName,
    Color? accentColor,
    Color? cardBorderColor,
    Color? glowColor,
    double? glowBlur,
    List<Shadow>? titleShadows,
    List<Shadow>? subtitleShadows,
    Brightness? brightness,
  }) => AppThemeConfig(
    mode: mode ?? this.mode,
    themeName: themeName ?? this.themeName,
    primaryColor: primaryColor ?? this.primaryColor,
    secondaryColor: secondaryColor ?? this.secondaryColor,
    backgroundColor: backgroundColor ?? this.backgroundColor,
    surfaceColor: surfaceColor ?? this.surfaceColor,
    textPrimary: textPrimary ?? this.textPrimary,
    textSecondary: textSecondary ?? this.textSecondary,
    dividerColor: dividerColor ?? this.dividerColor,
    selectedBg: selectedBg ?? this.selectedBg,
    selectedText: selectedText ?? this.selectedText,
    unselectedBg: unselectedBg ?? this.unselectedBg,
    unselectedText: unselectedText ?? this.unselectedText,
    backgroundGradientColors:
        backgroundGradientColors ?? this.backgroundGradientColors,
    backgroundGradientDirection:
        backgroundGradientDirection ?? this.backgroundGradientDirection,
    selectedGradientColors:
        selectedGradientColors ?? this.selectedGradientColors,
    sidebarStyleName: sidebarStyleName ?? this.sidebarStyleName,
    accentColor: accentColor ?? this.accentColor,
    cardBorderColor: cardBorderColor ?? this.cardBorderColor,
    glowColor: glowColor ?? this.glowColor,
    glowBlur: glowBlur ?? this.glowBlur,
    titleShadows: titleShadows ?? this.titleShadows,
    subtitleShadows: subtitleShadows ?? this.subtitleShadows,
    brightness: brightness ?? this.brightness,
  );

  @override
  ThemeExtension<AppThemeConfig> lerp(
    ThemeExtension<AppThemeConfig>? other,
    double t,
  ) {
    if (other is! AppThemeConfig) return this;
    Color blend(Color a, Color b) => Color.lerp(a, b, t) ?? a;
    List<Color>? blendList(List<Color>? a, List<Color>? b) {
      if (a == null || b == null || a.length != b.length) {
        return t < .5 ? a : b;
      }
      return [for (var i = 0; i < a.length; i++) blend(a[i], b[i])];
    }

    return AppThemeConfig(
      mode: t < .5 ? mode : other.mode,
      themeName: t < .5 ? themeName : other.themeName,
      primaryColor: blend(primaryColor, other.primaryColor),
      secondaryColor: blend(secondaryColor, other.secondaryColor),
      backgroundColor: blend(backgroundColor, other.backgroundColor),
      surfaceColor: blend(surfaceColor, other.surfaceColor),
      textPrimary: blend(textPrimary, other.textPrimary),
      textSecondary: blend(textSecondary, other.textSecondary),
      dividerColor: blend(dividerColor, other.dividerColor),
      selectedBg: blend(selectedBg, other.selectedBg),
      selectedText: blend(selectedText, other.selectedText),
      unselectedBg: blend(unselectedBg, other.unselectedBg),
      unselectedText: blend(unselectedText, other.unselectedText),
      backgroundGradientColors: blendList(
        backgroundGradientColors,
        other.backgroundGradientColors,
      ),
      backgroundGradientDirection: t < .5
          ? backgroundGradientDirection
          : other.backgroundGradientDirection,
      selectedGradientColors: blendList(
        selectedGradientColors,
        other.selectedGradientColors,
      ),
      sidebarStyleName: t < .5 ? sidebarStyleName : other.sidebarStyleName,
      accentColor: blend(accentColor, other.accentColor),
      cardBorderColor: blend(cardBorderColor, other.cardBorderColor),
      glowColor: blend(glowColor, other.glowColor),
      glowBlur: glowBlur + (other.glowBlur - glowBlur) * t,
      titleShadows: t < .5 ? titleShadows : other.titleShadows,
      subtitleShadows: t < .5 ? subtitleShadows : other.subtitleShadows,
      brightness: t < .5 ? brightness : other.brightness,
    );
  }
}

/// 当前选中的配色主题（唯一真源）。写法照 AppThemeStyleStore：选择
/// 立即生效、写盘串行化、后写者胜。键缺失 = fanrenAuto（存量行为）；
/// 存了非法值 = 回落 XP（源头规格，见 [AppThemeMode.fromStorage]）。
class AppThemeModeStore extends ValueNotifier<AppThemeMode> {
  AppThemeModeStore({Future<SharedPreferences> Function()? preferences})
    : _preferences = preferences ?? SharedPreferences.getInstance,
      super(AppThemeMode.fanrenAuto);

  static final instance = AppThemeModeStore();
  static const storageKey = 'appThemeMode';

  final Future<SharedPreferences> Function() _preferences;
  Future<void>? _loading;
  Future<void> _writes = Future<void>.value();
  bool _loaded = false;
  int _revision = 0;

  Future<void> load() {
    if (_loaded) return Future<void>.value();
    return _loading ??= _load();
  }

  Future<void> _load() async {
    final revision = _revision;
    try {
      final prefs = await _preferences();
      if (revision == _revision && _revision == 0) {
        final stored = prefs.get(storageKey);
        value = stored == null
            ? AppThemeMode.fanrenAuto
            : AppThemeMode.fromStorage(stored);
      }
      _loaded = true;
    } catch (_) {
      // 外观偏好读不到不许挡启动；保持 fanrenAuto，下次 load 再试。
    } finally {
      _loading = null;
    }
  }

  /// 点选即时生效。返回 false = 本会话已切换但落盘失败。
  Future<bool> select(AppThemeMode mode) {
    ++_revision;
    value = mode;
    final saved = _writes.then((_) async {
      try {
        final prefs = await _preferences();
        return await prefs.setString(storageKey, mode.storageValue);
      } catch (_) {
        return false;
      }
    });
    _writes = saved.then<void>((_) {});
    return saved;
  }
}

/// 底部导航按当前主题令牌的取色（照源头 §3.1 胶囊栏规格：栏面 =
/// surface 94%、边框 = divider、选中 = primary、未选 = textSecondary、
/// 指示器 = primary 淡底）。main 外壳在选了主题时用它给
/// EditableBottomNavBar 与 dock 喂色；fanrenAuto 走老路不经这里。
class AppNavColors {
  const AppNavColors({
    required this.dockColor,
    required this.dockBorder,
    required this.selected,
    required this.selectedLabel,
    required this.unselected,
    required this.indicator,
  });

  final Color dockColor;
  final Color dockBorder;
  final Color selected;
  final Color selectedLabel;
  final Color unselected;
  final Color indicator;

  static AppNavColors forConfig(AppThemeConfig config) => AppNavColors(
    dockColor: config.surfaceColor.withValues(alpha: 0.94),
    dockBorder: config.dividerColor,
    selected: config.primaryColor,
    selectedLabel: config.primaryColor,
    unselected: config.textSecondary,
    indicator: config.primaryColor.withValues(alpha: 0.16),
  );
}
