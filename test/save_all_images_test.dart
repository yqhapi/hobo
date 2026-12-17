import 'dart:async';
import 'dart:io';

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hobo/data/follow_tags.dart';
import 'package:hobo/data/media_saver.dart';
import 'package:hobo/data/models.dart';
import 'package:hobo/data/repo.dart';
import 'package:hobo/data/settings.dart';
import 'package:hobo/data/store.dart';
import 'package:hobo/ui/localizations.dart';
import 'package:hobo/ui/pages/image_viewer_page.dart';
import 'package:hobo/ui/routes.dart';
import 'package:hobo/ui/theme.dart';
import 'package:hobo/ui/widgets/image_actions.dart';
import 'package:prism_ui/prism_ui.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  late Directory tmp;
  late Settings settings;
  late Store store;
  late FollowTags tags;
  late Repo repo;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    tmp = Directory.systemTemp.createTempSync('hobo_save_all_test_');
    settings = Settings(prefs);
    store = await Store.open(tmp);
    tags = FollowTags(store);
    repo = Repo(store: store, settings: settings, followTags: tags);
  });

  tearDown(() {
    repo.dispose();
    if (tmp.existsSync()) tmp.deleteSync(recursive: true);
  });

  Widget wrapHost(Widget home) {
    return MultiProvider(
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
        home: home,
      ),
    );
  }

  group('原图地址与批量保存逻辑', () {
    test('originalImageUrl 升级 sinaimg 缩略图段为 large，不动外站链接', () {
      expect(
        MediaSaver.originalImageUrl('https://wx1.sinaimg.cn/orj360/abc.jpg'),
        'https://wx1.sinaimg.cn/large/abc.jpg',
      );
      expect(
        MediaSaver.originalImageUrl('https://wx3.sinaimg.cn/mw2000/def.png'),
        'https://wx3.sinaimg.cn/large/def.png',
      );
      expect(
        MediaSaver.originalImageUrl(
          'https://wx2.sinaimg.cn/crop.0.0.640.640/ghi.jpg',
        ),
        'https://wx2.sinaimg.cn/large/ghi.jpg',
      );
      expect(
        MediaSaver.originalImageUrl('https://example.com/orj360/keep.jpg'),
        'https://example.com/orj360/keep.jpg',
      );
    });

    test('saveAllPics 按序保存、跳过空项、记录进度与部分失败且阻止重入', () async {
      final progress = <(int, int)>[];
      final savedIndices = <int>[];
      final gate = Completer<void>();

      final pics = [
        const Pic(thumb: 'https://wx1.sinaimg.cn/orj360/1.jpg', large: 'https://wx1.sinaimg.cn/large/1.jpg'),
        const Pic(thumb: '', large: ''),
        const Pic(
          thumb: 'https://wx1.sinaimg.cn/orj360/2.jpg',
          large: 'https://wx1.sinaimg.cn/large/2.jpg',
          live: 'https://video.weibo.com/media/play?livephoto=a',
        ),
        const Pic(thumb: 'https://wx1.sinaimg.cn/orj360/3.jpg', large: 'https://wx1.sinaimg.cn/large/3.jpg'),
      ];

      final future = MediaSaver.saveAllPics(
        pics,
        onProgress: (current, total) => progress.add((current, total)),
        saveSingle: (pic, originalIndex) async {
          savedIndices.add(originalIndex);
          if (originalIndex == 0) {
            await gate.future;
            return false;
          }
          if (originalIndex == 2) return true;
          throw Exception('网络超时');
        },
      );

      // 正在批量保存时重入应被拦截。
      expect(MediaSaver.isBatchSaving, isTrue);
      await expectLater(
        MediaSaver.saveAllPics(
          [pics.first],
          saveSingle: (_, _) async => false,
        ),
        throwsA(isA<Object>()),
      );

      gate.complete();
      final result = await future;
      expect(MediaSaver.isBatchSaving, isFalse);
      expect(progress, [(1, 3), (2, 3), (3, 3)]);
      expect(savedIndices, [0, 2, 3]);
      expect(result.total, 3);
      expect(result.saved, 2);
      expect(result.failed, 1);
      expect(result.liveSaved, 1);
      expect(result.lastError, contains('网络超时'));
    });

    test('formatBatchSaveSummary 覆盖全部成功、含实况、部分失败与全部失败', () {
      expect(
        formatBatchSaveSummary(const BatchSaveResult(total: 0, saved: 0)),
        ('没有可保存的图片', BannerLevel.warning),
      );
      expect(
        formatBatchSaveSummary(const BatchSaveResult(total: 4, saved: 4)),
        ('已保存 4 张图片到相册', BannerLevel.success),
      );
      expect(
        formatBatchSaveSummary(
          const BatchSaveResult(total: 4, saved: 4, liveSaved: 2),
        ),
        ('已保存 4 张图片到相册（含 2 张实况）', BannerLevel.success),
      );
      expect(
        formatBatchSaveSummary(
          const BatchSaveResult(total: 4, saved: 3, lastError: '404'),
        ),
        ('已保存 3/4 张图片，1 张失败', BannerLevel.warning),
      );
      expect(
        formatBatchSaveSummary(
          const BatchSaveResult(total: 2, saved: 0, lastError: '无权限'),
        ),
        ('保存失败：无权限', BannerLevel.error),
      );
    });
  });

  group('一键保存所有图片 UI 入口', () {
    testWidgets('单图看图页不显示保存全部；多图看图页一键保存并实时展示进度', (tester) async {
      await tester.pumpWidget(
        wrapHost(
          const ImageViewerPage(
            pics: [Pic(thumb: '', large: '', width: 800, height: 600)],
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.textContaining('保存全部'), findsNothing);

      final step2 = Completer<void>();
      final step3 = Completer<void>();
      const pics = [
        Pic(thumb: '', large: '', width: 800, height: 600, heroTag: 'p0'),
        Pic(thumb: '', large: '', width: 800, height: 600, heroTag: 'p1'),
        Pic(thumb: '', large: '', width: 800, height: 600, heroTag: 'p2'),
      ];

      await tester.pumpWidget(
        wrapHost(
          ImageViewerPage(
            pics: pics,
            batchSaver: (items, onProgress) async {
              onProgress(1, items.length);
              await step2.future;
              onProgress(2, items.length);
              await step3.future;
              onProgress(3, items.length);
              return BatchSaveResult(total: items.length, saved: items.length);
            },
          ),
        ),
      );
      await tester.pumpAndSettle();

      // 不再在右下角显示重复的「保存全部」浮钮，统一收进顶栏更多菜单。
      expect(find.textContaining('保存全部'), findsNothing);

      await tester.tap(find.byTooltip('更多选项'));
      await tester.pumpAndSettle();
      expect(find.text('一键保存所有图片（3 张）'), findsOneWidget);

      await tester.tap(find.text('一键保存所有图片（3 张）'));
      await tester.pump();
      expect(find.text('保存中 1/3'), findsOneWidget);

      step2.complete();
      await tester.pump();
      expect(find.text('保存中 2/3'), findsOneWidget);

      step3.complete();
      await tester.pumpAndSettle();
      expect(find.text('1 / 3'), findsOneWidget);
      expect(find.text('已保存 3 张图片到相册'), findsOneWidget);
    });

    testWidgets('图片长按菜单与微博更多菜单均提供一键保存所有图片及查看编辑历史', (
      tester,
    ) async {
      const pics = [
        Pic(thumb: 'https://wx1.sinaimg.cn/orj360/a.jpg', large: 'https://wx1.sinaimg.cn/large/a.jpg'),
        Pic(thumb: 'https://wx1.sinaimg.cn/orj360/b.jpg', large: 'https://wx1.sinaimg.cn/large/b.jpg'),
      ];
      const status = Status(
        id: '9001',
        mid: '9001',
        textHtml: '带图且编辑过的微博',
        createdAt: '',
        source: '',
        media: [
          StatusMedia.pic(Pic(thumb: 'https://wx1.sinaimg.cn/orj360/a.jpg', large: 'https://wx1.sinaimg.cn/large/a.jpg')),
          StatusMedia.pic(Pic(thumb: 'https://wx1.sinaimg.cn/orj360/b.jpg', large: 'https://wx1.sinaimg.cn/large/b.jpg')),
        ],
        editCount: 2,
      );

      await tester.pumpWidget(
        wrapHost(
          Builder(
            builder: (context) => Column(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                TextButton(
                  onPressed: () => showImageActions(context, pics: pics, index: 0),
                  child: const Text('图片菜单'),
                ),
                TextButton(
                  onPressed: () => showStatusActions(context, status),
                  child: const Text('更多操作'),
                ),
              ],
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.text('图片菜单'));
      await tester.pumpAndSettle();
      expect(find.text('一键保存所有图片（2 张）'), findsOneWidget);
      await tester.tap(find.text('取消'));
      await tester.pumpAndSettle();

      await tester.tap(find.text('更多操作'));
      await tester.pumpAndSettle();
      expect(find.text('一键保存所有图片（2 张）'), findsOneWidget);
      expect(find.text('查看编辑历史'), findsOneWidget);
    });
  });
}
