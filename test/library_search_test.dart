import 'dart:io';

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hobo/data/follow_tags.dart';
import 'package:hobo/data/library_search.dart';
import 'package:hobo/data/likes_paging.dart';
import 'package:hobo/data/models.dart';
import 'package:hobo/data/repo.dart';
import 'package:hobo/data/settings.dart';
import 'package:hobo/data/store.dart';
import 'package:hobo/ui/localizations.dart';
import 'package:hobo/ui/pages/likes_page.dart';
import 'package:hobo/ui/theme.dart';
import 'package:prism_ui/prism_ui.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

Status _status({
  required String id,
  required String author,
  required String text,
  String remark = '',
  Status? retweeted,
  bool hasPic = false,
  bool hasVideo = false,
}) {
  return Status(
    id: id,
    mid: id,
    textHtml: text,
    createdAt: '刚刚',
    source: '微博',
    user: User(id: 'u_$id', name: author, remark: remark, avatar: ''),
    retweeted: retweeted,
    media: [
      if (hasPic)
        const StatusMedia.pic(
          Pic(
            thumb: 'https://wx1.sinaimg.cn/orj360/a.jpg',
            large: 'https://wx1.sinaimg.cn/large/a.jpg',
          ),
        ),
      if (hasVideo)
        StatusMedia.video(
          VideoInfo(
            title: '$author 的视频',
            cover: 'https://wx1.sinaimg.cn/orj360/v.jpg',
            url: 'https://f.video.weibocdn.com/a.mp4',
            statusId: id,
          ),
        ),
    ],
  );
}

class _FakeSearchLikesRepo extends Repo {
  _FakeSearchLikesRepo({
    required super.store,
    required super.settings,
    required super.followTags,
  });

  @override
  bool hasSession() => true;

  @override
  Future<LikedStatusesPage> likedStatuses({
    String? uid,
    String? cursor,
    bool force = false,
    Set<String> known = const {},
  }) async {
    if (cursor == null || cursor.isEmpty) {
      return LikedStatusesPage(
        items: [
          _status(id: '101', author: '关晓彤工作室', text: '侧拍花絮送达'),
          _status(id: '102', author: '科技日报', text: 'Flutter 新特性速览'),
        ],
        rawCount: 2,
        skipped: 0,
        nextCursor: '2',
        reachedEnd: false,
        repeated: false,
      );
    }
    return LikedStatusesPage(
      items: [
        _status(id: '103', author: '老微博博主', text: '去年的旅行日记'),
      ],
      rawCount: 1,
      skipped: 0,
      nextCursor: null,
      reachedEnd: true,
      repeated: false,
    );
  }
}

void main() {
  group('我的赞与收藏搜索匹配与缓存合并', () {
    test('支持多词 AND、@发布人、备注、正文、转发原博与媒体过滤', () {
      final origin = _status(
        id: '1',
        author: '关晓彤工作室',
        remark: '花絮号',
        text: '侧拍花絮送达 美成这样',
        hasPic: true,
      );
      final repost = _status(
        id: '2',
        author: '普通转发者',
        text: '好看！',
        retweeted: origin,
        hasVideo: true,
      );

      expect(tokenizeLibraryQuery(' @关晓彤   花絮 '), ['关晓彤', '花絮']);
      expect(matchesLibraryStatus(origin, '@关晓彤 花絮'), isTrue);
      expect(matchesLibraryStatus(origin, '花絮号 美成'), isTrue);
      expect(matchesLibraryStatus(origin, '关晓彤 不存在的词'), isFalse);
      expect(matchesLibraryStatus(repost, '关晓彤 好看'), isTrue);
      expect(matchesLibraryStatus(repost, '普通转发者 的视频'), isTrue);

      final photo = LikedPhoto(
        pid: 'p1',
        thumb: 'https://wx1.sinaimg.cn/orj360/p1.jpg',
        large: 'https://wx1.sinaimg.cn/large/p1.jpg',
        mid: origin.id,
        status: origin,
      );
      expect(matchesLibraryPhoto(photo, '关晓彤 花絮'), isTrue);
      expect(matchesLibraryPhoto(photo, '不存在'), isFalse);

      expect(matchesMediaFilter(origin, LibraryMediaFilter.all), isTrue);
      expect(matchesMediaFilter(origin, LibraryMediaFilter.image), isTrue);
      expect(matchesMediaFilter(origin, LibraryMediaFilter.video), isFalse);
      expect(matchesMediaFilter(repost, LibraryMediaFilter.video), isTrue);
      expect(matchesMediaFilter(repost, LibraryMediaFilter.image), isTrue);
    });

    test('头部增量合并保留已缓存的旧条目并去重', () {
      final sNew = _status(id: '3', author: 'A', text: '最新一条');
      final sMid = _status(id: '2', author: 'B', text: '中间一条（更新后）');
      final sMidOld = _status(id: '2', author: 'B', text: '中间一条（旧缓存）');
      final sOld = _status(id: '1', author: 'C', text: '很早以前的点赞');

      final merged = mergeHeadStatuses(
        fresh: [sNew, sMid],
        cached: [sMidOld, sOld],
      );
      expect(merged.overlapped, isTrue);
      expect(merged.items.map((e) => e.id).toList(), ['3', '2', '1']);
      expect(merged.items[1].plainText, '中间一条（更新后）');
    });

    test('Store 持久化读写微博与图片索引缓存', () async {
      final dir = Directory.systemTemp.createTempSync('hobo_lib_cache_test_');
      try {
        final store = await Store.open(dir);
        final status = _status(
          id: '501',
          author: '关晓彤工作室',
          text: '侧拍花絮送达',
          hasPic: true,
        );
        store.saveLibraryStatusCache(
          '10086',
          'likes_weibo',
          LibraryStatusCache(
            items: [status],
            nextCursor: '3',
            repeated: false,
            skipped: 1,
          ),
        );
        store.saveLibraryPhotoCache(
          '10086',
          'likes_photo',
          LibraryPhotoCache(
            photos: [
              LikedPhoto(
                pid: 'p501',
                thumb: 'https://wx1.sinaimg.cn/orj360/p501.jpg',
                large: 'https://wx1.sinaimg.cn/large/p501.jpg',
                mid: '501',
                objectId: '1042018:abc',
                status: status,
              ),
            ],
            nextCursor: 'since_2',
            total: 24,
          ),
        );

        await store.flushWrites();
        final reopened = await Store.open(dir);
        final loadedStatuses = reopened.libraryStatusCache('10086', 'likes_weibo');
        expect(loadedStatuses, isNotNull);
        expect(loadedStatuses!.items.single.id, '501');
        expect(loadedStatuses.nextCursor, '3');

        final loadedPhotos = reopened.libraryPhotoCache('10086', 'likes_photo');
        expect(loadedPhotos, isNotNull);
        expect(loadedPhotos!.photos.single.objectId, '1042018:abc');
        expect(loadedPhotos.photos.single.status?.user?.name, '关晓彤工作室');
        expect(loadedPhotos.total, 24);
      } finally {
        await Future<void>.delayed(const Duration(milliseconds: 50));
        if (dir.existsSync()) dir.deleteSync(recursive: true);
      }
    });
  });

  group('LikesPage 搜索与一键同步更早记录 UI', () {
    late Directory tmp;
    late Settings settings;
    late Store store;
    late FollowTags tags;
    late _FakeSearchLikesRepo repo;

    setUp(() async {
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      tmp = Directory.systemTemp.createTempSync('hobo_likes_search_ui_');
      settings = Settings(prefs);
      store = await Store.open(tmp);
      store.saveSession('SUB=test', uid: '10086');
      tags = FollowTags(store);
      repo = _FakeSearchLikesRepo(store: store, settings: settings, followTags: tags);
    });

    tearDown(() {
      repo.dispose();
      if (tmp.existsSync()) tmp.deleteSync(recursive: true);
    });

    testWidgets('点右上角搜索按发布人/博文过滤，并可点击同步更早记录找到更旧内容', (tester) async {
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

      await tester.tap(find.byTooltip('搜索'));
      await tester.pumpAndSettle();

      // 搜索第一页已有内容。
      await tester.enterText(find.byType(SearchField), '关晓彤');
      await tester.pumpAndSettle();
      expect(find.textContaining('侧拍花絮送达', findRichText: true), findsOneWidget);
      expect(find.textContaining('Flutter 新特性速览', findRichText: true), findsNothing);

      // 搜索第二页才有的更早内容，触发「同步更早记录」。
      await tester.enterText(find.byType(SearchField), '旅行日记');
      await tester.pumpAndSettle();
      expect(find.text('同步更早记录'), findsOneWidget);

      await tester.tap(find.text('同步更早记录'));
      await tester.pumpAndSettle();

      expect(find.textContaining('去年的旅行日记', findRichText: true), findsOneWidget);
    });
  });
}
