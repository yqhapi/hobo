import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:prism_ui/icons/icons.dart';
import 'package:prism_ui/prism_ui.dart';
import 'package:provider/provider.dart';

import '../../data/library_search.dart';
import '../../data/likes_paging.dart';
import '../../data/models.dart';
import '../../data/repo.dart';
import '../../data/settings.dart';
import '../../data/store.dart';
import '../routes.dart';
import '../theme.dart' show formatCount, sizedImageUrl;
import '../widgets/capsule.dart';
import '../widgets/common.dart';
import '../widgets/glyphs.dart';
import '../widgets/image_actions.dart';
import '../widgets/library_search_bar.dart';
import '../widgets/refresh.dart';
import '../widgets/remote_image.dart';
import '../widgets/status_card.dart';

/// 查看点赞的三个子栏，对齐微博官方客户端「我的赞」：微博 / 视频 / 图片。
enum LikesTab {
  weibo('微博'),
  video('视频'),
  photo('图片');

  const LikesTab(this.label);

  final String label;
}

/// 查看点赞（我的赞 / 他人公开的赞过）：
/// - 微博：`weibo.com/ajax/statuses/likelist`（桌面）+ `230869<uid>_-_mix`（m 站兜底）
/// - 视频：`weibo.com/ajax/profile/getLikeList`（桌面视频瀑布流）+ 微博流视频筛选兜底
/// - 图片：`m.weibo.cn/api/container/getSecond`（`107803<uid>_-_photolike`）+ 微博流配图兜底
class LikesPage extends StatefulWidget {
  const LikesPage({
    super.key,
    this.uid = '',
    this.name = '',
    this.isSelf = true,
    this.initialTab = LikesTab.weibo,
  });

  /// 目标用户 uid；为空时查看当前登录账号自己的点赞。
  final String uid;
  final String name;
  final bool isSelf;
  final LikesTab initialTab;

  @override
  State<LikesPage> createState() => _LikesPageState();
}

class _LikesPageState extends State<LikesPage> {
  late LikesTab _tab = widget.initialTab;

  /// 「视频」栏默认双列封面网格，支持一键切回完整微博卡片列表。
  bool _videoGrid = true;
  bool _loadQueued = false;

  // ---- 搜索与后台全量同步 ----
  final TextEditingController _searchController = TextEditingController();
  bool _searchOpen = false;
  String _query = '';
  LikesTab? _syncingTab;
  bool _cancelSync = false;

  // ---- 微博栏状态 ----
  final List<Status> _statuses = [];
  bool _statusesStarted = false;
  bool _statusesLoading = false;
  bool _statusesLoadingMore = false;
  String? _statusesCursor;
  String? _statusesError;
  bool _statusesRepeated = false;
  int _statusesSkipped = 0;

  // ---- 视频栏状态 ----
  final List<Status> _videos = [];
  bool _videosStarted = false;
  bool _videosLoading = false;
  bool _videosLoadingMore = false;
  String? _videosCursor;
  String? _videosError;
  bool _videosRepeated = false;
  bool _videosPrivacyRestricted = false;
  int _videosSkipped = 0;

  // ---- 图片栏状态 ----
  final List<LikedPhoto> _photos = [];
  bool _photosStarted = false;
  bool _photosLoading = false;
  bool _photosLoadingMore = false;
  String? _photosCursor;
  String? _photosError;
  bool _photosRepeated = false;
  int _photosTotal = 0;

  bool get _viewingSelf => widget.isSelf || widget.uid.trim().isEmpty;

  String get _title {
    if (_viewingSelf) return '我的赞';
    final name = widget.name.trim();
    return name.isEmpty ? '赞过' : '$name的赞';
  }

  String get _cacheOwner =>
      _viewingSelf ? (context.read<Repo>().session?.uid ?? '') : '';

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      _ensureTab(_tab);
    });
  }

  @override
  void dispose() {
    _cancelSync = true;
    _searchController.dispose();
    super.dispose();
  }

  void _selectTab(LikesTab tab) {
    if (tab == _tab) return;
    if (_syncingTab != null && _syncingTab != tab) {
      _cancelSync = true;
    }
    setState(() => _tab = tab);
    _ensureTab(tab);
  }

  void _toggleSearch() {
    setState(() {
      _searchOpen = !_searchOpen;
      if (!_searchOpen) {
        _searchController.clear();
        _query = '';
      }
    });
  }

  void _clearSearch() {
    _searchController.clear();
    setState(() => _query = '');
  }

  void _hydrateTabCache(LikesTab tab) {
    if (!_viewingSelf) return;
    final owner = _cacheOwner;
    if (owner.isEmpty) return;
    final store = context.read<Store>();
    switch (tab) {
      case LikesTab.weibo:
        final cached = store.libraryStatusCache(owner, 'likes_weibo');
        if (cached != null && _statuses.isEmpty) {
          _statuses
            ..clear()
            ..addAll(cached.items);
          _statusesCursor = cached.nextCursor;
          _statusesRepeated = cached.repeated;
          _statusesSkipped = cached.skipped;
        }
      case LikesTab.video:
        final cached = store.libraryStatusCache(owner, 'likes_video');
        if (cached != null && _videos.isEmpty) {
          _videos
            ..clear()
            ..addAll(cached.items);
          _videosCursor = cached.nextCursor;
          _videosRepeated = cached.repeated;
          _videosSkipped = cached.skipped;
        }
      case LikesTab.photo:
        final cached = store.libraryPhotoCache(owner, 'likes_photo');
        if (cached != null && _photos.isEmpty) {
          _photos
            ..clear()
            ..addAll(cached.photos);
          _photosCursor = cached.nextCursor;
          _photosRepeated = cached.repeated;
          _photosTotal = cached.total;
        }
    }
  }

  void _saveTabCache(LikesTab tab) {
    if (!_viewingSelf || !mounted) return;
    final owner = _cacheOwner;
    if (owner.isEmpty) return;
    final store = context.read<Store>();
    switch (tab) {
      case LikesTab.weibo:
        store.saveLibraryStatusCache(
          owner,
          'likes_weibo',
          LibraryStatusCache(
            items: List<Status>.from(_statuses),
            nextCursor: _statusesCursor,
            repeated: _statusesRepeated,
            skipped: _statusesSkipped,
          ),
        );
      case LikesTab.video:
        store.saveLibraryStatusCache(
          owner,
          'likes_video',
          LibraryStatusCache(
            items: List<Status>.from(_videos),
            nextCursor: _videosCursor,
            repeated: _videosRepeated,
            skipped: _videosSkipped,
          ),
        );
      case LikesTab.photo:
        store.saveLibraryPhotoCache(
          owner,
          'likes_photo',
          LibraryPhotoCache(
            photos: List<LikedPhoto>.from(_photos),
            nextCursor: _photosCursor,
            repeated: _photosRepeated,
            total: _photosTotal,
          ),
        );
    }
  }

  Future<void> _startSyncAll(LikesTab tab) async {
    if (_syncingTab != null) return;
    setState(() {
      _syncingTab = tab;
      _cancelSync = false;
    });
    try {
      while (mounted && !_cancelSync && _tab == tab) {
        final hasMore = switch (tab) {
          LikesTab.weibo =>
            _statusesCursor != null && _statusesCursor!.isNotEmpty,
          LikesTab.video => _videosCursor != null && _videosCursor!.isNotEmpty,
          LikesTab.photo => _photosCursor != null && _photosCursor!.isNotEmpty,
        };
        if (!hasMore) break;
        switch (tab) {
          case LikesTab.weibo:
            await _loadMoreStatuses();
            if (_statusesError != null) _cancelSync = true;
          case LikesTab.video:
            await _loadMoreVideos();
            if (_videosError != null) _cancelSync = true;
          case LikesTab.photo:
            await _loadMorePhotos();
            if (_photosError != null) _cancelSync = true;
        }
        if (!mounted || _cancelSync) break;
        final stillHasMore = switch (tab) {
          LikesTab.weibo =>
            _statusesCursor != null && _statusesCursor!.isNotEmpty,
          LikesTab.video => _videosCursor != null && _videosCursor!.isNotEmpty,
          LikesTab.photo => _photosCursor != null && _photosCursor!.isNotEmpty,
        };
        if (!stillHasMore) break;
        await Future<void>.delayed(const Duration(milliseconds: 420));
      }
    } finally {
      if (mounted) {
        setState(() {
          _syncingTab = null;
          _cancelSync = false;
        });
      }
    }
  }

  void _stopSync() {
    _cancelSync = true;
  }

  /// 滚动通知可能在布局期间触发，推到帧末再续页，避免帧内 setState 断言。
  void _scheduleLoadMore(LikesTab tab) {
    if (_loadQueued || _syncingTab == tab) return;
    _loadQueued = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _loadQueued = false;
      if (!mounted || _tab != tab) return;
      switch (tab) {
        case LikesTab.weibo:
          unawaited(_loadMoreStatuses());
        case LikesTab.video:
          unawaited(_loadMoreVideos());
        case LikesTab.photo:
          unawaited(_loadMorePhotos());
      }
    });
  }

  void _ensureTab(LikesTab tab) {
    if (_viewingSelf && !context.read<Repo>().hasSession()) return;
    _hydrateTabCache(tab);
    switch (tab) {
      case LikesTab.weibo:
        if (!_statusesStarted) unawaited(_refreshStatuses());
      case LikesTab.video:
        if (!_videosStarted) unawaited(_refreshVideos());
      case LikesTab.photo:
        if (!_photosStarted) unawaited(_refreshPhotos());
    }
  }

  Future<void> _refreshCurrent() => switch (_tab) {
    LikesTab.weibo => _refreshStatuses(),
    LikesTab.video => _refreshVideos(),
    LikesTab.photo => _refreshPhotos(),
  };

  // ---- 数据加载：微博 ----

  Future<void> _refreshStatuses() async {
    if (_statusesLoading) return;
    final repo = context.read<Repo>();
    if (_viewingSelf && !repo.hasSession()) return;
    setState(() {
      _statusesStarted = true;
      _statusesLoading = true;
      _statusesError = null;
    });
    try {
      final hadCache = _statuses.isNotEmpty;
      final existing = List<Status>.from(_statuses);
      final oldCursor = _statusesCursor;
      final oldRepeated = _statusesRepeated;
      final page = await repo.likedStatuses(uid: widget.uid, force: true);
      if (!mounted) return;
      final merged = hadCache
          ? mergeHeadStatuses(fresh: page.items, cached: existing)
          : (items: page.items, overlapped: false);
      setState(() {
        _statuses
          ..clear()
          ..addAll(merged.items);
        _statusesCursor = hadCache ? oldCursor : page.nextCursor;
        _statusesRepeated = hadCache ? oldRepeated : page.repeated;
        _statusesSkipped = hadCache ? _statusesSkipped : page.skipped;
        _statusesError = null;
        _statusesLoading = false;
      });
      _saveTabCache(LikesTab.weibo);
    } on Object catch (e) {
      if (!mounted) return;
      setState(() {
        _statusesError = e.toString();
        _statusesLoading = false;
      });
    }
  }

  Future<void> _loadMoreStatuses() async {
    final cursor = _statusesCursor;
    if (cursor == null ||
        cursor.isEmpty ||
        _statusesLoading ||
        _statusesLoadingMore) {
      return;
    }
    setState(() {
      _statusesLoadingMore = true;
      _statusesError = null;
    });
    try {
      final page = await context.read<Repo>().likedStatuses(
        uid: widget.uid,
        cursor: cursor,
        known: {for (final status in _statuses) status.id},
      );
      if (!mounted) return;
      final seen = {for (final status in _statuses) status.id};
      setState(() {
        _statuses.addAll(page.items.where((status) => seen.add(status.id)));
        _statusesCursor = page.nextCursor;
        _statusesRepeated = page.repeated;
        _statusesSkipped += page.skipped;
        _statusesLoadingMore = false;
      });
      _saveTabCache(LikesTab.weibo);
    } on Object catch (e) {
      if (!mounted) return;
      setState(() {
        _statusesError = e.toString();
        _statusesLoadingMore = false;
      });
    }
  }

  // ---- 数据加载：视频 ----

  Future<void> _refreshVideos() async {
    if (_videosLoading) return;
    final repo = context.read<Repo>();
    if (_viewingSelf && !repo.hasSession()) return;
    setState(() {
      _videosStarted = true;
      _videosLoading = true;
      _videosError = null;
      _videosPrivacyRestricted = false;
    });
    try {
      final hadCache = _videos.isNotEmpty;
      final existing = List<Status>.from(_videos);
      final oldCursor = _videosCursor;
      final oldRepeated = _videosRepeated;
      final page = await repo.likedVideos(uid: widget.uid, force: true);
      if (!mounted) return;
      final merged = hadCache
          ? mergeHeadStatuses(fresh: page.items, cached: existing)
          : (items: page.items, overlapped: false);
      setState(() {
        _videos
          ..clear()
          ..addAll(merged.items);
        _videosCursor = hadCache ? oldCursor : page.nextCursor;
        _videosRepeated = hadCache ? oldRepeated : page.repeated;
        _videosPrivacyRestricted = page.privacyRestricted;
        _videosSkipped = hadCache ? _videosSkipped : page.skipped;
        _videosError = null;
        _videosLoading = false;
      });
      _saveTabCache(LikesTab.video);
    } on Object catch (e) {
      if (!mounted) return;
      setState(() {
        _videosError = e.toString();
        _videosLoading = false;
      });
    }
  }

  Future<void> _loadMoreVideos() async {
    final cursor = _videosCursor;
    if (cursor == null ||
        cursor.isEmpty ||
        _videosLoading ||
        _videosLoadingMore) {
      return;
    }
    setState(() {
      _videosLoadingMore = true;
      _videosError = null;
    });
    try {
      final page = await context.read<Repo>().likedVideos(
        uid: widget.uid,
        cursor: cursor,
        known: {for (final status in _videos) status.id},
      );
      if (!mounted) return;
      final seen = {for (final status in _videos) status.id};
      setState(() {
        _videos.addAll(page.items.where((status) => seen.add(status.id)));
        _videosCursor = page.nextCursor;
        _videosRepeated = page.repeated;
        _videosSkipped += page.skipped;
        _videosLoadingMore = false;
      });
      _saveTabCache(LikesTab.video);
    } on Object catch (e) {
      if (!mounted) return;
      setState(() {
        _videosError = e.toString();
        _videosLoadingMore = false;
      });
    }
  }

  // ---- 数据加载：图片 ----

  Future<void> _refreshPhotos() async {
    if (_photosLoading) return;
    final repo = context.read<Repo>();
    if (_viewingSelf && !repo.hasSession()) return;
    setState(() {
      _photosStarted = true;
      _photosLoading = true;
      _photosError = null;
    });
    try {
      final hadCache = _photos.isNotEmpty;
      final existing = List<LikedPhoto>.from(_photos);
      final oldCursor = _photosCursor;
      final oldRepeated = _photosRepeated;
      final page = await repo.likedPhotos(uid: widget.uid, force: true);
      if (!mounted) return;
      final merged = hadCache
          ? mergeHeadPhotos(fresh: page.photos, cached: existing)
          : (photos: page.photos, overlapped: false);
      setState(() {
        _photos
          ..clear()
          ..addAll(merged.photos);
        _photosCursor = hadCache ? oldCursor : page.nextCursor;
        _photosRepeated = hadCache ? oldRepeated : page.repeated;
        if (page.total > 0) _photosTotal = page.total;
        _photosError = null;
        _photosLoading = false;
      });
      _saveTabCache(LikesTab.photo);
    } on Object catch (e) {
      if (!mounted) return;
      setState(() {
        _photosError = e.toString();
        _photosLoading = false;
      });
    }
  }

  Future<void> _loadMorePhotos() async {
    final cursor = _photosCursor;
    if (cursor == null ||
        cursor.isEmpty ||
        _photosLoading ||
        _photosLoadingMore) {
      return;
    }
    setState(() {
      _photosLoadingMore = true;
      _photosError = null;
    });
    try {
      final page = await context.read<Repo>().likedPhotos(
        uid: widget.uid,
        cursor: cursor,
        known: {for (final photo in _photos) photo.pid},
      );
      if (!mounted) return;
      final seen = {for (final photo in _photos) photo.pid};
      setState(() {
        _photos.addAll(page.photos.where((photo) => seen.add(photo.pid)));
        _photosCursor = page.nextCursor;
        _photosRepeated = page.repeated;
        if (page.total > 0) _photosTotal = page.total;
        _photosLoadingMore = false;
      });
      _saveTabCache(LikesTab.photo);
    } on Object catch (e) {
      if (!mounted) return;
      setState(() {
        _photosError = e.toString();
        _photosLoadingMore = false;
      });
    }
  }

  // ---- 交互 ----

  void _replaceStatus(Status updated) {
    var changed = false;
    final statusIndex = _statuses.indexWhere((s) => s.id == updated.id);
    if (statusIndex >= 0) {
      _statuses[statusIndex] = updated;
      changed = true;
    }
    final videoIndex = _videos.indexWhere((s) => s.id == updated.id);
    if (videoIndex >= 0) {
      _videos[videoIndex] = updated;
      changed = true;
    }
    if (changed && mounted) setState(() {});
  }

  Future<void> _toggleLike(Status status) async {
    final repo = context.read<Repo>();
    final settings = context.read<Settings>();
    if (repo.likeBlocked) {
      showHoboToast(context, '点赞太频繁，稍后再试', level: BannerLevel.warning);
      return;
    }
    if (settings.confirmLike && !status.liked) {
      final ok = await showHoboConfirm(
        context,
        title: '给 @${status.user?.name ?? '这条'} 点个赞？',
        confirmText: '点赞',
      );
      if (ok != true || !mounted) return;
    }
    final next = !status.liked;
    _replaceStatus(
      status.copyWith(
        liked: next,
        attitudes: (status.attitudes + (next ? 1 : -1)).clamp(0, 1 << 30),
      ),
    );
    try {
      await repo.like(status.id, liked: status.liked);
    } on Object catch (e) {
      if (!mounted) return;
      _replaceStatus(status);
      showHoboToast(
        context,
        e.toString(),
        level: repo.likeBlocked ? BannerLevel.warning : BannerLevel.error,
      );
    }
  }

  Future<void> _repost(Status status) async {
    final text = await showHoboInputDialog(
      context,
      title: '转发',
      hint: '说点什么（可留空）',
      multiline: true,
      confirmText: '转发',
    );
    if (text == null || !mounted) return;
    final repo = context.read<Repo>();
    await runGuarded(context, () async {
      await repo.repost(status.id, status.mid, text);
      if (!mounted) return;
      _replaceStatus(status.copyWith(reposts: status.reposts + 1));
      showHoboToast(context, '已转发');
    });
  }

  Future<void> _toggleFavorite(Status status) async {
    final result = await context.read<Repo>().toggleFavorite(status);
    if (!mounted) return;
    final label = result.favorited ? '已收藏' : '已取消收藏';
    final error = result.syncError;
    showHoboToast(
      context,
      error == null ? label : '$label，微博收藏失败：$error',
      level: error == null ? BannerLevel.info : BannerLevel.warning,
    );
  }

  void _openVideoStatus(Status status) {
    final videos = status.videos.isNotEmpty
        ? status.videos
        : (status.retweeted?.videos ?? const <VideoInfo>[]);
    final playable = [
      for (final video in videos)
        if (video.url.isNotEmpty) video,
    ];
    if (playable.isNotEmpty) {
      openVideos(context, playable, status: status);
    } else {
      openStatus(context, status);
    }
  }

  void _openPhoto(List<LikedPhoto> list, int index) {
    if (index < 0 || index >= list.length) return;
    final pics = <Pic>[
      for (var i = 0; i < list.length; i++)
        list[i].toPic(heroTag: 'liked-photo:${list[i].pid}:$i'),
    ];
    final hasAnyStatus = list.any(
      (photo) => photo.mid.isNotEmpty || photo.status != null,
    );
    openImages(
      context,
      pics: pics,
      index: index,
      sourceCornerRadius: 3,
      statusIds: hasAnyStatus
          ? [for (final photo in list) photo.mid]
          : const <String>[],
      statuses: hasAnyStatus
          ? [for (final photo in list) photo.status]
          : const <Status?>[],
      initialLiked: widget.isSelf,
    );
  }

  void _longPressPhoto(List<LikedPhoto> list, int index) {
    if (index < 0 || index >= list.length) return;
    showImageActions(
      context,
      pics: [for (final photo in list) photo.toPic()],
      index: index,
    );
  }

  // ---- 构建 ----

  List<Status> get _filteredStatuses => _query.trim().isEmpty
      ? _statuses
      : [
          for (final status in _statuses)
            if (matchesLibraryStatus(status, _query)) status,
        ];

  List<Status> get _filteredVideos => _query.trim().isEmpty
      ? _videos
      : [
          for (final status in _videos)
            if (matchesLibraryStatus(status, _query)) status,
        ];

  List<LikedPhoto> get _filteredPhotos => _query.trim().isEmpty
      ? _photos
      : [
          for (final photo in _photos)
            if (matchesLibraryPhoto(photo, _query)) photo,
        ];

  @override
  Widget build(BuildContext context) {
    final loggedIn = context.watch<Repo>().hasSession();
    final blocked = _viewingSelf && !loggedIn;
    final visibleStatuses = _filteredStatuses;
    final visibleVideos = _filteredVideos;
    final visiblePhotos = _filteredPhotos;
    final (cachedCount, matchCount, tabHasMore) = switch (_tab) {
      LikesTab.weibo => (
        _statuses.length,
        visibleStatuses.length,
        _statusesCursor != null && _statusesCursor!.isNotEmpty,
      ),
      LikesTab.video => (
        _videos.length,
        visibleVideos.length,
        _videosCursor != null && _videosCursor!.isNotEmpty,
      ),
      LikesTab.photo => (
        _photos.length,
        visiblePhotos.length,
        _photosCursor != null && _photosCursor!.isNotEmpty,
      ),
    };
    return HoboPage(
      title: _title,
      leading: const HoboBackButton(),
      actions: [
        if (!blocked)
          IconButton(
            onPressed: _toggleSearch,
            tooltip: _searchOpen ? '收起搜索' : '搜索',
            icon: GlyphIcon(
              _searchOpen ? Glyphs.close : Glyphs.search,
              size: 21,
            ),
          ),
        if (!blocked && _tab == LikesTab.video)
          IconButton(
            onPressed: () => setState(() => _videoGrid = !_videoGrid),
            tooltip: _videoGrid ? '切换为列表' : '切换为网格',
            icon: GlyphIcon(
              _videoGrid ? HoboGlyphs.list : HoboGlyphs.grid,
              size: 21,
            ),
          ),
        if (!blocked)
          IconButton(
            onPressed: () => unawaited(_refreshCurrent()),
            tooltip: '刷新',
            icon: const GlyphIcon(HoboGlyphs.refresh, size: 21),
          ),
      ],
      body: blocked
          ? HoboEmpty(
              title: '登录后查看我的赞',
              message: '纯本地模式看不到点赞记录，登录后可查看赞过的微博、视频与图片',
              icon: HoboGlyphs.like,
              action: TextButton(
                onPressed: () => openLogin(context),
                child: const Text('去登录'),
              ),
            )
          : Column(
              children: [
                SizedBox(height: pageTopInset(context)),
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 0, 16, 10),
                  child: HoboCapsule<LikesTab>(
                    value: _tab,
                    onChanged: _selectTab,
                    segments: [
                      for (final tab in LikesTab.values) (tab, tab.label),
                    ],
                  ),
                ),
                if (_searchOpen)
                  LibrarySearchBar(
                    controller: _searchController,
                    query: _query,
                    onQueryChanged: (value) => setState(() => _query = value),
                    cachedCount: cachedCount,
                    matchCount: matchCount,
                    hasMore: tabHasMore,
                    syncing: _syncingTab == _tab,
                    onStartSync: () => unawaited(_startSyncAll(_tab)),
                    onStopSync: _stopSync,
                    hintText: switch (_tab) {
                      LikesTab.weibo => '搜索赞过的微博（发布人 / 博文）',
                      LikesTab.video => '搜索赞过的视频（发布人 / 博文）',
                      LikesTab.photo => '搜索赞过的图片（发布人 / 博文）',
                    },
                  ),
                Expanded(
                  child: IndexedStack(
                    index: _tab.index,
                    children: [
                      _buildStatusesTab(context, visibleStatuses),
                      _buildVideosTab(context, visibleVideos),
                      _buildPhotosTab(context, visiblePhotos),
                    ],
                  ),
                ),
              ],
            ),
    );
  }

  Widget _buildSearchEmpty(BuildContext context, LikesTab tab, bool hasMore) {
    return HoboEmpty(
      title: '没有找到匹配「${_query.trim()}」的记录',
      message: hasMore
          ? '目前仅在已缓存的记录里搜索，点击下方可继续同步更早的点赞记录'
          : '已在全部已同步记录中检索，换个关键词试试',
      icon: Glyphs.search,
      action: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (hasMore && _syncingTab != tab)
            FilledButton(
              onPressed: () => unawaited(_startSyncAll(tab)),
              child: const Text('同步更早记录'),
            ),
          if (hasMore && _syncingTab != tab) const SizedBox(width: 8),
          TextButton(onPressed: _clearSearch, child: const Text('清空搜索')),
        ],
      ),
    );
  }

  Widget _buildStatusesTab(BuildContext context, List<Status> visible) {
    if (_statuses.isEmpty) {
      if (_statusesLoading) {
        return const HoboLoading(label: '正在加载赞过的微博…');
      }
      if (!_statusesStarted) return const SizedBox.shrink();
      return _emptyRefreshable(
        onRefresh: _refreshStatuses,
        title: _statusesError == null ? '还没有赞过的微博' : '赞过的微博没拉到',
        message: _statusesError == null
            ? '在微博里点过赞的动态会出现在这里'
            : '$_statusesError\n下拉或点右上角刷新重试',
        icon: HoboGlyphs.like,
      );
    }
    if (visible.isEmpty && _query.trim().isNotEmpty) {
      return _buildSearchEmpty(
        context,
        LikesTab.weibo,
        _statusesCursor != null && _statusesCursor!.isNotEmpty,
      );
    }
    return HoboRefresh(
      onRefresh: _refreshStatuses,
      topInset: 8,
      child: NotificationListener<ScrollNotification>(
        onNotification: (n) {
          if (n.metrics.axis == Axis.vertical && n.metrics.extentAfter < 600) {
            _scheduleLoadMore(LikesTab.weibo);
          }
          return false;
        },
        child: CustomScrollView(
          physics: const AlwaysScrollableScrollPhysics(
            parent: ClampingScrollPhysics(),
          ),
          slivers: [
            if (_statusesError != null)
              SliverToBoxAdapter(
                child: _errorStrip(
                  context,
                  _statusesError!,
                  onRetry: _statusesCursor != null
                      ? _loadMoreStatuses
                      : _refreshStatuses,
                ),
              ),
            SliverPadding(
              padding: const EdgeInsets.fromLTRB(16, 4, 16, 0),
              sliver: SliverList.separated(
                itemCount: visible.length,
                separatorBuilder: (_, _) => const SizedBox(height: 10),
                itemBuilder: (context, index) =>
                    _buildStatusCard(visible[index]),
              ),
            ),
            SliverToBoxAdapter(
              child: _listFooter(
                context,
                loading: _statusesLoadingMore,
                hasMore: _statusesCursor != null,
                onLoadMore: _loadMoreStatuses,
                endText: _statusesEndText(),
              ),
            ),
            SliverToBoxAdapter(
              child: SizedBox(height: pageBottomInset(context)),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildVideosTab(BuildContext context, List<Status> visible) {
    if (_videos.isEmpty) {
      if (_videosLoading) {
        return const HoboLoading(label: '正在加载赞过的视频…');
      }
      if (!_videosStarted) return const SizedBox.shrink();
      return _emptyRefreshable(
        onRefresh: _refreshVideos,
        title: _videosError != null
            ? '赞过的视频没拉到'
            : (_videosPrivacyRestricted ? '对方隐藏了赞过的视频' : '还没有赞过的视频'),
        message: _videosError != null
            ? '$_videosError\n下拉或点右上角刷新重试'
            : (_videosPrivacyRestricted
                  ? '对方在隐私设置中关闭了点赞展示'
                  : '在微博里点过赞的视频会出现在这里'),
        icon: HoboGlyphs.play,
      );
    }
    if (visible.isEmpty && _query.trim().isNotEmpty) {
      return _buildSearchEmpty(
        context,
        LikesTab.video,
        _videosCursor != null && _videosCursor!.isNotEmpty,
      );
    }
    return HoboRefresh(
      onRefresh: _refreshVideos,
      topInset: 8,
      child: NotificationListener<ScrollNotification>(
        onNotification: (n) {
          if (n.metrics.axis == Axis.vertical && n.metrics.extentAfter < 600) {
            _scheduleLoadMore(LikesTab.video);
          }
          return false;
        },
        child: CustomScrollView(
          physics: const AlwaysScrollableScrollPhysics(
            parent: ClampingScrollPhysics(),
          ),
          slivers: [
            if (_videosError != null)
              SliverToBoxAdapter(
                child: _errorStrip(
                  context,
                  _videosError!,
                  onRetry: _videosCursor != null
                      ? _loadMoreVideos
                      : _refreshVideos,
                ),
              ),
            if (_videoGrid)
              _LikedVideoGrid(
                statuses: visible,
                onPlay: _openVideoStatus,
                onOpenDetail: (status) => openStatus(context, status),
                onLongPress: (status) => showStatusActions(context, status),
              )
            else
              SliverPadding(
                padding: const EdgeInsets.fromLTRB(16, 4, 16, 0),
                sliver: SliverList.separated(
                  itemCount: visible.length,
                  separatorBuilder: (_, _) => const SizedBox(height: 10),
                  itemBuilder: (context, index) =>
                      _buildStatusCard(visible[index]),
                ),
              ),
            SliverToBoxAdapter(
              child: _listFooter(
                context,
                loading: _videosLoadingMore,
                hasMore: _videosCursor != null,
                onLoadMore: _loadMoreVideos,
                endText: _videosEndText(),
              ),
            ),
            SliverToBoxAdapter(
              child: SizedBox(height: pageBottomInset(context)),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildPhotosTab(BuildContext context, List<LikedPhoto> visible) {
    if (_photos.isEmpty) {
      if (_photosLoading) {
        return const HoboLoading(label: '正在加载赞过的图片…');
      }
      if (!_photosStarted) return const SizedBox.shrink();
      return _emptyRefreshable(
        onRefresh: _refreshPhotos,
        title: _photosError == null ? '还没有赞过的图片' : '赞过的图片没拉到',
        message: _photosError == null
            ? '点过赞的微博图片会集中展示在这里'
            : '$_photosError\n下拉或点右上角刷新重试',
        icon: HoboGlyphs.image,
      );
    }
    if (visible.isEmpty && _query.trim().isNotEmpty) {
      return _buildSearchEmpty(
        context,
        LikesTab.photo,
        _photosCursor != null && _photosCursor!.isNotEmpty,
      );
    }
    return HoboRefresh(
      onRefresh: _refreshPhotos,
      topInset: 8,
      child: NotificationListener<ScrollNotification>(
        onNotification: (n) {
          if (n.metrics.axis == Axis.vertical && n.metrics.extentAfter < 600) {
            _scheduleLoadMore(LikesTab.photo);
          }
          return false;
        },
        child: CustomScrollView(
          physics: const AlwaysScrollableScrollPhysics(
            parent: ClampingScrollPhysics(),
          ),
          slivers: [
            if (_photosError != null)
              SliverToBoxAdapter(
                child: _errorStrip(
                  context,
                  _photosError!,
                  onRetry: _photosCursor != null
                      ? _loadMorePhotos
                      : _refreshPhotos,
                ),
              ),
            if (_photosTotal > 0 && _query.trim().isEmpty)
              SliverToBoxAdapter(
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(16, 2, 16, 8),
                  child: Text(
                    '共 $_photosTotal 张',
                    style: AppTextStyle.caption1.of(context).copyWith(
                      color: context.colorScheme.onSurfaceVariant,
                    ),
                  ),
                ),
              ),
            _LikedPhotoGrid(
              photos: visible,
              onOpen: (index) => _openPhoto(visible, index),
              onLongPress: (index) => _longPressPhoto(visible, index),
            ),
            SliverToBoxAdapter(
              child: _listFooter(
                context,
                loading: _photosLoadingMore,
                hasMore: _photosCursor != null,
                onLoadMore: _loadMorePhotos,
                endText: _photosEndText(),
              ),
            ),
            SliverToBoxAdapter(
              child: SizedBox(height: pageBottomInset(context)),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildStatusCard(Status status) {
    return StatusCard(
      key: ValueKey(status.id.isEmpty ? status.mid : status.id),
      status: status,
      onOpen: () => openStatus(context, status),
      onOpenQuoted: (quoted) => openStatus(context, quoted),
      onUser: (user) => openUser(context, user),
      onLink: (url) => handleLink(context, url),
      onImage: (pics, index) => openImages(
        context,
        pics: pics,
        index: index,
        status: status,
      ),
      onLongPressImage: (pics, index) =>
          showImageActions(context, pics: pics, index: index),
      onVideo: (videos, index) => openVideos(context, videos, index: index),
      onLike: () => unawaited(_toggleLike(status)),
      onRepost: () => unawaited(_repost(status)),
      onComment: () => openStatus(context, status),
      onFavorite: () => unawaited(_toggleFavorite(status)),
      onEditHistory: () => openStatusEditHistory(context, status),
      onQuotedEditHistory: (quoted) => openStatusEditHistory(context, quoted),
      onLongPress: () => showStatusActions(context, status),
    );
  }

  Widget _emptyRefreshable({
    required Future<void> Function() onRefresh,
    required String title,
    required String message,
    required Glyph icon,
  }) {
    return HoboRefresh(
      onRefresh: onRefresh,
      topInset: 8,
      child: LayoutBuilder(
        builder: (context, constraints) => SingleChildScrollView(
          physics: const AlwaysScrollableScrollPhysics(
            parent: ClampingScrollPhysics(),
          ),
          padding: const EdgeInsets.fromLTRB(16, 8, 16, 24),
          child: ConstrainedBox(
            constraints: BoxConstraints(
              minHeight: (constraints.maxHeight - 32).clamp(
                0.0,
                double.infinity,
              ),
            ),
            child: HoboEmpty(
              title: title,
              message: message,
              icon: icon,
              action: TextButton(
                onPressed: () => unawaited(onRefresh()),
                child: const Text('重试'),
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _errorStrip(
    BuildContext context,
    String error, {
    required Future<void> Function() onRetry,
  }) {
    final scheme = context.colorScheme;
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 0, 16, 10),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
        decoration: ShapeDecoration(
          color: scheme.errorContainer.withValues(alpha: 0.55),
          shape: AppShape.md,
        ),
        child: Row(
          children: [
            GlyphIcon(HoboGlyphs.info, size: 15, color: scheme.onErrorContainer),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                '加载失败：$error',
                style: AppTextStyle.caption1
                    .of(context)
                    .copyWith(color: scheme.onErrorContainer),
              ),
            ),
            const SizedBox(width: 8),
            GestureDetector(
              onTap: () => unawaited(onRetry()),
              child: Text(
                '重试',
                style: AppTextStyle.caption1.of(context, emphasized: true).copyWith(
                  color: scheme.onErrorContainer,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _listFooter(
    BuildContext context, {
    required bool loading,
    required bool hasMore,
    required Future<void> Function() onLoadMore,
    required String endText,
  }) {
    if (loading) {
      return const Padding(
        padding: EdgeInsets.symmetric(horizontal: 16),
        child: HoboListFooter(loading: true, atEnd: false),
      );
    }
    if (hasMore) {
      return Padding(
        padding: const EdgeInsets.symmetric(vertical: 14),
        child: Center(
          child: HoboBarAction(
            label: '加载更多',
            onPressed: () => unawaited(onLoadMore()),
          ),
        ),
      );
    }
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 18),
      child: Text(
        endText,
        textAlign: TextAlign.center,
        style: AppTextStyle.caption1
            .of(context)
            .copyWith(color: context.colorScheme.onSurfaceVariant),
      ),
    );
  }

  String _statusesEndText() {
    if (_statusesRepeated) {
      return '微博把同一批赞又回了一遍，后面拉不动了';
    }
    final total = _statuses.length;
    if (total == 0) return '没有更多了';
    final skipped = _statusesSkipped == 0
        ? ''
        : '；另有 $_statusesSkipped 条原微博已不可见';
    return '已到最早一条，共 $total 条$skipped';
  }

  String _videosEndText() {
    if (_videosRepeated) {
      return '微博把同一批视频又回了一遍，后面拉不动了';
    }
    final total = _videos.length;
    if (total == 0) return '没有更多了';
    final skipped = _videosSkipped == 0
        ? ''
        : '；另有 $_videosSkipped 条视频已不可见';
    return '已到最早一条，共 $total 个视频$skipped';
  }

  String _photosEndText() {
    if (_photosRepeated) {
      return '微博把同一批图片又回了一遍，后面拉不动了';
    }
    final loaded = _photos.length;
    if (loaded == 0) return '没有更多了';
    return '已全部加载，共 $loaded 张图片';
  }
}

/// 赞过的视频网格：手机双列、平板自动扩展到 3~4 列。
/// 点击封面直接播放视频，点击下方正文进入原微博详情，长按呼出更多操作。
class _LikedVideoGrid extends StatelessWidget {
  const _LikedVideoGrid({
    required this.statuses,
    required this.onPlay,
    required this.onOpenDetail,
    required this.onLongPress,
  });

  final List<Status> statuses;
  final ValueChanged<Status> onPlay;
  final ValueChanged<Status> onOpenDetail;
  final ValueChanged<Status> onLongPress;

  @override
  Widget build(BuildContext context) {
    return SliverLayoutBuilder(
      builder: (context, constraints) {
        final available = constraints.crossAxisExtent - 32;
        final columns = gridColumnsFor(available, minTile: 168, max: 4).clamp(
          2,
          4,
        );
        return SliverPadding(
          padding: const EdgeInsets.fromLTRB(16, 4, 16, 0),
          sliver: SliverGrid.builder(
            gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
              crossAxisCount: columns,
              mainAxisSpacing: 10,
              crossAxisSpacing: 10,
              mainAxisExtent: 224,
            ),
            itemCount: statuses.length,
            itemBuilder: (context, index) {
              final status = statuses[index];
              return _LikedVideoTile(
                key: ValueKey('video:${status.id}'),
                status: status,
                onPlay: () => onPlay(status),
                onOpenDetail: () => onOpenDetail(status),
                onLongPress: () => onLongPress(status),
              );
            },
          ),
        );
      },
    );
  }
}

class _LikedVideoTile extends StatelessWidget {
  const _LikedVideoTile({
    super.key,
    required this.status,
    required this.onPlay,
    required this.onOpenDetail,
    required this.onLongPress,
  });

  final Status status;
  final VoidCallback onPlay;
  final VoidCallback onOpenDetail;
  final VoidCallback onLongPress;

  VideoInfo? get _video => status.video ?? status.retweeted?.video;

  String get _cover {
    final video = _video;
    if (video != null && video.cover.isNotEmpty) return video.cover;
    if (status.pics.isNotEmpty) return status.pics.first.large;
    if (status.retweeted?.pics.isNotEmpty == true) {
      return status.retweeted!.pics.first.large;
    }
    return '';
  }

  String get _caption {
    final text = status.plainText.trim();
    if (text.isNotEmpty) return text;
    final title = _video?.title.trim() ?? '';
    if (title.isNotEmpty) return title;
    return status.retweeted?.plainText.trim() ?? '微博视频';
  }

  @override
  Widget build(BuildContext context) {
    final scheme = context.colorScheme;
    final video = _video;
    final cover = _cover;
    final duration = video?.duration ?? Duration.zero;
    final user = status.user ?? status.retweeted?.user;

    return HoboCard(
      padding: EdgeInsets.zero,
      onPressed: onPlay,
      onLongPress: onLongPress,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          SizedBox(
            height: 126,
            child: Stack(
              fit: StackFit.expand,
              children: [
                if (cover.isNotEmpty)
                  LayoutBuilder(
                    builder: (context, constraints) {
                      final tileWidth = constraints.maxWidth.isFinite
                          ? constraints.maxWidth
                          : 168.0;
                      final decodeWidth =
                          (tileWidth * MediaQuery.devicePixelRatioOf(context))
                              .round()
                              .clamp(160, 1080);
                      return RemoteImage(
                        url: sizedImageUrl(cover, decodeWidth),
                        width: tileWidth,
                        maxCacheWidth: decodeWidth,
                        fit: BoxFit.cover,
                        placeholderColor:
                            context.surfaceLevel.next.next.colorOf(scheme),
                      );
                    },
                  )
                else
                  ColoredBox(
                    color: context.surfaceLevel.next.next.colorOf(scheme),
                  ),
                Center(
                  child: Container(
                    width: 34,
                    height: 34,
                    decoration: const ShapeDecoration(
                      color: Color(0x66000000),
                      shape: AppShape.full,
                    ),
                    child: const Center(
                      child: GlyphIcon(
                        HoboGlyphs.play,
                        size: 18,
                        color: Color(0xFFFFFFFF),
                      ),
                    ),
                  ),
                ),
                if (duration > Duration.zero)
                  Positioned(
                    right: 6,
                    bottom: 6,
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 6,
                        vertical: 2,
                      ),
                      decoration: const ShapeDecoration(
                        color: Color(0x99000000),
                        shape: AppShape.full,
                      ),
                      child: Text(
                        _formatDuration(duration),
                        style: AppTextStyle.caption1.of(context).copyWith(
                          fontSize: 10.5,
                          color: const Color(0xFFFFFFFF),
                        ),
                      ),
                    ),
                  ),
              ],
            ),
          ),
          Expanded(
            child: GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTap: onOpenDetail,
              child: Padding(
                padding: const EdgeInsets.fromLTRB(9, 7, 9, 8),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      _caption,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: AppTextStyle.footnote.of(context).copyWith(
                        fontSize: 12.5,
                        height: 1.35,
                        color: scheme.onSurface,
                      ),
                    ),
                    const Spacer(),
                    Row(
                      children: [
                        if (user != null && user.avatar.isNotEmpty) ...[
                          Avatar(url: user.avatar, size: 16),
                          const SizedBox(width: 5),
                        ],
                        Expanded(
                          child: Text(
                            user?.name ?? '',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: AppTextStyle.caption1.of(context).copyWith(
                              fontSize: 11,
                              color: scheme.onSurfaceVariant,
                            ),
                          ),
                        ),
                        const SizedBox(width: 6),
                        GlyphIcon(
                          status.liked
                              ? HoboGlyphs.like
                              : HoboGlyphs.likeOutline,
                          size: 11,
                          color: status.liked
                              ? scheme.primary
                              : scheme.onSurfaceVariant,
                        ),
                        const SizedBox(width: 3),
                        Text(
                          formatCount(status.attitudes),
                          style: AppTextStyle.caption1.of(context).copyWith(
                            fontSize: 10.5,
                            color: scheme.onSurfaceVariant,
                          ),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// 赞过的图片网格：手机三列，平板按宽度自动扩展到 4~6 列，支持实况图角标与 Hero 过渡。
class _LikedPhotoGrid extends StatelessWidget {
  const _LikedPhotoGrid({
    required this.photos,
    required this.onOpen,
    required this.onLongPress,
  });

  final List<LikedPhoto> photos;
  final ValueChanged<int> onOpen;
  final ValueChanged<int> onLongPress;

  @override
  Widget build(BuildContext context) {
    return SliverLayoutBuilder(
      builder: (context, constraints) {
        final available = constraints.crossAxisExtent - 24;
        final columns = gridColumnsFor(available, minTile: 112, max: 6).clamp(
          3,
          6,
        );
        return SliverPadding(
          padding: const EdgeInsets.fromLTRB(12, 2, 12, 0),
          sliver: SliverGrid.builder(
            gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
              crossAxisCount: columns,
              mainAxisSpacing: 3,
              crossAxisSpacing: 3,
              childAspectRatio: 1,
            ),
            itemCount: photos.length,
            itemBuilder: (context, index) => _LikedPhotoTile(
              photo: photos[index],
              index: index,
              onTap: () => onOpen(index),
              onLongPress: () => onLongPress(index),
            ),
          ),
        );
      },
    );
  }
}

class _LikedPhotoTile extends StatelessWidget {
  const _LikedPhotoTile({
    required this.photo,
    required this.index,
    required this.onTap,
    required this.onLongPress,
  });

  final LikedPhoto photo;
  final int index;
  final VoidCallback onTap;
  final VoidCallback onLongPress;

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, constraints) {
        final tileWidth = constraints.maxWidth.isFinite
            ? constraints.maxWidth
            : (MediaQuery.sizeOf(context).width - 30) / 3;
        final decodeWidth = (tileWidth * MediaQuery.devicePixelRatioOf(context))
            .round()
            .clamp(120, 1080);
        return Semantics(
          container: true,
          button: true,
          label: photo.isLive ? '实况图 ${index + 1}' : '照片 ${index + 1}',
          excludeSemantics: true,
          child: GestureDetector(
            onTap: onTap,
            onLongPress: onLongPress,
            child: ClipRRect(
              borderRadius: BorderRadius.circular(3),
              child: Stack(
                fit: StackFit.expand,
                children: [
                  Hero(
                    tag: 'liked-photo:${photo.pid}:$index',
                    createRectTween: (begin, end) =>
                        RectTween(begin: begin, end: end),
                    child: RemoteImage(
                      url: photo.thumb,
                      width: tileWidth > 0 ? tileWidth : null,
                      maxCacheWidth: decodeWidth,
                      fit: BoxFit.cover,
                      filterQuality: FilterQuality.low,
                      placeholderColor: context.surfaceLevel.next.colorOf(
                        context.colorScheme,
                      ),
                    ),
                  ),
                  if (photo.isLive)
                    Positioned(
                      left: 5,
                      top: 5,
                      child: Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 5,
                          vertical: 2,
                        ),
                        decoration: const ShapeDecoration(
                          color: Color(0x88000000),
                          shape: AppShape.full,
                        ),
                        child: const Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            GlyphIcon(
                              HoboGlyphs.livePhoto,
                              size: 11,
                              color: Color(0xFFFFFFFF),
                            ),
                            SizedBox(width: 2),
                            Text(
                              '实况',
                              style: TextStyle(
                                fontSize: 9.5,
                                fontWeight: FontWeight.w600,
                                color: Color(0xFFFFFFFF),
                                height: 1.1,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                ],
              ),
            ),
          ),
        );
      },
    );
  }
}

String _formatDuration(Duration duration) {
  final totalSeconds = duration.inSeconds;
  if (totalSeconds <= 0) return '';
  final hours = totalSeconds ~/ 3600;
  final minutes = (totalSeconds % 3600) ~/ 60;
  final seconds = totalSeconds % 60;
  final mm = minutes.toString().padLeft(2, '0');
  final ss = seconds.toString().padLeft(2, '0');
  return hours > 0 ? '$hours:$mm:$ss' : '$mm:$ss';
}
