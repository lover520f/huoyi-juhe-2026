/// 苹果CMS 取页器总时限用例（本机回环真 HTTP）：治
/// 「连接永不返回」的假死——单次尝试从 getUrl 起算封
/// 顶、超时强断收口；失败分类与逐次尝试日志如实出声。
@TestOn('vm')
library;

import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

import 'package:fqapp/actress/crawl_site.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  // flutter_test 默认把 HttpClient 换成挡网假件：本文件
  // 走本机回环真件（仅本文件，别的测试不受影响）。
  HttpOverrides.global = null;

  late HttpServer server;
  late String base;
  final hits = <String, int>{};
  final hanging = <HttpRequest>[];

  setUp(() async {
    hits.clear();
    server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    base = 'http://127.0.0.1:${server.port}';
    server.listen((request) {
      final path = request.uri.path;
      hits[path] = (hits[path] ?? 0) + 1;
      switch (path) {
        case '/ok':
          request.response
            ..statusCode = 200
            ..write('{"code":1,"list":[]}')
            ..close();
        case '/err':
          request.response
            ..statusCode = 500
            ..close();
        case '/hang':
          // 永不回：收下请求挂着，既不写也不关。
          hanging.add(request);
        default:
          request.response
            ..statusCode = 404
            ..close();
      }
    });
  });

  tearDown(() async {
    for (final request in hanging) {
      try {
        await request.response.close();
      } catch (_) {}
    }
    hanging.clear();
    await server.close(force: true);
  });

  test('正常取页：回正文、失败记录清零', () async {
    final fetcher = HttpMaccmsFetcher();
    final body = await fetcher('$base/ok');
    expect(body, contains('"code":1'));
    expect(fetcher.lastFailure, isNull);
  });

  test('假死收口：连接永不返回 → 总时限内断开、分类超时、逐次尝试有日志', () async {
    final logs = <String>[];
    final fetcher = HttpMaccmsFetcher(
      attemptTimeout: const Duration(milliseconds: 300),
      maxAttempts: 2,
      retryDelay: const Duration(milliseconds: 10),
    )..onAttemptLog = logs.add;
    final watch = Stopwatch()..start();
    final body = await fetcher('$base/hang');
    watch.stop();
    expect(body, isEmpty);
    // 两次尝试各 300ms＋间隔 10ms：远小于旧口径的最坏
    // 约 90 秒，更不许无限挂。
    expect(watch.elapsed, lessThan(const Duration(seconds: 5)));
    expect(hits['/hang'], 2, reason: '两次尝试都真发出了请求');
    expect(fetcher.lastFailure?.kind, MaccmsFetchFailureKind.timeout);
    expect(logs.length, 2);
    expect(logs.first, contains('第 1 次没取到'));
    expect(logs.first, contains('超时'));
    expect(logs.last, contains('第 2 次没取到'));
  });

  test('站点回错码：分类 badStatus、原因带状态码', () async {
    final fetcher = HttpMaccmsFetcher(maxAttempts: 1);
    final body = await fetcher('$base/err');
    expect(body, isEmpty);
    expect(fetcher.lastFailure?.kind, MaccmsFetchFailureKind.badStatus);
    expect(fetcher.lastFailure?.detail, contains('500'));
  });

  test('探活口：单次尝试不叠重试，假死也收口', () async {
    final fetcher = HttpMaccmsFetcher(
      attemptTimeout: const Duration(milliseconds: 300),
    );
    final watch = Stopwatch()..start();
    final body = await fetcher.probeCall('$base/hang');
    watch.stop();
    expect(body, isEmpty);
    expect(watch.elapsed, lessThan(const Duration(seconds: 3)));
    expect(hits['/hang'], 1, reason: '探活口只许尝试一次');
    expect(fetcher.lastFailure?.kind, MaccmsFetchFailureKind.timeout);
  });

  test('探活判定带预算：取页永不返回 → 预算内收口、逐候选有日志', () async {
    final logs = <String>[];
    final watch = Stopwatch()..start();
    final result = await probeMaccmsApiDetailed(
      (_) => Completer<String>().future,
      'https://example.com',
      candidateTimeout: const Duration(milliseconds: 200),
      budget: const Duration(milliseconds: 500),
      log: logs.add,
    );
    watch.stop();
    expect(result.apiBase, isNull);
    expect(result.sawBody, isFalse);
    expect(watch.elapsed, lessThan(const Duration(seconds: 3)));
    expect(logs, isNotEmpty);
    expect(logs.first, contains('[探活]'));
    expect(logs.first, contains('迟迟没回音'));
  });
}
