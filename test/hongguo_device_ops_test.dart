import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:fqapp/pages/hongguo_device_page.dart';
import 'package:fqapp/services/drama_playback.dart';
import 'package:fqapp/services/drama_site_content.dart';
import 'package:fqapp/services/drama_sites.dart';
import 'package:fqapp/services/hongguo_device_ops.dart';
import 'package:fqapp/services/hongguo_identity.dart';

HongguoIdentityService _identityService(MemoryHongguoIdentityStore store) {
  final now = DateTime(2026, 12, 5, 10);
  return HongguoIdentityService(
    store: store,
    ipProbe: () async => '1.2.3.4',
    clock: () => now,
  );
}

class _FakeProbeClient extends DramaSiteContentClient {
  _FakeProbeClient({this.onCatalog, this.onDetail, this.onPlay});

  final Future<DramaSiteCatalogPage> Function()? onCatalog;
  final Future<DramaSiteDetail> Function(String id)? onDetail;
  final Future<DramaPlaySource> Function(DramaSiteEpisode episode)? onPlay;

  @override
  Future<List<DramaSiteCategory>> categories() async => const [];

  @override
  Future<DramaSiteCatalogPage> catalog(String categoryId, int page) =>
      onCatalog!();

  @override
  Future<DramaSiteDetail> detail(String seriesId) => onDetail!(seriesId);

  @override
  Future<DramaPlaySource> playSource(DramaSiteEpisode episode) =>
      onPlay!(episode);
}

DramaSiteItem _item(String id, String title) =>
    DramaSiteItem(id: id, title: title, cover: '');

DramaSiteDetail _detail(String id) => DramaSiteDetail(
  id: id,
  title: '样本',
  cover: '',
  episodes: [DramaSiteEpisode(videoId: '$id-e1', title: '第1集', seriesId: id)],
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('重置纪元派生', () {
    const deriver = HongguoIdentityDeriver();

    test('纪元 0 与旧口径逐字一致（老用户升级不换身份）', () {
      final legacy = deriver.derive(
        ip: '1.2.3.4',
        dateStamp: '2026-12-05',
        generation: 0,
      );
      final epoch0 = deriver.derive(
        ip: '1.2.3.4',
        dateStamp: '2026-12-05',
        generation: 0,
        resetEpoch: 0,
      );
      expect(epoch0.deviceId, legacy.deviceId);
      expect(epoch0.installId, legacy.installId);
      expect(
        HongguoIdentityDeriver.seedFor(
          profile: HongguoDeviceProfile.current,
          ip: '1.2.3.4',
          dateStamp: '2026-12-05',
          generation: 0,
          resetEpoch: 0,
        ),
        'hg-anon-v1|${HongguoDeviceProfile.current.brand}|'
        '${HongguoDeviceProfile.current.model}|1.2.3.4|2026-12-05|0',
      );
    });

    test('纪元 +1 换根：同日同 IP 也派生出另一套', () {
      final base = deriver.derive(
        ip: '1.2.3.4',
        dateStamp: '2026-12-05',
        generation: 0,
      );
      final reset = deriver.derive(
        ip: '1.2.3.4',
        dateStamp: '2026-12-05',
        generation: 0,
        resetEpoch: 1,
      );
      expect(reset.deviceId, isNot(base.deviceId));
      expect(reset.installId, isNot(base.installId));
      expect(reset.resetEpoch, 1);
    });
  });

  group('身份服务重置', () {
    test('重置后只建立一次新身份并钉死；再重置再换一套', () async {
      final store = MemoryHongguoIdentityStore();
      final service = _identityService(store);

      final first = await service.ensureCurrent();
      final again = await service.ensureCurrent();
      expect(again.deviceId, first.deviceId);
      expect(service.resetEpoch, 0);

      await service.resetIdentity();
      expect(service.resetEpoch, 1);
      final rebuilt = await service.ensureCurrent();
      expect(rebuilt.deviceId, isNot(first.deviceId));
      final rebuiltAgain = await service.ensureCurrent();
      expect(rebuiltAgain.deviceId, rebuilt.deviceId);

      await service.resetIdentity();
      expect(service.resetEpoch, 2);
      final third = await service.ensureCurrent();
      expect(third.deviceId, isNot(rebuilt.deviceId));
    });

    test('落盘身份纪元与当前纪元不符时作废重派生', () async {
      final store = MemoryHongguoIdentityStore();
      final service = _identityService(store);
      final first = await service.ensureCurrent();
      // 模拟另一进程已推进纪元：落盘纪元改到 5，内存服务重建。
      await store.writeResetEpoch(5);
      final service2 = _identityService(store);
      final rebuilt = await service2.ensureCurrent();
      expect(rebuilt.deviceId, isNot(first.deviceId));
      expect(rebuilt.resetEpoch, 5);
    });
  });

  group('真实链检测', () {
    test('目录拉取失败出中文失败结论', () async {
      final result = await probeHongguoPlayback(
        clientFactory: () => _FakeProbeClient(
          onCatalog: () async => throw StateError('网络断了'),
        ),
      );
      expect(result.ok, isFalse);
      expect(result.headline, '异常 · 目录拉取失败');
    });

    test('逐部试到第二部成功：结论带剧名与清晰度', () async {
      final client = _FakeProbeClient(
        onCatalog: () async => DramaSiteCatalogPage(
          items: [_item('a', '剧一'), _item('b', '剧二')],
          hasMore: false,
        ),
        onDetail: (id) async {
          if (id == 'a') throw StateError('详情失败');
          return _detail(id);
        },
        onPlay: (_) async => const DramaPlaySource(
          url: 'https://cdn.test/v.m3u8',
          variants: [DramaPlayVariant(name: 'HD', url: 'u', height: 720)],
        ),
      );
      final result = await probeHongguoPlayback(clientFactory: () => client);
      expect(result.ok, isTrue);
      expect(result.headline, '正常 · 剧二 可播（720P）');
      expect(result.detail, contains('第 2 部'));
    });

    test('全部样本取流为空出失败结论并提示限流口径', () async {
      final client = _FakeProbeClient(
        onCatalog: () async => DramaSiteCatalogPage(
          items: [_item('a', '剧一')],
          hasMore: false,
        ),
        onDetail: (id) async => _detail(id),
        onPlay: (_) async => const DramaPlaySource(url: ''),
      );
      final result = await probeHongguoPlayback(clientFactory: () => client);
      expect(result.ok, isFalse);
      expect(result.headline, '异常 · 未能取到可播线路');
      expect(result.detail, contains('限流'));
    });

    test('候选口径：最近观看优先试播，命中即停（规格修正）', () async {
      final tried = <String>[];
      final client = _FakeProbeClient(
        onCatalog: () async => DramaSiteCatalogPage(
          items: [_item('home1', '首页剧')],
          hasMore: false,
        ),
        onDetail: (id) async {
          tried.add(id);
          return _detail(id);
        },
        onPlay: (_) async =>
            const DramaPlaySource(url: 'https://cdn.test/v.m3u8'),
      );
      final result = await probeHongguoPlayback(
        clientFactory: () => client,
        recentProvider: () async => [_item('recent1', '最近看过的剧')],
      );
      expect(result.ok, isTrue);
      expect(result.headline, '正常 · 最近看过的剧 可播');
      // 最近观看第一部就通，首页样本根本没被试到。
      expect(tried, ['recent1']);
    });

    test('候选口径：最近观看试完才补首页，且同剧不重复试', () async {
      final tried = <String>[];
      final client = _FakeProbeClient(
        onCatalog: () async => DramaSiteCatalogPage(
          items: [_item('recent1', '重合剧'), _item('home2', '首页第二部')],
          hasMore: false,
        ),
        onDetail: (id) async {
          tried.add(id);
          if (id != 'home2') throw StateError('这部不行');
          return _detail(id);
        },
        onPlay: (_) async =>
            const DramaPlaySource(url: 'https://cdn.test/v.m3u8'),
      );
      final result = await probeHongguoPlayback(
        clientFactory: () => client,
        recentProvider: () async => [_item('recent1', '重合剧')],
      );
      expect(result.ok, isTrue);
      expect(result.headline, '正常 · 首页第二部 可播');
      // recent1 只试一次（首页里的同 id 被去重），然后才到 home2。
      expect(tried, ['recent1', 'home2']);
    });

    test('候选口径：目录拉取失败但有最近观看候选时不整体判死', () async {
      final client = _FakeProbeClient(
        onCatalog: () async => throw StateError('网络断了'),
        onDetail: (id) async => _detail(id),
        onPlay: (_) async =>
            const DramaPlaySource(url: 'https://cdn.test/v.m3u8'),
      );
      final result = await probeHongguoPlayback(
        clientFactory: () => client,
        recentProvider: () async => [_item('recent1', '最近看过的剧')],
      );
      expect(result.ok, isTrue);
      expect(result.headline, '正常 · 最近看过的剧 可播');
    });

    test('清晰度标签：高度优先，其次变体名，无则空', () {
      expect(
        hongguoQualityLabel(
          const DramaPlaySource(
            url: 'u',
            variants: [DramaPlayVariant(name: 'x', url: 'u', height: 1080)],
          ),
        ),
        '1080P',
      );
      expect(
        hongguoQualityLabel(
          const DramaPlaySource(
            url: 'u',
            variants: [DramaPlayVariant(name: '720p 高清', url: 'u')],
          ),
        ),
        '720P',
      );
      expect(hongguoQualityLabel(const DramaPlaySource(url: 'u')), '');
    });
  });

  group('运维服务落盘', () {
    setUp(() => SharedPreferences.setMockInitialValues({}));

    test('检测结果落盘回显；重置清检测状态并留注记', () async {
      final store = MemoryHongguoIdentityStore();
      final ops = HongguoDeviceOpsService(
        identityService: _identityService(store),
        healthProbe: () async => const HongguoHealthResult(
          ok: true,
          headline: '正常 · 样本剧 可播（720P）',
          detail: '经真实播放链验证',
          atMs: 123,
        ),
      );
      expect(await ops.lastHealth(), isNull);

      final result = await ops.runHealthCheck();
      expect(result.ok, isTrue);
      final saved = await ops.lastHealth();
      expect(saved?.headline, '正常 · 样本剧 可播（720P）');
      expect(saved?.atMs, 123);

      final note = await ops.resetDeviceIdentity();
      expect(note, contains('已重置'));
      expect(await ops.lastHealth(), isNull);
      expect(await ops.resetNote(), contains('已重置'));
    });
  });

  group('设备身份页（widget）', () {
    testWidgets('三区渲染、检测出结论、重置走确认窗并回显', (tester) async {
      SharedPreferences.setMockInitialValues({});
      final store = MemoryHongguoIdentityStore();
      final ops = HongguoDeviceOpsService(
        identityService: _identityService(store),
        healthProbe: () async => const HongguoHealthResult(
          ok: true,
          headline: '正常 · 样本剧 可播（720P）',
          detail: '经真实播放链验证：第 1 部样本取流成功',
          atMs: 1765000000000,
        ),
      );
      await tester.pumpWidget(
        MaterialApp(home: HongguoDevicePage(ops: ops)),
      );
      await tester.pumpAndSettle();
      expect(find.text('红果设备身份'), findsOneWidget);
      expect(find.text('设备身份'), findsOneWidget);
      expect(find.text('检测状态'), findsOneWidget);
      expect(find.text('重置'), findsWidgets);
      expect(find.textContaining('当前设备号尾号'), findsOneWidget);
      expect(find.text('尚未检测（正常播放时不会主动检测）'), findsOneWidget);

      await tester.tap(find.text('检测连接与播放'));
      await tester.pumpAndSettle();
      expect(find.text('正常 · 样本剧 可播（720P）'), findsOneWidget);

      await tester.tap(find.text('重置设备身份（被限流时用）'));
      await tester.pumpAndSettle();
      expect(find.text('重置设备身份？'), findsOneWidget);
      await tester.tap(find.widgetWithText(FilledButton, '重置'));
      await tester.pumpAndSettle();
      expect(find.textContaining('已重置 1 次'), findsOneWidget);
      expect(find.text('设备身份已重置，等待下次播放重新建立'), findsWidgets);
    });
  });
}
