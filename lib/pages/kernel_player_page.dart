import 'dart:io' show Platform;

import 'package:flutter/material.dart';

import '../models/media_item.dart';
import '../models/playlet_comment.dart';
import '../models/series_detail.dart';
import '../services/drama_download_store.dart';
import '../services/drama_downloader.dart';
import '../services/library_store.dart';
import '../services/native_player.dart';
import '../services/playlet_interaction_posting.dart';
import '../services/player_kernel.dart';
import '../services/player_load_diagnostics.dart';
import '../services/player_preferences.dart';
import '../widgets/player/playlet_danmaku_loader.dart';
import 'mdk_player_page.dart';
import 'mpv_engine_gate.dart';
import 'mpv_player_page.dart';
import 'player_page.dart';

/// 全屏播放页的内核门面（多内核批＋第三内核批）：构造签名与
/// [PlayerPage] 逐项一致，全部既有入口改推本门面即可。生效内核
/// 为 EXO（默认、非安卓、或用户没改过选择）时原样构建
/// [PlayerPage]，行为与本批之前逐字相同；生效内核为 MPV／MDK
/// 时分别构建 [MpvPlayerPage]／[MdkPlayerPage]，只把核心观看契
/// 约的参数递过去（弹幕／热评／诊断等 EXO 页专属注入留在 EXO
/// 路径，能力差见第三内核批报告三核能力差表）。
///
/// MPV／MDK 页内的切核（切回 EXO 或改选另一个偏好内核）都经回
/// 调回到本门面：以全量原始参数重建并替换当前路由（切 EXO 带
/// forceExo、改选偏好不带），contentLoader 等注入一件不丢。
class KernelPlayerPage extends StatelessWidget {
  const KernelPlayerPage({
    super.key,
    required this.bookId,
    this.kind = 'video',
    required this.title,
    this.cover = '',
    required this.eps,
    required this.startIndex,
    this.startPosition,
    this.contentLoader,
    this.playerFactory,
    this.historyStore,
    this.loadDiagnostics,
    this.sourceScopeId,
    this.onSourceFailed,
    this.seriesLoader,
    this.initialSeriesDetail,
    this.danmakuFetcher,
    this.hotCommentsLoader,
    this.interactionPosting,
    this.shortSeries = false,
    this.aiGenerated = false,
    this.openFullScreen = false,
    this.startInBinge = false,
    this.popOnFullscreenExit = false,
    this.onAddToShelf,
    this.downloader,
    this.store,
    this.forceExo = false,
    this.forceKernel,
  });

  final String bookId;
  final String kind;
  final String title;
  final String cover;
  final List<Chapter> eps;
  final int startIndex;
  final Duration? startPosition;
  final Future<Map<String, dynamic>> Function(Chapter)? contentLoader;
  final NativePlayer Function()? playerFactory;
  final ReaderStore? historyStore;
  final SeriesDetail? initialSeriesDetail;
  final PlayerLoadDiagnostics? loadDiagnostics;
  final String? sourceScopeId;

  /// 透传给各内核页的失败逐出回调（见 PlayerPage.onSourceFailed）。
  final void Function(Chapter episode)? onSourceFailed;
  final Future<SeriesDetail> Function(String bookId)? seriesLoader;
  final Future<PlayletCommentPage> Function(DanmakuFetchRequest request)?
  danmakuFetcher;
  final Future<PlayletCommentPage> Function(String seriesId, String vid)?
  hotCommentsLoader;
  final bool shortSeries;
  final bool aiGenerated;
  final bool openFullScreen;

  /// 进页即刷剧（档2 批）：透传给三核页，还要过总开关才生效；
  /// 切核重建时原样带回，刷剧形态不因切核丢失。
  final bool startInBinge;
  final bool popOnFullscreenExit;
  final VoidCallback? onAddToShelf;
  final DramaDownloader? downloader;
  final DramaDownloadStore? store;
  final PlayletInteractionPosting? interactionPosting;

  /// 本次打开强制走 EXO（MPV 页切回时用）：不改用户保存的内核
  /// 选择，只影响这一次路由。
  final bool forceExo;

  /// 本次打开强制走指定内核（镜像批件③：网盘光盘镜像/ISO/VOB
  /// 的 forceMpv 经此强制 MPV）：不改用户保存的内核选择，只影响
  /// 这一次路由；优先级低于 [forceExo]、高于用户偏好，且同样过
  /// [effectivePlaybackKernel] 的平台门（非安卓仍回 EXO）。
  final PlaybackKernel? forceKernel;

  PlayerPage buildExoPage() {
    return PlayerPage(
      bookId: bookId,
      kind: kind,
      title: title,
      cover: cover,
      eps: eps,
      startIndex: startIndex,
      startPosition: startPosition,
      contentLoader: contentLoader,
      playerFactory: playerFactory,
      historyStore: historyStore,
      loadDiagnostics: loadDiagnostics,
      sourceScopeId: sourceScopeId,
      onSourceFailed: onSourceFailed,
      seriesLoader: seriesLoader,
      initialSeriesDetail: initialSeriesDetail,
      danmakuFetcher: danmakuFetcher,
      hotCommentsLoader: hotCommentsLoader,
      interactionPosting: interactionPosting,
      shortSeries: shortSeries,
      aiGenerated: aiGenerated,
      openFullScreen: openFullScreen,
      startInBinge: startInBinge,
      popOnFullscreenExit: popOnFullscreenExit,
      onAddToShelf: onAddToShelf,
      downloader: downloader,
      store: store,
    );
  }

  /// 以全量原始参数重建本门面并替换当前路由：切核时当前集与位
  /// 置由来源页带回，注入一件不丢。
  void _replaceWith(
    BuildContext context,
    int episodeIndex,
    Duration? position, {
    required bool forceExo,
  }) {
    Navigator.of(context).pushReplacement(
      MaterialPageRoute<void>(
        builder: (_) => KernelPlayerPage(
          bookId: bookId,
          kind: kind,
          title: title,
          cover: cover,
          eps: eps,
          startIndex: episodeIndex,
          startPosition: position,
          contentLoader: contentLoader,
          playerFactory: playerFactory,
          historyStore: historyStore,
          loadDiagnostics: loadDiagnostics,
          sourceScopeId: sourceScopeId,
          onSourceFailed: onSourceFailed,
          seriesLoader: seriesLoader,
          initialSeriesDetail: initialSeriesDetail,
          danmakuFetcher: danmakuFetcher,
          hotCommentsLoader: hotCommentsLoader,
          interactionPosting: interactionPosting,
          shortSeries: shortSeries,
          aiGenerated: aiGenerated,
          openFullScreen: openFullScreen,
          startInBinge: startInBinge,
          popOnFullscreenExit: popOnFullscreenExit,
          onAddToShelf: onAddToShelf,
          downloader: downloader,
          store: store,
          forceExo: forceExo,
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final kernel = forceExo
        ? PlaybackKernel.exo
        : forceKernel != null
        ? effectivePlaybackKernel(forceKernel!)
        : effectivePlaybackKernel(PlayerPreferences.kernel.value);
    if (kernel == PlaybackKernel.mpv) {
      final mpvPage = MpvPlayerPage(
        bookId: bookId,
        kind: kind,
        title: title,
        cover: cover,
        eps: eps,
        startIndex: startIndex,
        startPosition: startPosition,
        contentLoader: contentLoader,
        historyStore: historyStore,
        store: store,
        shortSeries: shortSeries,
        startInBinge: startInBinge,
        onFallbackToExo: (episodeIndex, position) =>
            _replaceWith(context, episodeIndex, position, forceExo: true),
        onSwitchToMdk: (episodeIndex, position) =>
            _replaceWith(context, episodeIndex, position, forceExo: false),
        onSourceFailed: onSourceFailed,
        // 红果弹幕（运维三件批件二）：与 EXO 页同一份取数闭包，
        // MPV 页内自研弹幕层消费；非红果入口为 null、不画入口。
        danmakuFetcher: danmakuFetcher,
      );
      // 引擎外置第 1 步：安卓上 MPV 已外置成独立引擎包，进页前
      // 先过引擎门（对账＋跨包加载）；不可用时以八因文案提示并
      // 回退 EXO 本次播放，不让用户对着黑屏。非安卓的 media_kit
      // 用自带库，不经此门、行为与此前一致。
      if (Platform.isAndroid) {
        return MpvEngineGate(
          onUnavailable: (status) {
            ScaffoldMessenger.of(
              context,
            ).showSnackBar(SnackBar(content: Text(status.message)));
            _replaceWith(context, startIndex, startPosition, forceExo: true);
          },
          child: mpvPage,
        );
      }
      return mpvPage;
    }
    if (kernel == PlaybackKernel.mdk) {
      return MdkPlayerPage(
        bookId: bookId,
        kind: kind,
        title: title,
        cover: cover,
        eps: eps,
        startIndex: startIndex,
        startPosition: startPosition,
        contentLoader: contentLoader,
        historyStore: historyStore,
        store: store,
        shortSeries: shortSeries,
        startInBinge: startInBinge,
        onFallbackToExo: (episodeIndex, position) =>
            _replaceWith(context, episodeIndex, position, forceExo: true),
        onSwitchKernel: (episodeIndex, position) =>
            _replaceWith(context, episodeIndex, position, forceExo: false),
        onSourceFailed: onSourceFailed,
      );
    }
    return buildExoPage();
  }
}
