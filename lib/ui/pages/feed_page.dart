import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:prism_ui/icons/icons.dart';
import 'package:prism_ui/prism_ui.dart';
import 'package:provider/provider.dart';

import '../../data/models.dart';
import '../../data/repo.dart';
import '../../data/settings.dart';
import '../../data/store.dart';
import '../chrome.dart';
import '../routes.dart';
import '../widgets/capsule.dart';
import '../widgets/common.dart';
import '../widgets/feed_list.dart';
import '../widgets/glyphs.dart';
import '../widgets/pager.dart';
import '../widgets/press_scale.dart';
import '../widgets/scroll_anchor.dart';

/// 首页：一条按栏目切换的微博流。顶栏胶囊与信息流共用一条弹簧，左右滑也能翻。
class FeedPage extends StatefulWidget {
  const FeedPage({super.key});

  @override
  State<FeedPage> createState() => _FeedPageState();
}

class _FeedPageState extends State<FeedPage>
    with WidgetsBindingObserver, TickerProviderStateMixin {
  static const double _toolbarHeight = 56;
  static const double _tabsHeight = 46;

  final Map<String, FeedController> _controllers = {};
  final Map<String, ScrollController> _scrolls = {};
  final Set<String> _restoredKeys = {};

  /// 从磁盘快照恢复时记下的锚点（停在哪条微博、项内偏移多少）。
  final Map<String, ({String id, int offset})> _snapshotAnchors = {};

  /// 每个栏目当前要显示的「上次刷到这里」分隔条（贴在锚点微博上方）；
  /// 下拉刷新到最新后清掉。
  final Map<String, String> _lastReadMarkers = {};

  /// 上次写进磁盘的列表签名：滚动停手只更新位置，列表没变就不重复编码整批微博。
  final Map<String, String> _snapshotSignatures = {};

  /// 已经挂载过的栏目：没点过的栏目等滑到跟前再挂，别一进 App 就拉全部。
  final Set<String> _mounted = {};
  List<FollowGroup> _groups = const [];
  bool _groupsLoaded = false;
  ChromeController? _chrome;
  Settings? _settings;
  Repo? _repo;
  Store? _store;
  Timer? _saveTimer;
  int _seenHomeTopRequests = 0;
  int _seenHomeRequests = 0;
  bool _restoring = false;
  bool _scrollingToTop = false;
  int _scrollToTopEpoch = 0;
  String _displayedTabKey = '';
  String? _nearbySignature;
  double _scrollAccum = 0;

  /// 顶栏胶囊与信息流共用的一条弹簧。
  late final HoboPagerController _pager = HoboPagerController(vsync: this);

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    WidgetsBinding.instance.addPostFrameCallback((_) => _loadGroups());
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _settings = context.read<Settings>();
    _repo = context.read<Repo>();
    _store = context.read<Store>();
    final chrome = context.read<ChromeController>();
    if (!identical(chrome, _chrome)) {
      _chrome?.removeListener(_handleChromeCommand);
      _chrome = chrome..addListener(_handleChromeCommand);
      _seenHomeTopRequests = chrome.homeTopRequests;
      _seenHomeRequests = chrome.homeRequests;
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _saveTimer?.cancel();
    _saveAnchor();
    _chrome?.removeListener(_handleChromeCommand);
    _pager.dispose();
    for (final controller in _controllers.values) {
      controller.dispose();
    }
    for (final scroll in _scrolls.values) {
      scroll.dispose();
    }
    super.dispose();
  }

  /// 退到后台就记一次位置：进程被系统杀掉时 dispose 不一定会跑。
  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.paused ||
        state == AppLifecycleState.inactive) {
      _saveTimer?.cancel();
      _saveAnchor();
    }
  }

  /// 单击 / 双击底栏「微博」：
  /// - 单击：不在顶部时立即平滑回顶（不等网络），已在顶部时顺手刷新；
  /// - 双击：先平滑回顶，到达顶部后再刷新到最新一条（期间浮出顶部刷新药丸）。
  void _handleChromeCommand() {
    final chrome = _chrome;
    if (chrome == null) return;
    final wantRefresh = chrome.homeRequests != _seenHomeRequests;
    final wantTop = chrome.homeTopRequests != _seenHomeTopRequests;
    _seenHomeRequests = chrome.homeRequests;
    _seenHomeTopRequests = chrome.homeTopRequests;
    if (wantRefresh) {
      chrome.setHidden(false);
      unawaited(_refreshToLatest());
    } else if (wantTop) {
      chrome.setHidden(false);
      unawaited(_handleHomeTop());
    }
  }

  /// 平滑滚回当前栏目顶部。
  ///
  /// 深刷几十条以后直接整段 `animateTo(0)` 会沿途构建、解码几十张离屏卡片导致掉帧卡顿；
  /// 超过约两屏半时先跳过中间离屏段到 1.5 屏处，再以平滑减速曲线一路滑进顶部，
  /// 返回值表示最终是否确实停在顶部（用户中途手动滑走时返回 false）。
  Future<bool> _scrollToTop([String? tabKey]) async {
    final key = tabKey ?? _activeTabKey;
    final scroll = _scrolls[key];
    if (scroll == null || !scroll.hasClients) return true;
    final pixels = scroll.position.pixels;
    if (pixels <= 1) return true;
    final epoch = ++_scrollToTopEpoch;
    _scrollingToTop = true;
    try {
      if (MediaQuery.maybeDisableAnimationsOf(context) == true) {
        scroll.jumpTo(0);
        return true;
      }
      final viewport = scroll.position.viewportDimension > 0
          ? scroll.position.viewportDimension
          : 800.0;
      final jumpThreshold = viewport * 2.2;
      final springStart = viewport * 1.5;
      if (pixels > jumpThreshold) {
        scroll.jumpTo(springStart.clamp(0.0, scroll.position.maxScrollExtent));
      }
      final distance = scroll.position.pixels;
      if (distance <= 1) return true;
      final durationMs =
          (220 + (distance / jumpThreshold).clamp(0.0, 1.0) * 160).round();
      await scroll.animateTo(
        0,
        duration: Duration(milliseconds: durationMs),
        curve: const Cubic(0.22, 1.0, 0.36, 1.0),
      );
      return mounted &&
          epoch == _scrollToTopEpoch &&
          scroll.hasClients &&
          scroll.position.pixels <= 16;
    } finally {
      if (epoch == _scrollToTopEpoch) _scrollingToTop = false;
    }
  }

  /// 当前真正显示的栏目：设置里的栏目被隐藏时会落到可见的第一个。
  String get _activeTabKey => _displayedTabKey.isNotEmpty
      ? _displayedTabKey
      : (_settings?.feedTabKey ?? '');

  /// 单击底栏「微博」或当前分组胶囊：滚在下方时立即平滑回顶，已在顶部时刷新。
  Future<void> _handleHomeTop() async {
    final key = _activeTabKey;
    final scroll = _scrolls[key];
    if (scroll != null && scroll.hasClients && scroll.position.pixels > 8) {
      await _scrollToTop(key);
      if (mounted) _saveTab(key);
      return;
    }
    await _refreshToLatest(key);
  }

  /// 双击底栏「微博」/ 发布成功后：先立即平滑回顶（0ms 响应且避免中途替换列表跳帧），
  /// 到顶后再刷新当前栏目（顶部浮出刷新药丸）。
  Future<void> _refreshToLatest([String? tabKey]) async {
    final key = tabKey ?? _activeTabKey;
    final controller = _controllers[key];
    if (controller == null) return;
    final reachedTop = await _scrollToTop(key);
    if (!mounted || !reachedTop) return;
    await controller.refresh();
    if (!mounted) return;
    if (controller.error != null) return;
    _clearLastReadMarker(key);
    if (mounted) {
      _snapshotSignatures.remove(key);
      _saveTab(key);
    }
  }

  /// 顶栏发布：发完刷新当前栏目并回到最新一条。
  Future<void> _compose() async {
    final published = await openCompose(context);
    if (published != true || !mounted) return;
    context.read<ChromeController>().setHidden(false);
    await _refreshToLatest();
  }

  /// 横滑经过哪一栏就先把它挂上，松手落格时内容已经在了。
  void _mount(int index) {
    final tabs = _tabsFor();
    if (index < 0 || index >= tabs.length) return;
    final key = tabs[index].key;
    if (_mounted.contains(key)) return;
    setState(() => _mounted.add(key));
  }

  /// 下滑藏起顶栏与底栏，上滑或到顶重新露出。
  /// 连续同向滑动累计超过阈值再切换，避免手指微抖反复触发显隐动画。
  void _handleScroll(double delta, bool atTop) {
    _scheduleSave();
    final chrome = _chrome;
    // 冷启动恢复位置或程序回顶也是一次滚动，别把它当成用户下滑而藏起顶栏和底栏。
    if (chrome == null || _restoring || _scrollingToTop) return;
    if (atTop) {
      _scrollAccum = 0;
      chrome.setHidden(false);
      return;
    }
    if (delta == 0) {
      _scrollAccum = 0;
      return;
    }
    if ((delta > 0 && _scrollAccum < 0) || (delta < 0 && _scrollAccum > 0)) {
      _scrollAccum = 0;
    }
    _scrollAccum += delta;
    final scroll = _scrolls[_activeTabKey];
    final pixels = scroll != null && scroll.hasClients
        ? scroll.position.pixels
        : 0;
    if (_scrollAccum > 24 && pixels > 240) {
      _scrollAccum = 0;
      chrome.setHidden(true);
    } else if (_scrollAccum < -16) {
      _scrollAccum = 0;
      chrome.setHidden(false);
    }
  }

  Future<void> _loadGroups() async {
    if (_groupsLoaded || !mounted) return;
    _groupsLoaded = true;
    final repo = context.read<Repo>();
    if (!repo.hasSession()) return;
    try {
      final groups = await repo.followGroups();
      if (mounted && groups.isNotEmpty) setState(() => _groups = groups);
    } on Object {
      // 分组拉不到不影响内置栏目。
    }
  }

  List<FeedTabSelection> _tabsFor() {
    final repo = context.read<Repo>();
    final guest = !repo.hasSession();
    final tabs = <FeedTabSelection>[
      const FeedTabSelection(FeedTabItem.follow),
      const FeedTabSelection(FeedTabItem.recommend),
      if (!guest) const FeedTabSelection(FeedTabItem.circle),
      if (!guest) const FeedTabSelection(FeedTabItem.special),
      if (!guest) const FeedTabSelection(FeedTabItem.secret),
      if (!guest) const FeedTabSelection(FeedTabItem.local),
      const FeedTabSelection(FeedTabItem.favorites),
      const FeedTabSelection(FeedTabItem.nearby),
      for (final group in _groups) FeedTabSelection(FeedTabItem.group, group),
    ];
    final visible = _settings?.visibleFeedTabs;
    if (visible != null) {
      tabs.removeWhere((tab) => !visible.contains(tab.key));
      if (tabs.isEmpty) {
        tabs.add(
          FeedTabSelection(
            guest ? FeedTabItem.recommend : FeedTabItem.follow,
          ),
        );
      }
    }
    return tabs;
  }

  bool _requiresLogin(FeedTabItem item) => switch (item) {
    FeedTabItem.follow ||
    FeedTabItem.circle ||
    FeedTabItem.special ||
    FeedTabItem.secret ||
    FeedTabItem.local ||
    FeedTabItem.group => true,
    _ => false,
  };

  FeedController _controllerFor(FeedTabSelection selection) {
    final key = selection.key;
    return _controllers.putIfAbsent(key, () {
      final controller = _createController(selection);
      // 上次落盘的列表先原样铺回来（不联网），所以停在哪条、那条前面的内容都还在。
      final snapshot = _store?.feedSnapshot(_owner(), key);
      if (snapshot != null) {
        controller.restore(
          snapshot.items,
          cursor: snapshot.cursor,
          page: snapshot.page,
          atEnd: snapshot.atEnd,
        );
        _snapshotAnchors[key] = (id: snapshot.anchorId, offset: snapshot.offset);
      }
      return controller;
    });
  }

  FeedController _createController(FeedTabSelection selection) {
    final repo = context.read<Repo>();
    switch (selection.item) {
        case FeedTabItem.follow:
          return FeedController(
            (cursor, {required force}) =>
                repo.friends(maxId: cursor, force: force),
          );
        case FeedTabItem.circle:
          return FeedController(
            (cursor, {required force}) =>
                repo.circle(maxId: cursor, force: force),
          );
        case FeedTabItem.recommend:
          return FeedController(
            (cursor, {required force}) =>
                repo.container('102803', sinceId: cursor, force: force),
          );
        case FeedTabItem.special:
          return FeedController(
            (cursor, {required force}) =>
                repo.special(maxId: cursor, force: force),
          );
        case FeedTabItem.secret:
          return FeedController(
            (cursor, {required force}) =>
                repo.secret(maxId: cursor, force: force),
          );
        case FeedTabItem.local:
          return FeedController(
            (cursor, {required force}) =>
                repo.localFollows(maxId: cursor, force: force),
          );
        case FeedTabItem.favorites:
          return FeedController(
            (cursor, {required force}) =>
                repo.favoriteFeed(cursor: cursor, force: force),
          );
        case FeedTabItem.nearby:
          return FeedController(
            (cursor, {required force}) {
              final s = context.read<Settings>();
              return repo.nearby(
                s.nearbyCustom ? '${s.nearbyPlaceLat}' : '31.2304',
                s.nearbyCustom ? '${s.nearbyPlaceLon}' : '121.4737',
                maxId: cursor,
                force: force,
              );
            },
          );
        case FeedTabItem.group:
          final gid = selection.group?.gid ?? '';
          return FeedController(
            (cursor, {required force}) => repo.groupFeed(gid, maxId: cursor),
          );
        case FeedTabItem.original:
        case FeedTabItem.none:
          return FeedController(
            (cursor, {required force}) =>
                repo.container('102803', sinceId: cursor, force: force),
          );
    }
  }

  ScrollController _scrollFor(String key) =>
      _scrolls.putIfAbsent(key, ScrollController.new);

  void _ensureLoaded(FeedController controller, String key) {
    if (controller.started || controller.loading) return;
    WidgetsBinding.instance.addPostFrameCallback((_) async {
      if (!mounted) return;
      await controller.ensureLoaded();
      // 列表加载完才有下标可落位：FeedPage 不监听控制器，这里主动补一次。
      if (mounted) _maybeRestore(controller, key);
    });
  }

  /// 回到上次停下的那条微博。
  ///
  /// 位置以每次停滚都会更新的 [Settings.feedAnchor] 为准；它指向的那条不在
  /// 当前列表里时，才退回快照里自带的锚点，最后才是旧版的下标兜底。
  void _maybeRestore(FeedController controller, String key) {
    if (_restoredKeys.contains(key)) return;
    if (!controller.started || controller.items.isEmpty) return;
    _restoredKeys.add(key);

    final saved = _settings?.feedAnchor(_owner(), key);
    final snapshot = _snapshotAnchors[key];
    var index = -1;
    var offset = 0.0;
    String? markerId;

    if (saved != null) {
      index = controller.items.indexWhere((status) => status.id == saved.id);
      if (index >= 0) {
        markerId = saved.id;
        offset = saved.offset.toDouble();
      }
    }

    if (index < 0 && snapshot != null) {
      index = controller.items.indexWhere((status) => status.id == snapshot.id);
      if (index >= 0) {
        markerId = snapshot.id;
        offset = snapshot.offset.toDouble();
      }
    }

    if (index < 0 && saved != null) {
      index = saved.index.clamp(0, controller.items.length - 1);
      offset = saved.offset.toDouble();
    }
    if (index < 0) return;
    if (index == 0 && offset <= 0) return;
    // 分隔条要露在顶端，落点按这一项的开头算（而不是上次滚到一半的偏移）。
    if (markerId != null) offset = 0;

    if (markerId != null) {
      _lastReadMarkers[key] = markerId;
      // 从网络首屏加载完再回到这儿时（没有快照的旧安装），这次 build 已经过去，
      // 补一帧 setState 才能把分隔条画出来。
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) setState(() {});
      });
    }
    final scroll = _scrollFor(key);
    WidgetsBinding.instance.addPostFrameCallback((_) async {
      if (!mounted) return;
      _restoring = true;
      try {
        await restoreScrollTo(scroll, index, offset);
      } finally {
        _restoring = false;
      }
    });
  }

  String _owner() => _repo?.session?.uid ?? '';

  void _scheduleSave() {
    _saveTimer?.cancel();
    _saveTimer = Timer(const Duration(milliseconds: 700), _saveAnchor);
  }

  static const _snapshotMaxItems = 60;
  static const _snapshotLeadItems = 15;

  void _saveAnchor() => _saveTab(_activeTabKey);

  /// 记下某个栏目此刻的锚点，并把当前列表 / 游标一起存成续看快照。
  void _saveTab(String key) {
    final settings = _settings;
    final store = _store;
    final scroll = _scrolls[key];
    if (settings == null ||
        store == null ||
        scroll == null ||
        !scroll.hasClients) {
      return;
    }
    final controller = _controllers[key];
    if (controller == null || controller.items.isEmpty) return;
    final anchor = firstVisibleAnchor(scroll);
    if (anchor == null) return;
    final index = anchor.index;
    if (index < 0 || index >= controller.items.length) return;
    final items = controller.items;
    var from = 0;
    var to = items.length;
    if (to - from > _snapshotMaxItems) {
      final maxStart = items.length - _snapshotMaxItems;
      from = (index - _snapshotLeadItems).clamp(0, maxStart);
      to = from + _snapshotMaxItems;
    }
    final slice = items.sublist(from, to);
    final anchorIndex = (index - from).clamp(0, slice.length - 1);
    final anchorId = slice[anchorIndex].id.isNotEmpty
        ? slice[anchorIndex].id
        : items[index].id;
    final offset = anchor.offset.round();
    settings.applyFeedAnchor(_owner(), key, items[index].id, index, offset);
    final signature =
        '${_owner()}:$from:$to:${items.length}:${slice.first.id}:${slice.last.id}:'
        '${controller.cursor}:${controller.page}:${controller.atEnd}';
    if (_snapshotSignatures[key] == signature) return;
    _snapshotSignatures[key] = signature;
    store.saveFeedSnapshot(
      _owner(),
      key,
      FeedSnapshot(
        items: slice,
        anchorId: anchorId,
        index: anchorIndex,
        offset: offset,
        cursor: controller.cursor,
        page: controller.page,
        atEnd: controller.atEnd,
      ),
    );
  }

  void _clearLastReadMarker(String key) {
    if (_lastReadMarkers.remove(key) == null) return;
    if (mounted) setState(() {});
  }

  void _select(FeedTabSelection selection) {
    if (selection.key == _displayedTabKey) return;
    _saveTimer?.cancel();
    _saveAnchor();
    final settings = context.read<Settings>();
    settings.applyFeedTab(selection);
    settings.applyFeedTabKey(selection.key);
    context.read<ChromeController>().setHidden(false);
    setState(() => _mounted.add(selection.key));
  }

  @override
  Widget build(BuildContext context) {
    // visibleFeedTabs 每次返回新的 Set.unmodifiable 视图，转成值相等的字符串签名，
    // 避免无关设置项通知时误判变化而重建整棵信息流。
    final (:feedTabKey, :visibleSignature, :nearbySignature, :nearbyLabel) =
        context.select<
          Settings,
          ({
            String feedTabKey,
            String visibleSignature,
            String nearbySignature,
            String nearbyLabel,
          })
        >(
          (s) => (
            feedTabKey: s.feedTab.key,
            visibleSignature: s.visibleFeedTabs?.join('\x00') ?? '*',
            nearbySignature:
                '${s.nearbyCustom}|${s.nearbyPlaceName}|${s.nearbyPlaceLat}|${s.nearbyPlaceLon}',
            nearbyLabel: s.nearbyCustom && s.nearbyPlaceName.isNotEmpty
                ? '当前城市：${s.nearbyPlaceName}'
                : '默认位置（上海）',
          ),
        );
    if (_nearbySignature != null && _nearbySignature != nearbySignature) {
      final nearbyKey = FeedTabItem.nearby.key;
      final existing = _controllers[nearbyKey];
      _lastReadMarkers.remove(nearbyKey);
      _snapshotSignatures.remove(nearbyKey);
      _snapshotAnchors.remove(nearbyKey);
      if (existing != null) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (!mounted) return;
          unawaited(_refreshToLatest(nearbyKey));
        });
      }
    }
    _nearbySignature = nearbySignature;
    final hasSession = context.select<Repo, bool>((r) => r.hasSession());
    final tabs = _tabsFor();
    var selected = tabs.firstWhere(
      (tab) => tab.key == feedTabKey,
      orElse: () => tabs.first,
    );
    if (!tabs.any((tab) => tab.key == selected.key)) {
      selected = tabs.first;
    }
    final guest = !hasSession;
    // 纯本地模式没有关注关系，落在「关注」只会看到空态，直接给推荐流。
    if (guest && _requiresLogin(selected.item)) {
      selected = tabs.firstWhere(
        (tab) => tab.item == FeedTabItem.recommend,
        orElse: () => tabs.first,
      );
    }
    assert(visibleSignature.isNotEmpty);
    _displayedTabKey = selected.key;
    _mounted.add(selected.key);
    _pager.setCount(tabs.length);
    final selectedIndex = tabs
        .indexWhere((tab) => tab.key == selected.key)
        .clamp(0, tabs.length - 1);

    // 只给已挂载的栏目建控制器 / 取数据，滑到跟前才挂。
    for (final tab in tabs) {
      if (!_mounted.contains(tab.key)) continue;
      final controller = _controllerFor(tab);
      _ensureLoaded(controller, tab.key);
      _maybeRestore(controller, tab.key);
    }

    final topPadding = MediaQuery.paddingOf(context).top;
    // 顶栏与栏目胶囊合成一整块：隐藏时一起滑走，不留遮罩盖在信息流上。
    final headerHeight = topPadding + _toolbarHeight + _tabsHeight;
    final headerBar = HoboBlurBar(
      child: Padding(
        padding: EdgeInsets.only(top: topPadding),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            SizedBox(
              height: _toolbarHeight,
              child: Row(
                children: [
                  const SizedBox(width: 16),
                  PressScale(
                    scale: 0.88,
                    child: IconButton.filled(
                      onPressed: _compose,
                      tooltip: '发微博',
                      icon: const GlyphIcon(
                        HoboGlyphs.add,
                        size: 22,
                        fill: 1,
                      ),
                    ),
                  ),
                  const Spacer(),
                  PressScale(
                    scale: 0.88,
                    child: IconButton(
                      onPressed: () => openSuperTopicHub(context),
                      tooltip: '超话',
                      icon: const GlyphIcon(
                        HoboGlyphs.superTopic,
                        size: 22,
                      ),
                    ),
                  ),
                  PressScale(
                    scale: 0.88,
                    child: IconButton(
                      onPressed: () => openHistory(context),
                      tooltip: '浏览历史',
                      icon: const GlyphIcon(
                        HoboGlyphs.clock,
                        size: 22,
                      ),
                    ),
                  ),
                  PressScale(
                    scale: 0.88,
                    child: IconButton(
                      onPressed: () => openLikes(context),
                      tooltip: '我的赞',
                      icon: const GlyphIcon(
                        HoboGlyphs.like,
                        size: 22,
                      ),
                    ),
                  ),
                  PressScale(
                    scale: 0.88,
                    child: IconButton(
                      onPressed: () => openFavorites(context),
                      tooltip: '收藏',
                      icon: const GlyphIcon(
                        HoboGlyphs.star,
                        size: 22,
                      ),
                    ),
                  ),
                  PressScale(
                    scale: 0.88,
                    child: IconButton(
                      onPressed: () => openSearch(context),
                      tooltip: '搜索',
                      icon: const GlyphIcon(Glyphs.search, size: 22),
                    ),
                  ),
                  PressScale(
                    scale: 0.88,
                    child: IconButton(
                      onPressed: () => openSettings(context),
                      tooltip: '设置',
                      icon: const GlyphIcon(
                        HoboGlyphs.wrench,
                        size: 22,
                      ),
                    ),
                  ),
                  const SizedBox(width: 6),
                ],
              ),
            ),
            SizedBox(
              height: _tabsHeight,
              child: Padding(
                padding: const EdgeInsets.fromLTRB(12, 4, 12, 4),
                child: Center(
                  child: HoboCapsule<String>(
                    segments: [
                      for (final tab in tabs) (tab.key, tab.label),
                    ],
                    value: selected.key,
                    onChanged: (key) => _select(
                      tabs.firstWhere(
                        (tab) => tab.key == key,
                        orElse: () => selected,
                      ),
                    ),
                    onReselected: (_) {
                      context.read<ChromeController>().setHidden(false);
                      unawaited(_handleHomeTop());
                    },
                    pageController: _pager,
                    height: 38,
                    scrollable: true,
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
    return Surface(
      color: SurfaceLevel.page.colorOf(context.colorScheme),
      child: Stack(
        children: [
          Positioned.fill(
            child: HoboPager(
              controller: _pager,
              index: selectedIndex,
              onIndexChanged: (index) {
                if (index >= 0 && index < tabs.length) _select(tabs[index]);
              },
              onNeedsPage: _mount,
              children: [
                for (final tab in tabs)
                  _mounted.contains(tab.key)
                      ? _tabPage(
                          tab,
                          headerHeight: headerHeight,
                          guest: guest,
                          nearbyLabel: nearbyLabel,
                        )
                      : const SizedBox.shrink(),
              ],
            ),
          ),
          Positioned(
            left: 0,
            right: 0,
            top: 0,
            child: Selector<ChromeController, bool>(
              selector: (_, chrome) => chrome.hidden,
              child: headerBar,
              builder: (_, hidden, child) =>
                  HoboSlideHidden(hidden: hidden, child: child!),
            ),
          ),
        ],
      ),
    );
  }

  Widget _tabPage(
    FeedTabSelection tab, {
    required double headerHeight,
    required bool guest,
    required String nearbyLabel,
  }) {
    final needsLogin = guest && _requiresLogin(tab.item);
    if (needsLogin) {
      return Padding(
        padding: EdgeInsets.only(top: headerHeight),
        child: HoboEmpty(
          title: '登录后可以看关注流',
          message: '纯本地模式只能浏览推荐与收藏',
          action: TextButton(
            onPressed: () => openLogin(context),
            child: const Text('去登录'),
          ),
        ),
      );
    }
    final leading = tab.item == FeedTabItem.nearby
        ? <Widget>[
            Padding(
              padding: const EdgeInsets.only(bottom: 10),
              child: GestureDetector(
                onTap: () => openNearbyCities(context),
                behavior: HitTestBehavior.opaque,
                child: HoboCard(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 14,
                    vertical: 10,
                  ),
                  child: Row(
                    children: [
                      GlyphIcon(
                        HoboGlyphs.location,
                        size: 16,
                        color: context.colorScheme.primary,
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          nearbyLabel,
                          style: AppTextStyle.footnote.of(context).copyWith(
                            fontSize: 12,
                            color: context.colorScheme.onSurfaceVariant,
                          ),
                        ),
                      ),
                      Text(
                        '切换城市',
                        style: AppTextStyle.footnote.of(context).copyWith(
                          fontSize: 12,
                          color: context.colorScheme.primary,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ]
        : const <Widget>[];
    return StatusList(
      key: ValueKey('feed-${tab.key}'),
      controller: _controllerFor(tab),
      scrollController: _scrollFor(tab.key),
      onScroll: _handleScroll,
      leading: leading,
      dockInset: true,
      padding: EdgeInsets.fromLTRB(
        16,
        headerHeight + 8,
        16,
        pageBottomInset(context),
      ),
      emptyTitle: tab.item == FeedTabItem.nearby
          ? '附近暂时没有内容'
          : (guest ? '这里还没有内容' : '还没有微博'),
      emptyMessage: tab.item == FeedTabItem.nearby
          ? '可以切换其他城市或下拉刷新试试'
          : (guest ? '登录后内容会更全' : '下拉刷新试试'),
      onRefresh: () async {
        context.read<ChromeController>().setHidden(false);
        final controller = _controllerFor(tab);
        await controller.refresh();
        if (!mounted) return;
        if (controller.error != null) return;
        // 刷新到最新以后，旧的「上次刷到这里」就没有意义了。
        _clearLastReadMarker(tab.key);
        _snapshotSignatures.remove(tab.key);
        _saveTab(tab.key);
      },
      lastReadBeforeId: _lastReadMarkers[tab.key],
      onOpenStatus: (status) => openStatus(context, status),
      onOpenUser: (user) => openUser(context, user),
      onOpenImage: (pics, index) =>
          openImages(context, pics: pics, index: index),
      onOpenVideo: (videos, index) => openVideos(context, videos, index: index),
      onLink: (url) => handleLink(context, url),
      onEditHistory: (status) => openStatusEditHistory(context, status),
      onLongPressStatus: (status) => showStatusActions(context, status),
    );
  }
}
