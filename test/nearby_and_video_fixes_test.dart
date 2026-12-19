import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:hobo/data/api.dart';
import 'package:hobo/data/models.dart';
import 'package:hobo/ui/pages/video_page.dart';

Map<String, dynamic> _json(String text) {
  final decoded = jsonDecode(text);
  return {for (final e in (decoded as Map).entries) e.key.toString(): e.value};
}

void main() {
  group('URL 参数拼接', () {
    test('Api.url 保留 base 中已有的查询参数并与新参数合并', () {
      final built = Api.url(
        'https://m.weibo.cn/api/feed/trendtop?containerid=102803_2222',
        {'lat': '31.2304', 'lon': '121.4737'},
      );
      final uri = Uri.parse(built);
      expect(uri.queryParameters['containerid'], '102803_2222');
      expect(uri.queryParameters['lat'], '31.2304');
      expect(uri.queryParameters['lon'], '121.4737');

      final overridden = Api.url(
        'https://m.weibo.cn/api/feed/trendtop?containerid=old',
        {'containerid': 'new'},
      );
      expect(Uri.parse(overridden).queryParameters['containerid'], 'new');
    });
  });

  group('视频过期预刷新与分组/桌面端兼容修复', () {
    test('shouldRefreshVideoBeforePlayback 对已过期快照直链返回 true，对新鲜直链返回 false', () {
      final now = DateTime.fromMillisecondsSinceEpoch(1797345000 * 1000);
      const expired = 1797300000;
      const fresh = 1797350000;

      const expiredVideo = VideoInfo(
        title: '过期快照视频',
        cover: '',
        url: 'https://f.video.weibocdn.com/o0/a.mp4?Expires=$expired&ssig=old',
        statusId: '5376167297422515',
      );
      expect(
        shouldRefreshVideoBeforePlayback(expiredVideo, null, now: now),
        isTrue,
      );

      const freshVideo = VideoInfo(
        title: '新鲜视频',
        cover: '',
        url: 'https://f.video.weibocdn.com/o0/a.mp4?Expires=$fresh&ssig=new',
        statusId: '5376167297422515',
      );
      expect(
        shouldRefreshVideoBeforePlayback(freshVideo, null, now: now),
        isFalse,
      );

      const noIdVideo = VideoInfo(
        title: '无微博id',
        cover: '',
        url: 'https://f.video.weibocdn.com/o0/a.mp4?Expires=$expired&ssig=old',
      );
      expect(
        shouldRefreshVideoBeforePlayback(noIdVideo, null, now: now),
        isFalse,
      );
    });

    test('matchQualityAfterRefresh 在刷新后尽量保持原清晰度档位', () {
      const fresh = VideoInfo(
        title: 't',
        cover: '',
        url: 'https://f.video.weibocdn.com/o0/720.mp4',
        qualities: [
          VideoQuality(
            label: '高清 1080p',
            url: 'https://f.video.weibocdn.com/o0/1080.mp4',
            height: 1080,
          ),
          VideoQuality(
            label: '高清 720p',
            url: 'https://f.video.weibocdn.com/o0/720.mp4',
            height: 720,
          ),
          VideoQuality(
            label: '标清 480p',
            url: 'https://f.video.weibocdn.com/o0/480.mp4',
            height: 480,
          ),
        ],
      );
      const preferred = VideoQuality(
        label: '标清 480p',
        url: 'https://f.video.weibocdn.com/o0/old_480.mp4',
        height: 480,
      );
      expect(
        matchQualityAfterRefresh(fresh, preferred)?.url,
        'https://f.video.weibocdn.com/o0/480.mp4',
      );
    });

    test('桌面端 story/无 video 标记但含 playback_list 的卡片可解析，且低于 720p 也优先 H.264', () {
      final freshSec = DateTime.now().millisecondsSinceEpoch ~/ 1000 + 3600;
      final status = Status.from(
        _json('''
        {
          "id": "5380000000000001",
          "text": "分组短视频",
          "page_info": {
            "type": "11",
            "object_type": "story",
            "page_title": "故事视频",
            "page_pic": "http://wx1.sinaimg.cn/orj480/story.jpg",
            "media_info": {
              "playback_list": [
                {
                  "meta": {"type": 1},
                  "play_info": {
                    "mime": "video/mp4",
                    "label": "hevc_mp4_hd",
                    "video_codecs": "hev1.1.6.L93.B0",
                    "width": 540,
                    "height": 960,
                    "url": "https://f.video.weibocdn.com/o0/hevc540.mp4?Expires=$freshSec"
                  }
                },
                {
                  "meta": {"type": 1},
                  "play_info": {
                    "mime": "video/mp4",
                    "label": "mp4_hd",
                    "video_codecs": "avc1.64001f",
                    "width": 540,
                    "height": 960,
                    "url": "https://f.video.weibocdn.com/o0/avc540.mp4?Expires=$freshSec"
                  }
                }
              ]
            }
          }
        }
        '''),
      );
      expect(status?.video, isNotNull);
      expect(status!.video!.url, contains('avc540.mp4'));
    });

    test('mix_media_info 与 page_info 指向同一视频的不同清晰度时不重复成两条视频', () {
      final status = Status.from(
        _json('''
        {
          "id": "5376058614350598",
          "text": "同一条视频",
          "mix_media_info": {
            "items": [
              {
                "type": "video",
                "data": {
                  "page_pic": {"url": "https://wx1.sinaimg.cn/orj480/cover_a.jpg"},
                  "media_info": {
                    "stream_url_hd": "https://f.video.weibocdn.com/o0/same720.mp4?label=mp4_720p"
                  }
                }
              }
            ]
          },
          "page_info": {
            "type": "video",
            "page_title": "标题",
            "page_pic": {"url": "https://wx2.sinaimg.cn/orj480/cover_b.jpg"},
            "urls": {
              "mp4_720p_mp4": "https://f.video.weibocdn.com/o0/same720.mp4?label=mp4_720p",
              "mp4_hd_mp4": "https://f.video.weibocdn.com/o0/same480.mp4?label=mp4_hd"
            },
            "media_info": {
              "stream_url_hd": "https://f.video.weibocdn.com/o0/same480.mp4?label=mp4_hd",
              "stream_url": "https://f.video.weibocdn.com/o0/same480.mp4?label=mp4_hd"
            }
          }
        }
        '''),
      );
      expect(status, isNotNull);
      expect(status!.videos, hasLength(1));
      expect(status.video!.qualities.length, 2);
    });

    test('isDirectVideoMediaUrl 支持 hevc 流并拒绝非视频后缀', () {
      expect(
        isDirectVideoMediaUrl(
          'https://f.video.weibocdn.com/o0/stream?label=hevc_mp4_hd&ssig=abc',
        ),
        isTrue,
      );
      expect(
        isDirectVideoMediaUrl(
          'https://wx1.sinaimg.cn/large/a.jpg?label=mp4_hd',
        ),
        isFalse,
      );
    });
  });
}
