import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

import 'package:fqapp/services/hgtv_content.dart';
import 'package:fqapp/services/hongguo_danmaku.dart';

Map<String, dynamic> _entry({
  required String id,
  required int offsetMs,
  String groupId = '222',
  int status = 1,
  String text = '好看',
}) {
  return {
    'comment': {
      'comment_id': id,
      'common': {
        'group_id': groupId,
        'status': status,
        'content': {'text': text},
        'user_info': {
          'base_info': {'user_name': '观众甲', 'user_avatar': ''},
        },
        'create_timestamp': 0,
      },
      'expand': {'offset_time': offsetMs},
      'stat': {'digg_count': 1, 'reply_count': 0},
    },
  };
}

Map<String, dynamic> _page({
  required List<Map<String, dynamic>> rows,
  int nextQuery = 20000,
  bool hasMore = true,
  String cursor = 'nc',
  int total = 42,
}) {
  return {
    'code': 0,
    'data': {
      'data_list': rows,
      'extra': {'next_query_danmaku_list_time': nextQuery},
      'common_list_info': {
        'cursor': cursor,
        'has_more': hasMore,
        'total': total,
      },
    },
  };
}

void main() {
  group('请求体', () {
    test('comment_type=20 时间轴口径与业务参数齐', () {
      final payload = buildHongguoDanmakuPayload(
        seriesId: '111',
        episodeId: '222',
        startOffsetMs: 5000,
        durationMs: 60000,
        cursor: 'c1',
      );
      expect(payload['comment_type'], 20);
      expect(payload['comment_source'], 601);
      expect(payload['server_channel'], 1000);
      expect(payload['group_id'], '222');
      expect(payload['group_type'], 30);
      expect(payload['count'], 90);
      expect(payload['cursor'], 'c1');
      final business = payload['business_param'] as Map<String, dynamic>;
      expect(business['book_id'], '111');
      expect(business['start_offset_time'], 5000);
      expect(business['playlet_item_duration'], 60000);
      expect(business['need_danmaku_guide_type'], [1, 3, 4, 2]);
    });
  });

  group('回包解析（窗口语义）', () {
    test('只收本集正常状态且落在窗口内的条目，按 id 去重', () {
      final page = parseHongguoDanmakuPage(
        _page(
          rows: [
            _entry(id: 'a', offsetMs: 6000),
            _entry(id: 'b', offsetMs: 7000, status: 2),
            _entry(id: 'c', offsetMs: 8000, groupId: '999'),
            _entry(id: 'd', offsetMs: 4999),
            _entry(id: 'e', offsetMs: 25000),
            _entry(id: 'a', offsetMs: 9000),
          ],
        ),
        episodeId: '222',
        startMs: 5000,
        durationMs: 60000,
      );
      expect(page.comments.map((c) => c.id).toList(), ['a']);
      expect(page.comments.single.offsetMs, 6000);
      expect(page.hasMore, isTrue);
      expect(page.cursor, 'nc');
      expect(page.nextQueryMs, 20000);
      expect(page.totalCount, 42);
    });

    test('next 越过时长即到尾：窗口收在时长处、hasMore 关、游标清', () {
      final page = parseHongguoDanmakuPage(
        _page(rows: [_entry(id: 'a', offsetMs: 59000)], nextQuery: 70000),
        episodeId: '222',
        startMs: 5000,
        durationMs: 60000,
      );
      expect(page.comments.single.offsetMs, 59000);
      expect(page.hasMore, isFalse);
      expect(page.cursor, '');
      expect(page.nextQueryMs, 60000);
    });

    test('next 不前进（<= start）按到头收尾，不死循环翻页', () {
      final page = parseHongguoDanmakuPage(
        _page(rows: [_entry(id: 'a', offsetMs: 6000)], nextQuery: 5000),
        episodeId: '222',
        startMs: 5000,
        durationMs: 60000,
      );
      expect(page.hasMore, isFalse);
      expect(page.nextQueryMs, 5000);
    });

    test('服务端 has_more=false 时即使没到尾也不再翻页', () {
      final page = parseHongguoDanmakuPage(
        _page(rows: const [], hasMore: false),
        episodeId: '222',
        startMs: 5000,
        durationMs: 60000,
      );
      expect(page.hasMore, isFalse);
    });

    test('业务错误码与空 data 回空页', () {
      final bad = parseHongguoDanmakuPage(
        {'code': 1, 'data': {}},
        episodeId: '222',
        startMs: 0,
        durationMs: 60000,
      );
      expect(bad.comments, isEmpty);
      expect(bad.hasMore, isFalse);
      final empty = parseHongguoDanmakuPage(
        {'code': 0},
        episodeId: '222',
        startMs: 0,
        durationMs: 60000,
      );
      expect(empty.comments, isEmpty);
    });
  });

  group('客户端接线', () {
    test('danmakuPage 走 comment/list 路径并带评论口专用头', () async {
      http.Request? captured;
      final client = HgtvContentClient(
        MockClient((request) async {
          captured = request;
          return http.Response.bytes(
            utf8.encode(jsonEncode(_page(rows: [_entry(id: 'a', offsetMs: 100)]))),
            200,
            headers: {'content-type': 'application/json; charset=utf-8'},
          );
        }),
      );
      final page = await client.danmakuPage(
        seriesId: '111',
        episodeId: '222',
        startOffsetMs: 0,
        durationMs: 60000,
      );
      expect(page.comments.single.id, 'a');
      expect(
        captured!.url.path,
        '/novel/commentapi/comment/list/222/v1/',
      );
      expect(captured!.headers['Comment-Source'], '601');
      expect(captured!.headers['Server-Channel'], '1000');
      final body = jsonDecode(captured!.body) as Map<String, dynamic>;
      expect(body['comment_type'], 20);
      expect(body['group_id'], '222');
    });
  });
}
