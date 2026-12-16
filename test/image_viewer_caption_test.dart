/// 看图页底部的正文简略框：有正文才出现，点一下把「当前第几张」交给调用方。
library;

import 'dart:io';

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hobo/data/follow_tags.dart';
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

const _pics = [
  Pic(thumb: '', large: '', width: 400, height: 500),
  Pic(thumb: '', large: '', width: 400, height: 500),
];

Status _status(String text) =>
    Status.from({
      'id': '5369795815407693',
      'mid': '5369795815407693',
      'text': text,
      'user': {'id': '1', 'screen_name': '测试号'},
    })!;

void main() {
  late Directory tmp;
  late Settings settings;
  late Store store;
  late FollowTags tags;
  late Repo repo;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    tmp = Directory.systemTemp.createTempSync('hobo_viewer_caption_test_');
    settings = Settings(prefs);
    store = await Store.open(tmp);
    tags = FollowTags(store);
    repo = Repo(store: store, settings: settings, followTags: tags);
  });

  tearDown(() {
    repo.dispose();
    if (tmp.existsSync()) tmp.deleteSync(recursive: true);
  });

  Future<void> pumpViewer(WidgetTester tester, Widget viewer) async {
    await tester.pumpWidget(
      MultiProvider(
        providers: [
          ChangeNotifierProvider.value(value: settings),
          Provider.value(value: store),
          ChangeNotifierProvider.value(value: tags),
          ChangeNotifierProvider.value(value: repo),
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
          home: viewer,
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  testWidgets('有正文时浮出简略框，点一下把当前页交给调用方', (tester) async {
    final handle = tester.ensureSemantics();
    var tapped = -1;
    await pumpViewer(
      tester,
      ImageViewerPage(
        pics: _pics,
        status: _status('<span>11月1日</span>开始执行的《跨境赌博防治条例》还是蛮狠的'),
        onOpenStatus: (index) => tapped = index,
      ),
    );

    expect(find.textContaining('跨境赌博防治条例'), findsOneWidget);
    expect(find.bySemanticsLabel(RegExp('查看微博正文')), findsOneWidget);
    await tester.tap(find.textContaining('跨境赌博防治条例'));
    await tester.pump();
    expect(tapped, 0);
    handle.dispose();
  });

  testWidgets('正文里的换行压成一行，超长仍是一块可点的框', (tester) async {
    await pumpViewer(
      tester,
      ImageViewerPage(
        pics: _pics,
        status: _status('<p>第一段</p><p>第二段</p>'),
        onOpenStatus: (_) {},
      ),
    );

    expect(find.text('第一段 第二段'), findsOneWidget);
  });

  testWidgets('一键保存在简略框上方，页码点留在最底下', (tester) async {
    await pumpViewer(
      tester,
      ImageViewerPage(
        pics: _pics,
        status: _status('底部这块正文'),
        onOpenStatus: (_) {},
      ),
    );

    final caption = tester.getRect(find.text('底部这块正文'));
    final pill = tester.getRect(find.text('保存全部 (2)'));
    final screen = tester.getSize(find.byType(ImageViewerPage));
    expect(pill.bottom, lessThanOrEqualTo(caption.top));
    // 框下面还留着页码点的位置。
    expect(caption.bottom, lessThan(screen.height - 20));
  });

  testWidgets('没有正文就不占版面', (tester) async {
    final handle = tester.ensureSemantics();
    await pumpViewer(tester, const ImageViewerPage(pics: _pics));

    expect(find.bySemanticsLabel(RegExp('查看微博正文')), findsNothing);
    handle.dispose();
  });

  testWidgets('按张传入不同微博快照时直接显示作者与正文并支持点进原博', (tester) async {
    final s1 = Status.from({
      'id': '10001',
      'mid': '10001',
      'text': '侧拍花絮送达',
      'user': {'id': '11', 'screen_name': '关晓彤工作室'},
    })!;
    final s2 = Status.from({
      'id': '10002',
      'mid': '10002',
      'text': '',
      'user': {'id': '12', 'screen_name': '纯图博主'},
    })!;
    var tapped = -1;
    await pumpViewer(
      tester,
      ImageViewerPage(
        pics: _pics,
        statuses: [s1, s2],
        onOpenStatus: (index) => tapped = index,
      ),
    );

    expect(find.text('@关晓彤工作室：侧拍花絮送达'), findsOneWidget);
    await tester.tap(find.text('@关晓彤工作室：侧拍花絮送达'));
    await tester.pump();
    expect(tapped, 0);
  });
}
