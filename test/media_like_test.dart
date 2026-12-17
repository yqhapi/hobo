import 'dart:io';

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hobo/data/follow_tags.dart';
import 'package:hobo/data/likes_paging.dart';
import 'package:hobo/data/models.dart';
import 'package:hobo/data/repo.dart';
import 'package:hobo/data/settings.dart';
import 'package:hobo/data/store.dart';
import 'package:hobo/ui/localizations.dart';
import 'package:hobo/ui/pages/image_viewer_page.dart';
import 'package:hobo/ui/theme.dart';
import 'package:prism_ui/prism_ui.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _FakePhotoLikeRepo extends Repo {
  _FakePhotoLikeRepo({
    required super.store,
    required super.settings,
    required super.followTags,
  });

  final List<({String objectId, bool liked, String pid})> calls = [];
  final Map<String, bool> _state = {};

  @override
  bool hasSession() => true;

  @override
  bool? photoLikeState(Pic pic) {
    final oid = pic.objectId.trim();
    if (oid.isNotEmpty && _state.containsKey(oid)) return _state[oid];
    final pid = pic.effectivePid;
    if (pid.isNotEmpty && _state.containsKey(pid)) return _state[pid];
    return null;
  }

  @override
  Future<String> resolvePhotoObjectId(Pic pic, {String statusId = ''}) async {
    if (pic.objectId.isNotEmpty) return pic.objectId;
    if (statusId == '5376132650372661' && pic.effectivePid == 'pid_mobile_1') {
      return '1042018:resolved_from_desktop';
    }
    return '';
  }

  @override
  Future<bool> likePhoto({
    required String objectId,
    required bool liked,
    String pid = '',
  }) async {
    calls.add((objectId: objectId, liked: liked, pid: pid));
    _state[objectId] = !liked;
    if (pid.isNotEmpty) _state[pid] = !liked;
    return true;
  }
}

void main() {
  test('Status.from 与 melike 解析保留单图 pid、objectId 与 statusId', () {
    final status = Status.from({
      'id': '5376132650372661',
      'mid': '5376132650372661',
      'text': '测试多图',
      'pic_ids': ['006EPQr0ly1ik0p3qiux4j36lr8t0kka'],
      'pic_infos': {
        '006EPQr0ly1ik0p3qiux4j36lr8t0kka': {
          'pic_id': '006EPQr0ly1ik0p3qiux4j36lr8t0kka',
          'object_id': '1042018:8f4f447d9375225064f023fb8232e0ca',
          'bmiddle': {'url': 'https://wx1.sinaimg.cn/wap360/006EPQr0ly1ik0p3qiux4j36lr8t0kka.jpg'},
          'large': {'url': 'https://wx1.sinaimg.cn/large/006EPQr0ly1ik0p3qiux4j36lr8t0kka.jpg'},
        },
      },
    })!;
    expect(status.pics, hasLength(1));
    expect(status.pics.first.pid, '006EPQr0ly1ik0p3qiux4j36lr8t0kka');
    expect(status.pics.first.objectId, '1042018:8f4f447d9375225064f023fb8232e0ca');
    expect(status.pics.first.statusId, '5376132650372661');

    final melike = parseMelikePhotosPage({
      'ok': 1,
      'data': {
        'cards': [
          {
            'pics': [
              {
                'pic_id': '006EPQr0ly1ik0pd6kmotj31n226q1kx',
                'object_id': '1042018:7763a36601159b17d99d367351be1ac6',
                'pic_small': 'https://wx1.sinaimg.cn/orj360/006EPQr0ly1ik0pd6kmotj31n226q1kx.jpg',
                'pic_ori': 'https://wx1.sinaimg.cn/large/006EPQr0ly1ik0pd6kmotj31n226q1kx.jpg',
                'mblog': {'id': '5376132650372661', 'text': '花絮'},
              },
            ],
          },
        ],
      },
    });
    expect(melike.photos, hasLength(1));
    expect(melike.photos.first.objectId, '1042018:7763a36601159b17d99d367351be1ac6');
    final pic = melike.photos.first.toPic();
    expect(pic.objectId, '1042018:7763a36601159b17d99d367351be1ac6');
    expect(pic.statusId, '5376132650372661');
  });

  group('看图页单张图片独立点赞交互', () {
    late Directory tmp;
    late Settings settings;
    late Store store;
    late FollowTags tags;
    late _FakePhotoLikeRepo repo;

    setUp(() async {
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      tmp = Directory.systemTemp.createTempSync('hobo_photo_like_test_');
      settings = Settings(prefs);
      store = await Store.open(tmp);
      tags = FollowTags(store);
      repo = _FakePhotoLikeRepo(store: store, settings: settings, followTags: tags);
    });

    tearDown(() {
      repo.dispose();
      if (tmp.existsSync()) tmp.deleteSync(recursive: true);
    });

    Widget host(Widget home) => MultiProvider(
      providers: [
        ChangeNotifierProvider.value(value: settings),
        Provider.value(value: store),
        ChangeNotifierProvider.value(value: tags),
        ChangeNotifierProvider<Repo>.value(value: repo),
      ],
      child: PrismApp(
        theme: hoboTheme(brightness: Brightness.dark, accentArgb: 0),
        localizationsDelegates: HoboUiLocalizations.delegates,
        supportedLocales: const [Locale('zh', 'CN')],
        locale: const Locale('zh', 'CN'),
        builder: (context, inner) => ViewScope(
          size: MediaQuery.sizeOf(context),
          isMobile: true,
          child: inner ?? const SizedBox.shrink(),
        ),
        home: home,
      ),
    );

    testWidgets('点单图点赞解析 object_id 并支持点赞与取消赞切换', (tester) async {
      await tester.pumpWidget(
        host(
          const ImageViewerPage(
            pics: [
              Pic(
                thumb: '',
                large: '',
                width: 600,
                height: 800,
                pid: 'pid_mobile_1',
                statusId: '5376132650372661',
              ),
            ],
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('赞'), findsOneWidget);
      await tester.tap(find.text('赞'));
      await tester.pumpAndSettle();

      expect(find.text('已赞'), findsOneWidget);
      expect(repo.calls, hasLength(1));
      expect(repo.calls.first.objectId, '1042018:resolved_from_desktop');
      expect(repo.calls.first.liked, isFalse);

      await tester.tap(find.text('已赞'));
      await tester.pumpAndSettle();

      expect(find.text('赞'), findsOneWidget);
      expect(repo.calls, hasLength(2));
      expect(repo.calls.last.liked, isTrue);
    });
  });
}
