// Issue #17 回归测试：
// 1. 特别关注组合游标与远端 + 本机合并分页；
// 2. 博主主页桌面端 mymblog 解析、移动端 page 兜底翻页与本人推广博保留；
// 3. 底栏单击已选中「微博」立即触发回顶、双击触发刷新、HoboRefresh 外部刷新药丸。
import 'dart:convert';

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hobo/data/models.dart';
import 'package:hobo/data/repo.dart';
import 'package:hobo/ui/chrome.dart';
import 'package:hobo/ui/theme.dart';
import 'package:hobo/ui/widgets/glyphs.dart';
import 'package:hobo/ui/widgets/refresh.dart';
import 'package:prism_ui/prism_ui.dart';

Map<String, dynamic> _json(String raw) {
  final decoded = jsonDecode(raw);
  return {for (final e in (decoded as Map).entries) e.key.toString(): e.value};
}

Status _status(String id, {String uid = '1'}) => Status(
  id: id,
  mid: id,
  textHtml: '微博 $id',
  createdAt: '2026-12-15 10:00:00',
  source: 'iPhone',
  user: User(id: uid, name: '博主$uid'),
);

void main() {
  group('博主主页与卡片解析', () {
    test('cardlistInfo 缺少 since_id 但给出 page 时产出 page:N 游标，不提前到底', () {
      final root = _json('''
      {
        "ok": 1,
        "data": {
          "cardlistInfo": {"containerid": "1076035888671022", "total": 1800, "page": 2},
          "cards": [
            {"card_type": 9, "mblog": {"id": "1001", "text": "第一条", "user": {"id": "5888671022", "screen_name": "博主"}}},
            {"card_type": 11, "card_group": [
              {"card_type": 11, "card_group": [
                {"card_type": 9, "mblog": {"id": "1002", "text": "嵌套组里的微博", "user": {"id": "5888671022", "screen_name": "博主"}}}
              ]}
            ]}
          ]
        }
      }
      ''');
      final page = parseCards(root, allowPromotedUid: '5888671022');
      expect(page.items.map((s) => s.id).toList(), ['1001', '1002']);
      expect(page.sinceId, 'page:2');
    });

    test('博主自己主页的粉丝头条/商业博不隐藏，第三方广告博照常过滤', () {
      final root = _json('''
      {
        "ok": 1,
        "data": {
          "cardlistInfo": {"since_id": "999"},
          "cards": [
            {"card_type": 9, "mblog": {
              "id": "2001", "text": "博主自己的商业合作", "mark": "1_reallog_mark_ad:1|WeiboAD",
              "user": {"id": "888", "screen_name": "博主A"}
            }},
            {"card_type": 9, "mblog": {
              "id": "2002", "text": "第三方信息流广告", "mark": "1_reallog_mark_ad:1|WeiboAD",
              "user": {"id": "999", "screen_name": "广告主"}
            }}
          ]
        }
      }
      ''');
      final profilePage = parseCards(root, allowPromotedUid: '888');
      expect(profilePage.items.map((s) => s.id).toList(), ['2001']);

      final feedPage = parseCards(root);
      expect(feedPage.items, isEmpty);
    });

    test('桌面端 mymblog 解析产出 desktop:<page>:<since_id> 游标并识别到底', () {
      final root = _json('''
      {
        "ok": 1,
        "data": {
          "since_id": "5000000001kp2",
          "list": [
            {"idstr": "5001", "mid": "5001", "text": "桌面第一条", "user": {"idstr": "777", "screen_name": "大V"}},
            {"idstr": "5000", "mid": "5000", "text": "桌面商业博", "mark": "WeiboAD", "user": {"idstr": "777", "screen_name": "大V"}}
          ]
        }
      }
      ''');
      final p1 = parseDesktopUserStatuses(root, uid: '777', page: 1);
      expect(p1.items.map((s) => s.id).toList(), ['5001', '5000']);
      expect(p1.sinceId, 'desktop:2:5000000001kp2');
      expect(p1.hasMore, isTrue);

      final parsed = parseDesktopUserCursor(p1.sinceId);
      expect(parsed?.page, 2);
      expect(parsed?.sinceId, '5000000001kp2');

      final endRoot = _json('{"ok": 1, "data": {"since_id": "", "list": []}}');
      final endPage = parseDesktopUserStatuses(
        endRoot,
        uid: '777',
        page: 2,
        currentSinceId: '5000000001kp2',
      );
      expect(endPage.items, isEmpty);
      expect(endPage.sinceId, isNull);
      expect(endPage.hasMore, isFalse);
    });
  });

  group('特别关注组合分页', () {
    test('远端分组有下一页时保留游标，且本机更旧的微博等待下一页不乱序提前', () {
      final page1 = mergeSpecialGroupAndLocal(
        gid: 'g_special',
        remoteItems: [_status('100', uid: 'r1'), _status('90', uid: 'r2')],
        remoteNext: '90',
        localUids: const ['l1'],
        localFetched: {
          'l1': [_status('95', uid: 'l1'), _status('80', uid: 'l1')],
        },
        prevLocalCursor: const {},
        localDone: const {},
      );

      // 80 落在远端本页最旧条目 90 之前，留待下一页输出。
      expect(page1.items.map((s) => s.id).toList(), ['100', '95', '90']);
      expect(page1.sinceId, isNotNull);
      final cursor1 = SpecialFeedCursor.parse(page1.sinceId);
      expect(cursor1?.mode, 'group');
      expect(cursor1?.gid, 'g_special');
      expect(cursor1?.remote, '90');
      expect(cursor1?.local['l1'], '95');
    });

    test('远端分组到底后继续翻本机用户，全部到底才返回 null 游标', () {
      final page = mergeSpecialGroupAndLocal(
        gid: 'g_special',
        remoteItems: const [],
        remoteNext: null,
        localUids: const ['l1'],
        localFetched: {
          'l1': [_status('80', uid: 'l1'), _status('70', uid: 'l1')],
        },
        prevLocalCursor: const {'l1': '95'},
        localDone: const {'l1'},
      );
      expect(page.items.map((s) => s.id).toList(), ['80', '70']);
      expect(page.sinceId, isNull);
      expect(page.hasMore, isFalse);
    });
  });

  group('回顶与刷新反馈交互', () {
    test('ChromeController 区分单击回顶与双击刷新计数', () {
      final chrome = ChromeController();
      var notifications = 0;
      chrome.addListener(() => notifications++);
      chrome.requestHomeTop();
      expect(chrome.homeTopRequests, 1);
      expect(chrome.homeRequests, 0);
      chrome.requestHomeRefresh();
      expect(chrome.homeRequests, 1);
      expect(notifications, 2);
    });

    testWidgets('AdaptiveShellScaffold 单击已选中格触发 onReselected，双击触发 onDoubleTap', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(412, 915);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final reselected = <int>[];
      final doubleTapped = <int>[];
      final selected = <int>[];

      await tester.pumpWidget(
        PrismApp(
          theme: hoboTheme(brightness: Brightness.light, accentArgb: 0xFF007AFF),
          home: AdaptiveLayoutScope(
            layout: AdaptiveLayout.phone,
            child: ViewScope(
              size: const Size(412, 915),
              isMobile: true,
              child: AdaptiveShellScaffold(
                body: const SizedBox.expand(),
                destinations: const [
                  NavigationDockDestination(glyph: HoboGlyphs.home, label: '微博'),
                  NavigationDockDestination(glyph: HoboGlyphs.explore, label: '发现'),
                ],
                selectedIndex: 0,
                onSelected: selected.add,
                onReselected: reselected.add,
                onDoubleTap: doubleTapped.add,
              ),
            ),
          ),
        ),
      );
      await tester.pump();

      final homeTarget = tester.getCenter(find.text('微博'));
      await tester.tapAt(homeTarget);
      await tester.pump(const Duration(milliseconds: 50));
      expect(reselected, [0]);
      expect(doubleTapped, isEmpty);

      // 320ms 内第二次点按同一格触发双击刷新。
      await tester.tapAt(homeTarget);
      await tester.pump(const Duration(milliseconds: 50));
      expect(doubleTapped, [0]);

      // 点按未选中的「发现」不触发 onReselected。
      final exploreTarget = tester.getCenter(find.text('发现'));
      await tester.tapAt(exploreTarget);
      await tester.pump(const Duration(milliseconds: 50));
      expect(reselected, [0]);
    });

    testWidgets('HoboRefresh 在外部 refreshing=true 时主动显示旋转药丸', (tester) async {
      await tester.pumpWidget(
        PrismApp(
          theme: hoboTheme(brightness: Brightness.light, accentArgb: 0xFF007AFF),
          home: HoboRefresh(
            refreshing: true,
            onRefresh: () async {},
            child: const SizedBox.expand(),
          ),
        ),
      );
      await tester.pump(const Duration(milliseconds: 100));
      expect(find.byType(ActivityIndicator), findsOneWidget);
    });
  });
}
