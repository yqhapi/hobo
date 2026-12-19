import 'dart:async';

import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:prism_ui/icons/icons.dart';
import 'package:prism_ui/prism_ui.dart';
import 'package:provider/provider.dart';

import '../../data/font_scale.dart';
import '../../data/models.dart';
import '../../data/repo.dart';
import '../../data/settings.dart';
import '../../data/store.dart';
import '../font_tuning.dart';
import '../routes.dart';
import '../theme.dart' show formatCount;
import '../widgets/capsule.dart';
import '../widgets/comment_tile.dart';
import '../widgets/common.dart';
import '../widgets/copy_dialog.dart';
import '../widgets/glyphs.dart';
import '../widgets/image_actions.dart';
import '../widgets/pager.dart';
import '../widgets/refresh.dart';
import '../widgets/remote_image.dart';
import '../widgets/status_card.dart';
import '../widgets/weibo_text.dart';

/// 微博详情页下方互动栏目：顺序为 转发 — 评论 — 赞，默认停在「评论」。
enum DetailTab {
  reposts('转发'),
  comments('评论'),
  likes('赞');

  const DetailTab(this.label);

  final String label;
}

/// 微博详情：正文 + 可左右滑动切换的「转发 / 评论 / 赞」。
class DetailPage extends StatefulWidget {
  const DetailPage({
    super.key,
    required this.statusId,
    this.mid = '',
    this.status,
    this.initialTab = DetailTab.comments,
  });

  final String statusId;
  final String mid;

  /// 列表里已经有的那一条：先铺出来再回源，平板分栏点开右栏不会是白的。
  final Status? status;

  /// 初始栏目，默认为「评论」。
  final DetailTab initialTab;

  @override
  State<DetailPage> createState() => _DetailPageState();
}

class _DetailPageState extends State<DetailPage>
    with TickerProviderStateMixin {
  late DetailTab _tab = widget.initialTab;
  late final HoboPagerController _pager = HoboPagerController(
    vsync: this,
    initialPage: widget.initialTab.index,
    count: DetailTab.values.length,
  );

  Status? _status;
  bool _loading = true;
  String? _error;

  // ---- 评论 ----
  final List<Comment> _comments = [];
  bool _commentsStarted = false;
  bool _loadingComments = false;
  bool _loadingMoreComments = false;
  bool _commentsEnd = false;
  String? _commentsError;
  String _maxId = '';
  int _maxIdType = 0;
  int _commentPage = 1;

  /// 连续几页没有一条新评论。热门 / 按时间翻页时页与页会重叠，
  /// 一页全重复不代表真到底了，给两页机会再收尾。
  int _dryMore = 0;
  CommentSort _sort = CommentSort.hot;

  /// 评论区请求序号：切排序 / 下拉刷新会开新请求，旧请求晚回来时整包丢掉，
  /// 不能拿「按热度」的结果盖到「按时间」的列表上。
  int _commentsRequest = 0;

  // ---- 转发 ----
  final List<Status> _reposts = [];
  bool _repostsStarted = false;
  bool _loadingReposts = false;
  bool _loadingMoreReposts = false;
  bool _repostsEnd = false;
  bool _repostsNeedLogin = false;
  String? _repostsError;
  int _repostPage = 1;
  int _repostsTotal = 0;
  int _repostsDryMore = 0;
  int _repostsRequest = 0;

  // ---- 赞 ----
  final List<AttitudeItem> _attitudes = [];
  bool _attitudesStarted = false;
  bool _loadingAttitudes = false;
  bool _loadingMoreAttitudes = false;
  bool _attitudesEnd = false;
  bool _attitudesNeedLogin = false;
  String? _attitudesError;
  int _attitudePage = 1;
  int _attitudesTotal = 0;
  int _attitudesDryMore = 0;
  int _attitudesRequest = 0;

  double _swipeDx = 0;
  double _swipeFrom = 0;
  bool _loadMoreQueued = false;

  bool get _disableAnimations =>
      MediaQuery.maybeDisableAnimationsOf(context) ?? false;

  @override
  void initState() {
    super.initState();
    // 有列表带过来的这条就立刻显示，加载态只留给真正什么都没有的时候。
    final prefill = widget.status;
    if (prefill != null) {
      _status = prefill;
      _loading = false;
    }
    WidgetsBinding.instance.addPostFrameCallback((_) => _loadAll());
  }

  @override
  void dispose() {
    _pager.dispose();
    super.dispose();
  }

  Future<void> _loadAll() async {
    await Future.wait([_loadStatus(), _refreshActiveTab()]);
  }

  Future<void> _refreshActiveTab() {
    return switch (_tab) {
      DetailTab.reposts => _loadReposts(),
      DetailTab.comments => _loadComments(),
      DetailTab.likes => _loadAttitudes(),
    };
  }

  void _ensureTabLoaded(DetailTab tab) {
    switch (tab) {
      case DetailTab.reposts:
        if (!_repostsStarted) unawaited(_loadReposts());
      case DetailTab.comments:
        if (!_commentsStarted) unawaited(_loadComments());
      case DetailTab.likes:
        if (!_attitudesStarted) unawaited(_loadAttitudes());
    }
  }

  void _selectTab(DetailTab tab, {bool syncPager = true}) {
    if (tab == _tab) return;
    setState(() => _tab = tab);
    if (syncPager &&
        (!_pager.isAnimating || (_pager.targetPage - tab.index).abs() > 0.01)) {
      _pager.goToPage(
        tab.index,
        velocity: _pager.velocity,
        animate: !_disableAnimations,
      );
    }
    _ensureTabLoaded(tab);
  }

  void _onSwipeStart(DragStartDetails details) {
    _swipeDx = 0;
    _swipeFrom = _pager.page;
    _pager.beginDrag();
  }

  void _onSwipeUpdate(DragUpdateDetails details) {
    final width = MediaQuery.sizeOf(context).width;
    if (width <= 0) return;
    _swipeDx += details.delta.dx;
    _pager.dragTo(
      _swipeFrom - _swipeDx / width,
      velocity: -details.delta.dx * 60 / width,
      animate: !_disableAnimations,
    );
  }

  void _onSwipeEnd(DragEndDetails details) {
    final width = MediaQuery.sizeOf(context).width;
    final velocity = width > 0 ? -(details.primaryVelocity ?? 0) / width : 0.0;
    _swipeDx = 0;
    final landed = _pager.endDrag(velocity, animate: !_disableAnimations);
    final next = DetailTab.values[landed];
    if (next != _tab) {
      HapticFeedback.selectionClick();
      _selectTab(next, syncPager: false);
    }
  }

  void _onSwipeCancel() {
    _swipeDx = 0;
    _pager.endDrag(0, animate: !_disableAnimations);
  }

  bool _onScroll(ScrollNotification notification) {
    if (notification is ScrollUpdateNotification &&
        notification.metrics.axis == Axis.vertical &&
        notification.metrics.pixels > 0 &&
        notification.metrics.extentAfter < 320) {
      _scheduleLoadMore();
    }
    return false;
  }

  void _scheduleLoadMore() {
    if (_loadMoreQueued) return;
    _loadMoreQueued = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _loadMoreQueued = false;
      if (!mounted) return;
      switch (_tab) {
        case DetailTab.reposts:
          if (_reposts.isNotEmpty && !_repostsEnd && !_loadingMoreReposts) {
            unawaited(_loadReposts(more: true));
          }
        case DetailTab.comments:
          if (_comments.isNotEmpty && !_commentsEnd && !_loadingMoreComments) {
            unawaited(_loadComments(more: true));
          }
        case DetailTab.likes:
          if (_attitudes.isNotEmpty &&
              !_attitudesEnd &&
              !_loadingMoreAttitudes) {
            unawaited(_loadAttitudes(more: true));
          }
      }
    });
  }

  Future<void> _loadStatus() async {
    final repo = context.read<Repo>();
    try {
      final status = await repo.detail(widget.statusId, force: true);
      if (!mounted) return;
      if (status != null) context.read<Store>().addStatusHistory(status);
      setState(() {
        _status = status;
        _loading = false;
      });
    } on Object catch (e) {
      if (mounted) {
        setState(() {
          _error = e.toString();
          _loading = false;
        });
      }
    }
  }

  Future<void> _loadComments({bool more = false}) async {
    final repo = context.read<Repo>();
    final status = _status;
    if (more && (_commentsEnd || _loadingMoreComments)) return;
    final sort = _sort;
    final request = ++_commentsRequest;
    setState(() {
      _commentsStarted = true;
      if (more) {
        _loadingMoreComments = true;
      } else {
        _loadingComments = true;
        _loadingMoreComments = false;
        _commentsError = null;
        _commentsEnd = false;
      }
    });
    try {
      final prevMaxId = _maxId;
      final page = await repo.comments(
        widget.statusId,
        mid: status?.mid ?? widget.mid,
        uid: status?.user?.id ?? '',
        sort: sort,
        maxId: more && prevMaxId.isNotEmpty ? prevMaxId : null,
        maxIdType: _maxIdType,
        page: more && sort == CommentSort.time && prevMaxId.isEmpty
            ? _commentPage + 1
            : 1,
      );
      if (!mounted || request != _commentsRequest) return;
      var added = page.items.length;
      setState(() {
        if (more) {
          added = appendUnique(_comments, page.items, (comment) => comment.id);
          _dryMore = added == 0 ? _dryMore + 1 : 0;
          if (sort == CommentSort.time) {
            final ordered = sortCommentsByTime(_comments);
            _comments
              ..clear()
              ..addAll(ordered);
          }
        } else {
          _dryMore = 0;
          // 整表换了（切排序 / 发完评论重拉），预览缓存跟着一起清，
          // 否则同一批评论再回来时不会补拉楼中楼。
          _previewFilled.clear();
          _comments
            ..clear()
            ..addAll(
              sort == CommentSort.time
                  ? sortCommentsByTime(page.items)
                  : page.items,
            );
        }
        final usesCursor =
            sort == CommentSort.hot ||
            page.maxId.isNotEmpty ||
            (page.nextPage == 0 && (!more || prevMaxId.isNotEmpty));
        if (usesCursor) {
          final nextMax = page.maxId;
          // 游标不往前走就是到底了；一页全是拿过的（翻页重叠）再给一页机会。
          _commentsEnd =
              _commentsEnd ||
              page.items.isEmpty ||
              nextMax.isEmpty ||
              (more && nextMax == prevMaxId) ||
              _dryMore >= 2;
          _maxId = nextMax.isEmpty ? (more ? prevMaxId : '') : nextMax;
          _maxIdType = page.maxIdType;
        } else {
          _maxId = '';
          _commentPage = more ? _commentPage + 1 : 1;
          _commentsEnd =
              page.nextPage == 0 || page.items.isEmpty || _dryMore >= 2;
        }
      });
      // 这一页里「有回复数、但列表没带楼中楼预览」的评论，补一次预览：
      // 热门榜与按时间流都会有部分评论未内联前几条，补上后卡片 / 融合两种样式都能直接看到。
      unawaited(_fillReplyPreviews(page.items, request));
    } on Object catch (e) {
      if (!mounted || request != _commentsRequest) return;
      if (!more) setState(() => _commentsError = e.toString());
    } finally {
      if (mounted && request == _commentsRequest) {
        setState(() {
          _loadingComments = false;
          _loadingMoreComments = false;
        });
      }
    }
  }

  Future<void> _loadReposts({bool more = false}) async {
    final repo = context.read<Repo>();
    if (more && (_repostsEnd || _loadingMoreReposts)) return;
    final request = ++_repostsRequest;
    final targetPage = more ? _repostPage + 1 : 1;
    setState(() {
      _repostsStarted = true;
      if (more) {
        _loadingMoreReposts = true;
      } else {
        _loadingReposts = true;
        _loadingMoreReposts = false;
        _repostsError = null;
        _repostsNeedLogin = false;
        _repostsEnd = false;
      }
    });
    try {
      final result = await repo.statusReposts(
        widget.statusId,
        page: targetPage,
        force: !more,
      );
      if (!mounted || request != _repostsRequest) return;
      setState(() {
        if (result.total > 0) _repostsTotal = result.total;
        if (more) {
          final added = appendUnique(
            _reposts,
            result.items,
            (s) => s.id.isNotEmpty ? s.id : s.mid,
          );
          _repostsDryMore = added == 0 ? _repostsDryMore + 1 : 0;
          _repostPage = targetPage;
        } else {
          _repostsDryMore = 0;
          _repostPage = 1;
          _repostsNeedLogin = result.requiresLogin;
          _reposts
            ..clear()
            ..addAll(result.items);
        }
        _repostsEnd =
            result.requiresLogin ||
            result.items.isEmpty ||
            result.nextPage == 0 ||
            _repostsDryMore >= 2;
      });
    } on Object catch (e) {
      if (!mounted || request != _repostsRequest) return;
      if (!more) setState(() => _repostsError = e.toString());
    } finally {
      if (mounted && request == _repostsRequest) {
        setState(() {
          _loadingReposts = false;
          _loadingMoreReposts = false;
        });
      }
    }
  }

  Future<void> _loadAttitudes({bool more = false}) async {
    final repo = context.read<Repo>();
    if (more && (_attitudesEnd || _loadingMoreAttitudes)) return;
    final request = ++_attitudesRequest;
    final targetPage = more ? _attitudePage + 1 : 1;
    setState(() {
      _attitudesStarted = true;
      if (more) {
        _loadingMoreAttitudes = true;
      } else {
        _loadingAttitudes = true;
        _loadingMoreAttitudes = false;
        _attitudesError = null;
        _attitudesNeedLogin = false;
        _attitudesEnd = false;
      }
    });
    try {
      final result = await repo.statusAttitudes(
        widget.statusId,
        page: targetPage,
        force: !more,
      );
      if (!mounted || request != _attitudesRequest) return;
      setState(() {
        if (result.total > 0) _attitudesTotal = result.total;
        if (more) {
          final added = appendUnique(
            _attitudes,
            result.items,
            (item) => item.user.id.isNotEmpty ? item.user.id : item.id,
          );
          _attitudesDryMore = added == 0 ? _attitudesDryMore + 1 : 0;
          _attitudePage = targetPage;
        } else {
          _attitudesDryMore = 0;
          _attitudePage = 1;
          _attitudesNeedLogin = result.requiresLogin;
          _attitudes
            ..clear()
            ..addAll(result.items);
        }
        _attitudesEnd =
            result.requiresLogin ||
            result.items.isEmpty ||
            result.nextPage == 0 ||
            _attitudesDryMore >= 2;
      });
    } on Object catch (e) {
      if (!mounted || request != _attitudesRequest) return;
      if (!more) setState(() => _attitudesError = e.toString());
    } finally {
      if (mounted && request == _attitudesRequest) {
        setState(() {
          _loadingAttitudes = false;
          _loadingMoreAttitudes = false;
        });
      }
    }
  }

  Future<void> _loginAndReload() async {
    final repo = context.read<Repo>();
    await openLogin(context);
    if (!mounted) return;
    if (repo.hasSession()) {
      unawaited(_refreshActiveTab());
    }
  }

  /// 这一页里还没带楼中楼预览的评论（`回复数 > 0` 且 `replies` 为空），
  /// 逐条补一次首屏回复；一次最多补 [maxPreviewFills] 条，别把评论列表打成爬虫。
  static const maxPreviewFills = 6;
  final Set<String> _previewFilled = {};

  Future<void> _fillReplyPreviews(List<Comment> page, int request) async {
    final repo = context.read<Repo>();
    final authorUid = _status?.user?.id ?? '';
    final targets = <Comment>[];
    for (final comment in page) {
      if (targets.length >= maxPreviewFills) break;
      if (comment.replyCount <= 0 || comment.replies.isNotEmpty) continue;
      if (comment.id.isEmpty || _previewFilled.contains(comment.id)) continue;
      _previewFilled.add(comment.id);
      targets.add(comment);
    }
    if (targets.isEmpty) return;
    var dirty = false;
    for (final target in targets) {
      if (!mounted || request != _commentsRequest) return;
      try {
        final replies = await repo.commentReplies(target.id, uid: authorUid);
        if (!mounted || request != _commentsRequest) return;
        final preview = replies.items.take(3).toList();
        if (preview.isEmpty) continue;
        final index = _comments.indexWhere((c) => c.id == target.id);
        if (index < 0) continue;
        final current = _comments[index];
        final nextTotal = replies.nextPage > current.replyCount
            ? replies.nextPage
            : current.replyCount;
        _comments[index] = current.copyWith(
          replies: preview,
          replyCount: nextTotal,
        );
        dirty = true;
      } on Object {
        // 单条预览失败不影响其它评论，也不弹提示：点进楼中楼还能看全。
      }
    }
    if (dirty && mounted && request == _commentsRequest) setState(() {});
  }

  void _switchSort(CommentSort sort) {
    if (sort == _sort) return;
    setState(() {
      _sort = sort;
      _comments.clear();
      _maxId = '';
      _maxIdType = 0;
      _commentPage = 1;
      _dryMore = 0;
      _commentsEnd = false;
    });
    _loadComments();
  }

  Future<void> _toggleLike() async {
    final status = _status;
    if (status == null) return;
    final repo = context.read<Repo>();
    if (repo.likeBlocked) {
      showHoboToast(context, '点赞太频繁，稍后再试', level: BannerLevel.warning);
      return;
    }
    final next = !status.liked;
    setState(() {
      _status = status.copyWith(
        liked: next,
        attitudes: (status.attitudes + (next ? 1 : -1)).clamp(0, 1 << 30),
      );
    });
    try {
      await repo.like(status.id, liked: status.liked);
      if (mounted && _attitudesStarted) {
        unawaited(_loadAttitudes());
      }
    } on Object catch (e) {
      if (!mounted) return;
      setState(() => _status = status);
      showHoboToast(
        context,
        e.toString(),
        level: repo.likeBlocked ? BannerLevel.warning : BannerLevel.error,
      );
    }
  }

  Future<void> _toggleFavorite() async {
    final status = _status;
    if (status == null) return;
    final repo = context.read<Repo>();
    // 本机先落，界面立刻有反馈；登录态下再写微博收藏夹，失败只提示不回滚。
    final result = await repo.toggleFavorite(status);
    if (!mounted) return;
    setState(() => _status = status.copyWith(favorited: result.favorited));
    final label = result.favorited ? '已收藏' : '已取消收藏';
    final error = result.syncError;
    showHoboToast(
      context,
      error == null ? label : '$label，微博收藏失败：$error',
      level: error == null ? BannerLevel.info : BannerLevel.warning,
    );
  }

  Future<void> _comment() async {
    final status = _status;
    if (status == null) return;
    final text = await showHoboInputDialog(
      context,
      title: '评论',
      hint: '说点什么…',
      multiline: true,
      confirmText: '发送',
    );
    if (text == null || text.isEmpty || !mounted) return;
    final repo = context.read<Repo>();
    await runGuarded(context, () async {
      await repo.comment(status.id, status.mid, text);
      if (!mounted) return;
      showHoboToast(context, '评论已发送');
      _loadComments();
    });
  }

  Future<void> _reply(Comment comment) async {
    final status = _status;
    if (status == null) return;
    final text = await showHoboInputDialog(
      context,
      title: '回复 @${comment.user?.name ?? ''}',
      hint: '回复…',
      multiline: true,
      confirmText: '发送',
    );
    if (text == null || text.isEmpty || !mounted) return;
    final repo = context.read<Repo>();
    await runGuarded(context, () async {
      await repo.replyComment(status.id, status.mid, comment.id, text);
      if (!mounted) return;
      showHoboToast(context, '回复已发送');
      _loadComments();
    });
  }

  Future<void> _repost() async {
    final status = _status;
    if (status == null) return;
    final text = await showHoboInputDialog(
      context,
      title: '转发',
      initial: '',
      hint: '说点什么（可留空）',
      multiline: true,
      confirmText: '转发',
    );
    if (text == null || !mounted) return;
    final repo = context.read<Repo>();
    await runGuarded(context, () async {
      await repo.repost(status.id, status.mid, text);
      if (!mounted) return;
      showHoboToast(context, '已转发');
      unawaited(_loadStatus());
      if (_repostsStarted) unawaited(_loadReposts());
    });
  }

  String _tabLabel(DetailTab tab, Status status) {
    final count = switch (tab) {
      DetailTab.reposts =>
        status.reposts > 0 ? status.reposts : _repostsTotal,
      DetailTab.comments => status.comments,
      DetailTab.likes =>
        status.attitudes > 0 ? status.attitudes : _attitudesTotal,
    };
    return count > 0 ? '${tab.label} ${formatCount(count)}' : tab.label;
  }

  @override
  Widget build(BuildContext context) {
    final status = _status;
    return HoboPage(
      title: '微博',
      leading: const HoboBackButton(),
      actions: [
        if (status != null)
          IconButton(
            onPressed: () => showStatusActions(context, status),
            tooltip: '更多',
            icon: const GlyphIcon(HoboGlyphs.more, size: 22),
          ),
      ],
      body: _buildBody(status),
    );
  }

  Widget _buildBody(Status? status) {
    if (_loading && status == null) {
      return const HoboLoading(label: '正在加载…');
    }
    if (status == null) {
      return HoboEmpty(
        title: _error ?? '微博不见了',
        message: '可能已经被删除或仅自己可见',
        action: TextButton(
          onPressed: _loadStatus,
          child: const Text('重试'),
        ),
      );
    }
    final padding = EdgeInsets.fromLTRB(16, pageTopInset(context), 16, 24);
    final (:commentStyle, :commentSpacing) = context.select<
      Settings,
      ({CommentStyle commentStyle, double commentSpacing})
    >((s) => (commentStyle: s.commentStyle, commentSpacing: s.commentSpacing));

    final headerWidgets = <Widget>[
      StatusCard(
        status: status,
        detail: true,
        onOpen: null,
        onOpenQuoted: (quoted) => openStatus(context, quoted),
        onUser: (user) => openUser(context, user),
        onImage: (pics, index) =>
            openImages(context, pics: pics, index: index, status: status),
        onLongPressImage: (pics, index) =>
            showImageActions(context, pics: pics, index: index),
        onVideo: (videos, index) => openVideos(context, videos, index: index),
        // 长按正文直接进复制面板；卡片「更多」里也是同一个入口。
        onLongPress: () => showHoboCopyDialog(context, statusCopyText(status)),
        onLink: (url) => handleLink(context, url),
        onLike: _toggleLike,
        onComment: _comment,
        onRepost: _repost,
        onFavorite: _toggleFavorite,
        onMore: () => showStatusActions(context, status),
        onEditHistory: () => openStatusEditHistory(context, status),
        onQuotedEditHistory: (quoted) => openStatusEditHistory(context, quoted),
      ),
      if (status.isEdited) ...[
        const SizedBox(height: 10),
        HoboCard(
          onPressed: () => openStatusEditHistory(context, status),
          child: Row(
            children: [
              GlyphIcon(
                HoboGlyphs.edit,
                size: 18,
                color: context.colorScheme.primary,
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Text.rich(
                  TextSpan(
                    children: [
                      TextSpan(
                        text: status.editCount > 0
                            ? '已编辑 ${status.editCount} 次'
                            : '已编辑',
                        style: AppTextStyle.footnote.of(context).copyWith(
                          fontSize: 13.5,
                          color: context.colorScheme.onSurface,
                        ),
                      ),
                      TextSpan(
                        text: ' · 查看编辑历史',
                        style: AppTextStyle.footnote.of(context).copyWith(
                          fontSize: 13.5,
                          fontWeight: FontWeight.w500,
                          color: context.colorScheme.primary,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
              GlyphIcon(
                Glyphs.chevronForward,
                size: 18,
                color: context.colorScheme.onSurfaceVariant,
              ),
            ],
          ),
        ),
      ],
      if (status.isVote && status.voteId != null) ...[
        const SizedBox(height: 10),
        HoboCard(
          onPressed: () => openVote(context, status.voteId!, status: status),
          child: Row(
            children: [
              GlyphIcon(
                HoboGlyphs.vote,
                size: 20,
                color: context.colorScheme.primary,
              ),
              const SizedBox(width: 10),
              const Expanded(child: Text('参与投票')),
              GlyphIcon(
                Glyphs.chevronForward,
                size: 18,
                color: context.colorScheme.onSurfaceVariant,
              ),
            ],
          ),
        ),
      ],
      const SizedBox(height: 16),
      HoboCapsule<DetailTab>(
        segments: [
          for (final tab in DetailTab.values) (tab, _tabLabel(tab, status)),
        ],
        value: _tab,
        onChanged: _selectTab,
        pageController: _pager,
        height: 38,
        scrollable: true,
        expand: true,
        minSegmentWidth: 56,
        segmentHorizontalPadding: 14,
      ),
      if (_tab == DetailTab.comments) ...[
        const SizedBox(height: 6),
        Row(
          children: [
            const Spacer(),
            // 官方评论区那样：右侧一个「按热度 / 按时间」的切换。
            GestureDetector(
              onTap: () => _switchSort(
                _sort == CommentSort.hot ? CommentSort.time : CommentSort.hot,
              ),
              behavior: HitTestBehavior.opaque,
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 4),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      _sort == CommentSort.hot ? '按热度' : '按时间',
                      style: AppTextStyle.footnote.of(context).copyWith(
                        fontSize: 13,
                        color: context.colorScheme.onSurfaceVariant,
                      ),
                    ),
                    const SizedBox(width: 4),
                    GlyphIcon(
                      Glyphs.sort,
                      size: 16,
                      color: context.colorScheme.onSurfaceVariant,
                    ),
                  ],
                ),
              ),
            ),
          ],
        ),
      ] else
        const SizedBox(height: 10),
    ];

    final contentSlivers = switch (_tab) {
      DetailTab.reposts => _repostSlivers(
        status,
        padding.left,
        commentSpacing,
      ),
      DetailTab.comments => _commentSlivers(
        status,
        padding.left,
        commentStyle,
        commentSpacing,
      ),
      DetailTab.likes => _attitudeSlivers(status, padding.left),
    };

    return HoboRefresh(
      onRefresh: _loadAll,
      topInset: padding.top,
      child: GestureDetector(
        behavior: HitTestBehavior.translucent,
        onHorizontalDragStart: _onSwipeStart,
        onHorizontalDragUpdate: _onSwipeUpdate,
        onHorizontalDragEnd: _onSwipeEnd,
        onHorizontalDragCancel: _onSwipeCancel,
        child: NotificationListener<ScrollNotification>(
          onNotification: _onScroll,
          child: CustomScrollView(
            physics: const AlwaysScrollableScrollPhysics(
              parent: ClampingScrollPhysics(),
            ),
            slivers: [
              SliverPadding(
                padding: EdgeInsets.fromLTRB(
                  padding.left,
                  padding.top,
                  padding.right,
                  0,
                ),
                sliver: SliverList(
                  delegate: SliverChildListDelegate(headerWidgets),
                ),
              ),
              for (final sliver in contentSlivers)
                _DetailSliverSlide(
                  pager: _pager,
                  index: _tab.index,
                  enabled: !_disableAnimations,
                  sliver: sliver,
                ),
              SliverToBoxAdapter(
                child: SizedBox(
                  height:
                      padding.bottom + 8 + MediaQuery.paddingOf(context).bottom,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  List<Widget> _commentSlivers(
    Status status,
    double horizontalPadding,
    CommentStyle commentStyle,
    double commentSpacing,
  ) {
    if (_loadingComments && _comments.isEmpty) {
      return const [
        SliverToBoxAdapter(
          child: Padding(
            padding: EdgeInsets.symmetric(vertical: 28),
            child: Center(child: ActivityIndicator(size: 22)),
          ),
        ),
      ];
    }
    if (_comments.isEmpty) {
      return [
        SliverToBoxAdapter(
          child: _TabEmptyPrompt(
            message: _commentsError ?? '还没有评论',
            actionLabel: _commentsError != null ? '重试' : null,
            onAction: _commentsError != null ? _loadComments : null,
          ),
        ),
      ];
    }
    return [
      SliverPadding(
        padding: EdgeInsets.symmetric(horizontal: horizontalPadding),
        sliver: SliverList.builder(
          itemCount: _comments.length,
          itemBuilder: (context, i) {
            final comment = _comments[i];
            return CommentTile(
              key: ValueKey(comment.id.isEmpty ? 'c$i' : comment.id),
              comment: comment,
              floor: i + 1,
              authorId: status.user?.id ?? '',
              style: commentStyle,
              spacing: commentSpacing,
              onReply: () => _reply(comment),
              onLike: () => _likeComment(comment),
              onUser: (user) => openUser(context, user),
              onLink: (url) => handleLink(context, url),
              onOpenImage: (pics, index) =>
                  openImages(context, pics: pics, index: index),
              onLongPressImage: (pics, index) =>
                  showImageActions(context, pics: pics, index: index),
              // 长按一条评论取文字，点按仍是点赞 / 回复那一排。
              onLongPress: () => showCommentActions(
                context,
                comment,
                onReply: () => _reply(comment),
              ),
              // 「查看全部 N 条回复」展开这一层的全部回复。
              onOpenReplies: () => openReplies(
                context,
                statusId: status.id,
                mid: status.mid,
                comment: comment,
                authorId: status.user?.id ?? '',
              ),
            );
          },
        ),
      ),
      SliverToBoxAdapter(
        child: _TabFooter(
          atEnd: _commentsEnd,
          loading: _loadingMoreComments,
          endLabel: '没有更多评论了',
          moreLabel: '加载更多评论',
          onLoadMore: () => _loadComments(more: true),
        ),
      ),
    ];
  }

  List<Widget> _repostSlivers(
    Status status,
    double horizontalPadding,
    double spacing,
  ) {
    if (_loadingReposts && _reposts.isEmpty) {
      return const [
        SliverToBoxAdapter(
          child: Padding(
            padding: EdgeInsets.symmetric(vertical: 28),
            child: Center(child: ActivityIndicator(size: 22)),
          ),
        ),
      ];
    }
    if (_reposts.isEmpty) {
      if (_repostsNeedLogin) {
        return [
          SliverToBoxAdapter(
            child: _TabEmptyPrompt(
              message: '登录微博后可查看转发列表',
              actionLabel: '去登录',
              onAction: _loginAndReload,
            ),
          ),
        ];
      }
      return [
        SliverToBoxAdapter(
          child: _TabEmptyPrompt(
            message: _repostsError ?? '还没有转发',
            actionLabel: _repostsError != null ? '重试' : null,
            onAction: _repostsError != null ? _loadReposts : null,
          ),
        ),
      ];
    }
    final authorId = status.user?.id ?? '';
    return [
      SliverPadding(
        padding: EdgeInsets.symmetric(horizontal: horizontalPadding),
        sliver: SliverList.builder(
          itemCount: _reposts.length,
          itemBuilder: (context, i) {
            final repost = _reposts[i];
            return _RepostTile(
              key: ValueKey(repost.id.isEmpty ? 'r$i' : repost.id),
              repost: repost,
              authorId: authorId,
              spacing: spacing,
              onOpen: () => openStatus(context, repost),
              onUser: (user) => openUser(context, user),
              onLink: (url) => handleLink(context, url),
              onLongPress: () =>
                  showHoboCopyDialog(context, statusCopyText(repost)),
            );
          },
        ),
      ),
      SliverToBoxAdapter(
        child: _TabFooter(
          atEnd: _repostsEnd,
          loading: _loadingMoreReposts,
          endLabel: '没有更多转发了',
          moreLabel: '加载更多转发',
          onLoadMore: () => _loadReposts(more: true),
        ),
      ),
    ];
  }

  List<Widget> _attitudeSlivers(Status status, double horizontalPadding) {
    if (_loadingAttitudes && _attitudes.isEmpty) {
      return const [
        SliverToBoxAdapter(
          child: Padding(
            padding: EdgeInsets.symmetric(vertical: 28),
            child: Center(child: ActivityIndicator(size: 22)),
          ),
        ),
      ];
    }
    if (_attitudes.isEmpty) {
      if (_attitudesNeedLogin) {
        return [
          SliverToBoxAdapter(
            child: _TabEmptyPrompt(
              message: '登录微博后可查看点赞人员',
              actionLabel: '去登录',
              onAction: _loginAndReload,
            ),
          ),
        ];
      }
      return [
        SliverToBoxAdapter(
          child: _TabEmptyPrompt(
            message: _attitudesError ?? '还没有人赞过',
            actionLabel: _attitudesError != null ? '重试' : null,
            onAction: _attitudesError != null ? _loadAttitudes : null,
          ),
        ),
      ];
    }
    final authorId = status.user?.id ?? '';
    return [
      SliverPadding(
        padding: EdgeInsets.symmetric(horizontal: horizontalPadding),
        sliver: SliverList.builder(
          itemCount: _attitudes.length,
          itemBuilder: (context, i) {
            final item = _attitudes[i];
            return _AttitudeTile(
              key: ValueKey(item.user.id.isEmpty ? 'a$i' : item.user.id),
              item: item,
              isAuthor: authorId.isNotEmpty && item.user.id == authorId,
              onUser: () => openUser(context, item.user),
            );
          },
        ),
      ),
      SliverToBoxAdapter(
        child: _TabFooter(
          atEnd: _attitudesEnd,
          loading: _loadingMoreAttitudes,
          endLabel: '没有更多点赞了',
          moreLabel: '加载更多赞',
          onLoadMore: () => _loadAttitudes(more: true),
        ),
      ),
    ];
  }

  Future<void> _likeComment(Comment comment) async {
    final repo = context.read<Repo>();
    final index = _comments.indexWhere((c) => c.id == comment.id);
    if (index < 0) return;
    final next = !comment.liked;
    setState(() {
      _comments[index] = comment.copyWith(
        liked: next,
        likes: comment.likes + (next ? 1 : -1),
      );
    });
    try {
      await repo.likeComment(comment.id, liked: comment.liked);
    } on Object catch (e) {
      if (!mounted) return;
      setState(() => _comments[index] = comment);
      showHoboToast(context, e.toString(), level: BannerLevel.error);
    }
  }
}

class _TabEmptyPrompt extends StatelessWidget {
  const _TabEmptyPrompt({
    required this.message,
    this.actionLabel,
    this.onAction,
  });

  final String message;
  final String? actionLabel;
  final VoidCallback? onAction;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 32, horizontal: 24),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(
            message,
            textAlign: TextAlign.center,
            style: AppTextStyle.footnote.of(context).copyWith(
              color: context.colorScheme.onSurfaceVariant,
            ),
          ),
          if (actionLabel != null && onAction != null) ...[
            const SizedBox(height: 8),
            TextButton(onPressed: onAction, child: Text(actionLabel!)),
          ],
        ],
      ),
    );
  }
}

class _TabFooter extends StatelessWidget {
  const _TabFooter({
    required this.atEnd,
    required this.loading,
    required this.endLabel,
    required this.moreLabel,
    required this.onLoadMore,
  });

  final bool atEnd;
  final bool loading;
  final String endLabel;
  final String moreLabel;
  final VoidCallback onLoadMore;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 6),
      child: Center(
        child: atEnd
            ? Text(
                endLabel,
                style: AppTextStyle.caption1.of(context).copyWith(
                  color: context.colorScheme.onSurfaceVariant,
                ),
              )
            : TextButton(
                onPressed: loading ? null : onLoadMore,
                child: loading
                    ? const ActivityIndicator(size: 16)
                    : Text(moreLabel),
              ),
      ),
    );
  }
}

class _AuthorChip extends StatelessWidget {
  const _AuthorChip();

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 1.5),
      decoration: ShapeDecoration(
        color: context.colorScheme.primary.withValues(alpha: 0.14),
        shape: AppShape.xs,
      ),
      child: Text(
        '博主',
        style: AppTextStyle.caption2.of(context).copyWith(
          fontSize: 9.5,
          height: 1.1,
          fontWeight: FontWeight.w600,
          color: context.colorScheme.primary,
        ),
      ),
    );
  }
}

/// 详情页「转发」栏里的单条转发记录。
class _RepostTile extends StatelessWidget {
  const _RepostTile({
    super.key,
    required this.repost,
    required this.authorId,
    required this.spacing,
    required this.onOpen,
    required this.onUser,
    required this.onLink,
    required this.onLongPress,
  });

  final Status repost;
  final String authorId;
  final double spacing;
  final VoidCallback onOpen;
  final ValueChanged<User> onUser;
  final ValueChanged<String> onLink;
  final VoidCallback onLongPress;

  String _metaLine() {
    final time = formatWeiboTime(repost.createdAt);
    final parts = <String>[
      if (time.isNotEmpty) time,
      if (repost.source.isNotEmpty) repost.source,
      if (repost.region.isNotEmpty) repost.region,
    ];
    return parts.join(' · ');
  }

  @override
  Widget build(BuildContext context) {
    final scheme = context.colorScheme;
    final user = repost.user;
    final isAuthor = authorId.isNotEmpty && user?.id == authorId;
    final meta = _metaLine();
    final hasCounts =
        repost.reposts > 0 || repost.comments > 0 || repost.attitudes > 0;
    final textHtml = repost.textHtml.trim();
    final isPlainDefault = repost.plainText.trim() == '转发微博';

    return Padding(
      padding: EdgeInsets.only(bottom: 10 * spacing),
      child: HoboCard(
        padding: EdgeInsets.fromLTRB(
          14,
          12 * spacing,
          14,
          10 * spacing,
        ),
        onPressed: onOpen,
        onLongPress: onLongPress,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                GestureDetector(
                  onTap: user == null ? null : () => onUser(user),
                  child: Avatar(url: user?.avatar ?? '', size: 36),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      GestureDetector(
                        onTap: user == null ? null : () => onUser(user),
                        behavior: HitTestBehavior.opaque,
                        child: Row(
                          children: [
                            Flexible(
                              child: Text(
                                user?.name.isNotEmpty == true
                                    ? user!.name
                                    : '微博用户',
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: context.tuneText(
                                  AppTextStyle.subheadline,
                                  FontCategory.author,
                                  emphasized: true,
                                  fontSize: 15,
                                  color: scheme.onSurface,
                                ),
                              ),
                            ),
                            if (user?.verified ?? false) ...[
                              const SizedBox(width: 4),
                              const VerifiedBadge(),
                            ],
                            if (user != null &&
                                user.membership != Membership.none) ...[
                              const SizedBox(width: 4),
                              MemberBadge(
                                svip: user.membership == Membership.svip,
                              ),
                            ],
                            if (isAuthor) ...[
                              const SizedBox(width: 5),
                              const _AuthorChip(),
                            ],
                          ],
                        ),
                      ),
                      if (meta.isNotEmpty) ...[
                        const SizedBox(height: 2),
                        Text(
                          meta,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: AppTextStyle.caption1.of(context).copyWith(
                            fontSize: 11.5,
                            color: scheme.onSurfaceVariant,
                          ),
                        ),
                      ],
                    ],
                  ),
                ),
              ],
            ),
            SizedBox(height: 8 * spacing),
            if (textHtml.isEmpty || isPlainDefault)
              Text(
                '转发微博',
                style: context.tuneText(
                  AppTextStyle.subheadline,
                  FontCategory.comment,
                  fontSize: 14.5,
                  height: 1.4,
                  color: scheme.onSurfaceVariant,
                ),
              )
            else
              WeiboText(
                html: textHtml,
                onLink: onLink,
                style: context.tuneText(
                  AppTextStyle.subheadline,
                  FontCategory.comment,
                  fontSize: 15,
                  height: 1.45,
                  color: scheme.onSurface,
                ),
              ),
            if (hasCounts) ...[
              SizedBox(height: 6 * spacing),
              Text(
                [
                  if (repost.reposts > 0) '转发 ${formatCount(repost.reposts)}',
                  if (repost.comments > 0) '评论 ${formatCount(repost.comments)}',
                  if (repost.attitudes > 0)
                    '赞 ${formatCount(repost.attitudes)}',
                ].join(' · '),
                style: AppTextStyle.caption1.of(context).copyWith(
                  fontSize: 11.5,
                  color: scheme.onSurfaceVariant,
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }
}

/// 详情页「赞」栏里的单条点赞用户卡片。
class _AttitudeTile extends StatelessWidget {
  const _AttitudeTile({
    super.key,
    required this.item,
    required this.isAuthor,
    required this.onUser,
  });

  final AttitudeItem item;
  final bool isAuthor;
  final VoidCallback onUser;

  String _subtitle() {
    if (item.user.description.isNotEmpty) return item.user.description;
    final time = formatWeiboTime(item.createdAt);
    return [
      if (time.isNotEmpty) time,
      if (item.source.isNotEmpty) item.source,
    ].join(' · ');
  }

  String _stats() {
    final parts = <String>[
      if (item.user.followers > 0) '${formatCount(item.user.followers)} 粉丝',
      if (item.user.statuses > 0) '${formatCount(item.user.statuses)} 微博',
    ];
    return parts.join(' · ');
  }

  @override
  Widget build(BuildContext context) {
    final scheme = context.colorScheme;
    final user = item.user;
    final subtitle = _subtitle();
    final stats = _stats();
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: HoboCard(
        onPressed: onUser,
        padding: const EdgeInsets.all(12),
        child: Row(
          children: [
            Avatar(url: user.avatar, size: 42),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Row(
                    children: [
                      Flexible(
                        child: Text(
                          user.name.isNotEmpty ? user.name : '微博用户',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: context.tuneText(
                            AppTextStyle.subheadline,
                            FontCategory.author,
                            emphasized: true,
                            fontSize: 15,
                            color: scheme.onSurface,
                          ),
                        ),
                      ),
                      if (user.verified) ...[
                        const SizedBox(width: 4),
                        const VerifiedBadge(),
                      ],
                      if (user.membership != Membership.none) ...[
                        const SizedBox(width: 4),
                        MemberBadge(svip: user.membership == Membership.svip),
                      ],
                      if (isAuthor) ...[
                        const SizedBox(width: 5),
                        const _AuthorChip(),
                      ],
                    ],
                  ),
                  if (subtitle.isNotEmpty) ...[
                    const SizedBox(height: 3),
                    Text(
                      subtitle,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: AppTextStyle.footnote.of(context).copyWith(
                        fontSize: 12.5,
                        height: 1.35,
                        color: scheme.onSurfaceVariant,
                      ),
                    ),
                  ],
                  if (stats.isNotEmpty) ...[
                    const SizedBox(height: 3),
                    Text(
                      stats,
                      style: AppTextStyle.caption1.of(context).copyWith(
                        fontSize: 11,
                        color: scheme.onSurfaceVariant,
                      ),
                    ),
                  ],
                ],
              ),
            ),
            const SizedBox(width: 6),
            GlyphIcon(
              Glyphs.chevronForward,
              size: 16,
              color: scheme.onSurfaceVariant,
            ),
          ],
        ),
      ),
    );
  }
}

/// 互动列表跟随横滑手势做轻微跟手位移，让「转发 — 评论 — 赞」滑动切换有明确空间反馈。
class _DetailSliverSlide extends SingleChildRenderObjectWidget {
  const _DetailSliverSlide({
    required this.pager,
    required this.index,
    required this.enabled,
    required Widget sliver,
  }) : super(child: sliver);

  final HoboPagerController pager;
  final int index;
  final bool enabled;

  @override
  _RenderDetailSliverSlide createRenderObject(BuildContext context) =>
      _RenderDetailSliverSlide(pager, index, enabled);

  @override
  void updateRenderObject(
    BuildContext context,
    _RenderDetailSliverSlide renderObject,
  ) {
    renderObject
      ..pager = pager
      ..index = index
      ..enabled = enabled;
  }
}

class _RenderDetailSliverSlide extends RenderProxySliver {
  _RenderDetailSliverSlide(this._pager, this._index, this._enabled);

  static const double _maxShift = 36;

  HoboPagerController _pager;
  set pager(HoboPagerController value) {
    if (identical(_pager, value)) return;
    if (attached) _pager.removeListener(markNeedsPaint);
    _pager = value;
    if (attached) _pager.addListener(markNeedsPaint);
    markNeedsPaint();
  }

  int _index;
  set index(int value) {
    if (_index == value) return;
    _index = value;
    markNeedsPaint();
  }

  bool _enabled;
  set enabled(bool value) {
    if (_enabled == value) return;
    _enabled = value;
    markNeedsPaint();
  }

  double get _dx {
    if (!_enabled) return 0;
    final delta = (_index - _pager.page).clamp(-1.0, 1.0);
    if (delta.abs() < 1e-4) return 0;
    return delta * _maxShift;
  }

  @override
  void attach(PipelineOwner owner) {
    super.attach(owner);
    _pager.addListener(markNeedsPaint);
  }

  @override
  void detach() {
    _pager.removeListener(markNeedsPaint);
    super.detach();
  }

  @override
  void paint(PaintingContext context, Offset offset) {
    if (child == null) return;
    final dx = _dx;
    context.paintChild(child!, dx == 0 ? offset : offset + Offset(dx, 0));
  }

  @override
  bool hitTestChildren(
    SliverHitTestResult result, {
    required double mainAxisPosition,
    required double crossAxisPosition,
  }) {
    return super.hitTestChildren(
      result,
      mainAxisPosition: mainAxisPosition,
      crossAxisPosition: crossAxisPosition - _dx,
    );
  }

  @override
  void applyPaintTransform(RenderObject child, Matrix4 transform) {
    final dx = _dx;
    if (dx != 0) transform.translateByDouble(dx, 0, 0, 1);
    super.applyPaintTransform(child, transform);
  }
}
