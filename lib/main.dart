import 'services/audio_downloader.dart';
import 'widgets/desktop_app_frame.dart';
import 'widgets/reader/reader_material_localizations.dart';
import 'services/native_player.dart';
import 'services/desktop_platform.dart';
import 'services/drama_site_content.dart';
import 'services/drama_sites.dart';
import 'services/web_page_fetch.dart';
import 'services/net_resilience.dart';
import 'services/platform_channel.dart';

import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter/services.dart';
import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:flutter_lucide/flutter_lucide.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:hive_ce_flutter/hive_flutter.dart';

import 'dart:async';
import 'dart:io';

import 'dart:ui' show ImageFilter;

import 'hiker/haikuo_clipboard_global.dart';
import 'pages/home_page.dart';
import 'pages/audio_page.dart';
import 'pages/cached_books_page.dart';
import 'pages/drama_page.dart';
import 'pages/library_page.dart';
import 'pages/live_page.dart';
import 'pages/mine_page.dart';
import 'actress/actress_nvku_page.dart';
import 'actress/actress_adapter_repository.dart';
import 'actress/actress_adapter_store.dart';
import 'actress/actress_mytv_bind.dart';
import 'actress/import_job_service.dart';
import 'pages/bottom_nav_manage_page.dart';
import 'services/app_log.dart';
import 'services/bottom_nav_prefs.dart';
import 'services/app_theme.dart';
import 'services/app_theme_config.dart';
import 'services/audio_download_store.dart';
import 'services/audio_floating_routes.dart';
import 'services/drama_cache_preferences.dart';
import 'services/audio_preferences.dart';
import 'services/player_preferences.dart';
import 'services/player_layout_preferences.dart';
import 'services/backend_service.dart';
import 'services/digg_store.dart';
import 'services/drama_channel_preferences.dart';
import 'services/drama_download_store.dart';
import 'services/drama_downloader.dart';
import 'services/fair_memory.dart';
import 'services/connectivity_status.dart';
import 'services/home_feed_cache.dart';
import 'services/hongguo_identity.dart';
import 'services/hongguo_remote_config.dart';
import 'services/library_store.dart';
import 'services/rank_cache.dart';
import 'services/player_style_config.dart';
import 'services/source_registry.dart';
import 'services/idj_plugin_store.dart';
import 'services/idj_runtime.dart';
import 'services/jar_bridge.dart';
import 'services/zakatv_builtin.dart';
import 'services/short_series_font_scale.dart';
import 'services/playlet_share.dart';
import 'services/poster_cache.dart';
import 'services/shelf_store.dart';
import 'services/swipe_guide_store.dart';
import 'services/local_media_proxy.dart';
import 'services/local_proxy_preferences.dart';
import 'services/local_proxy_route.dart';
import 'services/system_proxy.dart';
import 'widgets/editable_bottom_nav_bar.dart';
import 'widgets/external_intake_presenter.dart';
import 'widgets/whos_crawl_face.dart';
import 'widgets/lazy_indexed_stack.dart';
import 'widgets/home/home_design.dart';
import 'widgets/series_detail/moyi_detail_theme.dart';

Future<void> main() async {
  // 绑定初始化与 runApp 必须处在同一个 Zone：此前 `ensureInitialized` 在
  // Zone 外、`runApp` 在 `runZonedGuarded` 里，Flutter 每次冷启动都会断言
  // 「Zone mismatch」并把它当成框架异常抛出来（真机 app.log 每次启动一条
  // `[E] framework: Zone mismatch`，2026-10-25），把真正的异常淹没在启动
  // 噪声里。因此整条启动流程收进同一个受保护的 Zone。
  await runZonedGuarded(() async {
    WidgetsFlutterBinding.ensureInitialized();
    // 装配失败不许挡住界面：记一条错误后照常 runApp，各页面自行退化。
    try {
      await _prepareRuntime();
    } catch (error, stack) {
      AppLog.e('main', '启动装配失败，继续挂载界面', error: error, stack: stack);
    }
    // 后台导入未完成识别（2026-11-28 批）：残留「导入进行中」
    // 标记＝上次导入被系统中断，服务据此清 staging 并置中断态，
    // 管理页会给中文提示。fail-soft，不挡启动。
    unawaited(ImportJobService.instance.ensureStartupChecked());
    runApp(const ProviderScope(child: FqApp()));
  }, (error, stack) => AppLog.e('zone', '未捕获异步异常', error: error, stack: stack));
}

/// `runApp` 之前的运行时装配：桌面窗口回调、应用内日志、分享与 Rust 日志的桥。
/// 这些都不决定界面能不能起来，所以失败只记日志（见 [main]）。
Future<void> _prepareRuntime() async {
  if (isWindowsDesktop) await DesktopPlatform.instance.initialize();
  // 应用内日志：接管 debugPrint 与 FlutterError.onError，未处理异步异常由
  // [main] 的 runZonedGuarded 捕获；文件持久化异步开启，失败只退回内存模式。
  AppLog.instance.install();
  unawaited(AppLog.instance.startPersistence());
  // 启动就自动生成 MYTV/db 与 MYTV/m3u（2026-11-24 用户令，魔蚁 v63
  // 同款）：以前只在进演员库时才建目录，不进演员库文件夹就一直没有；
  // 启动先建一次，不等启动、不抛错，没权限时等用户授权后点“重新绑定”再建。
  if (Platform.isAndroid) {
    unawaited(ActressMytvBind.ensureFoldersAtStartup());
  }
  // 红果匿名身份的真机型号：启动早期经设备通道取一次送达身份
  // 层（fqapp/reader 的 deviceInfo），赶在身份服务首次校验前。
  // fail-soft：取不到/超时就退化档案池，不等启动；异步补达的
  // 真值只影响下一次身份校验，不动已定格的在播身份。
  unawaited(primeHongguoDeviceModel());
  // 红果远程配置装载：落盘缓存／自有镜像先行，无缓存才补一次
  // 同步；fail-soft，不挡启动（播放失败补拉走 notePlaybackFailure）。
  unawaited(HongguoRemoteConfig.shared.ensureLoaded());
  // 短剧分享的「系统分享」走 Android 的 Intent.ACTION_SEND
  //（官方同一条路径）。桥不可用时 PlayletShare 自动降级为复制链接，
  // 不会把失败说成成功。
  // 插件回 false 表示没能调起选择器（没有可分享的应用），必须原样返回：
  // 「调不起来」与「已分享」是两件事。
  SharePlusLite.handler = ({required title, required text}) async {
    final launched = await const AppMethodChannel(
      'fqapp/share',
    ).invokeMethod<bool>('shareText', {'title': title, 'text': text});
    return launched ?? false;
  };
  // Rust 核心日志的读取入口：日志页「Rust」视图读 runtime_dir/rust.log。
  // 核心只在 Android 落盘（桌面/测试构建不装 logger），读不到时页面给空态。
  RustLogSource.reader = BackendService.instance.readRustLog;
  if (isWindowsDesktop) {
    DesktopPlatform.instance.beforeClose = () async {
      DramaDownloader.instance.pauseAll();
      AudioDownloader.instance.pauseAll();
      await FairMemoryService.instance.flushForExit();
      try {
        await NativePlayer.pauseOthers();
      } catch (error, stack) {
        // 退出路径继续往下走，但失败要留痕：否则「关闭后还有声音」无从查起。
        AppLog.w('exit', '退出前暂停播放器失败', error: error, stack: stack);
      }
      try {
        await BackendService.instance.stop();
      } catch (error, stack) {
        AppLog.w('exit', '退出前停止后端失败', error: error, stack: stack);
      }
      await Hive.close();
    };
  }
}

Future<void> _initializeLocalData() async {
  await Hive.initFlutter();
  // 以下初始化互相独立（各开各的 box / 各读各的配置），串行等只会把
  // 磁盘 I/O 叠加到冷启动里；并行发起，失败语义与串行时一致：必需项
  // （书架/历史）失败仍使启动失败，可选项各自吞错退化。
  Future<void> optional(Future<void> Function() run) async {
    try {
      await run();
    } catch (error, stack) {
      // 可选项失败时启动照常继续，但必须留下可检索的记录，否则一个永远
      // 打不开的可选 box 会以「某功能默默不生效」的形式表现出来。
      AppLog.w('startup', '可选本地数据初始化失败，已跳过', error: error, stack: stack);
    }
  }

  await Future.wait<void>([
    LibraryStore.instance.init(),
    // The 加入书架 collection is optional data: a failure here must not block
    // startup, which is why it shares the retryable bootstrap with the history.
    ShelfStore.instance.init(),
    // 短剧 feed 的 点赞 也是可选本地数据，与书架同一处理：开箱失败不能让
    // 启动失败，否则一个纯装饰性的集合会拖住短剧页之外的所有功能。
    optional(() async {
      await DiggStore.instance.init();
      // DiggStore 自己把「不可用」当成「没有点赞」处理（见 _openBox）。
    }),
    // 「上滑查看更多视频」的一次性标记同样是可选数据：读不到就当没弹过，
    // 弹一次的语义退化成「本次启动弹一次」也不能拖住启动。
    optional(() async {
      await SwipeGuideStore.instance.init();
      // SwipeGuideStore 自己把「不可用」当成「未显示」处理。
    }),
    // 首页 feed 的冷启动缓存也是可选数据：打不开就当没有缓存，
    // 首页退化为先加载再显示，其余行为不变。
    optional(() async {
      HomeFeedCache.hiveReady = true;
      await HomeFeedCache.instance.warmUp();
      // HomeFeedCache 自己把「不可用」当成「没有缓存」处理。
    }),
    // 榜单缓存同理：开箱失败只是退化为每次现拉。
    optional(() async {
      RankCache.hiveReady = true;
      await RankCache.instance.warmUp();
      // RankCache 自己把「不可用」当成「没有缓存」处理。
    }),
    // 官方播放页开关（PlayerBottomStyleConfig / 清屏反转 / 横屏锁）随同一份
    // 运行时配置读取；读不到就用默认值，不能拖住启动。两者的 load 内部
    // 已各自吞错，这里再包一层 optional，把「不拖启动」从约定变成结构
    // 保证（20261129 启动门加固）。
    optional(PlayerStyleConfig.load),
    // 官方播放页字号档（jk3/b 的 SP）同理：读失败回标准档，不拖启动。
    optional(ShortSeriesFontScale.load),
    // 解码器偏好必须先进内存：`NativePlayer.create` 在起播路径上直接读它，
    // 不能在那里再 await 读盘（见 DecoderPreferenceCache 的说明）。
    optional(DecoderPreferenceCache.load),
    // 离线缓存的记录箱启动即打开：播放器的离线命中只在 box 就绪时才查
    // （避免运行中途首次 openBox 失败产生游离异步错误）。可选数据，失败
    // 只退化为「本会话不查离线」。
    optional(HiveDramaDownloadStore.instance.warmUp),
    // 听书音频离线记录箱：与短剧箱分开，同样只在就绪时才查离线命中。
    optional(HiveAudioDownloadStore.instance.warmUp),
  ]);
  // 听书后台播放开关：异步读取 SharedPreferences，失败退化为默认开启。
  unawaited(AudioPreferences.instance.load());
  // 短剧「边看边往后缓存」的开关与集数：同一条装配链里读，避免播放页
  // 起来时还没加载完、拿默认值把用户关掉的开关又打开。
  unawaited(DramaCachePreferences.instance.load());
  // 本地代理（FongMiTV 同款）：开关默认开，启动时读盘、开着就起服务
  // （9978 起找空闲端口），关着就不起；/proxy 的 do/siteKey 分发同
  // 时接线。失败只退化为「本次启动不常驻」，播放时按需再起，不挡启动。
  bindLocalProxyRoutes();
  // 网络容灾（GitHub 镜像回退 + DoH）：开关默认开、先读盘再装全局
  // HttpOverrides，让全应用 Dart 侧 HttpClient（含 package:http 与
  // 图片缓存管理器）在系统 DNS 失败/被污染时自动走加密 DNS 解析。
  // 覆盖不到的三条如实记账：Rust 核心解析在 Rust 侧、播放器原生
  // 取流、WebView 内核解析，都不在 Dart HttpClient 这层。
  unawaited(() async {
    try {
      await NetResiliencePreferences.instance.load();
      HttpOverrides.global = ResilientHttpOverrides();
    } catch (error, stack) {
      AppLog.w('startup', '网络容灾初始化失败，本次启动不启用', error: error, stack: stack);
    }
  }());
  unawaited(() async {
    try {
      await LocalProxyPreferences.instance.load();
      if (LocalProxyPreferences.instance.enabled.value) {
        await LocalMediaProxy.instance.start();
      }
    } catch (error, stack) {
      AppLog.w('startup', '本地代理启动失败，本次启动不常驻', error: error, stack: stack);
    }
  }());
  // 内置 jar 启动时校验一次落盘：覆盖安装后指纹变了就重解，避免用户
  // 第一次点站才解包、还撞上并发（见 jar_bridge 的竞态修复说明）。
  // 尽力而为，不挡启动；已落盘且指纹对得上时只是两次 MD5 读盘。
  unawaited(
    JarBridge.verifyBuiltinJar(
      assetPath: zakatvJarAsset,
      configId: zakatvJarId,
      md5: zakatvJarMd5,
    ),
  );
  unawaited(
    JarBridge.verifyBuiltinJar(
      assetPath: youtubeJarAsset,
      configId: youtubeJarId,
      md5: youtubeJarMd5,
    ),
  );
  // （内置导入站的 ensureBuiltinImportedSites 启动调用同样已解除，
  // 见上方站点库对账说明。）
  // 插件系统接线（用户 2026-11-26 令）：试加载走 QuickJS 运行时
  // 探针；装/卸/启停后登记表对账；站 key 撞名判定查登记表 + 站表。
  // 接线只是赋值与单例构造，正常不会失败；仍包一层护栏：插件
  // 系统坏掉只能让插件功能不可用，不许拖住启动（20261129 加固）。
  try {
    IdjPluginStore.probeHandler = IdjRuntime(
      store: SourceRegistry.instance.idjStore,
    ).probe;
    IdjPluginStore.onInstalledChanged = () {
      unawaited(SourceRegistry.instance.syncIdjPluginSites());
    };
    IdjPluginStore.siteKeyTaken = (siteKey) {
      if (SourceRegistry.instance.customById(siteKey) != null) return true;
      return allDramaSites.any((site) => site.id == siteKey);
    };
  } catch (error, stack) {
    AppLog.w('startup', '插件系统接线失败，插件功能本会话不可用', error: error, stack: stack);
  }
  // 短剧切后台悬浮窗开关（#24）：异步读取，失败退化为默认关闭。
  unawaited(PlayerPreferences.loadFloatingWindow());
  // 系统画中画「按 Home 自动进窗」开关：异步读取，失败退化为默认关闭。
  unawaited(PlayerPreferences.loadPipAutoEnter());
  // 播放器内核选择（多内核批）：异步读取，失败退化为默认 EXO。
  unawaited(PlayerPreferences.loadKernel());
  // EXO 渲染方式（表面/纹理）：异步读取，失败退化为默认表面。
  unawaited(PlayerPreferences.loadRenderMode());
  // 刷剧模式总开关（档2 批）：异步读取，失败退化为默认开启。
  unawaited(PlayerPreferences.loadBingeEnabled());
  // 离线缓存的网络门（官方 onNetChangeCheck）：断网/只剩计费链路时
  // 自动暂停下载队列，半成品保留。监听失败只退化为「无自动暂停」。
  try {
    Connectivity().onConnectivityChanged.listen((results) {
      final view = foldConnectivity(results);
      DramaDownloader.instance.updateConnectivity(
        online: view.online,
        metered: view.metered,
      );
      AudioDownloader.instance.updateConnectivity(
        online: view.online,
        metered: view.metered,
      );
      // 网络变化时重新应用出口代理：用户开关 VPN/梯子后，系统代理变了，
      // 核心的出口要跟着变（有代理走代理、无代理传空串回直连）；失败不抛、
      // 不影响下载队列的门控。
      unawaited(SystemProxyService.applyEgressProxy());
    });
  } catch (_) {
    // 监听连通性只为自动暂停下载；拿不到不构成启动失败，但值得留一条记录，
    // 否则「断网没自动暂停」会被当成下载器自己的 bug。
    AppLog.w('startup', '连通性监听注册失败，自动暂停下载不可用');
  }
  // 海报缓存的字节预算清扫：超额时删最旧的图。失败不影响任何页面。
  unawaited(PosterCache.instance.enforceBudget());
  // 小米澎湃 OS 公平运行内存：注册 TRIM/KILL 通道回调。必须在启动时构造，
  // 否则广播到达时 Dart 侧还没有处理函数，原生侧只能按“未处理”回。
  // 注册失败只退化为「无公平内存回调」，不许拖住启动（20261129 加固）。
  try {
    FairMemoryService.instance.init();
  } catch (error, stack) {
    AppLog.w('startup', '公平内存回调注册失败，已跳过', error: error, stack: stack);
  }
  // 偏好整体读不到（平台存储异常）时全部偏好退化为默认值继续
  // 启动：偏好与本地数据是两回事，不许互相挡门（20261129 加固）。
  final sp = await _loadPreferencesOrNull();
  if (sp != null) {
    // Note: Optional preference schemas cannot block local data startup; see
    // .agents/notes/implemented/bug-fix/2026-09-17-persistent-data-and-web-cancellation.md.
    final savedTheme = sp.get(themeModeKey);
    themeModeNotifier.value = themeModeFromName(
      savedTheme is String ? savedTheme : null,
    );
    // 墨水屏模式与深色模式同为可选偏好：读不到退化为关闭，不拖住启动。
    einkModeNotifier.value = sp.getBool(einkModeKey) ?? false;
    // OLED 纯黑与墨水屏互斥；两个旧值同时为 true 时墨水屏优先。
    oledModeNotifier.value = sp.getBool(oledModeKey) ?? false;
    // 背景主题：读不到或非法值退化为默认，不拖住启动。
    backgroundNotifier.value = AppBackground.decode(
      sp.getString(backgroundKey),
      sp.getString(backgroundImageKey),
    );
    // 配色主题：读不到退化为 fanrenAuto（存量观感）；选过主题时把深浅
    // 通知器同步到该主题的亮度，首帧起视觉与老读者取值一致。
    await AppThemeModeStore.instance.load();
    final savedThemeMode = AppThemeModeStore.instance.value;
    if (!savedThemeMode.isFanrenAuto) {
      themeModeNotifier.value = AppThemeConfig.forTheme(savedThemeMode).isDark
          ? ThemeMode.dark
          : ThemeMode.light;
    }
    // 播放页布局（短剧上下分屏/左右分栏）同样是可选偏好：读不到退化为
    // 沉浸式，不阻塞启动。
    PlayerLayoutPreferences.mode.value = PlayerLayoutPreferences.decode(
      sp.getString(PlayerLayoutPreferences.key),
    );
    // 短剧分区上次停在哪个频道（官方 SP `last_tab_type`）：同样只读一次，
    // 页面在 initState 同步取用，首帧不会先闪「推荐」。
    DramaChannelPreferences.load(sp);
  }
}

/// 读 SharedPreferences 实例；平台存储异常时回 null（调用方按
/// 「全部偏好用默认值」降级），不让偏好层把启动门挡死。
Future<SharedPreferences?> _loadPreferencesOrNull() async {
  try {
    return await SharedPreferences.getInstance();
  } catch (error, stack) {
    AppLog.w('startup', '偏好读取失败，本次启动使用默认值', error: error, stack: stack);
    return null;
  }
}

class FqApp extends StatefulWidget {
  const FqApp({super.key});

  @override
  State<FqApp> createState() => _FqAppState();
}

class _FqAppState extends State<FqApp> {
  // Official tabbar + 18dp applies on every page. Our floating dock is 64
  // high with an 8px gap; the desktop shell has no bottom bar.
  final _audioRoutes = AudioFloatingRoutes(
    defaultBottomInset: isWindowsDesktop ? 0 : 72,
  );
  // Desktop fullscreen reparents the content; keep the playback owner alive.
  final _audioScopeKey = GlobalKey();
  final _navigatorKey = isWindowsDesktop
      ? DesktopPlatform.navigatorKey
      : GlobalKey<NavigatorState>();

  @override
  void initState() {
    super.initState();
    // 外部打开导入（导入核查第二卷）：首帧后绑定 intake 呈现
    // 协调——用户在电报/文件管理器里点开站源文件选本 App 时，
    // 原生层送来的文件在这里排队分流导入并给中文结果。桌面版
    // 没有原生接收侧，绑定后两路来源都自然静默。
    WidgetsBinding.instance.addPostFrameCallback((_) {
      ExternalIntakePresenter.instance.bind(_navigatorKey);
      // 海阔口令全局守望（2026-12-05 定版）：不绑页面，App 在
      // 前台时剪贴板有海阔口令就在当前界面弹导入确认。
      HaikuoClipboardGlobalWatcher.instance.bind(_navigatorKey);
    });
  }

  @override
  void dispose() {
    HaikuoClipboardGlobalWatcher.instance.unbind();
    BackendService.instance.cancelStartupTimeout();
    _audioRoutes.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    // 网页引擎取页绑定导航键：伍果走 WebView 过指纹门，取页时往导航
    // 的 Overlay 里插离屏页；绑定是幂等赋值，每次重建都可跑。
    WebViewPageFetcher.bind(_navigatorKey);
    MaccmsContentClient.defaultWebFetch = WebViewPageFetcher.fetch;
    return ValueListenableBuilder<ThemeMode>(
      valueListenable: themeModeNotifier,
      builder: (context, mode, _) {
        return ValueListenableBuilder<bool>(
          valueListenable: einkModeNotifier,
          builder: (context, eink, _) {
            return ListenableBuilder(
              listenable: Listenable.merge([
                oledModeNotifier,
                backgroundNotifier,
                AppThemeModeStore.instance,
              ]),
              builder: (context, _) {
                final oled = oledModeNotifier.value;
                final background = backgroundNotifier.value;
                // 墨水屏强制浅色纯黑白：深色反白在墨水屏上残影最重。
                final effectiveMode = eink ? ThemeMode.light : mode;
                // 配色主题：选了主题走令牌路径（亮度由主题定），
                // fanrenAuto 走原来的深浅模式老路。
                final appThemeMode = AppThemeModeStore.instance.value;
                final themeConfig = appThemeMode.isFanrenAuto
                    ? null
                    : AppThemeConfig.forTheme(appThemeMode);
                // 主题渐变底：背景在默认档且主题带渐变时，脚手架改
                // 透明、builder 在正文下铺渐变层（与图片背景同构）。
                final gradientActive =
                    !eink &&
                    background.isDefault &&
                    themeConfig?.backgroundGradient != null;
                return MaterialApp(
                  navigatorKey: _navigatorKey,
                  navigatorObservers: [_audioRoutes],
                  builder: (context, child) {
                    final playback = AudioPlaybackScope(
                      key: _audioScopeKey,
                      navigatorKey: _navigatorKey,
                      recentListen: loadRecentListen,
                      child: child ?? const SizedBox.shrink(),
                    );
                    // mui 本地化补在 Navigator 之上：外壳是 SDK MaterialApp，
                    // 只提供 SDK 型的 MaterialLocalizations；material_ui 的
                    // showModalBottomSheet/showDialog 在调用点与路由里都要 mui
                    // 自己的那份（见 reader_material_localizations.dart）。
                    // Localizations.override 是叠加式合并，SDK 的 delegates
                    // 仍在，不动 localizationsDelegates 那行（#79 钉住它）。
                    final framed = ReaderMaterialLocalizations(
                      child: AudioFloatingRouteScope(
                        routes: _audioRoutes,
                        child: isWindowsDesktop
                            ? DesktopAppFrame(child: playback)
                            : playback,
                      ),
                    );
                    // 图片背景：图片铺满 + 半透明罩（浅色罩白、深色罩黑），
                    // 正文颜色按主题亮度来，罩住后仍可读；墨水屏不铺图。
                    if (!eink &&
                        background.isImage &&
                        background.imagePath != null) {
                      final isDark =
                          Theme.of(context).brightness == Brightness.dark;
                      final scrim = isDark ? Colors.black : Colors.white;
                      return Stack(
                        children: [
                          Positioned.fill(
                            child: Image.file(
                              File(background.imagePath!),
                              fit: BoxFit.cover,
                              errorBuilder: (context, _, _) =>
                                  Container(color: scrim),
                            ),
                          ),
                          Positioned.fill(
                            child: Container(
                              color: scrim.withValues(alpha: 0.55),
                            ),
                          ),
                          framed,
                        ],
                      );
                    }
                    // 主题渐变底：正文下铺主题渐变层（脚手架已透明）。
                    if (gradientActive) {
                      return Stack(
                        children: [
                          Positioned.fill(
                            child: Container(
                              decoration: BoxDecoration(
                                gradient: themeConfig!.backgroundGradient,
                              ),
                            ),
                          ),
                          framed,
                        ],
                      );
                    }
                    return framed;
                  },
                  title: '凡人影视',
                  debugShowCheckedModeBanner: false,
                  // OLED 纯黑只在深色下生效（浅色时 createTheme 直接忽略）。
                  theme: themeConfig != null
                      ? _theme(
                          themeConfig.brightness,
                          eink: eink,
                          oled: oled,
                          background: background,
                          config: themeConfig,
                          transparentScaffold: gradientActive,
                        )
                      : _theme(
                          Brightness.light,
                          eink: eink,
                          oled: oled,
                          background: background,
                        ),
                  darkTheme: themeConfig != null
                      ? _theme(
                          themeConfig.brightness,
                          eink: eink,
                          oled: oled,
                          background: background,
                          config: themeConfig,
                          transparentScaffold: gradientActive,
                        )
                      : _theme(
                          Brightness.dark,
                          eink: eink,
                          oled: oled,
                          background: background,
                        ),
                  themeMode: themeConfig != null
                      ? (themeConfig.isDark ? ThemeMode.dark : ThemeMode.light)
                      : effectiveMode,
                  // 全 App 文案是中文，系统文本菜单（复制/粘贴/全选）与 Material
                  // 内置文案也必须跟着中文：缺 delegates 时一律回退英文（#79）。
                  locale: const Locale('zh', 'CN'),
                  supportedLocales: const [Locale('zh', 'CN'), Locale('en')],
                  localizationsDelegates: GlobalMaterialLocalizations.delegates,
                  home: AppBootstrap(
                    backendStarter: BackendService.instance.start,
                    child: const RootShell(),
                  ),
                );
              },
            );
          },
        );
      },
    );
  }

  ThemeData _theme(
    Brightness brightness, {
    bool eink = false,
    bool oled = false,
    AppBackground? background,
    AppThemeConfig? config,
    bool transparentScaffold = false,
  }) => AppTheme.createTheme(
    brightness,
    einkMode: eink,
    oledMode: oled,
    background: background,
    config: config,
    transparentScaffold: transparentScaffold,
  );
}

/// Opens local data before any page can access LibraryStore's boxes. Failed
/// initialization is retryable without clearing or replacing the user's data.
/// See .agents/notes/implemented/bug-fix/2026-09-17-reviewed-runtime-boundaries.md.
///
/// When [backendStarter] is provided, the backend starts concurrently with
/// local-data init instead of waiting for it (the two chains are independent:
/// the backend only needs the asset bundle + app dir, never Hive/SharedPrefs
/// stores). The backend future is deliberately NOT awaited here: RootShell
/// awaits the same shared future (BackendService.start is idempotent) and
/// owns backend-error UI. When null (widget tests), no backend starts here.
class AppBootstrap extends StatefulWidget {
  final Widget child;
  final Future<void> Function()? initializer;
  final Future<void> Function()? backendStarter;

  const AppBootstrap({
    super.key,
    required this.child,
    this.initializer,
    this.backendStarter,
  });

  @override
  State<AppBootstrap> createState() => _AppBootstrapState();
}

class _AppBootstrapState extends State<AppBootstrap> {
  bool _initializing = false;
  bool _ready = false;
  bool _failed = false;
  Future<void>? _backendFuture;

  @override
  void initState() {
    super.initState();
    _initialize();
  }

  Future<void> _initialize() async {
    if (_initializing || _ready) return;
    setState(() {
      _initializing = true;
      _failed = false;
    });
    // Start the backend before awaiting local data (see class doc): the
    // two chains run concurrently; a retry must not start it twice.
    _backendFuture ??= widget.backendStarter?.call();
    // Attach a no-op error handler so a backend failure is never reported
    // as an unhandled async error if RootShell never mounts to await the
    // same future (e.g. local-data init keeps failing). RootShell awaiting
    // the original future still observes the error.
    unawaited(_backendFuture?.then<void>((_) {}, onError: (_) {}));
    try {
      await (widget.initializer ?? _initializeLocalData)();
      if (mounted) setState(() => _ready = true);
    } catch (_) {
      // 这里不写日志：启动失败发生在持久化开启之前，而 AppLog 的写入会排到
      // 那条尚未完成的 I/O 之后（test/app_bootstrap_test.dart 的失败路径用例
      // 因此会挂到超时）。失败本身已经由界面的重试入口与 runZonedGuarded 呈现。
      if (mounted) setState(() => _failed = true);
    } finally {
      _initializing = false;
    }
  }

  @override
  Widget build(BuildContext context) {
    if (_ready) return widget.child;
    return Scaffold(
      body: SafeArea(
        child: Center(
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(24),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (_failed)
                  Icon(
                    LucideIcons.triangle_alert,
                    color: Theme.of(context).colorScheme.error,
                  )
                else
                  const CircularProgressIndicator(),
                const SizedBox(height: 16),
                Text(_failed ? '无法读取本地数据' : '正在读取本地数据…'),
                if (_failed) ...[
                  const SizedBox(height: 8),
                  // 旧文案写「请检查设备可用空间」是误导：这道门失败
                  // 的真实原因多为数据目录/密钥/偏好等平台存储异常，
                  // 与空间无关（20261129 真机实报：空间剩 100 多 GB
                  // 照样挡门）。文案只说事实：暂时打不开、请重试。
                  const Text('本地数据暂时无法打开，请重试。', textAlign: TextAlign.center),
                  const SizedBox(height: 16),
                  OutlinedButton(
                    onPressed: _initialize,
                    child: const Text('重试'),
                  ),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class RootShell extends StatefulWidget {
  final Future<void> Function()? backendStarter;

  const RootShell({super.key, this.backendStarter});

  @override
  State<RootShell> createState() => _RootShellState();
}

class _RootShellState extends State<RootShell> {
  int _index = 0;

  /// 页签 id ↔ 页索引映射：下标即 LazyIndexedStack 的页索引，
  /// 顺序与 kBottomNavDefaultOrder 一致。页索引语义不变，底栏的
  /// 排序/隐藏只在这层映射之上做。
  static const List<String> _pageTabIds = kBottomNavDefaultOrder;

  /// 底栏页签偏好（顺序 + 隐藏集），变化时重建底栏。
  final BottomNavPrefs _bottomNavPrefs = BottomNavPrefs.instance;

  /// 底栏编辑态（长按页签进入）：拖动排序、点角标隐藏。
  bool _editingNav = false;
  bool _backendReady = false;

  /// 底部导航「演员库」tab（2026-11-24 用户令：底部导航影视改成
  /// 演员库）。入口口径（2026-11-30 整搬批定版）：演员库整模块以
  /// 火蚁版搬入，入口指火蚁版主页 ActressNvkuPage（首页作品流/
  /// 女优名单/本地数据库页签）；凡人旧原生页与合并网页入口/桥/
  /// 资源随整搬退役删除。原筑基境界门已随修仙体系整套摘除，直通。
  Widget _actressLibraryTab() {
    return ActressNvkuPage(
      repository: XiuxianAppRepository.shared,
      store: LocalStore.instance,
    );
  }

  /// 首页 feed 的滚动控制器，由壳层持有以便底部栏触发回顶部。

  /// 首页 feed 的滚动控制器，由壳层持有以便底部栏触发回顶部。
  final ScrollController _homeScroll = ScrollController();

  /// 上一次「重复点击底部首页 tab」的时间，用于 800ms 防抖。
  ///
  /// 官方对重复点击用 `throttleFirst(800L, MILLISECONDS)`
  /// （BookshelfVideoMultiTabFragment.java:101）。
  DateTime? _lastHomeTabRepeatAt;

  /// 底部 tab 被选中。重复点当前 tab 时回到首页顶部。
  ///
  /// 官方把它放在底部栏而不是页内：`onBottomTabRepeatClick()` 转发到当前
  /// fragment，最终是 `scrollToPosition(0)`（BookshelfVideoTabFragment.java:247）。
  /// 首页头部是普通 sliver（不是折叠 AppBar），把 offset 归零即等价，吸顶的
  /// 分类栏会自己重新吸住。
  void _selectTab(int index) {
    if (index != _index) {
      setState(() => _index = index);
      return;
    }
    if (index != 0) return; // 只有首页有 feed 需要回顶
    final now = DateTime.now();
    final last = _lastHomeTabRepeatAt;
    if (last != null && now.difference(last).inMilliseconds < 800) return;
    _lastHomeTabRepeatAt = now;
    if (!_homeScroll.hasClients) return;
    // 官方是瞬间跳转（scrollToPosition(0)），没有动画。
    _homeScroll.jumpTo(_homeScroll.position.minScrollExtent);
  }

  String? _backendError;

  @override
  void initState() {
    super.initState();
    // 短剧频道在推荐（视频流）与浅色页之间切换时，悬浮 dock 和系统导航栏
    // 要跟着换肤，所以停在壳层的 build 里监听。
    dramaLightPageNotifier.addListener(_onDramaChromeChanged);
    _bottomNavPrefs.addListener(_onBottomNavChanged);
    unawaited(_bottomNavPrefs.load());
    _startBackend();
  }

  void _onDramaChromeChanged() {
    if (mounted) setState(() {});
  }

  void _onBottomNavChanged() {
    if (mounted) setState(() {});
  }

  /// 编辑态点角标隐藏页签：被守卫拦下（只剩最后一个可见页签）
  /// 时给中文提示。
  Future<void> _onHideNavTab(String id) async {
    final ok = await _bottomNavPrefs.hide(id);
    if (!ok && mounted) {
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(const SnackBar(content: Text('至少保留一个页签')));
    }
  }

  /// A backend (re)start already in flight. Retries tapped twice must not
  /// start the core twice; the guard also keeps a retry from flashing the
  /// loading screen — while it runs, the old error stays on the degraded
  /// banner and the main UI stays up (see [_degradedShell]).
  bool _backendStarting = false;

  Future<void> _startBackend() async {
    if (_backendStarting) return;
    _backendStarting = true;
    try {
      await (widget.backendStarter ?? BackendService.instance.start)();
      if (mounted) {
        setState(() {
          _backendReady = true;
          _backendError = null;
        });
      }
    } catch (e) {
      if (mounted) {
        setState(() {
          _backendError = '$e';
        });
      }
    } finally {
      _backendStarting = false;
    }
  }

  /// Degraded shell: the normal main UI with a banner on top saying the
  /// local service failed and some features are unavailable, plus a retry
  /// that really restarts the core and an offline-reading entry. Used when
  /// the backend never came up (e.g. its loopback port stayed held by a
  /// stale process) instead of blocking the whole app on a failure page.
  Widget _degradedShell(Widget shell) {
    final error = _backendError;
    return Scaffold(
      body: SafeArea(
        child: Column(
          children: [
            Material(
              color: Theme.of(context).colorScheme.errorContainer,
              child: Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: 12,
                  vertical: 8,
                ),
                child: Row(
                  children: [
                    const Icon(LucideIcons.triangle_alert, size: 18),
                    const SizedBox(width: 8),
                    const Expanded(child: Text('本地服务启动失败，部分功能不可用')),
                    TextButton(
                      onPressed: _startBackend,
                      child: const Text('重试'),
                    ),
                    TextButton(
                      onPressed: () => Navigator.push(
                        context,
                        MaterialPageRoute(
                          builder: (_) => const CachedBooksPage(),
                        ),
                      ),
                      child: const Text('离线阅读'),
                    ),
                  ],
                ),
              ),
            ),
            if (error != null)
              // 报错可能很长（测试里 80 行）：直接放 Column 会溢出；
              // 用剩余高度滚动，长报错可滚着看，不顶掉下面的主界面。
              Flexible(
                child: SingleChildScrollView(
                  child: Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 24,
                      vertical: 4,
                    ),
                    child: Text(
                      error,
                      textAlign: TextAlign.center,
                      style: const TextStyle(fontSize: 12, color: Colors.red),
                    ),
                  ),
                ),
              ),
            Expanded(child: shell),
          ],
        ),
      ),
    );
  }

  /// 本地阅读数据降级态（LibraryStore/ShelfStore 真箱打不开、
  /// 以临时空箱兜底本会话）：主界面照常打开，顶一条横幅说明
  /// 历史与书架本会话为空、原数据未动，并给真重试（重新走
  /// 两库 init，密钥恢复后横幅自动消失）。与本地服务降级横幅
  /// （[_degradedShell]）同款式、两回事，可同时出现。
  bool get _localDataDegraded =>
      LibraryStore.instance.initDegraded || ShelfStore.instance.initDegraded;

  Future<void> _retryLocalData() async {
    try {
      await LibraryStore.instance.init();
    } catch (_) {
      // init 内部已降级处理；连临时箱都开不出时保留横幅现状。
    }
    try {
      await ShelfStore.instance.init();
    } catch (_) {}
    if (mounted) setState(() {});
  }

  Widget _localDataDegradedShell(Widget shell) {
    return Scaffold(
      body: SafeArea(
        child: Column(
          children: [
            Material(
              color: Theme.of(context).colorScheme.errorContainer,
              child: Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: 12,
                  vertical: 8,
                ),
                child: Row(
                  children: [
                    const Icon(LucideIcons.triangle_alert, size: 18),
                    const SizedBox(width: 8),
                    const Expanded(
                      child: Text('本地阅读数据暂时打不开，历史与书架本会话为空（原数据未动）'),
                    ),
                    TextButton(
                      onPressed: () => unawaited(_retryLocalData()),
                      child: const Text('重试'),
                    ),
                  ],
                ),
              ),
            ),
            Expanded(child: shell),
          ],
        ),
      ),
    );
  }

  @override
  void dispose() {
    dramaLightPageNotifier.removeListener(_onDramaChromeChanged);
    _bottomNavPrefs.removeListener(_onBottomNavChanged);
    _homeScroll.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    // 本地服务起不来也不整页拦死：还没出结果时只显示加载；一旦失败就进
    // 主界面、顶一条横幅提示部分功能不可用（见 [_degradedShell]），失败
    // 原因仍留在横幅里，重试点下去重新拉起核心。
    final backendDegraded = !_backendReady && _backendError != null;
    if (!_backendReady && !backendDegraded) {
      return _BootLoading(
        label: '正在启动本地服务...',
        action: TextButton.icon(
          onPressed: () => Navigator.push(
            context,
            MaterialPageRoute(builder: (_) => const CachedBooksPage()),
          ),
          icon: const Icon(LucideIcons.download),
          label: const Text('离线阅读'),
        ),
      );
    }
    final Widget shell;
    if (isWindowsDesktop) {
      shell = ValueListenableBuilder<int>(
        valueListenable: desktopTab,
        builder: (context, index, _) {
          AudioFloatingRouteScope.configure(context, hidden: index == 1);
          return LazyIndexedStack(
            index: index,
            children: [
              const HomePage(),
              DramaPage(active: index == 1),
              _actressLibraryTab(),
              const LivePage(),
              LibraryPage(
                onBrowse: () => desktopTab.value = 0,
                onFindDrama: () => desktopTab.value = 1,
              ),
              const MinePage(),
            ],
          );
        },
      );
    } else {
      AudioFloatingRouteScope.configure(context, hidden: _index == 1);
      final palette = HomePalette.of(context);
      final isDark = Theme.of(context).brightness == Brightness.dark;
      final isDramaTab = _index == 1;
      // 短剧的推荐频道压在全屏视频流上，dock 用深色玻璃。
      final dramaOnVideo = isDramaTab && !dramaLightPageNotifier.value;
      // 墨水屏模式：本 build 由 Theme 变化触发重建（上面读了 Theme.of），
      // 这里直接读 notifier 当前值即可拿到最新开关，不另加监听。
      final eink = einkModeNotifier.value;
      // 第 27 轮背景全换补漏：全页已是魔蚁深紫蓝渐变底，底部导航 dock 与
      // 顶栏也必须走深底（墨水屏除外：白底黑字另有分支）。原来只在深色外观
      // 或短剧视频流时用深色 dock，浅色外观下是白底圆角条，与深底整页脱节。
      final glassDark = !eink || isDark || dramaOnVideo;
      // OLED 纯黑只在深色外观下生效，浅色 / 墨水屏时该值为 false。
      final oled = oledActive();
      // 底栏编辑态（长按页签进入）。
      final editingNav = _editingNav;
      // 配色主题（选了主题时非空）：外壳 / dock / 底栏按令牌成套换色；
      // fanrenAuto 为 null，下面各处保持魔蚁深紫老样子一字不变。短剧
      // 视频流与 OLED 是场景特例，主题色不覆盖它们（themedDock 排除）。
      final themeConfig = activeThemeConfig();
      final navColors = themeConfig == null
          ? null
          : AppNavColors.forConfig(themeConfig);
      final themedDock = themeConfig != null && !dramaOnVideo && !oled;
      final navUnselectedColor = eink
          ? Colors.black
          : (themedDock
                ? themeConfig.textSecondary
                : (glassDark
                      ? Colors.white.withValues(alpha: 0.65)
                      : palette.muted));
      final navBar = EditableBottomNavBar(
        tabs: bottomNavTabDefs(_bottomNavPrefs.visibleIds),
        // 当前页页签已被隐藏时 _pageTabIds[_index] 不在可见列表里，
        // 控件内无页签命中即无选中态，不会崩。
        selectedId: _pageTabIds[_index],
        editing: editingNav,
        selectedColor: eink ? Colors.black : HomePalette.accent,
        selectedIconColor: eink ? Colors.white : HomePalette.accent,
        selectedLabelColor: eink
            ? Colors.black
            : (glassDark ? HomePalette.accent : palette.accentText),
        unselectedColor: navUnselectedColor,
        indicatorColor: eink
            ? Colors.black
            : HomePalette.accent.withValues(alpha: glassDark ? 0.20 : 0.12),
        onSelect: (id) => _selectTab(_pageTabIds.indexOf(id)),
        onEnterEdit: () => setState(() => _editingNav = true),
        onHide: (id) => unawaited(_onHideNavTab(id)),
        onMove: (id, target) => unawaited(_bottomNavPrefs.move(id, target)),
      );

      // 编辑态工具条：坐在 dock 上方的一条深色圆角条（选了主题时跟
      // dock 一起走主题面色/字色）。
      final navEditBar = Container(
        decoration: BoxDecoration(
          color: themedDock ? themeConfig.surfaceColor : moyiSheetFill,
          borderRadius: BorderRadius.circular(20),
          border: Border.all(
            color: themedDock
                ? navColors!.dockBorder
                : Colors.white.withValues(alpha: 0.16),
            width: 0.8,
          ),
        ),
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
        child: Row(
          children: [
            Expanded(
              child: Text(
                '拖动排序 · 点 － 隐藏',
                style: TextStyle(
                  fontSize: 12.5,
                  color: themedDock ? themeConfig.textPrimary : Colors.white,
                ),
              ),
            ),
            // 「管理」按钮是「我的」页签被隐藏后的后路：移动端设置页入口
            // 只在「我的」页顶栏齿轮，「我的」隐藏后从那里够不着设置；
            // 长按底栏进编辑态、点这里仍能打开底部导航管理页恢复页签。
            TextButton(
              onPressed: () => Navigator.push(
                context,
                MaterialPageRoute<void>(
                  builder: (_) => const BottomNavManagePage(),
                ),
              ),
              child: const Text('管理'),
            ),
            TextButton(
              onPressed: () => setState(() => _editingNav = false),
              child: const Text('完成'),
            ),
          ],
        ),
      );

      // 静态半透明底：与毛玻璃同色，供短剧 tab 复用（短剧 tab 背后是每帧
      // 变化的视频流，BackdropFilter 每帧重算模糊，GPU 满负荷；该 tab 下
      // 用静态底，外观几乎不变；切出短剧 tab 后恢复毛玻璃）。OLED 纯黑直接
      // 用不透明的近黑底：纯黑画布上毛玻璃只会晕出一圈灰，还白白模糊每帧。
      // 第 27 轮背景全换补漏：其余 tab 的 dock 不再是白底（浅灰色圆角条），
      // 改实色深紫 moyiSheetFill，与顶栏统一；短剧视频流仍沿用原来的深色
      // 玻璃（背后是视频流，半透明 + 静态底是省 GPU 的做法，不动）。
      final staticNavBar = Container(
        decoration: BoxDecoration(
          color: oled
              ? const Color(0xFF0C0C0E)
              : (dramaOnVideo
                    ? const Color(0xFF161619).withValues(alpha: 0.72)
                    : (themedDock ? navColors!.dockColor : moyiSheetFill)),
          borderRadius: BorderRadius.circular(28),
          border: Border.all(
            color: themedDock
                ? navColors!.dockBorder
                : Colors.white.withValues(alpha: 0.16),
            width: 0.8,
          ),
        ),
        child: navBar,
      );

      // 系统导航栏（Android 底部系统自绘的那条）按当前画布取色。Flutter 的
      // light / dark 两套预设都把它写成纯黑底 + 白图标，浅色页面下会在最底部
      // 留一条突兀的黑带；短剧只有视频流（推荐）背后是视频，仍用黑。
      // 第 27 轮背景全换补漏：各页已是魔蚁深紫蓝底，系统导航栏底色跟顶栏 /
      // 底部 dock 统一用实色深紫 moyiSheetFill，不再是浅色画布色；墨水屏除外。
      final lightSystemIcons = eink
          ? (dramaOnVideo || isDark)
          : (themeConfig != null ? (dramaOnVideo || themeConfig.isDark) : true);
      shell = Scaffold(
        // 壳层画布：透明顶栏（影视 / 我的页 AppBar）透出的是这里。浅色外观下
        // 主题画布是白色，顶栏“影视 / 游戏 / 分类”一行与状态栏下方就是那块
        // 浅色底（白字“分类”在上面发白）；全页已是魔蚁深紫蓝，壳层画布跟顶栏
        // 统一用实色深紫，墨水屏除外。
        backgroundColor: eink
            ? null
            : (themeConfig == null
                  ? moyiSheetFill
                  : (themeConfig.backgroundGradient != null &&
                            backgroundNotifier.value.isDefault
                        ? Colors.transparent
                        : themeConfig.backgroundColor)),
        extendBody: true,
        // 状态栏图标亮度挂在壳层、按选中 tab 切换：短剧页是黑底视频流（官方
        // SeriesMallFragment 的透明顶栏直接压在 feed 上），深色图标在黑底上
        // 整条状态栏都看不见，必须浅色；其余三页浅色底用深色。样式放壳层而不是
        // 各页内部，是因为 IndexedStack 里未选中的页不参与绘制，页内
        // AnnotatedRegion 切走后会残留上一个页的样式。
        // 第 27 轮背景全换补漏：各页顶栏已是深底，状态栏图标一律浅色才看得清
        // （墨水屏白底除外，仍按原来的深色图标）。
        body: Stack(
          children: [
            AnnotatedRegion<SystemUiOverlayStyle>(
              value:
                  (lightSystemIcons
                          ? SystemUiOverlayStyle.light
                          : SystemUiOverlayStyle.dark)
                      .copyWith(
                        systemNavigationBarColor: dramaOnVideo
                            ? Colors.black
                            : (eink
                                  ? palette.canvas
                                  : (themedDock
                                        ? themeConfig.surfaceColor
                                        : moyiSheetFill)),
                        systemNavigationBarDividerColor: dramaOnVideo
                            ? Colors.black
                            : (eink
                                  ? palette.canvas
                                  : (themedDock
                                        ? themeConfig.surfaceColor
                                        : moyiSheetFill)),
                        systemNavigationBarIconBrightness: lightSystemIcons
                            ? Brightness.light
                            : Brightness.dark,
                      ),
              child: LazyIndexedStack(
                index: _index,
                children: [
                  HomePage(scrollController: _homeScroll),
                  DramaPage(active: _index == 1),
                  _actressLibraryTab(),
                  const LivePage(),
                  // 空书架上的「去书城找书」切回首页 tab；收藏空态的「找短剧」
                  // 切到短剧 tab。
                  LibraryPage(
                    onBrowse: () => setState(() => _index = 0),
                    onFindDrama: () => setState(() => _index = 1),
                  ),
                  const MinePage(),
                ],
              ),
            ),
            // whos 一键爬取的最小化小条（widgets/whos_crawl_face.dart）：
            // 爬取窗最小化后在这里显示进度、点开回窗口，未最小化时
            // 自收零尺寸。数据库市场导入在新底没有 RootShell 小条
            // （进度在数据库管理页与市场提示条里，段3 口径），本位
            // 只挂爬取一条，不与旧树的双条并排同位。
            const Positioned(
              left: 16,
              right: 16,
              bottom: 100,
              child: WhosCrawlStrip(),
            ),
          ],
        ),
        bottomNavigationBar: SafeArea(
          top: false,
          left: false,
          right: false,
          child: Padding(
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
            child: RepaintBoundary(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (editingNav) navEditBar,
                  if (editingNav) const SizedBox(height: 8),
                  Container(
                    decoration: BoxDecoration(
                      borderRadius: BorderRadius.circular(28),
                      // 墨水屏：阴影是灰阶 + 刷新残影来源，直接去掉，改用实线边框。
                      boxShadow: eink
                          ? null
                          : [
                              BoxShadow(
                                color: Colors.black.withValues(
                                  alpha: glassDark ? 0.38 : 0.08,
                                ),
                                blurRadius: 22,
                                offset: const Offset(0, 8),
                              ),
                              BoxShadow(
                                color: HomePalette.accent.withValues(
                                  alpha: glassDark ? 0.06 : 0.03,
                                ),
                                blurRadius: 14,
                                offset: const Offset(0, 2),
                              ),
                            ],
                    ),
                    child: ClipRRect(
                      borderRadius: BorderRadius.circular(28),
                      // 墨水屏：BackdropFilter 毛玻璃会把底部栏变成一团灰，改实色。
                      // 短剧 tab：背后是每帧变化的视频流，BackdropFilter 每帧都要
                      // 重算模糊，GPU 一直满负荷；该 tab 下改用同色静态半透明底，
                      // 外观几乎不变，省掉每帧重栅格化。切出短剧 tab 后恢复毛玻璃。
                      child: eink
                          ? Container(
                              decoration: BoxDecoration(
                                color: Colors.white,
                                borderRadius: BorderRadius.circular(28),
                                border: Border.all(
                                  color: Colors.black,
                                  width: 0.8,
                                ),
                              ),
                              child: navBar,
                            )
                          : isDramaTab || oled
                          ? staticNavBar
                          : BackdropFilter(
                              filter: ImageFilter.blur(sigmaX: 18, sigmaY: 18),
                              child: staticNavBar,
                            ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      );
    }
    final wrapped = _localDataDegraded ? _localDataDegradedShell(shell) : shell;
    return backendDegraded ? _degradedShell(wrapped) : wrapped;
  }
}

/// 启动/加载页（2026-12-04 用户令）：原来是个转圈，用户要「图标里的人物
/// 头像胶卷跟着转」——改成把 App 图标裁成圆盘慢慢旋，像胶卷盘在卷，底下
/// 一行文案；「离线阅读」这类入口原样挂在文案下面。
///
/// 透明圆裁 + 匀速旋转，不闪、不吃内存：图标是包内资源，一次解码复用。
class _BootLoading extends StatefulWidget {
  const _BootLoading({required this.label, this.action});

  /// 文案：读盘/起服务两种。
  final String label;

  /// 文案下面的入口（启动服务时是「离线阅读」），没有就不占位。
  final Widget? action;

  @override
  State<_BootLoading> createState() => _BootLoadingState();
}

class _BootLoadingState extends State<_BootLoading>
    with SingleTickerProviderStateMixin {
  // 9 秒一圈：看得见在转，又不至于转得人心慌。
  late final AnimationController _spin = AnimationController(
    vsync: this,
    duration: const Duration(seconds: 9),
  )..repeat();

  @override
  void dispose() {
    _spin.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Scaffold(
      body: SafeArea(
        child: Center(
          child: SingleChildScrollView(
            padding: const EdgeInsets.symmetric(vertical: 24),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                RotationTransition(
                  turns: _spin,
                  child: ClipOval(
                    child: Image.asset(
                      'assets/images/app_logo.webp',
                      width: 132,
                      height: 132,
                      fit: BoxFit.cover,
                      filterQuality: FilterQuality.medium,
                    ),
                  ),
                ),
                const SizedBox(height: 20),
                Text(
                  widget.label,
                  style: theme.textTheme.bodyMedium?.copyWith(
                    color: theme.colorScheme.onSurfaceVariant,
                  ),
                ),
                if (widget.action != null) widget.action!,
              ],
            ),
          ),
        ),
      ),
    );
  }
}
