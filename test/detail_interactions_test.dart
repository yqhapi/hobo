import 'dart:io';

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hobo/data/follow_tags.dart';
import 'package:hobo/data/models.dart';
import 'package:hobo/data/repo.dart';
import 'package:hobo/data/settings.dart';
import 'package:hobo/data/store.dart';
import 'package:hobo/ui/localizations.dart';
import 'package:hobo/ui/pages/detail_page.dart';
import 'package:hobo/ui/pages/settings_page.dart';
import 'package:hobo/ui/theme.dart';
import 'package:hobo/ui/widgets/capsule.dart';
import 'package:prism_ui/prism_ui.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _FakeDetailRepo extends Repo {
  _FakeDetailRepo({
    required super.store,
    required super.settings,
    required super.followTags,
    required this.sampleStatus,
  });

  final Status sampleStatus;
  int detailCalls = 0;
  int commentCalls = 0;
  int repostCalls = 0;
  int attitudeCalls = 0;

  @override
  Future<Status?> detail(String id, {bool force = false}) async {
    detailCalls++;
    return sampleStatus;
  }

  @override
  Future<CommentPage> comments(
    String id, {
    String mid = '',
    String uid = '',
    CommentSort sort = CommentSort.hot,
    String? maxId,
    int maxIdType = 0,
    int page = 1,
    bool force = false,
  }) async {
    commentCalls++;
    return const CommentPage(
      [
        Comment(
          id: 'c1',
          textHtml: '这是一条测试评论',
          user: User(id: 'u_c1', name: '评论用户甲'),
          createdAt: '2分钟前',
        ),
      ],
      '',
      0,
    );
  }

  @override
  Future<RepostPage> statusReposts(
    String id, {
    int page = 1,
    bool force = false,
  }) async {
    repostCalls++;
    return const RepostPage(
      [
        Status(
          id: 'r1',
          mid: 'r1',
          textHtml: '太棒了转发一下',
          createdAt: '3分钟前',
          source: 'iPhone',
          user: User(id: 'u_r1', name: '转发用户乙'),
        ),
      ],
      total: 5,
    );
  }

  @override
  Future<AttitudePage> statusAttitudes(
    String id, {
    int page = 1,
    bool force = false,
  }) async {
    attitudeCalls++;
    return const AttitudePage(
      [
        AttitudeItem(
          id: 'a1',
          user: User(
            id: 'u_a1',
            name: '点赞用户丙',
            description: '喜欢看风景',
            followers: 1200,
            statuses: 88,
          ),
          createdAt: '1分钟前',
          source: 'Android',
        ),
      ],
      total: 18,
    );
  }
}

void main() {
  group('转发与点赞列表解析', () {
    test('parseDesktopRepostsPage 解析转发与分页及未登录提示', () {
      final loggedIn = parseDesktopRepostsPage(
        {
          'ok': 1,
          'total_number': 42,
          'max_page': 3,
          'data': [
            {
              'idstr': '9001',
              'mid': '9001',
              'text': '转发内容测试',
              'created_at': '刚刚',
              'source': '<a href="#">iPhone</a>',
              'user': {'idstr': '101', 'screen_name': '路人甲'},
            },
          ],
        },
        page: 1,
      );
      expect(loggedIn.items, hasLength(1));
      expect(loggedIn.items.first.user?.name, '路人甲');
      expect(loggedIn.total, 42);
      expect(loggedIn.nextPage, 2);
      expect(loggedIn.requiresLogin, isFalse);

      final guest = parseDesktopRepostsPage(
        {
          'ok': 1,
          'data': const [],
          'total_number': 0,
          'max_page': 0,
          'empty_tip': '前方拥堵，请登录后使用',
        },
        page: 1,
      );
      expect(guest.items, isEmpty);
      expect(guest.nextPage, 0);
      expect(guest.requiresLogin, isTrue);
    });

    test('parseMobileRepostsPage 识别 ok=-100 与正常页', () {
      final needLogin = parseMobileRepostsPage({'ok': -100}, page: 1);
      expect(needLogin.requiresLogin, isTrue);

      final ok = parseMobileRepostsPage(
        {
          'ok': 1,
          'data': {
            'max': 2,
            'total_number': 15,
            'data': [
              {
                'id': '9002',
                'mid': '9002',
                'text': '转发微博',
                'user': {'id': 102, 'screen_name': '路人乙'},
              },
            ],
          },
        },
        page: 1,
      );
      expect(ok.items, hasLength(1));
      expect(ok.nextPage, 2);
      expect(ok.total, 15);
    });

    test('parseDesktopAttitudesPage 与 parseMobileAttitudesPage 正确分页', () {
      final desktop = parseDesktopAttitudesPage(
        {
          'ok': 1,
          'total_number': 25,
          'data': [
            for (var i = 0; i < 20; i++)
              {
                'user': {
                  'idstr': 'u$i',
                  'screen_name': '用户$i',
                  'description': '简介$i',
                  'followers_count': 100 + i,
                },
              },
          ],
        },
        page: 1,
      );
      expect(desktop.items, hasLength(20));
      expect(desktop.nextPage, 2);

      final desktopLast = parseDesktopAttitudesPage(
        {
          'ok': 1,
          'total_number': 25,
          'data': [
            for (var i = 20; i < 25; i++)
              {
                'user': {'idstr': 'u$i', 'screen_name': '用户$i'},
              },
          ],
        },
        page: 2,
      );
      expect(desktopLast.items, hasLength(5));
      expect(desktopLast.nextPage, 0);

      final mobile = parseMobileAttitudesPage(
        {
          'ok': 1,
          'data': {
            'max': 122,
            'total_number': 6063,
            'data': [
              {
                'id': 5377758198497322,
                'created_at': '1分钟前',
                'source': 'vivo X300 Pro',
                'user': {
                  'id': 1822659267,
                  'screen_name': '咕噜糖糖咕噜',
                  'followers_count': '820',
                },
              },
            ],
          },
        },
        page: 1,
      );
      expect(mobile.items, hasLength(1));
      expect(mobile.items.first.user.name, '咕噜糖糖咕噜');
      expect(formatWeiboTime(mobile.items.first.createdAt), '1分钟前');
      expect(mobile.items.first.source, 'vivo X300 Pro');
      expect(mobile.nextPage, 2);
    });
  });

  group('DetailPage 与 SettingsPage', () {
    late Directory tmp;
    late Settings settings;
    late Store store;
    late FollowTags tags;
    late _FakeDetailRepo repo;

    const sampleStatus = Status(
      id: '50001',
      mid: '50001',
      textHtml: '这是一条用于详情页测试的主微博',
      createdAt: '10分钟前',
      source: '微博',
      user: User(id: 'author1', name: '原博主'),
      reposts: 5,
      comments: 9,
      attitudes: 18,
    );

    setUp(() async {
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      tmp = Directory.systemTemp.createTempSync('hobo_detail_test_');
      settings = Settings(prefs);
      store = await Store.open(tmp);
      tags = FollowTags(store);
      repo = _FakeDetailRepo(
        store: store,
        settings: settings,
        followTags: tags,
        sampleStatus: sampleStatus,
      );
    });

    tearDown(() {
      repo.dispose();
      if (tmp.existsSync()) tmp.deleteSync(recursive: true);
    });

    Widget wrap(Widget home) {
      return MultiProvider(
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
    }

    testWidgets('默认显示评论，按转发—评论—赞顺序支持左右滑动并懒加载', (tester) async {
      await tester.pumpWidget(
        wrap(
          const DetailPage(
            statusId: '50001',
            mid: '50001',
            status: sampleStatus,
          ),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));

      // 三个栏目按「转发 — 评论 — 赞」从左到右排列。
      final capsule = find.byType(HoboCapsule<DetailTab>);
      final repostX = tester
          .getCenter(find.descendant(of: capsule, matching: find.text('转发 5')))
          .dx;
      final commentX = tester
          .getCenter(find.descendant(of: capsule, matching: find.text('评论 9')))
          .dx;
      final likeX = tester
          .getCenter(find.descendant(of: capsule, matching: find.text('赞 18')))
          .dx;
      expect(repostX, lessThan(commentX));
      expect(commentX, lessThan(likeX));

      // 默认停在「评论」且只请求了评论接口。
      expect(repo.commentCalls, 1);
      expect(repo.repostCalls, 0);
      expect(repo.attitudeCalls, 0);
      expect(find.text('评论用户甲'), findsOneWidget);

      // 从评论向右滑过半屏 -> 切到「转发」并懒加载转发列表。
      await tester.drag(
        find.byType(CustomScrollView),
        const Offset(500, 0),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 600));
      expect(repo.repostCalls, 1);
      expect(find.text('转发用户乙'), findsOneWidget);
      expect(
        find.textContaining('太棒了转发一下', findRichText: true),
        findsOneWidget,
      );

      // 向左滑回「评论」，再向左滑到「赞」并懒加载点赞人员。
      await tester.drag(
        find.byType(CustomScrollView),
        const Offset(-500, 0),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 600));
      expect(find.text('评论用户甲'), findsOneWidget);

      await tester.drag(
        find.byType(CustomScrollView),
        const Offset(-500, 0),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 600));
      expect(repo.attitudeCalls, 1);
      expect(find.text('点赞用户丙'), findsOneWidget);
      expect(find.text('喜欢看风景'), findsOneWidget);
    });

    testWidgets('设置页已移除关于、捐赠与附近城市模块', (tester) async {
      await tester.pumpWidget(wrap(const SettingsPage()));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));

      expect(find.text('附近城市'), findsNothing);

      // 滚到底部确认不存在「关于 Hobo」「捐赠」「附近城市」。
      await tester.drag(find.byType(ListView).first, const Offset(0, -2000));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));

      expect(find.text('关于 Hobo'), findsNothing);
      expect(find.text('捐赠'), findsNothing);
      expect(find.text('赞赏码'), findsNothing);
      expect(find.text('附近城市'), findsNothing);
    });

    test('旧缓存里的 nearby 栏目配置在冷启动时会被安全过滤', () async {
      SharedPreferences.setMockInitialValues({
        'feed_tab': 'nearby',
        'feed_tab_key': 'nearby',
        'feed_tabs_visible': ['follow', 'nearby', 'recommend'],
      });
      final prefs = await SharedPreferences.getInstance();
      final loaded = Settings(prefs);
      expect(loaded.feedTab.item, FeedTabItem.follow);
      expect(loaded.feedTabKey, 'follow');
      expect(loaded.visibleFeedTabs, {'follow', 'recommend'});
    });
  });
}
