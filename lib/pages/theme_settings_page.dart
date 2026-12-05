import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_lucide/flutter_lucide.dart';

import '../services/app_theme.dart';
import '../services/app_theme_config.dart';

/// 外观主题选择页（火蚁主题切换对位件）：卡片以每套主题自己的配色
/// 绘制，点选即时生效——根组件监听 AppThemeModeStore 重建 MaterialApp，
/// 本页也当场换色。页尾「恢复默认主题」回 XP（源头规格）。
class ThemeSettingsPage extends StatelessWidget {
  const ThemeSettingsPage({super.key});

  Future<void> _select(BuildContext context, AppThemeMode mode) async {
    final saved = await applyAppThemeMode(mode);
    if (!saved && context.mounted) {
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(const SnackBar(content: Text('主题已切换，但未能保存')));
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('外观主题')),
      body: ListenableBuilder(
        listenable: AppThemeModeStore.instance,
        builder: (context, _) {
          final current = AppThemeModeStore.instance.value;
          return ListView(
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 24),
            children: [
              Text(
                '点选即时生效，整套界面与底部导航一起换色。',
                style: TextStyle(
                  fontSize: 13,
                  color: Theme.of(context).colorScheme.onSurfaceVariant,
                ),
              ),
              const SizedBox(height: 12),
              _AutoCard(
                selected: current.isFanrenAuto,
                onTap: () =>
                    unawaited(_select(context, AppThemeMode.fanrenAuto)),
              ),
              const SizedBox(height: 12),
              GridView.builder(
                shrinkWrap: true,
                physics: const NeverScrollableScrollPhysics(),
                gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
                  crossAxisCount: 2,
                  crossAxisSpacing: 12,
                  mainAxisSpacing: 12,
                  childAspectRatio: 1.45,
                ),
                itemCount: appThemeCardOrder.length,
                itemBuilder: (context, index) {
                  final mode = appThemeCardOrder[index];
                  final config = AppThemeConfig.forTheme(mode);
                  return _ThemeCard(
                    config: config,
                    selected: current == mode,
                    onTap: () => unawaited(_select(context, mode)),
                  );
                },
              ),
              const SizedBox(height: 20),
              OutlinedButton(
                onPressed: () =>
                    unawaited(_select(context, AppThemeMode.xpWindows)),
                child: const Text('恢复默认主题（XP）'),
              ),
            ],
          );
        },
      ),
    );
  }
}

/// 回存量行为的一张宽卡：凡人金＋跟随系统深浅（fanrenAuto）。
class _AutoCard extends StatelessWidget {
  const _AutoCard({required this.selected, required this.onTap});

  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Material(
      color: scheme.surface,
      borderRadius: BorderRadius.circular(14),
      child: InkWell(
        borderRadius: BorderRadius.circular(14),
        onTap: onTap,
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(14),
            border: Border.all(
              color: selected ? scheme.primary : scheme.outlineVariant,
              width: selected ? 2 : 1,
            ),
          ),
          child: Row(
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      '凡人金（跟随深浅）',
                      style: TextStyle(
                        fontSize: 15,
                        fontWeight: FontWeight.w700,
                        color: scheme.onSurface,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      '一直以来的样子：金色品牌配色，深浅由「主题模式」决定',
                      style: TextStyle(
                        fontSize: 12,
                        color: scheme.onSurfaceVariant,
                      ),
                    ),
                  ],
                ),
              ),
              if (selected)
                Icon(LucideIcons.check, size: 18, color: scheme.primary),
            ],
          ),
        ),
      ),
    );
  }
}

/// 一张主题卡：全用该主题自己的令牌绘制（源头 §1.2 同款：名＋侧边栏
/// 样式名＋配色条＋三颗色块；真内容预览是可舍项，不做）。
class _ThemeCard extends StatelessWidget {
  const _ThemeCard({
    required this.config,
    required this.selected,
    required this.onTap,
  });

  final AppThemeConfig config;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final gradient =
        config.selectedGradient ??
        LinearGradient(colors: [config.primaryColor, config.secondaryColor]);
    return Material(
      color: config.surfaceColor,
      borderRadius: BorderRadius.circular(14),
      child: InkWell(
        borderRadius: BorderRadius.circular(14),
        onTap: onTap,
        child: Container(
          padding: const EdgeInsets.all(12),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(14),
            border: Border.all(
              color: selected ? config.primaryColor : config.dividerColor,
              width: selected ? 2 : 1,
            ),
          ),
          child: Stack(
            children: [
              Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    config.themeName,
                    style: TextStyle(
                      fontSize: 15,
                      fontWeight: FontWeight.w700,
                      color: config.textPrimary,
                    ),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    config.sidebarStyleName,
                    style: TextStyle(fontSize: 12, color: config.textSecondary),
                  ),
                  const Spacer(),
                  Row(
                    children: [
                      _Dot(
                        color: config.surfaceColor,
                        ring: config.dividerColor,
                      ),
                      const SizedBox(width: 6),
                      _Dot(
                        color: config.primaryColor,
                        ring: config.dividerColor,
                      ),
                      const SizedBox(width: 6),
                      _Dot(
                        color: config.secondaryColor,
                        ring: config.dividerColor,
                      ),
                    ],
                  ),
                  const SizedBox(height: 8),
                  Container(
                    height: 8,
                    decoration: BoxDecoration(
                      gradient: gradient,
                      borderRadius: BorderRadius.circular(4),
                    ),
                  ),
                ],
              ),
              if (selected)
                Positioned(
                  top: 0,
                  right: 0,
                  child: Icon(
                    LucideIcons.check,
                    size: 18,
                    color: config.primaryColor,
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }
}

class _Dot extends StatelessWidget {
  const _Dot({required this.color, required this.ring});

  final Color color;
  final Color ring;

  @override
  Widget build(BuildContext context) {
    return Container(
      width: 16,
      height: 16,
      decoration: BoxDecoration(
        color: color,
        shape: BoxShape.circle,
        border: Border.all(color: ring, width: 1),
      ),
    );
  }
}
