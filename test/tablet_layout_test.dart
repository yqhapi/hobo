/// 平板模式回归：断点纯函数、导航命中几何、手机不变量、双栏与右栏返回语义、
/// 多尺寸不溢出，外加宽栏里的图片上限。
///
/// 这些断言都在**目标尺寸的画布**上跑（1280×800 十寸横屏、800×1280 八寸竖屏、
/// 412×915 手机竖屏、915×412 手机横屏），不靠改模拟器分辨率造平板。
library;

import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hobo/data/models.dart';
import 'package:hobo/ui/localizations.dart';
import 'package:hobo/ui/nav.dart';
import 'package:hobo/ui/shell.dart';
import 'package:hobo/ui/theme.dart';
import 'package:hobo/ui/widgets/glyphs.dart';
import 'package:hobo/ui/widgets/remote_image.dart';
import 'package:hobo/ui/widgets/status_card.dart';
import 'package:prism_ui/prism_ui.dart';

/// 形态作用域：与 `app.dart` 同款装配（`AdaptiveLayoutScope` 包 `ViewScope`），
/// 只是形态来自一个可监听的值，好让测试中途翻转「平板模式」。
class _LayoutHost extends StatelessWidget {
  const _LayoutHost({
    required this.size,
    required this.child,
    this.layout,
  });

  final Size size;
  final Widget child;

  /// null 等于「跟随屏幕」（不装 scope）；测试用它注入强制形态。
  final ValueListenable<AdaptiveLayout>? layout;

  @override
  Widget build(BuildContext context) {
    Widget wrap(AdaptiveLayout value) => AdaptiveLayoutScope(
      layout: value,
      child: ViewScope(
        size: size,
        isMobile: true,
        child: child,
      ),
    );
    final listenable = layout;
    if (listenable == null) return wrap(AdaptiveLayout.auto);
    return ValueListenableBuilder<AdaptiveLayout>(
      valueListenable: listenable,
      builder: (context, value, _) => wrap(value),
    );
  }
}

/// 平板壳层的探针：用**和真机同一份** [buildShellContent] + [openDetail] 装配，
/// 只把四个栏目的内容换成不会联网的占位页。
class _ProbeShell extends StatefulWidget {
  const _ProbeShell({super.key, required this.exitRequests});

  final ValueNotifier<int> exitRequests;

  @override
  State<_ProbeShell> createState() => _ProbeShellState();
}

class _ProbeShellState extends State<_ProbeShell> {
  final DetailPaneController pane = DetailPaneController();
  int index = 0;

  @override
  void dispose() {
    pane.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final twoPane = context.canShowTwoPane;
    final pages = <Widget>[
      const _ProbeMaster(),
      _ProbeTab(label: '发现页'),
    ];
    return PopScope(
      // 和 shell.dart 一样的接力：双栏先让右栏退，退空了才交回宿主（真机是退出确认）。
      canPop: false,
      onPopInvokedWithResult: (didPop, _) {
        if (didPop) return;
        if (twoPane && pane.hasContent) {
          pane.handleBack();
          return;
        }
        widget.exitRequests.value++;
      },
      child: AdaptiveShellScaffold(
        body: buildShellContent(
          twoPane: twoPane,
          pane: pane,
          master: IndexedStack(index: index, children: pages),
        ),
        destinations: const [
          NavigationDockDestination(glyph: HoboGlyphs.home, label: '微博'),
          NavigationDockDestination(glyph: HoboGlyphs.explore, label: '发现'),
        ],
        selectedIndex: index,
        onSelected: (value) => setState(() => index = value),
        capped: !twoPane,
      ),
    );
  }
}

/// 主栏占位：一个「开详情」的落点、一个「整页推入」的落点。
class _ProbeMaster extends StatelessWidget {
  const _ProbeMaster();

  @override
  Widget build(BuildContext context) {
    return Align(
      alignment: Alignment.topLeft,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          const Text('关注页'),
          GestureDetector(
            key: const ValueKey('open-detail'),
            behavior: HitTestBehavior.opaque,
            onTap: () => openDetail(
              context,
              const SizedBox.expand(key: ValueKey('detail-page')),
              selection: 'probe',
            ),
            child: const SizedBox(height: 60),
          ),
          GestureDetector(
            key: const ValueKey('open-push'),
            behavior: HitTestBehavior.opaque,
            onTap: () => pushPage(
              context,
              const SizedBox.expand(key: ValueKey('pushed-page')),
            ),
            child: const SizedBox(height: 60),
          ),
        ],
      ),
    );
  }
}

class _ProbeTab extends StatelessWidget {
  const _ProbeTab({required this.label});

  final String label;

  @override
  Widget build(BuildContext context) => Text(label);
}

Future<GlobalKey<_ProbeShellState>> _pumpProbe(
  WidgetTester tester,
  Size size, {
  ValueNotifier<int>? exitRequests,
  ValueListenable<AdaptiveLayout>? layout,
}) async {
  final key = GlobalKey<_ProbeShellState>();
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    MediaQuery(
      data: MediaQueryData(size: size),
      child: PrismApp(
        theme: hoboTheme(brightness: Brightness.light, accentArgb: 0),
        liquidGlass: null,
        localizationsDelegates: HoboUiLocalizations.delegates,
        supportedLocales: const [Locale('zh', 'CN')],
        locale: const Locale('zh', 'CN'),
        builder: (context, inner) => _LayoutHost(
          size: size,
          layout: layout,
          child: inner ?? const SizedBox.shrink(),
        ),
        home: _ProbeShell(key: key, exitRequests: exitRequests ?? ValueNotifier(0)),
      ),
    ),
  );
  await tester.pumpAndSettle();
  return key;
}

void main() {
  group('平板断点', () {
    test('窗口尺寸类按 600 / 840 / 1200 切分', () {
      expect(windowSizeOf(320), WindowSize.compact);
      expect(windowSizeOf(599.9), WindowSize.compact);
      expect(windowSizeOf(600), WindowSize.medium);
      expect(windowSizeOf(839), WindowSize.medium);
      expect(windowSizeOf(840), WindowSize.expanded);
      expect(windowSizeOf(1199), WindowSize.expanded);
      expect(windowSizeOf(1200), WindowSize.large);
    });

    test('媒体宽度上限只在超过 720 后咬合', () {
      expect(mediaMaxWidthFor(320), 320);
      expect(mediaMaxWidthFor(412), 412);
      expect(mediaMaxWidthFor(760), mediaMaxWidth);
      expect(mediaMaxWidthFor(double.infinity), mediaMaxWidth);
    });

    test('形态开关优先于尺寸，但双栏仍要宽度', () {
      const phone = Size(412, 915);
      const wideLandscape = Size(915, 412);
      expect(usesTabletLayoutFor(phone), isFalse);
      expect(usesTabletLayoutFor(wideLandscape), isFalse);
      expect(usesTabletLayoutFor(phone, layout: AdaptiveLayout.tablet), isTrue);
      expect(usesTabletLayoutFor(wideLandscape, layout: AdaptiveLayout.auto),
          isFalse);
      expect(usesTabletLayoutFor(const Size(1280, 800),
          layout: AdaptiveLayout.phone), isFalse);
      // 钉成平板也要宽 ≥ 720 才开双栏：412 宽只能侧栏 + 单栏。
      expect(twoPaneMinWidth, 720);
    });

    test('网格列数按可用宽度算，不再写死', () {
      expect(gridColumnsFor(380, minTile: 170), 2);
      expect(gridColumnsFor(668, minTile: 170), 3);
      expect(gridColumnsFor(808, minTile: 170), 4);
      expect(gridColumnsFor(double.infinity, minTile: 170), 1);
    });

    test('图片档位按像素宽挑，不认识的尺寸不会被拼出来', () {
      const url = 'https://wx1.sinaimg.cn/large/0092j2IYgy1abc.jpg';
      expect(sizedImageUrl(url, 300), contains('/orj360/'));
      expect(sizedImageUrl(url, 690), contains('/mw690/'));
      expect(sizedImageUrl(url, 1000), contains('/large/'));
      // 不是 large 的地址原样返回（缩略图、视频封面都不该被改写）。
      const other = 'https://wx1.sinaimg.cn/orj360/0092j2IYgy1abc.jpg';
      expect(sizedImageUrl(other, 1000), other);
    });
  });

  group('导航命中几何', () {
    const phone = Size(412, 915);

    test('底栏宽度按格数算，四格才是 360', () {
      expect(dockBarWidthFor(phone.width, 4), 360);
      expect(dockBarWidthFor(phone.width, 3), 274);
      expect(dockBarWidthFor(phone.width, 5), phone.width - 42);
    });

    test('每一格的落点与越界空白', () {
      const count = 4;
      final barWidth = dockBarWidthFor(phone.width, count);
      final barLeft = (phone.width - barWidth) / 2;
      // 药丸外面两侧点不中任何一格。
      expect(dockIndexAt(Offset(barLeft - 6, 30), count, phone), -1);
      expect(dockIndexAt(Offset(barLeft + barWidth + 6, 30), count, phone), -1);
      for (var i = 0; i < count; i++) {
        final center = barLeft + 4 + (barWidth - 8) * (i + 0.5) / count;
        expect(dockIndexAt(Offset(center, 30), count, phone), i);
      }
    });

    test('侧栏行号：首行偏移、含状态栏的修正、列外与越界', () {
      const paneWidth = railCompactWidth;
      // 首行中心：竖向留白 4 + 开关行 44 + 间隙 8 + 半行 20 = 76。
      expect(
        railIndexAt(const Offset(20, 76), count: 4, paneWidth: paneWidth),
        0,
      );
      expect(
        railIndexAt(const Offset(20, 120), count: 4, paneWidth: paneWidth),
        1,
      );
      expect(
        railIndexAt(const Offset(20, 208), count: 4, paneWidth: paneWidth),
        3,
      );
      // 开关那一行不是目的地。
      expect(
        railIndexAt(const Offset(20, 20), count: 4, paneWidth: paneWidth),
        -1,
      );
      // 行号 4 超出了四格。
      expect(
        railIndexAt(const Offset(20, 400), count: 4, paneWidth: paneWidth),
        -1,
      );
      // 侧栏右边缘之外（探针盒子比侧栏宽时可能出现）不算命中。
      expect(
        railIndexAt(
          const Offset(railCompactWidth - 2, 76),
          count: 4,
          paneWidth: railCompactWidth,
        ),
        -1,
      );
      // 真机有 24dp 状态栏：整列要跟着下移，漏掉这段就会命中上一格。
      expect(
        railIndexAt(
          const Offset(20, 100),
          count: 4,
          paneWidth: paneWidth,
          safeArea: const EdgeInsets.only(top: 24),
        ),
        0,
      );
      expect(
        railIndexAt(
          const Offset(20, 76),
          count: 4,
          paneWidth: paneWidth,
          safeArea: const EdgeInsets.only(top: 24),
        ),
        -1,
      );
    });
  });

  group('手机模式不变量', () {
    testWidgets('平板才有的东西一个都不出现', (tester) async {
      await _pumpProbe(tester, const Size(412, 915));

      expect(find.byType(NavigationDock), findsOneWidget);
      expect(find.byType(NavigationSidebar), findsNothing);
      expect(find.byType(TwoPaneScaffold), findsNothing);
      expect(find.text('点左边任意一条看详情'), findsNothing);
    });

    testWidgets('内容铺满整屏，没有被内容列收窄', (tester) async {
      await _pumpProbe(tester, const Size(412, 915));

      final body = tester.getRect(find.byType(IndexedStack));
      expect(body.left, 0);
      expect(body.width, 412);
    });

    testWidgets('openDetail 不写右栏，推入页铺满整屏', (tester) async {
      final key = await _pumpProbe(tester, const Size(412, 915));

      await tester.tap(find.byKey(const ValueKey('open-detail')));
      await tester.pumpAndSettle();

      expect(key.currentState!.pane.hasContent, isFalse);
      final page = tester.getRect(find.byKey(const ValueKey('detail-page')));
      expect(page.left, 0);
      expect(page.width, 412);
    });

    testWidgets('手机横屏同样按手机处理', (tester) async {
      await _pumpProbe(tester, const Size(915, 412));

      expect(find.byType(NavigationDock), findsOneWidget);
      expect(find.byType(NavigationSidebar), findsNothing);
      expect(find.byType(TwoPaneScaffold), findsNothing);
      expect(tester.getRect(find.byType(IndexedStack)).width, 915);
    });
  });

  group('平板双栏', () {
    testWidgets('导航换成侧栏，主栏与右栏并排', (tester) async {
      await _pumpProbe(tester, const Size(1280, 800));

      expect(find.byType(NavigationSidebar), findsOneWidget);
      expect(find.byType(NavigationDock), findsNothing);
      expect(find.byType(TwoPaneScaffold), findsOneWidget);
      expect(find.text('点左边任意一条看详情'), findsOneWidget);

      final rail = tester.getRect(find.byType(NavigationSidebar));
      expect(rail.width, closeTo(railCompactWidth, 0.5));

      // 主栏是 380（列表默认宽），且不超可用宽度的一半。
      final master = tester.getRect(find.byType(IndexedStack));
      final body = tester.getRect(find.byType(TwoPaneScaffold));
      expect(master.left, closeTo(rail.right, 0.5));
      expect(master.width, closeTo(380, 1));
      expect(master.width, lessThanOrEqualTo(body.width / 2 + 0.5));
    });

    testWidgets('点列表项写进右栏，而不是整页盖住左边', (tester) async {
      final key = await _pumpProbe(tester, const Size(1280, 800));

      await tester.tap(find.byKey(const ValueKey('open-detail')));
      await tester.pumpAndSettle();

      expect(key.currentState!.pane.hasContent, isTrue);
      expect(key.currentState!.pane.selection, 'probe');
      expect(find.text('点左边任意一条看详情'), findsNothing);

      final detail = tester.getRect(find.byKey(const ValueKey('detail-page')));
      // 详情只占右半边：左边的主栏还在。
      expect(detail.left, greaterThan(railCompactWidth));
      expect(detail.width, lessThan(1280 - railCompactWidth - 380));
      expect(find.text('关注页'), findsOneWidget);
    });

    testWidgets('系统返回三段接力：退下钻页 → 清空右栏 → 交回宿主', (tester) async {
      final exits = ValueNotifier<int>(0);
      final key = await _pumpProbe(
        tester,
        const Size(1280, 800),
        exitRequests: exits,
      );
      final pane = key.currentState!.pane;

      await tester.tap(find.byKey(const ValueKey('open-detail')));
      await tester.pumpAndSettle();
      expect(pane.hasContent, isTrue);

      // 右栏里再下钻一页（详情 → 楼中楼 / 用户主页那种）。
      pane.navigatorKey.currentState!.push(
        CardPageRoute<void>(
          builder: (_) => const SizedBox.expand(key: ValueKey('nested-page')),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('nested-page')), findsOneWidget);

      // ① 先退下钻页，右栏还在。
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(exits.value, 0);
      expect(pane.hasContent, isTrue);
      expect(find.byKey(const ValueKey('nested-page')), findsNothing);
      expect(find.byKey(const ValueKey('detail-page')), findsOneWidget);

      // ② 再清空右栏，回到占位。
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(exits.value, 0);
      expect(pane.hasContent, isFalse);
      expect(find.text('点左边任意一条看详情'), findsOneWidget);

      // ③ 右栏空了，返回才交回宿主（真机是退出确认）。
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(exits.value, 1);
    });
  });

  group('平板模式开关', () {
    testWidgets('412 强制平板：出侧栏，但不开双栏', (tester) async {
      await _pumpProbe(
        tester,
        const Size(412, 915),
        layout: ValueNotifier(AdaptiveLayout.tablet),
      );

      expect(find.byType(NavigationSidebar), findsOneWidget);
      expect(find.byType(NavigationDock), findsNothing);
      // 412 宽放不下两栏：仍是单栏铺满（扣掉侧栏那 48），只是导航换成了侧栏。
      expect(find.byType(TwoPaneScaffold), findsNothing);
      expect(
        tester.getRect(find.byType(IndexedStack)).width,
        closeTo(412 - railCompactWidth, 0.5),
      );
    });

    testWidgets('915×412 强制平板：够宽就开双栏', (tester) async {
      await _pumpProbe(
        tester,
        const Size(915, 412),
        layout: ValueNotifier(AdaptiveLayout.tablet),
      );

      expect(find.byType(NavigationSidebar), findsOneWidget);
      expect(find.byType(TwoPaneScaffold), findsOneWidget);
    });

    testWidgets('1097×617 强制手机：退底栏并铺满', (tester) async {
      await _pumpProbe(
        tester,
        const Size(1097, 617),
        layout: ValueNotifier(AdaptiveLayout.phone),
      );

      expect(find.byType(NavigationDock), findsOneWidget);
      expect(find.byType(NavigationSidebar), findsNothing);
      expect(find.byType(TwoPaneScaffold), findsNothing);
      final body = tester.getRect(find.byType(IndexedStack));
      expect(body.left, 0);
      expect(body.width, 1097);
    });

    testWidgets('翻转开关当场生效，不用重开页面', (tester) async {
      final layout = ValueNotifier(AdaptiveLayout.phone);
      addTearDown(layout.dispose);
      await _pumpProbe(tester, const Size(1097, 617), layout: layout);
      expect(find.byType(NavigationDock), findsOneWidget);

      layout.value = AdaptiveLayout.tablet;
      await tester.pumpAndSettle();
      expect(find.byType(NavigationSidebar), findsOneWidget);
      expect(find.byType(TwoPaneScaffold), findsOneWidget);

      layout.value = AdaptiveLayout.auto;
      await tester.pumpAndSettle();
      // 1097×617 本来就是平板档，切回跟随屏幕应与强制平板一致。
      expect(find.byType(NavigationSidebar), findsOneWidget);
      expect(find.byType(TwoPaneScaffold), findsOneWidget);
    });

    testWidgets('跟随屏幕时 412 仍是手机形态', (tester) async {
      await _pumpProbe(tester, const Size(412, 915));

      expect(find.byType(NavigationDock), findsOneWidget);
      expect(find.byType(NavigationSidebar), findsNothing);
      expect(find.byType(TwoPaneScaffold), findsNothing);
    });
  });

  group('多尺寸不溢出', () {
    const sizes = [
      Size(1280, 800),
      Size(800, 1280),
      Size(412, 915),
    ];

    for (final size in sizes) {
      testWidgets('${size.width.toInt()}×${size.height.toInt()} 下点遍四格', (
        tester,
      ) async {
        final key = await _pumpProbe(tester, size);
        final railMode = size.shortestSide >= tabletMinShortestSide;
        expect(
          find.byType(NavigationSidebar),
          railMode ? findsOneWidget : findsNothing,
        );

        for (var index = 0; index < 4; index++) {
          if (railMode) {
            // 侧栏第 index 行的中心：状态栏（测试画布为 0）+ 4 + 44 + 8 之后
            // 每行 44 一格，行内半个 40。
            final rail = tester.getRect(find.byType(NavigationSidebar));
            await tester.tapAt(
              Offset(rail.left + rail.width / 2, rail.top + 76 + 44.0 * index),
            );
          } else {
            final bar = tester.getRect(find.byType(NavigationDock));
            final barWidth = dockBarWidthFor(bar.width, 4);
            final left = bar.left + (bar.width - barWidth) / 2;
            await tester.tapAt(
              Offset(
                left + 4 + (barWidth - 8) * (index + 0.5) / 4,
                bar.center.dy,
              ),
            );
          }
          await tester.pumpAndSettle();

          // 真的切过去了（不然坐标打偏时这个用例就是在空跑），且没有溢出。
          expect(
            key.currentState!.index,
            index,
            reason: '${size.width.toInt()}×${size.height.toInt()} 第 $index 格没切过去',
          );
          expect(tester.takeException(), isNull);
        }
      });
    }
  });

  group('宽栏里的图片', () {
    Future<double?> singlePicWidth(WidgetTester tester, double width) async {
      tester.view.physicalSize = Size(width, 800);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(
        MediaQuery(
          data: MediaQueryData(size: Size(width, 800)),
          child: PrismApp(
            theme: hoboTheme(brightness: Brightness.light, accentArgb: 0),
            liquidGlass: null,
            localizationsDelegates: HoboUiLocalizations.delegates,
            supportedLocales: const [Locale('zh', 'CN')],
            locale: const Locale('zh', 'CN'),
            home: const Align(
              alignment: Alignment.topLeft,
              child: SizedBox(
                width: 900,
                child: _WideSinglePic(),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      final image = tester.widget<RemoteImage>(find.byType(RemoteImage).first);
      return image.width;
    }

    testWidgets('宽栏单图最多 720 宽，手机宽度原样', (tester) async {
      expect(await singlePicWidth(tester, 900), mediaMaxWidth);
    });
  });
}

/// 400×225 的横图：单图在宽容器里应当停在 720，而不是跟着容器一路放大。
class _WideSinglePic extends StatelessWidget {
  const _WideSinglePic();

  @override
  Widget build(BuildContext context) {
    return const PicGrid(
      pics: [
        Pic(
          thumb: 'https://example.com/a.jpg',
          large: 'https://example.com/a.jpg',
          width: 1600,
          height: 900,
        ),
      ],
    );
  }
}
