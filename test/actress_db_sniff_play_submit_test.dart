// 嗅探批追加口径验收（2026-12-06 用户令「自动提交给播放
// 器播放」）：嗅探认出并打开的外来库，作品线路不许只摆链
// 接——点开作品即自动提交：
// 1. 直链：以 av_total.db 真样本行（ROE-360、真 m3u8）走
// 完「嗅探认出 → 挂载打开 → 取作品 → 进详情页」全链，
// 断言竞速把这条 m3u8 提交到播放器入口（受控假播放器
// 的 create 调用）。本机无真机：验到播放器入口为止，
// 真机起播未验（见本批报告）。
// 2. 磁力：外来作品自带磁力时自动提交 115 离线——已登录
// 才真提交（假提交器记账断言）、未登录不提交且留中文
// 小字。
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fqapp/actress/actress_adapter_http.dart';
import 'package:fqapp/actress/actress_db_kind.dart';
import 'package:fqapp/actress/actress_db_sniff.dart';
import 'package:fqapp/actress/actress_javdb_api.dart';
import 'package:fqapp/actress/actress_library_db.dart';
import 'package:fqapp/actress/actress_work_detail_page.dart';
import 'package:fqapp/actress/mounted_library.dart';
import 'package:fqapp/actress/mounted_open_profile.dart';
import 'package:fqapp/cloud_drive/auto_offline.dart';
import 'package:fqapp/cloud_drive/cloud_115_offline.dart';
import 'package:path/path.dart' as path;
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite/sqflite.dart';
// ignore: implementation_imports
import 'package:sqflite_common/src/mixin/factory.dart'
show buildDatabaseFactory;

import 'actress_fixtures.dart';
import 'support/controlled_player.dart';

const _sampleM3u8 =
'https://v-proxy.imgcaches.cc/20260323/LLBFJSso/index.m3u8';
const _sampleMagnet =
'magnet:?xt=urn:btih:0123456789abcdef0123456789abcdef01234567';

/// 假 sqflite 后端：results / tasks 两表（av_total.db 真结
/// 构），items 查询回真样本行 ROE-360。
class _ResultsFakeBackend {
static const _schema = <String, List<({String name, int pk})>>{
'results': [
(name: 'id', pk: 1),
(name: 'url', pk: 0),
(name: 'title', pk: 0),
(name: 'clean_title', pk: 0),
(name: 'fanhao', pk: 0),
(name: 'main_cate', pk: 0),
(name: 'sub_cate', pk: 0),
(name: 'magnet_list', pk: 0),
(name: 'video_url', pk: 0),
(name: 'is_youma', pk: 0),
(name: 'time', pk: 0),
],
'tasks': [
(name: 'id', pk: 1),
(name: 'url', pk: 0),
(name: 'status', pk: 0),
],
};

var _nextId = 0;

List<Map<String, Object?>> _respond(String sql) {
final upper = sql.toUpperCase();
if (upper.contains('QUICK_CHECK')) {
return [
{'quick_check': 'ok'},
];
}
if (upper.contains('SQLITE_MASTER')) {
if (upper.contains('COUNT(')) {
return [
{'COUNT(*)': _schema.length},
];
}
return [for (final table in _schema.keys) {'name': table}];
}
if (upper.startsWith('PRAGMA')) {
final table = RegExp(r'"([^"]+)"').firstMatch(sql)?.group(1)?? '';
return [
for (final col in _schema[table]?? const [])
{'name': col.name, 'pk': col.pk, 'type': 'TEXT'},
];
}
if (upper.contains('GROUP BY')) {
return [
{'COUNT(*)': 1352},
];
}
if (upper.contains(' AS V ')) {
return [
{'v': _sampleM3u8},
];
}
if (upper.contains('__TITLE')) {
return [
{
'__mk': 1,
'__title': '超級傳奇美巨乳人妻復活第二彈',
'__cover': '',
'__cat': '',
'__code': '',
'__play': _sampleM3u8,
},
];
}
if (upper.contains('COUNT(')) {
return [
{'COUNT(*)': 1},
];
}
return const [];
}

Future<dynamic> invoke(String method, [Object? arguments]) async {
final args = (arguments as Map?)?.cast<String, Object?>()?? const {};
switch (method) {
case 'openDatabase':
return ++_nextId;
case 'closeDatabase':
return null;
case 'query':
return _respond((args['sql'] as String?)?? '');
case 'execute':
case 'insert':
return null;
case 'update':
case 'delete':
return 0;
case 'getDatabasesPath':
return Directory.systemTemp.path;
case 'databaseExists':
return true;
case 'batch':
return const [];
default:
return null;
}
}
}

class _ThrowingJavdb extends JavdbApiClient {
@override
Future<List<JavdbMovie>> searchMovies(String keyword, {int page = 1}) async =>
throw StateError('接口挂了');

@override
Future<JavdbMovieExtra> movieExtra(String movieId) async =>
throw StateError('接口挂了');

@override
Future<List<JavdbMagnet>> movieMagnets(String movieId) async =>
const <JavdbMagnet>[];
}

Future<FeedProbeResponse> _probeAlive(
String url,
Map<String, String> headers,
Duration timeout,
) async {
return FeedProbeResponse(
statusCode: 200,
headers: const {},
headBytes: utf8.encode('#EXTM3U\n#EXT-X-VERSION:3\n'),
);
}

Future<void> _until(
WidgetTester tester,
bool Function() ready, {
int rounds = 60,
}) async {
for (var i = 0; i < rounds; i++) {
if (ready()) return;
await tester.runAsync(
() => Future<void>.delayed(const Duration(milliseconds: 50)),
);
await tester.pump(const Duration(milliseconds: 50));
}
fail('等待超时');
}

void main() {
TestWidgetsFlutterBinding.ensureInitialized();

late Directory tempDir;
late MountedOverlayStore overlayStore;
late MountedOpenProfileStore profileStore;

setUp(() async {
SharedPreferences.setMockInitialValues({});
tempDir = await Directory.systemTemp.createTemp('db_sniff_play_');
TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
.setMockMethodCallHandler(
const MethodChannel('plugins.flutter.io/path_provider'),
(call) async => tempDir.path,
);
overlayStore = MountedOverlayStore(directoryResolver: () async => tempDir);
profileStore = MountedOpenProfileStore(
directoryResolver: () async => tempDir,
);
databaseFactory = buildDatabaseFactory(
invokeMethod: _ResultsFakeBackend().invoke,
);
});

tearDown(() async {
databaseFactory = null;
TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
.setMockMethodCallHandler(
const MethodChannel('plugins.flutter.io/path_provider'),
null,
);
if (tempDir.existsSync()) tempDir.deleteSync(recursive: true);
});

ActressWorkDetailPage page({
required MountedLibraryItem item,
ControlledNativePlayer? player,
ActressAutoOffline? autoOffline,
}) {
return ActressWorkDetailPage.mounted(
item: item,
mountPath: path.join(tempDir.path, 'av_total.db'),
mountName: 'AV资源总库',
fallback: ActressLibraryDbFallback(pathResolver: () async => null),
repository: FixtureRepository(),
javdbClient: _ThrowingJavdb(),
probeFetch: _probeAlive,
autoOffline: autoOffline,
playerFactory: () => player?? ControlledNativePlayer(),
playUrlPrep: (url, headers) async => url,
mountedOverlayStore: overlayStore,
mountedCodeMetaLoader:
({required dramaId, required title, required sourceId}) async =>
null,
mountedStillsLoader: ({required code, client}) async => const [],
);
}

testWidgets('成果库作品直链：打开详情页自动竞速提交到播放器入口', (tester) async {
tester.view.physicalSize = const Size(420, 2600);
tester.view.devicePixelRatio = 1.0;
addTearDown(tester.view.reset);

// 嗅探认出：真文件头＋假后端结构 → 爬虫成果库。
final dbFile = File(path.join(tempDir.path, 'av_total.db'));
await tester.runAsync(
() => dbFile.writeAsBytes([
...actressDbSqliteMagicBytes,
...List<int>.filled(128, 0),
]),
);
final sniff = await tester.runAsync(() => sniffActressDbFile(dbFile.path));
expect(sniff!.format, ActressDbSniffFormat.crawlerResults);
expect(sniff.worksCount, 1352);

// 挂载打开取作品：播放列必须是 video_url（真直链），
// 不是 url（详情页地址）。
final openResult = await tester.runAsync(
() => MountedLibraryReader.open(dbFile.path, profileStore: profileStore),
);
expect(openResult!.isOk, isTrue, reason: openResult.error?? '');
final items = await tester.runAsync(
() => openResult.reader!.items(limit: 10),
);
expect(items, hasLength(1));
final item = items!.single;
// 合版口径（20261206+1）：成果库走 results 适配器，rawPlay
// 是打包线路字段（正片$址），拆集落点仍须是 video_url 真直链。
final episodes = splitMountedPlayField(item.rawPlay);
expect(episodes.map((e) => e.url), contains(_sampleM3u8));
await tester.runAsync(() => openResult.reader!.close());

// 点开作品：竞速自动把这条 m3u8 提交到播放器入口。
final player = ControlledNativePlayer();
await tester.pumpWidget(MaterialApp(home: page(item: item, player: player)));
await _until(
tester,
() => player.calls.any((call) => call == 'create:$_sampleM3u8'),
);
expect(player.calls, contains('create:$_sampleM3u8'));
expect(tester.takeException(), isNull);
});

ActressAutoOffline fakeAutoOffline({
required bool loggedIn,
required List<String> submitted,
}) {
return ActressAutoOffline(
isEnabled: () async => true,
isLoggedIn: () async => loggedIn,
wasSubmitted: (_) async => false,
markSubmitted: (_) async {},
taskExists: (_, _) async => false,
driveHasFile: (_) async => false,
submit: (url) async {
submitted.add(url);
return const Pan115SubmitResult(ok: true);
},
);
}

testWidgets('外来作品磁力：已登录自动提交 115 离线', (tester) async {
tester.view.physicalSize = const Size(420, 2600);
tester.view.devicePixelRatio = 1.0;
addTearDown(tester.view.reset);

final submitted = <String>[];
const item = MountedLibraryItem(
rowKey: 'id:9',
title: 'ROE-360 磁力作品',
cover: '',
category: '',
rawPlay: _sampleMagnet,
code: 'ROE-360',
);
await tester.pumpWidget(
MaterialApp(
home: page(
item: item,
autoOffline: fakeAutoOffline(loggedIn: true, submitted: submitted),
),
),
);
await _until(tester, () => submitted.isNotEmpty);
expect(submitted, [_sampleMagnet]);
await _until(
tester,
() => find.text('已自动提交到 115 离线下载').evaluate().isNotEmpty,
);
expect(tester.takeException(), isNull);
});

testWidgets('外来作品磁力：未登录不提交、只留中文小字', (tester) async {
tester.view.physicalSize = const Size(420, 2600);
tester.view.devicePixelRatio = 1.0;
addTearDown(tester.view.reset);

final submitted = <String>[];
const item = MountedLibraryItem(
rowKey: 'id:10',
title: 'ROE-360 磁力作品',
cover: '',
category: '',
rawPlay: _sampleMagnet,
code: 'ROE-360',
);
await tester.pumpWidget(
MaterialApp(
home: page(
item: item,
autoOffline: fakeAutoOffline(loggedIn: false, submitted: submitted),
),
),
);
await _until(
tester,
() => find.text('未登录 115 网盘，自动离线已跳过').evaluate().isNotEmpty,
);
expect(submitted, isEmpty);
expect(tester.takeException(), isNull);
});
}
