import 'dart:io';

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hobo/data/follow_tags.dart';
import 'package:hobo/data/models.dart';
import 'package:hobo/data/repo.dart';
import 'package:hobo/data/settings.dart';
import 'package:hobo/data/store.dart';
import 'package:hobo/ui/chrome.dart';
import 'package:hobo/ui/localizations.dart';
import 'package:hobo/ui/theme.dart';
import 'package:hobo/ui/widgets/home_drawer.dart';
import 'package:prism_ui/prism_ui.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

Future<({Directory dir, Store store, Settings settings, Repo repo, FollowTags tags})>
_makeDeps({bool loggedIn = false}) async {
  SharedPreferences.setMockInitialValues({});
  final prefs = await SharedPreferences.getInstance();
  final dir = await Directory.systemTemp.createTemp('hobo_drawer_test_');
  final store = await Store.open(dir);
  final settings = Settings(prefs);
  final tags = FollowTags(store);
  if (loggedIn) {
    store.saveSession('SUB=test_cookie', uid: '10086');
    store.saveAccount(
      const Account(
        uid: '10086',
        name: '测试用户',
        avatar: '',
        cookie: 'SUB=test_cookie',
      ),
    );
  }
  final repo = Repo(store: store, settings: settings, followTags: tags);
  return (dir: dir, store: store, settings: settings, repo: repo, tags: tags);
}

Widget _host({
  required Store store,
  required Settings settings,
  required Repo repo,
  required FollowTags tags,
}) {
  return MultiProvider(
    providers: [
      Provider<Store>.value(value: store),
      ChangeNotifierProvider<Settings>.value(value: settings),
      ChangeNotifierProvider<FollowTags>.value(value: tags),
      ChangeNotifierProvider<Repo>.value(value: repo),
      ChangeNotifierProvider<ChromeController>(
        create: (_) => ChromeController(),
      ),
    ],
    child: PrismApp(
      theme: hoboTheme(brightness: Brightness.light, accentArgb: 0),
      liquidGlass: null,
      localizationsDelegates: HoboUiLocalizations.delegates,
      supportedLocales: const [Locale('zh', 'CN')],
      locale: const Locale('zh', 'CN'),
      home: Builder(
        builder: (context) => Center(
          child: FilledButton(
            onPressed: () => showHoboHomeDrawer(context),
            child: const Text('打开侧边栏'),
          ),
        ),
      ),
    ),
  );
}

void main() {
  testWidgets('未登录时侧边栏展示登录引导与常用入口，不含已移除功能', (tester) async {
    final deps = await _makeDeps(loggedIn: false);
    addTearDown(() async {
      await Future<void>.delayed(const Duration(milliseconds: 50));
      if (deps.dir.existsSync()) deps.dir.deleteSync(recursive: true);
    });

    await tester.pumpWidget(
      _host(
        store: deps.store,
        settings: deps.settings,
        repo: deps.repo,
        tags: deps.tags,
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.text('打开侧边栏'));
    await tester.pumpAndSettle();

    expect(find.text('还没有登录'), findsOneWidget);
    expect(find.text('登录微博'), findsOneWidget);
    expect(find.text('超话'), findsOneWidget);
    expect(find.text('我的赞'), findsOneWidget);
    expect(find.text('收藏'), findsOneWidget);
    expect(find.text('浏览历史'), findsOneWidget);
    expect(find.text('设置'), findsOneWidget);
    expect(find.text('草稿箱'), findsNothing);
    expect(find.text('通知中心'), findsNothing);
    expect(find.text('消息'), findsNothing);

    // 点击右侧遮罩关闭抽屉。
    await tester.tapAt(const Offset(760, 300));
    await tester.pumpAndSettle();
    expect(find.text('还没有登录'), findsNothing);
  });

  testWidgets('登录后侧边栏顶部展示账号资料卡与账号管理入口', (tester) async {
    final deps = await _makeDeps(loggedIn: true);
    addTearDown(() async {
      await Future<void>.delayed(const Duration(milliseconds: 50));
      if (deps.dir.existsSync()) deps.dir.deleteSync(recursive: true);
    });

    await tester.pumpWidget(
      _host(
        store: deps.store,
        settings: deps.settings,
        repo: deps.repo,
        tags: deps.tags,
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.text('打开侧边栏'));
    await tester.pumpAndSettle();

    expect(find.text('测试用户'), findsOneWidget);
    expect(find.text('UID 10086'), findsOneWidget);
    expect(find.text('账号管理'), findsOneWidget);
    expect(find.text('超话'), findsOneWidget);
    expect(find.text('我的赞'), findsOneWidget);
    expect(find.text('收藏'), findsOneWidget);
    expect(find.text('浏览历史'), findsOneWidget);
    expect(find.text('设置'), findsOneWidget);
  });
}
