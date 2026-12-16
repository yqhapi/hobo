/// 「我的赞 / 查看点赞」三个数据源的解析与分页回归测试：
/// - 赞过的微博：`weibo.com/ajax/statuses/likelist` + m 站 `230869<uid>_-_mix`
/// - 赞过的视频：`weibo.com/ajax/profile/getLikeList`
/// - 赞过的图片：`m.weibo.cn/api/container/getSecond`（`107803<uid>_-_photolike`）+ 微博流兜底抽取
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:hobo/data/likes_paging.dart';
import 'package:hobo/data/models.dart';

Map<String, dynamic> _mblog(
  String id, {
  bool withVideo = false,
  bool withPics = false,
  int attitudesStatus = 1,
}) => {
  'id': id,
  'idstr': id,
  'mid': id,
  'mblogid': 'M$id',
  'text': '第 $id 条点赞微博',
  'created_at': 'Wed Nov 19 10:00:00 +0800 2026',
  'attitudes_status': attitudesStatus,
  'attitudes_count': 42,
  'user': {'id': '100', 'screen_name': '测试博主'},
  if (withVideo)
    'page_info': {
      'type': '11',
      'object_type': 'video',
      'page_title': '测试视频 $id',
      'page_pic': 'https://wx1.sinaimg.cn/large/cover_$id.jpg',
      'media_info': {
        'stream_url': 'https://f.video.weibocdn.com/$id.mp4',
        'stream_url_hd': 'https://f.video.weibocdn.com/${id}_hd.mp4',
        'duration': 75,
      },
    },
  if (withPics)
    'pic_ids': ['pic_${id}_1', 'pic_${id}_2'],
  if (withPics)
    'pic_infos': {
      'pic_${id}_1': {
        'bmiddle': {'url': 'https://wx1.sinaimg.cn/wap360/pic_${id}_1.jpg'},
        'large': {'url': 'https://wx1.sinaimg.cn/large/pic_${id}_1.jpg'},
      },
      'pic_${id}_2': {
        'bmiddle': {'url': 'https://wx2.sinaimg.cn/wap360/pic_${id}_2.jpg'},
        'large': {'url': 'https://wx2.sinaimg.cn/large/pic_${id}_2.jpg'},
      },
    },
};

void main() {
  group('赞过的微博（likelist）', () {
    test('解析正常页并保留 attitudes_status 为已赞态', () {
      final root = {
        'ok': 1,
        'data': {
          'list': [_mblog('101'), _mblog('102', attitudesStatus: 0)],
        },
      };
      final page = parseLikedStatusesPage(root, page: 1);
      expect(page.items.map((s) => s.id), ['101', '102']);
      expect(page.items.every((s) => s.liked), isTrue);
      expect(page.rawCount, 2);
      expect(page.skipped, 0);
      expect(page.nextCursor, '2');
      expect(page.reachedEnd, isFalse);
      expect(page.repeated, isFalse);
    });

    test('夹杂已删除条目时计入 skipped 且不提前终止翻页', () {
      final root = {
        'ok': 1,
        'data': {
          'list': [
            {'id': '100', 'deleted': '1', 'text': '抱歉，此微博已被作者删除'},
            _mblog('101'),
            {'id': '102', 'text': ''},
          ],
        },
      };
      final page = parseLikedStatusesPage(root, page: 2);
      expect(page.rawCount, 3);
      expect(page.items.map((s) => s.id), ['101']);
      expect(page.skipped, 2);
      expect(page.nextCursor, '3');
      expect(page.reachedEnd, isFalse);
    });

    test('空数组表示到底，整页重复标记 repeated', () {
      final end = parseLikedStatusesPage({
        'ok': 1,
        'data': {'list': const <dynamic>[]},
      }, page: 5);
      expect(end.reachedEnd, isTrue);
      expect(end.nextCursor, isNull);

      final repeated = parseLikedStatusesPage(
        {
          'ok': 1,
          'data': {
            'list': [_mblog('201'), _mblog('202')],
          },
        },
        page: 3,
        known: const {'201', '202'},
      );
      expect(repeated.repeated, isTrue);
      expect(repeated.nextCursor, isNull);
    });
  });

  group('赞过的微博（m 站 230869_-_mix 兜底）', () {
    test('展开 card_type 11 与 card_type 9 的 mblog', () {
      final root = {
        'ok': 1,
        'data': {
          'cardlistInfo': {'page': 2},
          'cards': [
            {
              'card_type': 11,
              'card_group': [
                {'card_type': 9, 'mblog': _mblog('301')},
              ],
            },
            {'card_type': 9, 'mblog': _mblog('302')},
          ],
        },
      };
      final page = parseMobileLikedStatusesPage(root, page: 1);
      expect(page.items.map((s) => s.id), ['301', '302']);
      expect(page.nextCursor, '2');
      expect(page.reachedEnd, isFalse);
    });
  });

  group('赞过的视频（getLikeList）', () {
    test('游标正常前进与 next_cursor=-1 到底', () {
      final p1 = parseLikedVideosPage({
        'ok': 1,
        'data': {
          'list': [
            _mblog('401', withVideo: true),
            {'id': '402', 'deleted': 1},
          ],
          'next_cursor': 53120001,
          'is_owner': true,
          'attitude_privacy': 0,
        },
      }, currentCursor: '0');
      expect(p1.items.map((s) => s.id), ['401']);
      expect(p1.items.first.video, isNotNull);
      expect(p1.items.first.video!.duration, const Duration(seconds: 75));
      expect(p1.skipped, 1);
      expect(p1.nextCursor, '53120001');
      expect(p1.reachedEnd, isFalse);

      final end = parseLikedVideosPage({
        'ok': 1,
        'data': {
          'list': [_mblog('403', withVideo: true)],
          'next_cursor': -1,
          'is_owner': true,
          'attitude_privacy': 0,
        },
      }, currentCursor: '53120001');
      expect(end.items.map((s) => s.id), ['403']);
      expect(end.nextCursor, isNull);
      expect(end.reachedEnd, isTrue);
    });

    test('他人隐藏点赞时标记 privacyRestricted', () {
      final restricted = parseLikedVideosPage({
        'ok': 1,
        'data': {
          'list': const <dynamic>[],
          'next_cursor': -1,
          'is_owner': false,
          'attitude_privacy': 3,
        },
      }, currentCursor: '0');
      expect(restricted.privacyRestricted, isTrue);
      expect(restricted.reachedEnd, isTrue);
      expect(restricted.nextCursor, isNull);
    });
  });

  group('赞过的图片（107803_-_photolike 与微博流兜底）', () {
    test('解析 card_type 35 图片列表与实况图并读取总数', () {
      final root = {
        'ok': 1,
        'data': {
          'count': 513,
          'cardlistInfo': {'page': 2},
          'cards': [
            {
              'card_type': 35,
              'cols': 4,
              'pics': [
                {
                  'pic_id': 'pid_normal',
                  'pic_small': 'https://wx1.sinaimg.cn/thumb180/pid_normal.jpg',
                  'pic_middle': 'https://wx1.sinaimg.cn/wap360/pid_normal.jpg',
                  'pic_ori': 'https://wx1.sinaimg.cn/large/pid_normal.jpg',
                },
                {
                  'pic_id': 'pid_live',
                  'pic_middle': 'http://wx2.sinaimg.cn/wap360/pid_live.jpg',
                  'pic_ori': 'http://wx2.sinaimg.cn/large/pid_live.jpg',
                  'type': 'livephoto',
                  'video':
                      'https://video.weibo.com/media/play?livephoto=https%3A%2F%2Fus.sinaimg.cn%2Fabc.mov',
                },
              ],
            },
          ],
        },
      };
      final page = parseLikedPhotosPage(root, page: 1);
      expect(page.total, 513);
      expect(page.photos, hasLength(2));
      expect(page.photos.first.pid, 'pid_normal');
      expect(page.photos.first.isLive, isFalse);
      expect(page.photos.last.pid, 'pid_live');
      expect(page.photos.last.isLive, isTrue);
      expect(page.photos.last.thumb, startsWith('https://'));
      expect(page.photos.last.large, startsWith('https://'));
      expect(page.nextCursor, '2');
      expect(page.reachedEnd, isFalse);
    });

    test('getSecond 越界返回 ok=0 + pics=[] 时干净判到底', () {
      final root = {
        'ok': 0,
        'data': {
          'count': 513,
          'pics': const <dynamic>[],
          'cardlistInfo': {'page': 1000},
        },
      };
      final page = parseLikedPhotosPage(root, page: 999);
      expect(page.photos, isEmpty);
      expect(page.reachedEnd, isTrue);
      expect(page.nextCursor, isNull);
    });

    test('从点赞微博流兜底抽取图片与筛选视频', () {
      final s1 = Status.from(_mblog('501', withPics: true))!;
      final s2 = Status.from(_mblog('502', withVideo: true))!;
      final photos = extractLikedPhotosFromStatuses([s1, s2]);
      expect(photos.map((p) => p.pid), ['pic_501_1', 'pic_501_2']);
      expect(photos.every((p) => p.mid == '501'), isTrue);

      final videos = filterVideoStatuses([s1, s2]);
      expect(videos.map((s) => s.id), ['502']);
    });

    test('解析 231826_-_melike 相册并提取每张图内嵌的原微博与 since_id 游标', () {
      final root = {
        'ok': 1,
        'data': {
          'cardlistInfo': {'since_id': '5334292857097108'},
          'cards': [
            {
              'card_type': 11,
              'card_group': [
                {
                  'card_type': 47,
                  'pics': [
                    {
                      'pic_id': 'melike_pic_1',
                      'pic_small': 'https://wx4.sinaimg.cn/or480/melike_pic_1.jpg',
                      'pic_middle': 'https://wx4.sinaimg.cn/or960/melike_pic_1.jpg',
                      'pic_big': 'https://wx4.sinaimg.cn/woriginal/melike_pic_1.jpg',
                      'mblog': {
                        'id': '5368742966199648',
                        'idstr': '5368742966199648',
                        'mid': '5368742966199648',
                        'text': '侧拍花絮送达@关晓彤 美成这样啥意思',
                        'user': {'id': '99', 'screen_name': '关晓彤工作室'},
                      },
                    },
                  ],
                },
              ],
            },
          ],
        },
      };
      final page = parseMelikePhotosPage(root);
      expect(page.photos, hasLength(1));
      final first = page.photos.first;
      expect(first.pid, 'melike_pic_1');
      expect(first.mid, '5368742966199648');
      expect(first.status, isNotNull);
      expect(first.status!.user?.name, '关晓彤工作室');
      expect(first.status!.plainText, contains('侧拍花絮送达'));
      expect(page.nextCursor, '5334292857097108');
      expect(page.reachedEnd, isFalse);

      final end = parseMelikePhotosPage(
        {
          'ok': 1,
          'data': {
            'cardlistInfo': {'since_id': '0'},
            'cards': const <dynamic>[],
          },
        },
        currentCursor: '5334292857097108',
      );
      expect(end.reachedEnd, isTrue);
      expect(end.nextCursor, isNull);
    });
  });
}
