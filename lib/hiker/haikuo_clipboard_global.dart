import 'dart:async';

import 'package:flutter/widgets.dart';

import 'haikuo_clipboard.dart';
import 'haikuo_store.dart';
import 'hiker_sites.dart';

/// 海阔口令全局守望（用户 2026-12-05 定版）：App 级生命周期
/// 观察者，不绑任何页面——App 回到前台、以及冷启动首帧时
/// 各查一次剪贴板，有海阔口令就弹导入确认窗。检测口径与
/// 三条护栏（同内容只弹一次 / 自复制不回弹 / 已导入不重弹）
/// 都在 [maybePromptHaikuoClipboardImportGlobally] 里，本类
/// 只负责「什么时候查、用哪个 context 弹」。
///
/// 绑定方式与 ExternalIntakePresenter 同款：FqApp 把根导航键
/// 交进来，弹窗走根导航的 context，用户停在哪个界面都弹。
class HaikuoClipboardGlobalWatcher with WidgetsBindingObserver {
  HaikuoClipboardGlobalWatcher._();

  static final HaikuoClipboardGlobalWatcher instance =
      HaikuoClipboardGlobalWatcher._();

  GlobalKey<NavigatorState>? _navigatorKey;
  HaikuoStore? _storeOverride;
  HaikuoClipboardSeenSetStore? _seenSetStoreOverride;
  bool _bound = false;
  bool _checking = false;

  /// [store] / [seenSetStore] 仅供测试注入，生产不传。
  void bind(
    GlobalKey<NavigatorState> navigatorKey, {
    HaikuoStore? store,
    HaikuoClipboardSeenSetStore? seenSetStore,
  }) {
    _navigatorKey = navigatorKey;
    _storeOverride = store;
    _seenSetStoreOverride = seenSetStore;
    if (_bound) return;
    _bound = true;
    WidgetsBinding.instance.addObserver(this);
    // 冷启动：App 打开前就复制好的口令，首帧后查一次。
    WidgetsBinding.instance.addPostFrameCallback((_) => checkNow());
  }

  void unbind() {
    if (!_bound) return;
    _bound = false;
    WidgetsBinding.instance.removeObserver(this);
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state != AppLifecycleState.resumed) return;
    // 稍等一拍让前台路由落稳，再用根导航 context 弹窗。
    Future<void>.delayed(const Duration(milliseconds: 300), checkNow);
  }

  /// 立即查一次（回前台调度与测试共用入口）：正在查（含弹窗
  /// 未关）时不重入；根导航还没就绪就静默跳过。
  Future<void> checkNow() async {
    if (_checking) return;
    final context = _navigatorKey?.currentContext;
    if (context == null) return;
    _checking = true;
    try {
      await maybePromptHaikuoClipboardImportGlobally(
        context,
        store: _storeOverride,
        seenSetStore: _seenSetStoreOverride,
      );
    } catch (_) {
      // 检测失败绝不打扰用户，更不许把 App 带崩。
    } finally {
      _checking = false;
    }
  }
}
