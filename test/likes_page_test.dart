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
import 'package:hobo/ui/pages/likes_page.dart';
import 'package:hobo/ui/theme.dart';
import 'package:hobo/ui/widgets/status_card.dart';
import 'package:prism_ui/prism_ui.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _FakeLikesRepo extends Repo {
  _FakeLikesRepo({
    required super.store,
    required super.settings,
    required super.followTags,
  });

  int statusCalls = 0;
  int videoCalls = 0;
  int photoCalls = 0;

  @override
  Future<LikedStatusesPage> likedStatuses({
    String? uid,
    String? cursor,
    bool force = false,
    Set<String> known = const {},
  }) async {
    statusCalls++;
    return LikedStatusesPage(
      items: [
        Status(
          id: '1001',
          mid: '1001',
          textHtml: '赞过的一条测试微博',
          createdAt: '1000',
          source: '微博',
          user: const User(id: 'u1', name: '作者甲'),
          attitudes: 12,
          liked: true,
        ),
      ],
      rawCount: 1,
      skipped: 0,
      nextCursor: null,
      reachedEnd: true,
      repeated: false,
    );
  }

  @override
  Future<LikedVideosPage> likedVideos({
    String? uid,
    String? cursor,
    bool force = false,
    Set<String> known = const {},
  }) async {
    videoCalls++;
    return LikedVideosPage(
      items: [
        Status(
          id: '2001',
          mid: '2001',
          textHtml: '赞过的一条测试视频',
          createdAt: '2000',
          source: '微博视频',
          user: const User(id: 'u2', name: '视频博主'),
          attitudes: 88,
          liked: true,
          media: const [
            StatusMedia.video(
              VideoInfo(
                title: '测试视频标题',
                cover: '',
                url: 'https://f.video.weibocdn.com/test.mp4',
                duration: Duration(seconds: 95),
              ),
            ),
          ],
        ),
      ],
      rawCount: 1,
      skipped: 0,
      nextCursor: null,
      reachedEnd: true,
      repeated: false,
    );
  }

  @override
  Future<LikedPhotosPage> likedPhotos({
    String? uid,
    String? cursor,
    bool force = false,
    Set<String> known = const {},
  }) async {
    photoCalls++;
    return const LikedPhotosPage(
      photos: [
        LikedPhoto(
          pid: 'pic1',
          thumb: '',
          large: '',
          live: 'https://video.weibo.com/media/play?livephoto=1',
        ),
        LikedPhoto(pid: 'pic2', thumb: '', large: ''),
      ],
      rawCount: 2,
      nextCursor: null,
      reachedEnd: true,
      repeated: false,
      total: 2,
    );
  }
}

void main() {
  late Directory tmp;
  late Settings settings;
  late Store store;
  late FollowTags tags;
  late _FakeLikesRepo repo;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    tmp = Directory.systemTemp.createTempSync('hobo_likes_page_test_');
    settings = Settings(prefs);
    store = await Store.open(tmp);
    tags = FollowTags(store);
    repo = _FakeLikesRepo(store: store, settings: settings, followTags: tags);
  });

  tearDown(() {
    repo.dispose();
    if (tmp.existsSync()) tmp.deleteSync(recursive: true);
  });

  Future<void> pumpLikesPage(WidgetTester tester) async {
    await tester.pumpWidget(
      MultiProvider(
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
          home: const LikesPage(),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  testWidgets('未登录时提示去登录，不触发点赞接口请求', (tester) async {
    await pumpLikesPage(tester);

    expect(find.text('登录后查看我的赞'), findsOneWidget);
    expect(find.text('去登录'), findsOneWidget);
    expect(repo.statusCalls, 0);
    expect(repo.videoCalls, 0);
    expect(repo.photoCalls, 0);
  });

  testWidgets('登录后按栏目懒加载微博、视频与图片，并支持视频网格/列表切换', (tester) async {
    repo.session = Session(
      cookie: 'SUB=token',
      uid: '42',
      savedAt: DateTime.now().millisecondsSinceEpoch,
    );

    await pumpLikesPage(tester);

    // 首屏只拉微博栏。
    expect(repo.statusCalls, 1);
    expect(repo.videoCalls, 0);
    expect(repo.photoCalls, 0);
    expect(find.byType(StatusCard), findsOneWidget);
    expect(
      find.textContaining('赞过的一条测试微博', findRichText: true),
      findsOneWidget,
    );

    // 切到视频栏：默认网格视图，展示时长与正文。
    await tester.tap(find.text('视频'));
    await tester.pumpAndSettle();
    expect(repo.videoCalls, 1);
    expect(find.text('01:35'), findsOneWidget);
    expect(find.text('视频博主'), findsOneWidget);

    // 切换成列表视图：展示完整 StatusCard（IndexedStack 下只计当前可见栏）。
    await tester.tap(find.byTooltip('切换为列表'));
    await tester.pumpAndSettle();
    expect(find.byType(StatusCard), findsOneWidget);
    expect(
      find.textContaining('赞过的一条测试视频', findRichText: true),
      findsOneWidget,
    );

    // 切到图片栏：展示总数与实况角标。
    await tester.tap(find.text('图片'));
    await tester.pumpAndSettle();
    expect(repo.photoCalls, 1);
    expect(find.text('共 2 张'), findsOneWidget);
    expect(find.text('实况'), findsOneWidget);
  });
}
