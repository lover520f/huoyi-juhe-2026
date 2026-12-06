import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:fqapp/services/hongguo_remote_config.dart';
import 'package:fqapp/services/hongguo_sign.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// 记录调用顺序的假取数器：命中 bodies 返回正文，未命中返回 null
/// （模拟这一路失败）。
class _FakeFetch {
  final Map<String, String> bodies = {};
  final List<String> calls = [];

  Future<String?> call(Uri uri) async {
    final url = uri.toString();
    calls.add(url);
    return bodies[url];
  }
}

final _v5Path = HongguoRemoteConfig.protocolPaths[0];
final _vendorPath = HongguoRemoteConfig.protocolPaths[1];

String _raw(String path) => '${HongguoRemoteConfig.protocolRawBase}$path';
String _proxy1(String path) => 'https://gh-proxy.com/${_raw(path)}';
String _proxy2(String path) => 'https://gh-proxy.org/${_raw(path)}';

const _v5Good = '''
object V5Constants {
  const val field21: Int = 415
  const val flags: String = "00000000000000ff"
}
''';

const _v5Bad = '''
object V5Constants {
  const val field21: Int = 312
  const val flags: String = "4001000000000000"
}
''';

const _vendorGood = '''
object VendorConstants {
  const val versionCode: Int = 74732
  const val versionName: String = "7.4.7.32"
  const val channel: String = "update_64"
  const val deviceType: String = "25053RT47C"
  const val deviceBrand: String = "Redmi"
  const val osVersion: String = "16"
  const val osApi: Int = 36
}
''';

const _vendorStale = '''
object VendorConstants {
  const val versionCode: Int = 71332
  const val versionName: String = "7.1.3.32"
}
''';

HongguoRemoteConfig _config(
  _FakeFetch fake, {
  Future<String?> Function()? mirrorLoader,
  Future<void> Function(String)? mirrorWriter,
  DateTime Function()? clock,
}) {
  return HongguoRemoteConfig(
    fetcher: fake.call,
    mirrorLoader: mirrorLoader ?? () async => null,
    mirrorWriter: mirrorWriter ?? (_) async {},
    clock: clock,
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    HongguoRemoteConfig.resetCurrentForTests();
  });

  group('① 回落顺序', () {
    test('加速1失败→加速2命中即止，不再走直连', () async {
      final fake = _FakeFetch();
      // V5：加速1 无、加速2 有；Vendor：加速1 即有；Signer 全无。
      fake.bodies[_proxy2(_v5Path)] = _v5Good;
      fake.bodies[_proxy1(_vendorPath)] = _vendorGood;
      final config = _config(fake);

      expect(await config.syncNow(), isTrue);

      final calls = fake.calls;
      // 线路通道最先。
      expect(calls.first, HongguoRemoteConfig.routesUrl);
      // V5 先试加速1、再加速2，命中后不走直连。
      expect(calls.indexOf(_proxy1(_v5Path)), greaterThan(0));
      expect(
        calls.indexOf(_proxy2(_v5Path)),
        greaterThan(calls.indexOf(_proxy1(_v5Path))),
      );
      expect(calls.contains(_raw(_v5Path)), isFalse);
      // Vendor 加速1 命中，不试加速2。
      expect(calls.contains(_proxy1(_vendorPath)), isTrue);
      expect(calls.contains(_proxy2(_vendorPath)), isFalse);
      // 命中值已生效。
      expect(HongguoRemoteConfig.current.field21, 415);
      expect(HongguoRemoteConfig.current.versionCode, 74732);
    });
  });

  group('② 白名单拒坏值', () {
    test('规则层：312 与旧 flags 必拒、地板外版本必拒', () {
      expect(HongguoRemoteRules.field21Ok(312), isFalse);
      expect(HongguoRemoteRules.field21Ok(369), isTrue);
      expect(HongguoRemoteRules.field21Ok(199), isFalse);
      expect(HongguoRemoteRules.field21Ok(501), isFalse);
      expect(HongguoRemoteRules.flagsOk('4001000000000000'), isFalse);
      expect(HongguoRemoteRules.flagsOk('4480000000000000'), isFalse);
      expect(HongguoRemoteRules.flagsOk('0000000000000000'), isTrue);
      expect(HongguoRemoteRules.versionCodeOk(71332), isFalse);
      expect(HongguoRemoteRules.versionCodeOk(74732), isTrue);
      expect(HongguoRemoteRules.versionNameOk('7.1.3.32'), isFalse);
      expect(HongguoRemoteRules.versionNameOk('7.4.7.32'), isTrue);
    });

    test('同步层：坏值喂入整项不采，好值才采', () async {
      final bad = _FakeFetch();
      bad.bodies[_proxy1(_v5Path)] = _v5Bad;
      bad.bodies[_proxy1(_vendorPath)] = _vendorStale;
      expect(await _config(bad).syncNow(), isTrue);
      final afterBad = HongguoRemoteConfig.current;
      expect(afterBad.field21, 369); // 312 被拒，保留基线好值
      expect(afterBad.flagsHex, '0000000000000000'); // 旧 flags 被拒
      expect(afterBad.versionCode, 74332); // 71332 低于地板被拒
      expect(afterBad.versionName, '7.4.3.32'); // 7.1.3.32 被拒

      HongguoRemoteConfig.resetCurrentForTests();
      final good = _FakeFetch();
      good.bodies[_proxy1(_v5Path)] = _v5Good;
      good.bodies[_proxy1(_vendorPath)] = _vendorGood;
      expect(await _config(good).syncNow(), isTrue);
      final afterGood = HongguoRemoteConfig.current;
      expect(afterGood.field21, 415);
      expect(afterGood.flagsHex, '00000000000000ff');
      expect(afterGood.versionCode, 74732);
      expect(afterGood.versionName, '7.4.7.32');
    });
  });

  group('③ 节流', () {
    test('10 分钟内二次失败不重复拉取', () async {
      var now = DateTime(2026, 12, 5, 12);
      final fake = _FakeFetch();
      fake.bodies[HongguoRemoteConfig.routesUrl] =
          '{"routes":["api5-normal-sinfonlineb.fqnovel.com"]}';
      final config = _config(fake, clock: () => now);

      await config.notePlaybackFailure();
      final afterFirst = fake.calls.length;
      expect(afterFirst, greaterThan(0));

      now = now.add(const Duration(minutes: 5));
      await config.notePlaybackFailure();
      expect(fake.calls.length, afterFirst);

      now = now.add(const Duration(minutes: 6));
      await config.notePlaybackFailure();
      expect(fake.calls.length, greaterThan(afterFirst));
    });
  });

  group('④ 基线兜底', () {
    test('全源不可达时用包内基线且值=369/全零', () async {
      final fake = _FakeFetch(); // 全部未命中
      final config = _config(fake);
      expect(await config.syncNow(), isFalse);
      expect(
        HongguoRemoteConfig.current,
        HongguoRemoteValues.baseline,
      );
      expect(HongguoRemoteConfig.current.field21, 369);
      expect(HongguoRemoteConfig.current.flagsHex, '0000000000000000');
      expect(
        HongguoRemoteConfig.current.host,
        'api5-normal-sinfonlineb.fqnovel.com',
      );

      await config.ensureLoaded();
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(HongguoRemoteConfig.current, HongguoRemoteValues.baseline);
    });
  });

  group('⑤ 正常播放零联网', () {
    test('有落盘缓存时装载不发请求，签名取头不发请求', () async {
      final seedFetch = _FakeFetch();
      seedFetch.bodies[_proxy1(_v5Path)] = _v5Good;
      seedFetch.bodies[_proxy1(_vendorPath)] = _vendorGood;
      expect(await _config(seedFetch).syncNow(), isTrue);
      expect(HongguoRemoteConfig.current.field21, 415);

      HongguoRemoteConfig.resetCurrentForTests();
      final counting = _FakeFetch();
      final config = _config(counting);
      await config.ensureLoaded();
      expect(counting.calls, isEmpty);
      expect(HongguoRemoteConfig.current.field21, 415);
      expect(HongguoRemoteConfig.current.versionCode, 74732);

      // 正常播放路径只是读当前值生成签名头，不触发任何取数。
      final headers = hongguoPlayerHeaders(
        url: '${HongguoRemoteConfig.current.baseUrl}'
            '/novel/player/video_detail/v1/?aid=8662&device_id=123',
        body: utf8.encode('{"series_id":"1"}'),
        now: DateTime.fromMillisecondsSinceEpoch(1760000000000, isUtc: true),
      );
      expect(headers['X-Medusa'], isNotNull);
      expect(counting.calls, isEmpty);
    });
  });

  group('⑦ 自有线路保留', () {
    const ownB = 'api5-normal-sinfonlineb.fqnovel.com';
    const remoteC = 'api5-normal-sinfonlinec.fqnovel.com';
    const remoteD = 'api5-normal-sinfonlined.fqnovel.com';

    test('同步到位：优先用他的，自有仍在候选列且占表头', () async {
      final fake = _FakeFetch();
      // 远程表里混入我方自有 B：自有不进远程表、不被顶替。
      fake.bodies[HongguoRemoteConfig.routesUrl] =
          '{"routes":["$remoteC","$ownB","$remoteD"]}';
      expect(await _config(fake).syncNow(), isTrue);

      final current = HongguoRemoteConfig.current;
      // 优先 host = 远程首位（尝鲜优先）。
      expect(current.host, remoteC);
      // 远程表只增：C、D 在列，自有 B 不入远程表。
      expect(current.remoteHosts, [remoteC, remoteD]);
      // 候选全表：自有恒占表头，远程随后，逐条可选。
      expect(current.hostCandidates, [ownB, remoteC, remoteD]);
      // 尝试序：先他的，其后自有保底。
      expect(current.attemptHosts, [remoteC, ownB, remoteD]);
    });

    test('他的 routes 全挂：当前值不动，自有逐条仍可选', () async {
      final fake = _FakeFetch();
      fake.bodies[HongguoRemoteConfig.routesUrl] =
          '{"routes":["$remoteC","$remoteD"]}';
      expect(await _config(fake).syncNow(), isTrue);
      final before = HongguoRemoteConfig.current;

      // 全源不可达：同步失败、当前值整表保留。
      expect(await _config(_FakeFetch()).syncNow(), isFalse);
      expect(HongguoRemoteConfig.current, before);
      expect(
        HongguoRemoteConfig.current.hostCandidates,
        [ownB, remoteC, remoteD],
      );
      expect(
        HongguoRemoteConfig.current.attemptHosts,
        contains(ownB),
      );

      // 从未同步过（冷启全挂）时，候选表就是自有全集本身。
      HongguoRemoteConfig.resetCurrentForTests();
      expect(HongguoRemoteValues.baseline.hostCandidates, [ownB]);
      expect(HongguoRemoteValues.baseline.attemptHosts, [ownB]);
    });

    test('合并口径：同名不顶替、上限只挤远程、自有恒在', () {
      final merged = HongguoRemoteRules.merge(
        base: HongguoRemoteValues.baseline,
        routeHosts: [
          for (var i = 1; i <= 10; i++) 'api5-normal-x$i.fqnovel.com',
        ],
      );
      // 上限 8 只挤远程尾部；自有不入远程表、恒占候选表头。
      expect(merged.remoteHosts.length, HongguoRemoteValues.maxRemoteHosts);
      expect(merged.remoteHosts, isNot(contains(ownB)));
      expect(merged.hostCandidates.first, ownB);
      expect(
        merged.hostCandidates.length,
        HongguoRemoteValues.maxRemoteHosts + 1,
      );

      // 再喂已在列的远程＋自有：远程表一字不变（只增不删、同名不顶替）。
      final again = HongguoRemoteRules.merge(
        base: merged,
        routeHosts: [ownB, merged.remoteHosts.first],
      );
      expect(again.remoteHosts, merged.remoteHosts);
      expect(again.hostCandidates.first, ownB);
    });

    test('远程表落盘往返：冷启动零联网恢复，自有仍占表头', () async {
      final fake = _FakeFetch();
      fake.bodies[HongguoRemoteConfig.routesUrl] =
          '{"routes":["$remoteC","$remoteD"]}';
      expect(await _config(fake).syncNow(), isTrue);

      HongguoRemoteConfig.resetCurrentForTests();
      final counting = _FakeFetch();
      await _config(counting).ensureLoaded();
      expect(counting.calls, isEmpty);
      final current = HongguoRemoteConfig.current;
      expect(current.host, remoteC);
      expect(current.remoteHosts, [remoteC, remoteD]);
      expect(current.hostCandidates, [ownB, remoteC, remoteD]);
    });
  });

  group('⑥ 镜像刷新', () {
    test('拉到新版后镜像被刷新，冷启动可从镜像恢复 host', () async {
      var stored = '{"routes":["api5-normal-sinfonlinea.fqnovel.com"]}';
      final fake = _FakeFetch();
      fake.bodies[HongguoRemoteConfig.routesUrl] =
          '{"routes":[{"host":"api5-normal-sinfonlinec.fqnovel.com",'
          '"path":"/reading/bookapi/video_tab/video_model/v1/"}]}';
      final config = _config(
        fake,
        mirrorLoader: () async => stored,
        mirrorWriter: (body) async {
          stored = body;
        },
      );
      expect(await config.syncNow(), isTrue);
      expect(
        HongguoRemoteConfig.current.host,
        'api5-normal-sinfonlinec.fqnovel.com',
      );
      expect(
        HongguoRemoteRules.hostsFromRoutesJson(stored),
        contains('api5-normal-sinfonlinec.fqnovel.com'),
      );

      // 冷启动：无落盘缓存、取数全失败，host 仍从刷新后的镜像恢复。
      SharedPreferences.setMockInitialValues({});
      HongguoRemoteConfig.resetCurrentForTests();
      final cold = _config(
        _FakeFetch(),
        mirrorLoader: () async => stored,
      );
      await cold.ensureLoaded();
      expect(
        HongguoRemoteConfig.current.host,
        'api5-normal-sinfonlinec.fqnovel.com',
      );
    });
  });
}
