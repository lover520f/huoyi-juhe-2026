import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:fqapp/pages/theme_settings_page.dart';
import 'package:fqapp/services/app_theme.dart';
import 'package:fqapp/services/app_theme_config.dart';
import 'package:fqapp/widgets/editable_bottom_nav_bar.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('令牌表与源头对位', () {
    test('XP 全表逐字（源头 §2.1）', () {
      final xp = AppThemeConfig.forTheme(AppThemeMode.xpWindows);
      expect(xp.themeName, 'XP');
      expect(xp.primaryColor, const Color(0xFF245EDC));
      expect(xp.secondaryColor, const Color(0xFF3F8CF3));
      expect(xp.backgroundColor, const Color(0xFFECE9D8));
      expect(xp.surfaceColor, const Color(0xFFFFFFFF));
      expect(xp.textPrimary, const Color(0xFF1A1A1A));
      expect(xp.textSecondary, const Color(0xFF4A4A4A));
      expect(xp.dividerColor, const Color(0xFFD4D0C8));
      expect(xp.selectedBg, const Color(0xFF245EDC));
      expect(xp.selectedText, const Color(0xFFFFFFFF));
      expect(xp.unselectedBg, const Color(0xFFF1F1EA));
      expect(xp.unselectedText, const Color(0xFF4A4A4A));
      expect(xp.backgroundGradientColors, [
        const Color(0xFF5A7EDC),
        const Color(0xFF245EDC),
      ]);
      expect(xp.selectedGradientColors, [
        const Color(0xFF3F8CF3),
        const Color(0xFF245EDC),
      ]);
      expect(xp.accentColor, const Color(0xFF3D9E3D));
      expect(xp.cardBorderColor, const Color(0xFFD4D0C8));
      expect(xp.glowBlur, 0);
      expect(xp.brightness, Brightness.light);
    });

    test('其余主题抽查（源头 §2.4）', () {
      final gold = AppThemeConfig.forTheme(AppThemeMode.goldVip);
      expect(gold.primaryColor, const Color(0xFFFFC107));
      expect(gold.selectedText, const Color(0xFF000000));
      expect(gold.brightness, Brightness.dark);
      final win7 = AppThemeConfig.forTheme(AppThemeMode.win7);
      expect(win7.primaryColor, const Color(0xFF0078D4));
      expect(win7.backgroundColor, const Color(0xFF002147));
      final neon = AppThemeConfig.forTheme(AppThemeMode.purpleNeon);
      expect(neon.glowBlur, 18);
      expect(neon.titleShadows, hasLength(2));
      final minimal = AppThemeConfig.forTheme(AppThemeMode.minimalCard);
      expect(minimal.backgroundGradientColors, isNull);
      expect(minimal.selectedGradientColors, isNull);
      // 16 套卡片齐全（含凡人金两套），无重复。
      expect(appThemeCardOrder, hasLength(16));
      expect(appThemeCardOrder.toSet(), hasLength(16));
    });

    test('fromStorage：合法名 round-trip、非法值回落 XP', () {
      for (final mode in AppThemeMode.values) {
        expect(AppThemeMode.fromStorage(mode.name), mode);
      }
      expect(AppThemeMode.fromStorage('nonsense'), AppThemeMode.xpWindows);
      expect(AppThemeMode.fromStorage(42), AppThemeMode.xpWindows);
    });
  });

  group('AppThemeModeStore 持久化', () {
    test('无键 = fanrenAuto（存量行为）', () async {
      SharedPreferences.setMockInitialValues({});
      final store = AppThemeModeStore();
      await store.load();
      expect(store.value, AppThemeMode.fanrenAuto);
    });

    test('选择落盘、新实例读回（重启不丢）', () async {
      SharedPreferences.setMockInitialValues({});
      final store = AppThemeModeStore();
      await store.load();
      expect(await store.select(AppThemeMode.goldVip), isTrue);
      expect(store.value, AppThemeMode.goldVip);
      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getString('appThemeMode'), 'goldVip');
      final reopened = AppThemeModeStore();
      await reopened.load();
      expect(reopened.value, AppThemeMode.goldVip);
    });

    test('存了非法值回落 XP', () async {
      SharedPreferences.setMockInitialValues({'appThemeMode': 'bogus'});
      final store = AppThemeModeStore();
      await store.load();
      expect(store.value, AppThemeMode.xpWindows);
    });
  });

  group('createTheme 令牌派生', () {
    test('XP：主色/底色/面色按 §2.2 派生，令牌挂 extension', () {
      final xp = AppThemeConfig.forTheme(AppThemeMode.xpWindows);
      final theme = AppTheme.createTheme(Brightness.light, config: xp);
      expect(theme.colorScheme.primary, const Color(0xFF245EDC));
      expect(theme.colorScheme.surface, const Color(0xFFFFFFFF));
      expect(theme.colorScheme.onSurface, const Color(0xFF1A1A1A));
      expect(theme.scaffoldBackgroundColor, const Color(0xFFECE9D8));
      expect(theme.brightness, Brightness.light);
      expect(theme.extension<AppThemeConfig>()?.mode, AppThemeMode.xpWindows);
    });

    test('黑金VIP：深色亮度与主色', () {
      final gold = AppThemeConfig.forTheme(AppThemeMode.goldVip);
      final theme = AppTheme.createTheme(Brightness.dark, config: gold);
      expect(theme.colorScheme.primary, const Color(0xFFFFC107));
      expect(theme.brightness, Brightness.dark);
      expect(theme.scaffoldBackgroundColor, const Color(0xFF121212));
    });

    test('老路不变：无 config 时仍是凡人金，extension 为凡人金', () {
      final dark = AppTheme.createTheme(Brightness.dark);
      expect(dark.colorScheme.primary, const Color(0xFFD4AF37));
      expect(dark.extension<AppThemeConfig>()?.mode, AppThemeMode.fanrenGold);
      final light = AppTheme.createTheme(Brightness.light);
      expect(light.colorScheme.primary, const Color(0xFF9C7C1C));
      expect(
        light.extension<AppThemeConfig>()?.mode,
        AppThemeMode.fanrenGoldLight,
      );
    });
  });

  group('导航栏取色（AppNavColors）', () {
    test('XP：面 94%、选中主色、未选次字（源头 §3.1）', () {
      final colors = AppNavColors.forConfig(
        AppThemeConfig.forTheme(AppThemeMode.xpWindows),
      );
      expect(colors.dockColor, const Color(0xFFFFFFFF).withValues(alpha: 0.94));
      expect(colors.dockBorder, const Color(0xFFD4D0C8));
      expect(colors.selected, const Color(0xFF245EDC));
      expect(colors.unselected, const Color(0xFF4A4A4A));
    });
  });

  testWidgets('切换主题：Material 界面与底栏成套换色、即时生效', (tester) async {
    SharedPreferences.setMockInitialValues({});
    final store = AppThemeModeStore();
    await store.load();
    await store.select(AppThemeMode.xpWindows);

    Color? probedPrimary;
    Color? probedScaffold;
    AppThemeMode? probedMode;
    await tester.pumpWidget(
      ListenableBuilder(
        listenable: store,
        builder: (context, _) {
          final mode = store.value;
          final config = mode.isFanrenAuto
              ? null
              : AppThemeConfig.forTheme(mode);
          return MaterialApp(
            theme: config == null
                ? AppTheme.createTheme(Brightness.light)
                : AppTheme.createTheme(config.brightness, config: config),
            home: Builder(
              builder: (context) {
                probedPrimary = Theme.of(context).colorScheme.primary;
                probedScaffold = Theme.of(context).scaffoldBackgroundColor;
                probedMode = AppThemeConfig.of(context).mode;
                final nav = AppNavColors.forConfig(AppThemeConfig.of(context));
                return Scaffold(
                  bottomNavigationBar: EditableBottomNavBar(
                    tabs: const [
                      BottomNavTabDef(
                        id: 'home',
                        icon: Icons.home,
                        label: '首页',
                      ),
                      BottomNavTabDef(
                        id: 'mine',
                        icon: Icons.person,
                        label: '我的',
                      ),
                    ],
                    selectedId: 'home',
                    editing: false,
                    selectedColor: nav.selected,
                    selectedIconColor: nav.selected,
                    selectedLabelColor: nav.selectedLabel,
                    unselectedColor: nav.unselected,
                    indicatorColor: nav.indicator,
                    onSelect: (_) {},
                    onEnterEdit: () {},
                    onHide: (_) {},
                    onMove: (_, _) {},
                  ),
                );
              },
            ),
          );
        },
      ),
    );
    await tester.pumpAndSettle();
    expect(probedMode, AppThemeMode.xpWindows);
    expect(probedPrimary, const Color(0xFF245EDC));
    expect(probedScaffold, const Color(0xFFECE9D8));
    // 底栏选中图标 = XP 主色。
    final selectedIcon = tester.widget<Icon>(find.byIcon(Icons.home).first);
    expect(selectedIcon.color, const Color(0xFF245EDC));

    // 切黑金VIP：整套当场换色，不重启。
    await store.select(AppThemeMode.goldVip);
    await tester.pumpAndSettle();
    expect(probedMode, AppThemeMode.goldVip);
    expect(probedPrimary, const Color(0xFFFFC107));
    expect(probedScaffold, const Color(0xFF121212));
    final goldIcon = tester.widget<Icon>(find.byIcon(Icons.home).first);
    expect(goldIcon.color, const Color(0xFFFFC107));
  });

  testWidgets('主题选择页：点 XP 卡即选中并落盘', (tester) async {
    SharedPreferences.setMockInitialValues({});
    final store = AppThemeModeStore.instance;
    await store.load();
    await tester.pumpWidget(const MaterialApp(home: ThemeSettingsPage()));
    await tester.pumpAndSettle();
    expect(find.text('凡人金（跟随深浅）'), findsOneWidget);
    // XP 卡在首屏第一格，直接点。
    await tester.tap(find.text('XP').first);
    await tester.pumpAndSettle();
    expect(store.value, AppThemeMode.xpWindows);
    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getString('appThemeMode'), 'xpWindows');
    // 页尾「恢复默认」在懒加载列表底部，拖到底才建出来。
    for (var i = 0; i < 14 && find.text('恢复默认主题（XP）').evaluate().isEmpty; i++) {
      await tester.drag(find.byType(ListView), const Offset(0, -400));
      await tester.pumpAndSettle();
    }
    expect(find.text('恢复默认主题（XP）'), findsOneWidget);
    // 复位供其它用例。
    await store.select(AppThemeMode.fanrenAuto);
  });
}
