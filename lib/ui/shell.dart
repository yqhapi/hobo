import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:prism_ui/icons/icons.dart';
import 'package:prism_ui/prism_ui.dart';
import 'package:provider/provider.dart';

import '../data/repo.dart';
import '../data/settings.dart';
import '../data/update.dart';
import 'chrome.dart';
import 'pages/feed_page.dart';
import 'pages/search_page.dart';
import 'widgets/common.dart';
import 'widgets/glyphs.dart';
import 'widgets/update_dialog.dart';

/// 应用外壳：双栏页面（「微博」与「发现」）+ 居中的两格底栏。
class HoboShell extends StatefulWidget {
  const HoboShell({super.key});

  @override
  State<HoboShell> createState() => _HoboShellState();
}

class _HoboShellState extends State<HoboShell> {
  int _index = 0;

  /// 平板双栏右侧那半边的状态：跨栏切换不丢，返回键也先落到它身上。
  final DetailPaneController _detailPane = DetailPaneController();
  bool _autoUpdateTriggered = false;

  /// 退出确认对话框开着的时候，连续按返回不再叠第二个。
  bool _exitPrompting = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      unawaited(_checkAutoUpdate());
    });
  }

  /// 冷启动后在首页静默检测一次更新；有新版本且未勾选「不再提醒」时弹出更新窗口。
  Future<void> _checkAutoUpdate() async {
    if (_autoUpdateTriggered || !mounted) return;
    _autoUpdateTriggered = true;
    final settings = context.read<Settings>();
    if (!settings.autoCheckUpdate) return;
    await Future<void>.delayed(const Duration(milliseconds: 600));
    if (!mounted) return;
    final result = await Updater.checkForUpdate(settings: settings);
    if (!mounted || !result.shouldPrompt) return;
    // 只在首页本身处于前台顶层时弹窗，避免盖住登录页、看图页或视频页。
    if (_index != 0) return;
    if (ModalRoute.of(context)?.isCurrent != true) return;
    final info = result.update!;
    final action = await showUpdateDialog(
      context,
      info,
      currentVersion: result.currentVersion,
      showDontRemind: true,
    );
    if (!mounted) return;
    if (action.dontRemind) {
      settings.applySkippedUpdate(info.version);
    }
    if (action.update) {
      await openReleasePage(context, info);
    }
  }

  void _onDockSelected(int index) {
    // 换页时顶栏底栏都回来，不然藏在底部就没法再切回去。
    context.read<ChromeController>().setHidden(false);
    setState(() => _index = index);
  }

  @override
  void dispose() {
    _detailPane.dispose();
    super.dispose();
  }

  /// 单击已选中的当前格：首页立即可响应平滑回顶（已在顶时触发刷新）。
  void _onNavReselected(int index) {
    if (index != 0) return;
    final chrome = context.read<ChromeController>();
    chrome.setHidden(false);
    chrome.requestHomeTop();
  }

  /// 再点一次当前格：首页回顶并刷新。底栏与侧栏共用（探针按各自的几何判落点）。
  void _onNavDoubleTap(int index) {
    if (index != 0) return;
    _refreshHome();
  }

  void _refreshHome() {
    final chrome = context.read<ChromeController>();
    chrome.setHidden(false);
    if (_index != 0) setState(() => _index = 0);
    chrome.requestHomeRefresh();
  }

  /// 返回键在壳层没有可退的页面了：问一句再退，还是直接退，看设置。
  Future<void> _requestExit() async {
    if (_exitPrompting) return;
    if (!context.read<Settings>().confirmExit) {
      await SystemNavigator.pop();
      return;
    }
    _exitPrompting = true;
    try {
      final ok = await showHoboConfirm(
        context,
        title: '退出 Hobo?',
        confirmText: '是',
        cancelText: '否',
        destructive: true,
      );
      if (ok == true && mounted) await SystemNavigator.pop();
    } finally {
      _exitPrompting = false;
    }
  }

  @override
  Widget build(BuildContext context) {
    // 只订阅壳层真正关心的字段：避免滚动显隐底栏或无关设置/Cookie 更新重建整棵页面树。
    final uid = context.select<Repo, String>((repo) => repo.session?.uid ?? '');
    final (:blurEffects, :dockGlassStyle, :glassStyle) = context.select<
      Settings,
      ({
        bool blurEffects,
        DockGlassPreset dockGlassStyle,
        NavigationDockGlassStyle glassStyle,
      })
    >(
      (s) => (
        blurEffects: s.blurEffects,
        dockGlassStyle: s.dockGlassStyle,
        glassStyle: s.navigationDockGlassStyle,
      ),
    );
    final pages = <Widget>[
      FeedPage(key: ValueKey('feed-$uid')),
      const SearchPage(showBack: false),
    ];
    final activeIndex = _index.clamp(0, pages.length - 1);
    final tabs = IndexedStack(index: activeIndex, children: pages);
    // 10 寸以上的平板（短边 ≥ 600dp 且够宽）把详情放右栏：左列表点一条，
    // 右栏就地展开，来回比较不用退页面。手机形态这个分支不存在。
    final twoPane = context.canShowTwoPane;
    return PopScope(
      // 壳层是栈底：返回键落到这里就是要退出 App，先问一句再走。
      // 设置里关掉「退出前二次确认」时直接交给系统。
      // 双栏时先让右栏退：右栏自己的页面栈 → 清空右栏 → 才轮到退出确认。
      canPop: false,
      onPopInvokedWithResult: (didPop, _) {
        if (didPop) return;
        if (twoPane && _detailPane.hasContent) {
          _detailPane.handleBack();
          return;
        }
        unawaited(_requestExit());
      },
      child: Surface(
        color: SurfaceLevel.page.colorOf(context.colorScheme),
        child: AdaptiveShellScaffold(
          body: buildShellContent(
            twoPane: twoPane,
            pane: _detailPane,
            master: tabs,
          ),
          destinations: const [
            NavigationDockDestination(glyph: HoboGlyphs.home, label: '微博'),
            NavigationDockDestination(glyph: HoboGlyphs.explore, label: '发现'),
          ],
          selectedIndex: activeIndex,
          onSelected: _onDockSelected,
          // 单击当前「微博」平滑回顶、双击回顶刷新：底栏与侧栏共用同一套探针。
          onReselected: _onNavReselected,
          onDoubleTap: _onNavDoubleTap,
          // 双栏时两栏各自够窄，再把整对框进 840 的内容列只会浪费平板给的空间。
          capped: !twoPane,
          tintSelection:
              blurEffects && dockGlassStyle == DockGlassPreset.crystal,
          glassStyle: glassStyle,
          // 滚动隐藏只对底栏有意义：侧栏收起来等于把导航收没了。
          dockWrapper: (context, dock) => Selector<ChromeController, bool>(
            selector: (_, chrome) => chrome.hidden,
            child: dock,
            builder: (_, hidden, child) => AnimatedSlide(
              offset: hidden ? const Offset(0, 1) : Offset.zero,
              duration: const Duration(milliseconds: 220),
              curve: Curves.easeOutCubic,
              child: AnimatedLiquidGlassFade(
                opacity: hidden ? 0 : 1,
                duration: const Duration(milliseconds: 160),
                child: child,
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// 壳层内容的组合：手机只有主格；平板把主格与右栏拼成两栏。
///
/// 单独抽出来是为了平板回归测试能直接复用同一份装配 —— 测试里再抄一遍双栏
/// 结构，抄出来的东西和真机跑的不是一回事，断言也就没意义了。
Widget buildShellContent({
  required bool twoPane,
  required DetailPaneController pane,
  required Widget master,
}) {
  if (!twoPane) return master;
  return DetailPaneScope(
    controller: pane,
    child: TwoPaneScaffold(
      master: master,
      detail: DetailPane(
        controller: pane,
        placeholder: const _DetailPlaceholder(),
      ),
    ),
  );
}

/// 双栏右栏还空着时的占位：告诉人点左边就行，不用找「返回」。
class _DetailPlaceholder extends StatelessWidget {
  const _DetailPlaceholder();

  @override
  Widget build(BuildContext context) {
    final scheme = context.colorScheme;
    return Surface(
      color: SurfaceLevel.page.colorOf(scheme),
      child: Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            GlyphIcon(
              HoboGlyphs.home,
              size: 40,
              color: scheme.onSurfaceVariant.withValues(alpha: 0.45),
            ),
            const SizedBox(height: 12),
            Text(
              '点左边任意一条看详情',
              style: AppTextStyle.subheadline.of(context).copyWith(
                fontSize: 14,
                color: scheme.onSurfaceVariant,
              ),
            ),
          ],
        ),
      ),
    );
  }
}
