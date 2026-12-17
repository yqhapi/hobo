import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:prism_ui/icons/icons.dart';
import 'package:prism_ui/prism_ui.dart';
import 'package:provider/provider.dart';

import '../../data/library_search.dart';
import '../../data/models.dart';
import '../../data/repo.dart';
import '../../data/settings.dart';
import '../../data/store.dart';
import '../routes.dart';
import '../widgets/app_icon.dart';
import '../widgets/common.dart';
import '../widgets/glyphs.dart';
import '../widgets/image_actions.dart';
import '../widgets/library_search_bar.dart';
import '../widgets/refresh.dart';
import '../widgets/remote_image.dart';
import '../widgets/status_card.dart';

/// 收藏夹：登录态下读微博收藏夹（网页版 / 官方客户端收藏过的都在），
/// 纯本地模式退回本机那份星标。
class FavoritesPage extends StatefulWidget {
  const FavoritesPage({super.key});

  @override
  State<FavoritesPage> createState() => _FavoritesPageState();
}

class _FavoritesPageState extends State<FavoritesPage> {
  /// 光标还在就说明后面还有一页，列表末尾给「加载更多」。
  List<Status> _items = const [];
  bool _online = false;
  bool _loading = false;
  String? _cursor;
  String? _error;

  /// 翻页停下来的原因：true = 服务端把同一页又回了一遍（深页被截断），
  /// false = 真的没有更旧的收藏了。两者的提示不能混着说。
  bool _repeated = false;

  /// 一路下来解析不出来的条目数：收藏的原微博被删、被设成仅粉丝可见时，
  /// 服务端还是算它一条，但拿不到 id 也就上不了屏。
  int _skipped = 0;

  /// [ _error ] 是刷新第一页失败（此时底下那份是本机镜像）还是翻某一页失败
  /// （此时底下那份是已经拉到的在线收藏）。两种说法不能混。
  bool _refreshFailed = false;
  bool _hasOnlineCache = false;

  // ---- 搜索与全量同步 ----
  final TextEditingController _searchController = TextEditingController();
  bool _searchOpen = false;
  String _query = '';
  LibraryMediaFilter _mediaFilter = LibraryMediaFilter.all;
  bool _syncingAll = false;
  bool _cancelSync = false;

  String get _cacheOwner => context.read<Repo>().session?.uid ?? '';

  @override
  void initState() {
    super.initState();
    _loadInitial();
    unawaited(_refresh());
  }

  @override
  void dispose() {
    _cancelSync = true;
    _searchController.dispose();
    super.dispose();
  }

  void _toggleSearch() {
    setState(() {
      _searchOpen = !_searchOpen;
      if (!_searchOpen) {
        _searchController.clear();
        _query = '';
        _mediaFilter = LibraryMediaFilter.all;
      }
    });
  }

  void _clearSearch() {
    _searchController.clear();
    setState(() {
      _query = '';
      _mediaFilter = LibraryMediaFilter.all;
    });
  }

  /// 优先从本机在线收藏缓存秒开（支持离线/瞬时全量搜索），没有时退回本机星标。
  void _loadInitial() {
    final repo = context.read<Repo>();
    final store = context.read<Store>();
    final owner = repo.session?.uid ?? '';
    if (repo.session?.loggedIn == true && owner.isNotEmpty) {
      final cached = store.libraryStatusCache(owner, 'online_favorites');
      if (cached != null && cached.items.isNotEmpty) {
        setState(() {
          _online = true;
          _hasOnlineCache = true;
          _items = cached.items;
          _cursor = cached.nextCursor;
          _repeated = cached.repeated;
          _skipped = cached.skipped;
        });
        return;
      }
    }
    _loadLocal();
  }

  void _saveOnlineCache() {
    if (!_online || !mounted) return;
    final owner = _cacheOwner;
    if (owner.isEmpty) return;
    context.read<Store>().saveLibraryStatusCache(
      owner,
      'online_favorites',
      LibraryStatusCache(
        items: _items,
        nextCursor: _cursor,
        repeated: _repeated,
        skipped: _skipped,
      ),
    );
  }

  /// 本机星标先铺一屏，联网那条回来了再换掉；纯本地模式到这里就结束。
  void _loadLocal() {
    setState(() => _items = context.read<Store>().favorites());
  }

  Future<void> _refresh() async {
    final repo = context.read<Repo>();
    final online = repo.session?.loggedIn == true;
    if (!online) {
      setState(() {
        _online = false;
        _hasOnlineCache = false;
        _error = null;
        _loading = false;
      });
      _loadLocal();
      return;
    }
    setState(() {
      _online = true;
      _loading = _items.isEmpty;
      _error = null;
    });
    try {
      final hadOnlineCache = _hasOnlineCache && _items.isNotEmpty;
      final existing = List<Status>.from(_items);
      final oldCursor = _cursor;
      final oldRepeated = _repeated;
      final oldSkipped = _skipped;
      final page = await repo.onlineFavorites(force: true);
      if (!mounted) return;
      final merged = hadOnlineCache
          ? mergeHeadStatuses(fresh: page.items, cached: existing)
          : (items: page.items, overlapped: false);
      setState(() {
        _items = merged.items;
        _hasOnlineCache = true;
        _cursor = hadOnlineCache ? oldCursor : page.nextCursor;
        _repeated = hadOnlineCache ? oldRepeated : page.repeated;
        _skipped = hadOnlineCache ? oldSkipped : page.skipped;
        _refreshFailed = false;
        _loading = false;
      });
      _saveOnlineCache();
    } on Object catch (e) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _error = e.toString();
        _refreshFailed = true;
      });
    }
  }

  Future<void> _loadMore() async {
    final cursor = _cursor;
    if (cursor == null || cursor.isEmpty || _loading) return;
    setState(() => _loading = true);
    try {
      final page = await context.read<Repo>().onlineFavorites(
        cursor: cursor,
        known: {for (final status in _items) status.id},
      );
      if (!mounted) return;
      final seen = {for (final status in _items) status.id};
      setState(() {
        _items = [
          ..._items,
          ...page.items.where((status) => seen.add(status.id)),
        ];
        _cursor = page.nextCursor;
        _repeated = page.repeated;
        _skipped += page.skipped;
        _error = null;
        _refreshFailed = false;
        _loading = false;
      });
      _saveOnlineCache();
    } on Object catch (e) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _error = e.toString();
        _refreshFailed = false;
      });
    }
  }

  Future<void> _startSyncAll() async {
    if (_syncingAll || !_online) return;
    setState(() {
      _syncingAll = true;
      _cancelSync = false;
    });
    try {
      while (mounted && !_cancelSync) {
        final cursor = _cursor;
        if (cursor == null || cursor.isEmpty) break;
        await _loadMore();
        if (_error != null || !mounted || _cancelSync) break;
        if (_cursor == null || _cursor!.isEmpty) break;
        await Future<void>.delayed(const Duration(milliseconds: 420));
      }
    } finally {
      if (mounted) {
        setState(() {
          _syncingAll = false;
          _cancelSync = false;
        });
      }
    }
  }

  void _stopSync() {
    _cancelSync = true;
  }

  List<Status> get _filteredItems {
    final hasQuery = _query.trim().isNotEmpty;
    if (!hasQuery && _mediaFilter == LibraryMediaFilter.all) return _items;
    return [
      for (final status in _items)
        if (matchesMediaFilter(status, _mediaFilter) &&
            matchesLibraryStatus(status, _query))
          status,
    ];
  }

  @override
  Widget build(BuildContext context) {
    return HoboPage(
      title: '收藏',
      leading: const HoboBackButton(),
      actions: [
        if (_items.isNotEmpty)
          IconButton(
            onPressed: _toggleSearch,
            tooltip: _searchOpen ? '收起搜索' : '搜索',
            icon: GlyphIcon(
              _searchOpen ? Glyphs.close : Glyphs.search,
              size: 21,
            ),
          ),
        if (_online)
          HoboBarAction(
            label: '刷新',
            onPressed: () => unawaited(_refresh()),
          ),
      ],
      body: _buildBody(context),
    );
  }

  Widget _buildBody(BuildContext context) {
    if (_items.isEmpty) {
      if (_loading) return const HoboLoading(label: '正在读微博收藏…');
      return HoboEmpty(
        title: _error == null ? '还没有收藏' : '收藏没拉到',
        message: _error == null
            ? (_online ? '在微博里收藏的会出现在这里' : '在微博卡片的操作栏里点收藏')
            : '$_error\n下拉或点右上角「刷新」重试',
        icon: HoboGlyphs.star,
      );
    }
    final visible = _filteredItems;
    final hasMore = _online && _cursor != null && _cursor!.isNotEmpty;
    final hasTopHeader = _searchOpen || _error != null;
    return HoboRefresh(
      onRefresh: _refresh,
      topInset: context.appBarInset,
      child: Column(
        children: [
          if (_searchOpen) ...[
            SizedBox(height: pageTopInset(context)),
            LibrarySearchBar(
              controller: _searchController,
              query: _query,
              onQueryChanged: (value) => setState(() => _query = value),
              cachedCount: _items.length,
              matchCount: visible.length,
              hasMore: hasMore,
              syncing: _syncingAll,
              onStartSync: hasMore ? () => unawaited(_startSyncAll()) : null,
              onStopSync: _stopSync,
              hintText: '搜索收藏（发布人 / 博文）',
              mediaFilter: _mediaFilter,
              onMediaFilterChanged: (f) => setState(() => _mediaFilter = f),
            ),
          ],
          if (_error != null) _noticeStrip(context, withTopInset: !_searchOpen),
          Expanded(
            child: visible.isEmpty
                ? HoboEmpty(
                    title: _query.trim().isNotEmpty
                        ? '没有找到匹配「${_query.trim()}」的收藏'
                        : '当前筛选下暂无收藏',
                    message: hasMore
                        ? '目前仅在已缓存的 ${_items.length} 条收藏里检索，可点击下方继续同步更早记录'
                        : '已在全部已同步收藏中检索，换个关键词或筛选条件试试',
                    icon: Glyphs.search,
                    action: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        if (hasMore && !_syncingAll)
                          FilledButton(
                            onPressed: () => unawaited(_startSyncAll()),
                            child: const Text('同步更早记录'),
                          ),
                        if (hasMore && !_syncingAll) const SizedBox(width: 8),
                        TextButton(
                          onPressed: _clearSearch,
                          child: const Text('重置筛选'),
                        ),
                      ],
                    ),
                  )
                : ListView.separated(
                    padding: EdgeInsets.fromLTRB(
                      16,
                      hasTopHeader ? 4 : pageTopInset(context),
                      16,
                      pageBottomInset(context),
                    ),
                    itemCount: visible.length + 1,
                    separatorBuilder: (_, _) => const SizedBox(height: 10),
                    itemBuilder: (context, index) {
                      if (index >= visible.length) return _footer(context);
                      final status = visible[index];
                      return StatusCard(
                        status: status,
                        onOpen: () => openStatus(context, status),
                        onOpenQuoted: (quoted) => openStatus(context, quoted),
                        onUser: (user) => openUser(context, user),
                        onLink: (url) => handleLink(context, url),
                        onImage: (pics, i) => openImages(
                          context,
                          pics: pics,
                          index: i,
                          status: status,
                        ),
                        onLongPressImage: (pics, i) =>
                            showImageActions(context, pics: pics, index: i),
                        onVideo: (videos, index) => openVideos(
                          context,
                          videos,
                          index: index,
                          status: status,
                        ),
                        onEditHistory: () =>
                            openStatusEditHistory(context, status),
                        onQuotedEditHistory: (quoted) =>
                            openStatusEditHistory(context, quoted),
                        onLongPress: () => _remove(status),
                        onFavorite: () => _remove(status),
                      );
                    },
                  ),
          ),
        ],
      ),
    );
  }

  /// 顶部提示条：刷新失败时不能再悄悄退回本机列表——之前正是这样，
  /// 用户看到的是「同步成功但只有最近这些」，实际是这一页根本没拉回来。
  Widget _noticeStrip(BuildContext context, {bool withTopInset = true}) {
    final scheme = context.colorScheme;
    return Padding(
      padding: EdgeInsets.fromLTRB(
        16,
        withTopInset ? pageTopInset(context) : 0,
        16,
        6,
      ),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
        decoration: ShapeDecoration(
          color: scheme.errorContainer.withValues(alpha: 0.55),
          shape: AppShape.md,
        ),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            GlyphIcon(HoboGlyphs.info, size: 15, color: scheme.onErrorContainer),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                _refreshFailed
                    ? '底下列表是本机已存的那份，微博收藏夹没拉到：$_error'
                    : '这一页没拉回来：$_error（已拉到的还在下面，点「加载更多」重试）',
                style: AppTextStyle.caption1
                    .of(context)
                    .copyWith(color: scheme.onErrorContainer),
              ),
            ),
          ],
        ),
      ),
    );
  }

  /// 列表末尾：还有下一页就给「加载更多」，到底了就说清是哪种到底。
  Widget _footer(BuildContext context) {
    if (_cursor != null) {
      return Center(
        child: HoboBarAction(
          label: _loading ? '加载中…' : '加载更多',
          onPressed: _loading ? null : () => unawaited(_loadMore()),
        ),
      );
    }
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 18),
      child: Text(
        _endText(),
        textAlign: TextAlign.center,
        style: AppTextStyle.caption1
            .of(context)
            .copyWith(color: context.colorScheme.onSurfaceVariant),
      ),
    );
  }

  String _endText() {
    final total = _items.length;
    if (!_online) {
      return total == 0 ? '本机没有收藏' : '本机收藏就到这儿，共 $total 条';
    }
    if (_repeated) {
      return '微博把同一批收藏又回了一遍，后面拉不动了——不是全部读完，'
          '是服务端深页只给到这里';
    }
    if (total == 0) return '没有更多了';
    final skipped = _skipped == 0
        ? ''
        : '；另有 $_skipped 条原微博已不可见（被删 / 仅粉丝可见），没算进来';
    return '已到收藏夹最早一条，共 $total 条$skipped';
  }

  Future<void> _remove(Status status) async {
    final repo = context.read<Repo>();
    final store = context.read<Store>();
    final ok = await showHoboConfirm(
      context,
      title: '取消收藏？',
      destructive: true,
    );
    if (ok != true || !mounted) return;
    String? error;
    // 在线收藏页里取消就得连服务器一起删；不然下次刷新它又回来了。
    if (_online) {
      try {
        await repo.setOnlineFavorite(status.id, favorited: false);
      } on Object catch (e) {
        error = e.toString();
      }
    }
    store.removeFavorite(status.id);
    repo.localFavoriteIds.remove(status.id);
    repo.favoritesVersion++;
    if (!mounted) return;
    setState(() {
      _items = [
        for (final item in _items)
          if (item.id != status.id) item,
      ];
    });
    _saveOnlineCache();
    showHoboToast(
      context,
      error == null ? '已移出收藏' : '本机已移出，微博收藏没删成：$error',
      level: error == null ? BannerLevel.info : BannerLevel.warning,
    );
  }
}

/// 浏览历史：本地记录，最多 100 条。

class HistoryPage extends StatefulWidget {
  const HistoryPage({super.key});

  @override
  State<HistoryPage> createState() => _HistoryPageState();
}

class _HistoryPageState extends State<HistoryPage> {
  List<HistoryItem> _items = const [];

  @override
  void initState() {
    super.initState();
    _load();
  }

  void _load() {
    setState(() => _items = context.read<Store>().history());
  }

  @override
  Widget build(BuildContext context) {
    return HoboPage(
      title: '浏览历史',
      leading: const HoboBackButton(),
      actions: [
        if (_items.isNotEmpty)
          HoboBarAction(
            label: '清空',
            onPressed: () async {
              final ok = await showHoboConfirm(
                context,
                title: '清空浏览历史？',
                destructive: true,
              );
              if (ok == true) {
                context.read<Store>().clearHistory();
                _load();
              }
            },
          ),
      ],
      body: _items.isEmpty
          ? const HoboEmpty(
              title: '还没有浏览记录',
              message: '看过的微博会出现在这里',
              icon: HoboGlyphs.clock,
            )
          : ListView.separated(
              padding: EdgeInsets.fromLTRB(
                16,
                pageTopInset(context),
                16,
                pageBottomInset(context),
              ),
              itemCount: _items.length,
              separatorBuilder: (_, _) => const SizedBox(height: 8),
              itemBuilder: (context, index) {
                final item = _items[index];
                return HoboCard(
                  onPressed: () => openStatusById(context, item.id, item.mid),
                  onLongPress: () {
                    context.read<Store>().removeHistory(item.id);
                    _load();
                  },
                  padding: const EdgeInsets.all(12),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          Expanded(
                            child: Text(
                              item.user.isEmpty ? '微博' : item.user,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: AppTextStyle.subheadline.of(context)
                                  .copyWith(
                                    fontSize: 13,
                                    fontWeight: FontWeight.w600,
                                    color: context.colorScheme.onSurface,
                                  ),
                            ),
                          ),
                          if (item.time > 0) ...[
                            const SizedBox(width: 8),
                            Text(
                              formatWeiboTime('${item.time}'),
                              style: AppTextStyle.caption1.of(context).copyWith(
                                fontSize: 11,
                                color: context.colorScheme.onSurfaceVariant,
                              ),
                            ),
                          ],
                        ],
                      ),
                      const SizedBox(height: 3),
                      Text(
                        item.text,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: AppTextStyle.footnote.of(context).copyWith(
                          fontSize: 12.5,
                          color: context.colorScheme.onSurfaceVariant,
                        ),
                      ),
                    ],
                  ),
                );
              },
            ),
    );
  }
}

/// 账号管理：切换、添加、移除。

class AccountsPage extends StatefulWidget {
  const AccountsPage({super.key});

  @override
  State<AccountsPage> createState() => _AccountsPageState();
}

class _AccountsPageState extends State<AccountsPage> {
  @override
  Widget build(BuildContext context) {
    final repo = context.watch<Repo>();
    final accounts = repo.store.accounts();
    final current = repo.session?.uid ?? '';
    return HoboPage(
      title: '账号',
      leading: const HoboBackButton(),
      actions: [
        HoboBarAction(
          label: '添加',
          onPressed: () => openLogin(context, addAccount: true),
        ),
      ],
      body: ListView(
        padding: EdgeInsets.fromLTRB(
          16,
          pageTopInset(context),
          16,
          pageBottomInset(context),
        ),
        children: [
          if (accounts.isEmpty)
            const HoboEmpty(
              title: '还没有保存的账号',
              message: '登录一次就会记在这里',
              icon: HoboGlyphs.person,
            )
          else
            HoboCard(
              padding: EdgeInsets.zero,
              child: Column(
                children: [
                  for (final account in accounts)
                    HoboRow(
                      title: account.name.isEmpty ? account.uid : account.name,
                      subtitle: account.uid == current ? '当前账号' : null,
                      leading: Avatar(url: account.avatar, size: 32),
                      trailing: account.uid == current
                          ? GlyphIcon(
                              HoboGlyphs.check,
                              size: 18,
                              color: context.colorScheme.primary,
                            )
                          : null,
                      onPressed: () async {
                        await repo.switchAccount(account);
                        if (context.mounted) {
                          showHoboToast(context, '已切换账号');
                          Navigator.of(context).maybePop();
                        }
                      },
                    ),
                ],
              ),
            ),
          const SizedBox(height: 16),
          HoboSection(
            title: '本地模式',
            footer: '纯本地模式不写入任何账号 cookie，只领取访客身份用于浏览。',
            children: [
              HoboRow(
                title: '纯本地浏览',
                subtitle: context.watch<Settings>().localMode && !repo.hasSession()
                    ? '已开启（无登录态只读）'
                    : '未开启',
                leading: const GlyphIcon(HoboGlyphs.link, size: 20),
                onPressed: () async {
                  await repo.enterLocalMode();
                  if (context.mounted) showHoboToast(context, '已进入本地模式');
                },
              ),
            ],
          ),
        ],
      ),
    );
  }
}

/// 关于页。

class AboutPage extends StatelessWidget {
  const AboutPage({super.key});

  @override
  Widget build(BuildContext context) {
    final settings = context.watch<Settings>();
    return HoboPage(
      title: '关于',
      leading: const HoboBackButton(),
      body: ListView(
        padding: EdgeInsets.fromLTRB(
          16,
          pageTopInset(context),
          16,
          pageBottomInset(context),
        ),
        children: [
          const SizedBox(height: 12),
          Center(
            child: Column(
              children: [
                HoboAppIcon(size: 76, shape: settings.iconShape),
                const SizedBox(height: 14),
                Text(
                  'Hobo',
                  style: AppTextStyle.title1.of(context).copyWith(
                    fontSize: 26,
                    fontWeight: FontWeight.w700,
                    color: context.colorScheme.onSurface,
                  ),
                ),
                const SizedBox(height: 4),
                Text(
                  '版本 1.19.4（build 33）',
                  style: AppTextStyle.footnote.of(context).copyWith(
                    fontSize: 12,
                    color: context.colorScheme.onSurfaceVariant,
                  ),
                ),
                const SizedBox(height: 10),
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 24),
                  child: Text(
                    'Hobo 是一个第三方微博客户端。界面基于 FlClash 的 prism_ui，'
                    '底栏、卡片、弹层与转场与 prism 设计语言保持一致。',
                    textAlign: TextAlign.center,
                    style: AppTextStyle.footnote.of(context).copyWith(
                      fontSize: 13,
                      height: 1.5,
                      color: context.colorScheme.onSurfaceVariant,
                    ),
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: 24),
          HoboSection(
            title: '信息',
            children: [
              HoboRow(
                title: '开源组件',
                subtitle: 'prism_ui · dio · provider · video_player',
                leading: const GlyphIcon(HoboGlyphs.info, size: 20),
                onPressed: () {
                  Clipboard.setData(
                    const ClipboardData(
                      text: 'prism_ui, dio, provider, video_player, webview_flutter',
                    ),
                  );
                  showHoboToast(context, '已复制组件列表');
                },
              ),
              HoboRow(
                title: '隐私说明',
                subtitle: '登录 Cookie 只存放在本机应用私有目录',
                leading: const GlyphIcon(HoboGlyphs.info, size: 20),
                onPressed: () => showHoboAlert(
                  context,
                  title: '隐私说明',
                  message:
                      'Hobo 不收集任何账号数据。Cookie、收藏与浏览历史都保存在本机，'
                      '卸载应用即删除。所有请求直接发往微博接口。',
                ),
              ),
            ],
          ),
          const SizedBox(height: 20),
          Center(
            child: Text(
              'Made with prism_ui',
              style: AppTextStyle.caption1.of(context).copyWith(
                fontSize: 11,
                color: context.colorScheme.onSurfaceVariant,
              ),
            ),
          ),
        ],
      ),
    );
  }
}
