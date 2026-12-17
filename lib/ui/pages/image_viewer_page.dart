import 'dart:async';
import 'dart:io';
import 'dart:math' as math;
import 'dart:ui' show lerpDouble;

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:prism_ui/icons/icons.dart';
import 'package:prism_ui/prism_ui.dart';
import 'package:provider/provider.dart';
import 'package:video_player/video_player.dart';

import '../../data/media_saver.dart';
import '../../data/models.dart';
import '../../data/repo.dart';
import '../../data/settings.dart';
import '../routes.dart' show openLogin;
import '../widgets/common.dart';
import '../widgets/glyphs.dart';
import '../widgets/image_actions.dart' show formatBatchSaveSummary;
import '../widgets/remote_image.dart';
import '../widgets/status_card.dart' show picHeroTag;

enum _LiveState { idle, loading, ready, failed }

/// 专用于看图页的半透明淡入路由：
///
/// 相比通用的 [CardPageRoute] 侧滑推入，看图路由保持底层页面静止，背景蒙层随 Hero
/// 展开平滑变黑，退出或下拉拖拽关闭时无缝飞回缩略图原位。
class ImageViewerRoute extends PageRoute<void> {
  ImageViewerRoute({
    required this.pics,
    this.initialIndex = 0,
    this.sourceCornerRadius = AppCorner.md,
    this.status,
    this.statusIds = const [],
    this.statuses = const [],
    this.initialLiked = false,
    this.onOpenStatus,
  });

  final List<Pic> pics;
  final int initialIndex;
  final double sourceCornerRadius;

  /// 整组图同属一条微博时直接给正文，看图页底部会浮一个正文简略框。
  final Status? status;

  /// 每张图各自的微博 id（个人页相册：一屏图来自很多条微博），和 [pics] 等长。
  final List<String> statusIds;

  /// 每张图各自已知的微博快照（如「我的赞 → 图片」内嵌的 `mblog`），和 [pics] 等长；
  /// 有快照时直接铺出底部博文简略框并点进详情，不用每翻一张都重新请求详情接口。
  final List<Status?> statuses;

  /// 打开时图片是否默认处于已赞状态（如从本人「我的赞 → 图片」进入）。
  final bool initialLiked;

  /// 点简略框：参数是当前第几张图，由调用方决定跳去哪条正文。
  final void Function(int index)? onOpenStatus;

  @override
  bool get opaque => false;

  @override
  bool get barrierDismissible => false;

  @override
  Color? get barrierColor => null;

  @override
  String? get barrierLabel => null;

  @override
  bool get maintainState => true;

  @override
  Duration get transitionDuration => const Duration(milliseconds: 300);

  @override
  Duration get reverseTransitionDuration => const Duration(milliseconds: 240);

  @override
  Widget buildPage(
    BuildContext context,
    Animation<double> animation,
    Animation<double> secondaryAnimation,
  ) {
    return ImageViewerPage(
      pics: pics,
      initialIndex: initialIndex,
      routeAnimation: animation,
      sourceCornerRadius: sourceCornerRadius,
      status: status,
      statusIds: statusIds,
      statuses: statuses,
      initialLiked: initialLiked,
      onOpenStatus: onOpenStatus,
    );
  }

  @override
  Widget buildTransitions(
    BuildContext context,
    Animation<double> animation,
    Animation<double> secondaryAnimation,
    Widget child,
  ) {
    return child;
  }
}

/// 长图判定与「按宽度铺满」的纯几何，看图页与单测共用。
///
/// 看图页里图片是 `Center` 里按 contain 排版的：一张竖长图（截图、聊天记录）会先按
/// 高度塞进视口，宽度只剩窄窄一条，字小到看不清。[readableScale] 就是「把宽度铺满」
/// 的那一档，[topAligned] 给出对应的起始矩阵——从图片最上面看起，而不是停在中间。
class LongImageFit {
  const LongImageFit._();

  /// 高宽比到多少算长图。长截图、聊天记录长图一般在 2 以上；普通竖图（3:4、9:16）
  /// 落在 1.3–1.8，不会被误判。
  static const ratio = 2.0;

  /// 普通图放到 4 倍就够看了；长图的可读比例更高时按它抬高上限。
  static const defaultMaxScale = 4.0;

  static bool isLong(double aspect) =>
      aspect > 0 && aspect.isFinite && 1 / aspect >= ratio;

  /// 图片按 contain 放进 [viewport] 后的尺寸。
  static Size fittedSize(double aspect, Size viewport) {
    if (aspect <= 0 || !aspect.isFinite || viewport.isEmpty) return viewport;
    final width = viewport.height * aspect;
    if (width <= viewport.width) return Size(width, viewport.height);
    return Size(viewport.width, viewport.width / aspect);
  }

  /// 长图按宽度铺满视口的缩放；已经够宽（或不是长图）时返回 1。
  static double readableScale(double aspect, Size viewport) {
    final fitted = fittedSize(aspect, viewport);
    if (fitted.width <= 0) return 1;
    final scale = viewport.width / fitted.width;
    return scale <= 1.01 ? 1 : scale;
  }

  /// 这一页最多能放大到多少倍：可读比例够不着 4 倍时跟着抬高。
  static double maxScale(double aspect, Size viewport) =>
      math.max(defaultMaxScale, readableScale(aspect, viewport));

  /// 按 [scale] 放大后「从图片顶部看起、横向居中」的矩阵。
  ///
  /// 长图本来就是按高度塞满视口的，顶部已经对齐，纵向不动；能被整张放下的图
  /// 才需要纵向居中。
  static Matrix4 topAligned({
    required double aspect,
    required Size viewport,
    required double scale,
  }) {
    final fitted = fittedSize(aspect, viewport);
    final dx = viewport.width * (1 - scale) / 2;
    final dy = fitted.height >= viewport.height - 0.5
        ? 0.0
        : viewport.height * (1 - scale) / 2;
    return Matrix4.identity()
      ..translateByDouble(dx, dy, 0, 1)
      ..scaleByDouble(scale, scale, 1, 1);
  }

  /// 放大后单轴上允许的平移量：图片不能从视口边上拖出空白。
  ///
  /// 比 [InteractiveViewer] 自带的边界窄一点——它按整块视口（而不是图片本身）
  /// 算边界，长图放大后滚不到最下面。
  static double clampAxis({
    required double value,
    required double viewport,
    required double content,
    required double scale,
  }) {
    final extent = content * scale;
    if (extent <= viewport) return viewport * (1 - scale) / 2;
    final origin = (viewport - content) / 2;
    return value.clamp(
      viewport - scale * (origin + content),
      -scale * origin,
    );
  }
}

/// 看图：左右翻页 + 双指缩放 + 双击放大 / 复原 + 下拉手势关闭 + 实况图查看与保存。
///
/// 展开与收起动画：
/// - 配合 [ImageViewerRoute] 做透明背景渐暗与线性 Hero 展开，避免侧滑与 Hero 互相打架；
/// - 穿梭层同时叠放已解码缩略图与高清原图，且平滑插值超椭圆圆角（缩略图圆角 → 0），
///   首帧无灰块闪烁、落位无圆角跳变；
/// - 未放大时支持单指上下拖拽跟手缩放并动态透出底层页面，松手超过阈值直接飞回原位。
///
/// 长图（见 [LongImageFit]）另外两件事：打开时自动放大到宽度铺满、从最上面看起；
/// 放大后上下拖动加权平移，一屏一屏挪长图不用来回搓。
class ImageViewerPage extends StatefulWidget {
  const ImageViewerPage({
    super.key,
    required this.pics,
    this.initialIndex = 0,
    this.routeAnimation,
    this.sourceCornerRadius = AppCorner.md,
    this.batchSaver,
    this.status,
    this.statusIds = const [],
    this.statuses = const [],
    this.initialLiked = false,
    this.onOpenStatus,
  });

  final List<Pic> pics;
  final int initialIndex;
  final Animation<double>? routeAnimation;
  final double sourceCornerRadius;

  /// 整组图同属一条微博时直接给正文，底部浮正文简略框。
  final Status? status;

  /// 每张图各自的微博 id（个人页相册），和 [pics] 等长。
  final List<String> statusIds;

  /// 每张图各自已知的微博快照（如「我的赞 → 图片」），和 [pics] 等长。
  final List<Status?> statuses;

  /// 打开时图片是否默认处于已赞状态（如从本人「我的赞 → 图片」进入）。
  final bool initialLiked;

  /// 点简略框：参数是当前第几张图。
  final void Function(int index)? onOpenStatus;

  /// 可选注入的批量保存器（测试用）；不传则走 [MediaSaver.saveAllPics]。
  final Future<BatchSaveResult> Function(
    List<Pic> pics,
    void Function(int current, int total) onProgress,
  )?
  batchSaver;

  @override
  State<ImageViewerPage> createState() => _ImageViewerPageState();
}

class _ImageViewerPageState extends State<ImageViewerPage>
    with TickerProviderStateMixin {
  static const _dismissDistance = 108.0;
  static const _dismissVelocity = 680.0;
  static const _maxDragExtent = 320.0;

  /// 长图放大后上下拖动的权重：手指走 1，图片走 1.6，长图一屏一屏挪得快一些。
  static const _longPanWeight = 1.6;

  late final PageController _pageController = PageController(
    initialPage: widget.initialIndex,
  );
  final Map<int, TransformationController> _controllers = {};
  final Map<int, double> _resolvedAspects = {};

  late final AnimationController _zoomController = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 240),
  );
  late final Animation<double> _zoomCurve = CurvedAnimation(
    parent: _zoomController,
    curve: Curves.easeOutCubic,
  );
  Matrix4 _zoomFrom = Matrix4.identity();
  Matrix4 _zoomTo = Matrix4.identity();
  int? _zoomingIndex;

  // 下拉关闭跟手状态与未达阈值时的回弹动画。
  late final AnimationController _dragResetController = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 220),
  );
  late final Animation<double> _dragResetCurve = CurvedAnimation(
    parent: _dragResetController,
    curve: Curves.easeOutCubic,
  );
  Offset _dragOffset = Offset.zero;
  Offset _dragResetFrom = Offset.zero;
  bool _draggingDismiss = false;
  bool _dismissing = false;
  int _activePointers = 0;

  late int _index = widget.initialIndex;
  bool _chrome = true;
  bool _saving = false;
  bool _savingAll = false;
  int _saveAllCurrent = 0;
  int _saveAllTotal = 0;
  bool _currentZoomed = false;

  /// 当前页的视口（图片 contain 进来以后的实际画布），长图的可读缩放按它算。
  Size _viewport = Size.zero;

  /// 已经自动放大过的页：只打扰一次，用户自己缩过以后不再动它。
  final Set<int> _autoScaled = {};

  /// 放大后是否锁住左右翻页：普通图放大就锁；长图在「刚好铺满宽度」这一档
  /// 横向没有可平移的余量，继续留给翻页，再放大才锁。
  bool _pageLocked = false;

  // 长图放大后的加权平移：只读指针事件，不进手势竞技场，双指时让给缩放。
  final Set<int> _panPointers = {};
  int? _panPointer;
  Offset _panLast = Offset.zero;
  Duration _panStamp = Duration.zero;
  double _panVelocity = 0;
  double _panDy = 0;
  double _panDx = 0;
  bool _panVertical = false;

  /// 松手时按最后一小段速度再滑一段：长图一屏一屏挪太累，甩一下就能翻过去。
  late final AnimationController _panFling = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 420),
  );
  int _flingIndex = 0;
  double _flingFrom = 0;
  double _flingTo = 0;

  // 实况图播放状态（仅维护当前页的一路播放器，切页或退出立即释放）。
  int _liveGen = 0;
  int? _livePageIndex;
  _LiveState _liveState = _LiveState.idle;
  File? _liveFile;
  VideoPlayerController? _liveController;
  bool _livePlaying = false;
  bool _liveHolding = false;
  bool _liveMuted = false;

  Pic get _currentPic => widget.pics[_index.clamp(0, widget.pics.length - 1)];

  /// 正文简略框的文字，按微博 id 缓存：`plainText` 要过一遍 HTML，不能每帧算。
  final Map<String, String> _captionTexts = {};
  final Set<String> _captionLoading = {};

  /// 单张图片点赞状态（按页下标缓存，并同步写入 [Repo.photoLikeState]）。
  final Map<int, bool> _photoLikedOverrides = {};
  final Set<int> _photoLiking = {};

  double get _dragProgress =>
      (_dragOffset.dy.abs() / _maxDragExtent).clamp(0.0, 1.0);

  double get _dragScale => (1.0 - _dragProgress * 0.34).clamp(0.64, 1.0);

  double get _dragBackdropFactor =>
      (1.0 - _dragProgress * 0.85).clamp(0.0, 1.0);

  @override
  void initState() {
    super.initState();
    _zoomController.addListener(_applyZoom);
    _dragResetController.addListener(_applyDragReset);
    _panFling.addListener(_applyPanFling);
    final known = widget.status;
    if (known != null) {
      final text = _captionSummary(known);
      if (text.isNotEmpty) _captionTexts[known.id] = text;
    }
    for (final item in widget.statuses) {
      if (item == null || item.id.isEmpty) continue;
      final text = _captionSummary(item, includeAuthor: true);
      if (text.isNotEmpty) _captionTexts[item.id] = text;
    }
    _ensureCaption(_index);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) unawaited(_prepareLiveFor(_index));
    });
    // 长图的自动放大要等展开动画走完（Hero 还在飞行时改矩阵会跟着一起晃）。
    final route = widget.routeAnimation;
    if (route == null) {
      WidgetsBinding.instance.addPostFrameCallback((_) => _maybeAutoReadable(_index));
    } else {
      route.addStatusListener(_onRouteStatus);
      if (route.status == AnimationStatus.completed) {
        WidgetsBinding.instance
            .addPostFrameCallback((_) => _maybeAutoReadable(_index));
      }
    }
  }

  void _onRouteStatus(AnimationStatus status) {
    if (status == AnimationStatus.completed) _maybeAutoReadable(_index);
  }

  /// 当前这张图对应的微博 id：整组图同属一条时用 [ImageViewerPage.status]，
  /// 个人页相册按位置取各自的。
  String _statusIdAt(int index) {
    if (index >= 0 && index < widget.statusIds.length) {
      final id = widget.statusIds[index];
      if (id.isNotEmpty) return id;
    }
    if (index >= 0 && index < widget.statuses.length) {
      final id = widget.statuses[index]?.id ?? '';
      if (id.isNotEmpty) return id;
    }
    return widget.status?.id ?? '';
  }

  /// 用于解析单张图片 `object_id` 的所属微博 id（兜底读 [Pic.statusId]）。
  String _photoStatusIdAt(int index) {
    final fromCaption = _statusIdAt(index);
    if (fromCaption.isNotEmpty) return fromCaption;
    if (index >= 0 && index < widget.pics.length) {
      return widget.pics[index].statusId.trim();
    }
    return '';
  }

  bool _canLikePhotoAt(int index) {
    if (index < 0 || index >= widget.pics.length) return false;
    final pic = widget.pics[index];
    if (pic.objectId.trim().isNotEmpty) return true;
    return _photoStatusIdAt(index).isNotEmpty && pic.effectivePid.isNotEmpty;
  }

  bool _isPhotoLikedAt(int index) {
    final local = _photoLikedOverrides[index];
    if (local != null) return local;
    final pic = widget.pics[index.clamp(0, widget.pics.length - 1)];
    final fromRepo = context.read<Repo>().photoLikeState(pic);
    if (fromRepo != null) return fromRepo;
    return widget.initialLiked;
  }

  Future<void> _togglePhotoLike(int index) async {
    if (!_canLikePhotoAt(index) || _photoLiking.contains(index)) return;
    final repo = context.read<Repo>();
    if (!repo.hasSession()) {
      showHoboToast(context, '登录后可点赞', level: BannerLevel.warning);
      openLogin(context);
      return;
    }
    final pic = widget.pics[index];
    final prevLiked = _isPhotoLikedAt(index);
    if (!prevLiked && context.read<Settings>().confirmLike) {
      final ok = await showHoboConfirm(
        context,
        title: '确认点赞这张图片？',
        confirmText: '点赞',
      );
      if (ok != true || !mounted) return;
    }
    HapticFeedback.lightImpact();
    setState(() {
      _photoLiking.add(index);
      _photoLikedOverrides[index] = !prevLiked;
    });
    try {
      final objectId = await repo.resolvePhotoObjectId(
        pic,
        statusId: _photoStatusIdAt(index),
      );
      if (objectId.isEmpty) {
        throw Exception('未获取到该图片的点赞标识');
      }
      await repo.likePhoto(
        objectId: objectId,
        liked: prevLiked,
        pid: pic.effectivePid,
      );
      if (mounted) {
        showHoboToast(context, prevLiked ? '已取消赞' : '已赞图片');
      }
    } on Object catch (e) {
      if (mounted) {
        setState(() => _photoLikedOverrides[index] = prevLiked);
        showHoboToast(context, e.toString(), level: BannerLevel.error);
      }
    } finally {
      if (mounted) setState(() => _photoLiking.remove(index));
    }
  }

  /// 相册里每张图来自不同微博，正文按当前这张现拉；拉不到就不显示简略框。
  void _ensureCaption(int index) {
    if (widget.status != null) return;
    final id = _statusIdAt(index);
    if (id.isEmpty ||
        _captionTexts.containsKey(id) ||
        _captionLoading.contains(id)) {
      return;
    }
    _captionLoading.add(id);
    unawaited(_loadCaption(id));
  }

  Future<void> _loadCaption(String id) async {
    try {
      final status = await context.read<Repo>().detail(id);
      if (!mounted || status == null) return;
      final text = _captionSummary(status);
      if (text.isEmpty) return;
      setState(() => _captionTexts[id] = text);
    } on Object {
      // 正文没拉到就只看图，不弹错。
    } finally {
      _captionLoading.remove(id);
    }
  }

  static String _captionSummary(Status status, {bool includeAuthor = false}) {
    final text = status.plainText.trim().replaceAll(RegExp(r'\s+'), ' ');
    if (!includeAuthor) return text;
    final author = status.user?.name.trim() ?? '';
    if (text.isEmpty) {
      return author.isEmpty ? '查看原微博' : '@$author · 查看原微博';
    }
    return author.isEmpty ? text : '@$author：$text';
  }

  String get _currentCaption => _captionTexts[_statusIdAt(_index)] ?? '';

  void _openCaptionStatus() => widget.onOpenStatus?.call(_index);

  @override
  void dispose() {
    widget.routeAnimation?.removeStatusListener(_onRouteStatus);
    _liveGen++;
    _disposeLiveController();
    _zoomController.dispose();
    _dragResetController.dispose();
    _panFling.dispose();
    for (final controller in _controllers.values) {
      controller.dispose();
    }
    _pageController.dispose();
    super.dispose();
  }

  void _disposeLiveController() {
    final ctrl = _liveController;
    _liveController = null;
    if (ctrl != null) {
      ctrl.removeListener(_onLiveVideoTick);
      unawaited(ctrl.dispose());
    }
  }

  void _resetLiveState() {
    _liveGen++;
    _disposeLiveController();
    _livePageIndex = null;
    _liveState = _LiveState.idle;
    _liveFile = null;
    _livePlaying = false;
    _liveHolding = false;
  }

  Future<void> _prepareLiveFor(int index, {bool forceRetry = false}) async {
    if (!mounted || index < 0 || index >= widget.pics.length) return;
    final pic = widget.pics[index];
    if (!pic.isLive) {
      if (_liveController != null || _liveState != _LiveState.idle) {
        setState(_resetLiveState);
      }
      return;
    }
    if (!forceRetry &&
        _livePageIndex == index &&
        (_liveState == _LiveState.loading || _liveState == _LiveState.ready)) {
      return;
    }

    _disposeLiveController();
    final gen = ++_liveGen;
    setState(() {
      _livePageIndex = index;
      _liveState = _LiveState.loading;
      _liveFile = null;
      _livePlaying = false;
    });

    try {
      final cookie = context.read<Repo>().cookie();
      final file = await MediaSaver.cacheLiveVideo(
        pic.live,
        cookie: cookie,
        force: forceRetry,
      );
      if (!mounted || gen != _liveGen) return;
      final ctrl = VideoPlayerController.file(file);
      await ctrl.initialize();
      if (!mounted || gen != _liveGen) {
        await ctrl.dispose();
        return;
      }
      await ctrl.setLooping(false);
      await ctrl.setVolume(_liveMuted ? 0 : 1);
      ctrl.addListener(_onLiveVideoTick);
      setState(() {
        _liveFile = file;
        _liveController = ctrl;
        _liveState = _LiveState.ready;
      });
      if (_liveHolding) {
        unawaited(_startLivePlayback());
      }
    } on Object {
      if (!mounted || gen != _liveGen) return;
      setState(() {
        _liveState = _LiveState.failed;
        _livePlaying = false;
        _liveHolding = false;
      });
    }
  }

  void _onLiveVideoTick() {
    final ctrl = _liveController;
    if (ctrl == null || !mounted || !_livePlaying) return;
    final value = ctrl.value;
    final duration = value.duration;
    if (duration > Duration.zero &&
        !value.isPlaying &&
        value.position >= duration - const Duration(milliseconds: 60)) {
      if (_liveHolding) {
        return;
      }
      setState(() => _livePlaying = false);
      unawaited(ctrl.seekTo(Duration.zero));
    }
  }

  Future<void> _startLivePlayback() async {
    final ctrl = _liveController;
    if (ctrl == null || !ctrl.value.isInitialized) return;
    HapticFeedback.lightImpact();
    await ctrl.setVolume(_liveMuted ? 0 : 1);
    await ctrl.seekTo(Duration.zero);
    if (!mounted || !identical(ctrl, _liveController)) return;
    setState(() => _livePlaying = true);
    await ctrl.play();
  }

  Future<void> _stopLivePlayback() async {
    final ctrl = _liveController;
    if (_livePlaying && mounted) {
      setState(() => _livePlaying = false);
    }
    if (ctrl == null) return;
    await ctrl.pause();
    await Future<void>.delayed(const Duration(milliseconds: 220));
    if (!mounted || !identical(ctrl, _liveController) || _livePlaying) return;
    await ctrl.seekTo(Duration.zero);
  }

  void _onLiveHoldStart(int index) {
    if (index != _index || _draggingDismiss) return;
    if (_controllerFor(index).value.getMaxScaleOnAxis() > 1.05) return;
    _liveHolding = true;
    if (_liveState == _LiveState.ready) {
      unawaited(_startLivePlayback());
    } else if (_liveState == _LiveState.failed || _liveState == _LiveState.idle) {
      unawaited(_prepareLiveFor(index, forceRetry: true));
    }
  }

  void _onLiveHoldEnd() {
    if (!_liveHolding) return;
    _liveHolding = false;
    unawaited(_stopLivePlayback());
  }

  void _onLivePillTap() {
    if (!_currentPic.isLive) return;
    switch (_liveState) {
      case _LiveState.ready:
        if (_livePlaying) {
          _liveHolding = false;
          unawaited(_stopLivePlayback());
        } else {
          unawaited(_startLivePlayback());
        }
      case _LiveState.failed:
      case _LiveState.idle:
        unawaited(_prepareLiveFor(_index, forceRetry: true));
      case _LiveState.loading:
        break;
    }
  }

  void _toggleLiveMute() {
    final next = !_liveMuted;
    setState(() => _liveMuted = next);
    unawaited(_liveController?.setVolume(next ? 0 : 1));
  }

  TransformationController _controllerFor(int index) {
    return _controllers.putIfAbsent(index, () {
      final ctrl = TransformationController();
      ctrl.addListener(() {
        if (!mounted || index != _index) return;
        final scale = ctrl.value.getMaxScaleOnAxis();
        final zoomed = scale > 1.03;
        final locked = _locksPaging(index, scale);
        if (zoomed != _currentZoomed || locked != _pageLocked) {
          setState(() {
            _currentZoomed = zoomed;
            _pageLocked = locked;
          });
        }
      });
      return ctrl;
    });
  }

  /// 这一页的宽高比：接口给了宽高就直接用，没给就等图片解码出来的实际尺寸。
  double? _aspectOf(int index) {
    if (index < 0 || index >= widget.pics.length) return null;
    final pic = widget.pics[index];
    if (pic.width > 0 && pic.height > 0) return pic.width / pic.height;
    return _resolvedAspects[index];
  }

  bool _isLongImage(int index) {
    final aspect = _aspectOf(index);
    return aspect != null && LongImageFit.isLong(aspect);
  }

  /// 放大后要不要锁住左右翻页。
  bool _locksPaging(int index, double scale) {
    if (scale <= 1.03) return false;
    final aspect = _aspectOf(index);
    if (aspect == null || !LongImageFit.isLong(aspect) || _viewport.isEmpty) {
      return true;
    }
    final readable = LongImageFit.readableScale(aspect, _viewport);
    return (scale - readable).abs() > 0.02;
  }

  bool get _longZoomed => _currentZoomed && _isLongImage(_index);

  /// 长图打开 / 翻到这一页时把宽度铺满，并从图片最上面看起。
  void _maybeAutoReadable(int index) {
    if (!mounted || index != _index || _autoScaled.contains(index)) return;
    final aspect = _aspectOf(index);
    final viewport = _viewport;
    if (aspect == null || viewport.isEmpty) return;
    _autoScaled.add(index);
    if (!LongImageFit.isLong(aspect)) return;
    final scale = LongImageFit.readableScale(aspect, viewport);
    if (scale <= 1.01) return;
    _animateZoom(
      index,
      LongImageFit.topAligned(aspect: aspect, viewport: viewport, scale: scale),
    );
  }

  void _onLongPanDown(PointerDownEvent event) {
    _panPointers.add(event.pointer);
    if (_panPointers.length > 1) {
      // 双指交给 InteractiveViewer 缩放，中途也不再平移。
      _panPointer = null;
      return;
    }
    _panFling.stop();
    if (!_longZoomed) return;
    _panPointer = event.pointer;
    _panLast = event.position;
    _panStamp = event.timeStamp;
    _panVelocity = 0;
    _panDy = 0;
    _panDx = 0;
    _panVertical = false;
  }

  void _onLongPanMove(PointerMoveEvent event) {
    if (event.pointer != _panPointer) return;
    if (!_longZoomed || _zoomController.isAnimating || _draggingDismiss) return;
    final delta = event.position - _panLast;
    final idle = event.timeStamp - _panStamp;
    _panLast = event.position;
    _panStamp = event.timeStamp;
    _panDy += delta.dy;
    _panDx += delta.dx;
    // 横滑留给翻页：先看出这次是不是在上下拖，再决定要不要自己接管。
    if (!_panVertical) {
      if (_panDy.abs() <= _panDx.abs() + 6) return;
      _panVertical = true;
    }
    final weighted = Offset(delta.dx, delta.dy * _longPanWeight);
    if (idle > Duration.zero && idle < const Duration(milliseconds: 200)) {
      _panVelocity = weighted.dy / (idle.inMicroseconds / 1e6);
    }
    _panLongImage(_index, weighted);
  }

  void _onLongPanEnd(PointerEvent event) {
    _panPointers.remove(event.pointer);
    if (event.pointer != _panPointer) return;
    _panPointer = null;
    if (!_panVertical || !_longZoomed) return;
    // 手指停住再松开就不该继续滑。
    if (event.timeStamp - _panStamp > const Duration(milliseconds: 140)) return;
    _startPanFling(_panVelocity);
  }

  void _startPanFling(double velocity) {
    if (velocity.abs() < 320) return;
    final controller = _controllers[_index];
    final aspect = _aspectOf(_index);
    final viewport = _viewport;
    if (controller == null || aspect == null || viewport.isEmpty) return;
    final matrix = controller.value;
    final scale = matrix.getMaxScaleOnAxis();
    if (scale <= 1.01) return;
    final fitted = LongImageFit.fittedSize(aspect, viewport);
    final origin = matrix.getTranslation().y;
    final target = LongImageFit.clampAxis(
      value: origin + velocity * 0.22,
      viewport: viewport.height,
      content: fitted.height,
      scale: scale,
    );
    if ((target - origin).abs() < 2) return;
    _flingIndex = _index;
    _flingFrom = origin;
    _flingTo = target;
    _panFling
      ..stop()
      ..value = 0
      ..forward();
  }

  void _applyPanFling() {
    final controller = _controllers[_flingIndex];
    final aspect = _aspectOf(_flingIndex);
    final viewport = _viewport;
    if (controller == null || aspect == null || viewport.isEmpty) {
      _panFling.stop();
      return;
    }
    final matrix = controller.value;
    final fitted = LongImageFit.fittedSize(aspect, viewport);
    final value = Curves.decelerate.transform(_panFling.value);
    final dy = LongImageFit.clampAxis(
      value: _flingFrom + (_flingTo - _flingFrom) * value,
      viewport: viewport.height,
      content: fitted.height,
      scale: matrix.getMaxScaleOnAxis(),
    );
    controller.value = matrix.clone()
      ..setTranslationRaw(matrix.getTranslation().x, dy, 0);
  }

  /// 长图放大后的加权平移：InteractiveViewer 的边界按整块视口算，滚不到长图底部，
  /// 拖动也是 1:1 的；这里直接改矩阵，按图片自己的尺寸夹边。
  void _panLongImage(int index, Offset delta) {
    final controller = _controllers[index];
    final aspect = _aspectOf(index);
    final viewport = _viewport;
    if (controller == null || aspect == null || viewport.isEmpty) return;
    final matrix = controller.value;
    final scale = matrix.getMaxScaleOnAxis();
    if (scale <= 1.01) return;
    final fitted = LongImageFit.fittedSize(aspect, viewport);
    final origin = matrix.getTranslation();
    final dx = LongImageFit.clampAxis(
      value: origin.x + delta.dx,
      viewport: viewport.width,
      content: fitted.width,
      scale: scale,
    );
    final dy = LongImageFit.clampAxis(
      value: origin.y + delta.dy,
      viewport: viewport.height,
      content: fitted.height,
      scale: scale,
    );
    controller.value = matrix.clone()..setTranslationRaw(dx, dy, 0);
  }

  void _applyZoom() {
    final index = _zoomingIndex;
    if (index == null) return;
    final controller = _controllers[index];
    if (controller == null) return;
    controller.value = Matrix4Tween(
      begin: _zoomFrom,
      end: _zoomTo,
    ).transform(_zoomCurve.value);
  }

  void _animateZoom(int index, Matrix4 target) {
    _panFling.stop();
    _zoomingIndex = index;
    _zoomFrom = _controllerFor(index).value;
    _zoomTo = target;
    _zoomController
      ..stop()
      ..value = 0
      ..forward();
  }

  void _onDoubleTap(int index, TapDownDetails details) {
    if (_livePlaying) unawaited(_stopLivePlayback());
    final controller = _controllerFor(index);
    final scale = controller.value.getMaxScaleOnAxis();
    if (scale > 1.05) {
      _animateZoom(index, Matrix4.identity());
      return;
    }
    const target = 2.5;
    final point = details.localPosition;
    final matrix = Matrix4.identity()
      ..translate(-point.dx * (target - 1), -point.dy * (target - 1))
      ..scale(target);
    _animateZoom(index, matrix);
  }

  void _applyDragReset() {
    if (!mounted) return;
    setState(() {
      _dragOffset = Offset.lerp(
        _dragResetFrom,
        Offset.zero,
        _dragResetCurve.value,
      )!;
    });
  }

  void _onVerticalDragStart(DragStartDetails details) {
    if (_currentZoomed || _activePointers > 1 || _dismissing) return;
    if (_livePlaying) unawaited(_stopLivePlayback());
    _dragResetController.stop();
    setState(() => _draggingDismiss = true);
  }

  void _onVerticalDragUpdate(DragUpdateDetails details) {
    if (!_draggingDismiss || _currentZoomed || _activePointers > 1) return;
    setState(() {
      _dragOffset += Offset(details.delta.dx * 0.55, details.delta.dy);
    });
  }

  void _onVerticalDragEnd(DragEndDetails details) {
    if (!_draggingDismiss) return;
    final velocityY = details.velocity.pixelsPerSecond.dy;
    final shouldDismiss =
        _dragOffset.dy.abs() >= _dismissDistance ||
        (velocityY.abs() >= _dismissVelocity &&
            velocityY.sign == _dragOffset.dy.sign);
    if (shouldDismiss) {
      _dismissing = true;
      Navigator.of(context).maybePop();
      return;
    }
    _springDragBack();
  }

  void _springDragBack() {
    if (!_draggingDismiss && _dragOffset == Offset.zero) return;
    _dragResetFrom = _dragOffset;
    setState(() => _draggingDismiss = false);
    if (_dragResetFrom == Offset.zero) return;
    _dragResetController
      ..stop()
      ..value = 0
      ..forward();
  }

  void _recordResolvedAspect(int index, double aspect) {
    if (aspect <= 0 || !aspect.isFinite) return;
    final prev = _resolvedAspects[index];
    if (prev != null && (prev - aspect).abs() < 0.005) return;
    _resolvedAspects[index] = aspect;
    if (mounted && index == _index) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        // 接口没给宽高时，长图的可读放大要等这里拿到真实比例。
        _maybeAutoReadable(index);
        setState(() {
          final scale = _controllers[index]?.value.getMaxScaleOnAxis() ?? 1.0;
          _pageLocked = _locksPaging(index, scale);
        });
      });
    }
  }

  /// 保存当前这张图到系统相册：实况图默认封装为 Motion Photo，静图直接存原图。
  Future<void> _saveCurrent() async {
    if (_saving || _savingAll) return;
    final pic = _currentPic;
    if (pic.isLive) {
      await _saveCurrentLivePhoto();
    } else {
      await _saveCurrentStill();
    }
  }

  /// 一键保存当前图集的全部图片：底部胶囊实时更新进度，结束后弹一条汇总提示。
  Future<void> _saveAll() async {
    if (_saving || _savingAll || widget.pics.isEmpty) return;
    if (widget.batchSaver == null && MediaSaver.isBatchSaving) {
      showHoboToast(context, '正在批量保存图片，请稍候…');
      return;
    }
    final banner = BannerHost.maybeOf(context);
    final total = widget.pics.length;
    setState(() {
      _savingAll = true;
      _saveAllCurrent = 1;
      _saveAllTotal = total;
    });
    try {
      final cachedVideos = <int, File>{
        if (_livePageIndex != null && _liveFile != null)
          _livePageIndex!: _liveFile!,
      };
      void handleProgress(int current, int count) {
        if (!mounted) return;
        setState(() {
          _saveAllCurrent = current;
          _saveAllTotal = count;
        });
      }

      final custom = widget.batchSaver;
      final result = custom != null
          ? await custom(widget.pics, handleProgress)
          : await MediaSaver.saveAllPics(
              widget.pics,
              cookie: context.read<Repo>().cookie(),
              cachedVideos: cachedVideos,
              onProgress: handleProgress,
            );
      final (message, level) = formatBatchSaveSummary(result);
      if (banner != null && banner.mounted) {
        banner.show(message, level: level);
      } else if (mounted) {
        showHoboToast(context, message, level: level);
      }
    } on Object catch (e) {
      final message = '保存失败：$e';
      if (banner != null && banner.mounted) {
        banner.show(message, level: BannerLevel.error);
      } else if (mounted) {
        showHoboToast(context, message, level: BannerLevel.error);
      }
    } finally {
      if (mounted) {
        setState(() {
          _savingAll = false;
          _saveAllCurrent = 0;
          _saveAllTotal = 0;
        });
      }
    }
  }

  Future<void> _saveCurrentStill() async {
    if (_saving || _savingAll) return;
    final pic = _currentPic;
    final url = pic.large.isNotEmpty ? pic.large : pic.thumb;
    if (url.isEmpty) return;
    setState(() => _saving = true);
    try {
      await MediaSaver.saveImage(url, cookie: context.read<Repo>().cookie());
      if (mounted) showHoboToast(context, '已保存到相册');
    } on Object catch (e) {
      if (mounted) {
        showHoboToast(context, '保存失败：$e', level: BannerLevel.error);
      }
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  Future<void> _saveCurrentLivePhoto() async {
    if (_saving || _savingAll) return;
    final pic = _currentPic;
    final imageUrl = pic.large.isNotEmpty ? pic.large : pic.thumb;
    if (imageUrl.isEmpty || !pic.isLive) return;
    setState(() => _saving = true);
    try {
      await MediaSaver.saveLivePhoto(
        imageUrl: imageUrl,
        liveUrl: pic.live,
        cookie: context.read<Repo>().cookie(),
        cachedVideo: _livePageIndex == _index ? _liveFile : null,
      );
      if (mounted) showHoboToast(context, '已保存实况图到相册');
    } on Object catch (e) {
      if (mounted) {
        showHoboToast(context, '保存实况图失败：$e', level: BannerLevel.error);
      }
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  Future<void> _saveCurrentLiveVideo() async {
    if (_saving || _savingAll) return;
    final pic = _currentPic;
    if (!pic.isLive) return;
    setState(() => _saving = true);
    try {
      await MediaSaver.saveLiveVideo(
        pic.live,
        cookie: context.read<Repo>().cookie(),
        cachedVideo: _livePageIndex == _index ? _liveFile : null,
      );
      if (mounted) showHoboToast(context, '已保存实况视频到相册');
    } on Object catch (e) {
      if (mounted) {
        showHoboToast(context, '保存实况视频失败：$e', level: BannerLevel.error);
      }
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  /// 更多操作菜单：静图由长按触发，实况图由顶栏「更多」触发（长按让给实况播放）。
  Future<void> _showActions(int index) async {
    final pic = widget.pics[index.clamp(0, widget.pics.length - 1)];
    final url = pic.large.isNotEmpty ? pic.large : pic.thumb;
    final title = widget.pics.length > 1
        ? '${pic.isLive ? '实况图' : '图片'} ${index + 1}/${widget.pics.length}'
        : (pic.isLive ? '实况图' : '图片');
    await showHoboActionSheet(
      context,
      title: title,
      actions: [
        if (pic.isLive) ...[
          ('保存实况图', _saveCurrentLivePhoto),
          ('仅保存静图', _saveCurrentStill),
          ('仅保存实况视频', _saveCurrentLiveVideo),
        ] else
          ('保存图片', _saveCurrentStill),
        if (widget.pics.length > 1)
          ('一键保存所有图片（${widget.pics.length} 张）', _saveAll),
        (
          '复制图片链接',
          () {
            Clipboard.setData(ClipboardData(text: url));
            showHoboToast(context, '图片链接已复制');
          },
        ),
        if (pic.isLive)
          (
            '复制实况视频链接',
            () {
              Clipboard.setData(ClipboardData(text: pic.live));
              showHoboToast(context, '实况视频链接已复制');
            },
          ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final current = _currentPic;
    final routeAnim = widget.routeAnimation ?? kAlwaysCompleteAnimation;
    final disableAnimations = MediaQuery.disableAnimationsOf(context);
    final showChrome = _chrome && !_draggingDismiss && !_dismissing;

    return Listener(
      onPointerDown: (_) {
        _activePointers++;
        if (_activePointers > 1 && _draggingDismiss) {
          _springDragBack();
        }
      },
      onPointerUp: (_) {
        _activePointers = (_activePointers - 1).clamp(0, 10);
      },
      onPointerCancel: (_) {
        _activePointers = (_activePointers - 1).clamp(0, 10);
      },
      child: AnimatedBuilder(
        animation: routeAnim,
        builder: (context, child) {
          final rawT = disableAnimations ? 1.0 : routeAnim.value;
          final scrimT = Curves.easeOutCubic.transform(rawT.clamp(0.0, 1.0));
          final backdropAlpha = (scrimT * _dragBackdropFactor).clamp(0.0, 1.0);
          final chromeRouteOpacity = disableAnimations
              ? 1.0
              : ((rawT - 0.35) / 0.65).clamp(0.0, 1.0);
          return Stack(
            children: [
              Positioned.fill(
                child: ColoredBox(
                  color: Color.fromRGBO(0, 0, 0, backdropAlpha),
                ),
              ),
              Positioned.fill(
                child: _wrapNonHeroEntrance(
                  rawT: rawT,
                  disableAnimations: disableAnimations,
                  child: child!,
                ),
              ),
              Positioned(
                left: 0,
                right: 0,
                top: 0,
                child: IgnorePointer(
                  ignoring: !showChrome || chromeRouteOpacity < 0.2,
                  child: Opacity(
                    opacity: chromeRouteOpacity,
                    child: AnimatedOpacity(
                      opacity: showChrome ? 1.0 : 0.0,
                      duration: const Duration(milliseconds: 180),
                      curve: Curves.easeOutCubic,
                      child: _TopBar(
                        index: _index,
                        total: widget.pics.length,
                        pic: current,
                        saving: _saving || _savingAll,
                        progressLabel: _savingAll
                            ? '保存中 $_saveAllCurrent/${_saveAllTotal > 0 ? _saveAllTotal : widget.pics.length}'
                            : null,
                        onSave: _saveCurrent,
                        onMore: () => _showActions(_index),
                      ),
                    ),
                  ),
                ),
              ),
              Positioned(
                left: 0,
                right: 0,
                bottom: MediaQuery.paddingOf(context).bottom + 12,
                child: IgnorePointer(
                  ignoring: !showChrome || chromeRouteOpacity < 0.2,
                  child: Opacity(
                    opacity: chromeRouteOpacity,
                    child: AnimatedOpacity(
                      opacity: showChrome ? 1.0 : 0.0,
                      duration: const Duration(milliseconds: 180),
                      curve: Curves.easeOutCubic,
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          if (current.isLive || _canLikePhotoAt(_index))
                            Padding(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 14,
                              ),
                              child: Row(
                                children: [
                                  if (current.isLive)
                                    _LiveControls(
                                      state: _liveState,
                                      playing: _livePlaying,
                                      muted: _liveMuted,
                                      onTogglePlay: _onLivePillTap,
                                      onToggleMute: _toggleLiveMute,
                                    ),
                                  const Spacer(),
                                  if (_canLikePhotoAt(_index))
                                    _PhotoLikePill(
                                      liked: _isPhotoLikedAt(_index),
                                      busy: _photoLiking.contains(_index),
                                      onTap: () => _togglePhotoLike(_index),
                                    ),
                                ],
                              ),
                            ),
                          if (_currentCaption.isNotEmpty)
                            Padding(
                              padding: const EdgeInsets.fromLTRB(12, 10, 12, 0),
                              child: _CaptionBox(
                                text: _currentCaption,
                                onTap: _openCaptionStatus,
                              ),
                            ),
                          if (widget.pics.length > 1)
                            Padding(
                              padding: const EdgeInsets.only(top: 12),
                              child: IgnorePointer(
                                child: Row(
                                  mainAxisAlignment: MainAxisAlignment.center,
                                  children: [
                                    for (var i = 0; i < widget.pics.length; i++)
                                      AnimatedContainer(
                                        duration: const Duration(
                                          milliseconds: 220,
                                        ),
                                        curve: Curves.easeOutCubic,
                                        width: i == _index ? 16 : 6,
                                        height: 6,
                                        margin: const EdgeInsets.symmetric(
                                          horizontal: 3,
                                        ),
                                        decoration: ShapeDecoration(
                                          color: i == _index
                                              ? const Color(0xFFFFFFFF)
                                              : const Color(0x66FFFFFF),
                                          shape: AppShape.full,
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
                ),
              ),
            ],
          );
        },
        child: Transform.translate(
          offset: _dragOffset,
          child: Transform.scale(
            scale: _dragScale,
            child: LayoutBuilder(
              builder: (context, constraints) {
                // 图片按 contain 排进这块画布；长图的可读缩放、平移边界都按它算。
                _viewport = constraints.biggest;
                return PageView.builder(
                  controller: _pageController,
                  physics: _pageLocked || _draggingDismiss
                      ? const NeverScrollableScrollPhysics()
                      : const BouncingScrollPhysics(),
                  itemCount: widget.pics.length,
                  onPageChanged: (index) {
                    if (index == _index) return;
                    _panFling.stop();
                    final scale =
                        _controllers[index]?.value.getMaxScaleOnAxis() ?? 1.0;
                    setState(() {
                      _index = index;
                      _currentZoomed = scale > 1.03;
                      _pageLocked = _locksPaging(index, scale);
                      _resetLiveState();
                    });
                    unawaited(_prepareLiveFor(index));
                    _maybeAutoReadable(index);
                    _ensureCaption(index);
                  },
                  itemBuilder: (context, index) => _buildPage(context, index),
                );
              },
            ),
          ),
        ),
      ),
    );
  }

  /// 从无 Hero 入口（如正文「查看图片」文字链、私信图）打开时，走顺滑缩放 + 渐显兜底。
  Widget _wrapNonHeroEntrance({
    required double rawT,
    required bool disableAnimations,
    required Widget child,
  }) {
    if (disableAnimations || _currentPic.heroTag.isNotEmpty || rawT >= 1.0) {
      return child;
    }
    final curved = Curves.easeOutCubic.transform(rawT.clamp(0.0, 1.0));
    return Opacity(
      opacity: curved,
      child: Transform.scale(scale: lerpDouble(0.92, 1.0, curved)!, child: child),
    );
  }

  Widget _buildPage(BuildContext context, int index) {
    final pic = widget.pics[index];
    final original =
        context.read<Settings>().imageBrowseQuality ==
        ImageBrowseQuality.original;
    final largeUrl = original && pic.large.isNotEmpty
        ? pic.large
        : (pic.large.isNotEmpty ? pic.large : pic.thumb);
    final isCurrentLive =
        pic.isLive && index == _index && _livePageIndex == index;
    final liveCtrl = isCurrentLive ? _liveController : null;

    final knownAspect = pic.width > 0 && pic.height > 0
        ? pic.width / pic.height
        : (_resolvedAspects[index] ??
              (liveCtrl != null &&
                      liveCtrl.value.isInitialized &&
                      liveCtrl.value.aspectRatio > 0
                  ? liveCtrl.value.aspectRatio
                  : null));

    Widget imageLayer = _ProgressiveViewerImage(
      thumbUrl: pic.thumb,
      largeUrl: largeUrl,
      fit: knownAspect != null ? BoxFit.cover : BoxFit.contain,
      onResolvedSize: (width, height) {
        if (width > 0 && height > 0) {
          _recordResolvedAspect(index, width / height);
        }
      },
    );

    Widget heroWidget = Hero(
      tag: picHeroTag(pic),
      createRectTween: (begin, end) => RectTween(begin: begin, end: end),
      flightShuttleBuilder: (
        flightContext,
        animation,
        flightDirection,
        fromHeroContext,
        toHeroContext,
      ) {
        return _ImageHeroShuttle(
          animation: animation,
          flightDirection: flightDirection,
          fromHeroContext: fromHeroContext,
          toHeroContext: toHeroContext,
          largeUrl: largeUrl,
          thumbUrl: pic.thumb,
          sourceCornerRadius: widget.sourceCornerRadius,
        );
      },
      child: imageLayer,
    );

    Widget content = heroWidget;

    if (pic.isLive) {
      final videoReady = liveCtrl != null && liveCtrl.value.isInitialized;
      Widget liveOverlay() {
        if (!videoReady) return const SizedBox.shrink();
        final size = liveCtrl.value.size;
        return IgnorePointer(
          child: AnimatedOpacity(
            opacity: _livePlaying ? 1.0 : 0.0,
            duration: const Duration(milliseconds: 220),
            curve: Curves.easeOutCubic,
            child: ClipRect(
              child: FittedBox(
                fit: BoxFit.cover,
                child: SizedBox(
                  width: size.width > 0 ? size.width : 1,
                  height: size.height > 0 ? size.height : 1,
                  child: VideoPlayer(liveCtrl),
                ),
              ),
            ),
          ),
        );
      }

      if (knownAspect != null && knownAspect > 0) {
        content = AspectRatio(
          aspectRatio: knownAspect,
          child: Stack(
            fit: StackFit.expand,
            children: [
              heroWidget,
              if (videoReady) liveOverlay(),
            ],
          ),
        );
      } else if (videoReady) {
        content = Stack(
          alignment: Alignment.center,
          children: [
            heroWidget,
            AspectRatio(
              aspectRatio: liveCtrl.value.aspectRatio > 0
                  ? liveCtrl.value.aspectRatio
                  : 3 / 4,
              child: liveOverlay(),
            ),
          ],
        );
      }
    } else if (knownAspect != null && knownAspect > 0) {
      // 将目标 Hero 精确约束到图片原始宽高比：展开/收起时 `BoxFit.cover` 与最终画面
      // 严丝合缝，不会出现跳变或拉伸黑边。
      content = AspectRatio(aspectRatio: knownAspect, child: heroWidget);
    }

    // 长图：横向按宽度铺满后没得平移（也在这一档保留翻页），纵向自己带权重地滚。
    final longImage = knownAspect != null && LongImageFit.isLong(knownAspect);

    Widget viewer = InteractiveViewer(
      transformationController: _controllerFor(index),
      // 长图的平移由 [_panLongImage] 接管：InteractiveViewer 的边界按整块视口算，
      // 长图放大后滚不到图片底部。
      panEnabled: _currentZoomed && !longImage,
      minScale: 1.0,
      maxScale: knownAspect == null
          ? LongImageFit.defaultMaxScale
          : LongImageFit.maxScale(knownAspect, _viewport),
      onInteractionStart: (_) {
        if (_liveHolding) _onLiveHoldEnd();
      },
      child: Center(child: content),
    );
    if (longImage) {
      // 只读指针事件，不和页面的 tap / 双击 / 横滑抢手势竞技场。
      viewer = Listener(
        onPointerDown: _onLongPanDown,
        onPointerMove: _onLongPanMove,
        onPointerUp: _onLongPanEnd,
        onPointerCancel: _onLongPanEnd,
        child: viewer,
      );
    }

    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: () => setState(() => _chrome = !_chrome),
      onLongPress: pic.isLive ? null : () => _showActions(index),
      onLongPressStart: pic.isLive ? (_) => _onLiveHoldStart(index) : null,
      onLongPressEnd: pic.isLive ? (_) => _onLiveHoldEnd() : null,
      onLongPressCancel: pic.isLive ? _onLiveHoldEnd : null,
      onDoubleTapDown: (details) => _onDoubleTap(index, details),
      onDoubleTap: () {},
      onVerticalDragStart: _currentZoomed ? null : _onVerticalDragStart,
      onVerticalDragUpdate: _currentZoomed ? null : _onVerticalDragUpdate,
      onVerticalDragEnd: _currentZoomed ? null : _onVerticalDragEnd,
      onVerticalDragCancel: _currentZoomed ? null : _springDragBack,
      child: viewer,
    );
  }
}

/// 渐进式看图组件：底层先用已缓存缩略图秒开占位，高清原图就绪后无缝淡入覆盖。
class _ProgressiveViewerImage extends StatefulWidget {
  const _ProgressiveViewerImage({
    required this.thumbUrl,
    required this.largeUrl,
    required this.fit,
    this.onResolvedSize,
  });

  final String thumbUrl;
  final String largeUrl;
  final BoxFit fit;
  final void Function(int width, int height)? onResolvedSize;

  @override
  State<_ProgressiveViewerImage> createState() =>
      _ProgressiveViewerImageState();
}

class _ProgressiveViewerImageState extends State<_ProgressiveViewerImage> {
  bool _largeLoaded = false;
  ImageStream? _stream;
  ImageStreamListener? _listener;

  @override
  void initState() {
    super.initState();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _resolveNaturalSize();
  }

  @override
  void didUpdateWidget(covariant _ProgressiveViewerImage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.largeUrl != widget.largeUrl ||
        oldWidget.thumbUrl != widget.thumbUrl) {
      _largeLoaded = false;
      _resolveNaturalSize();
    }
  }

  @override
  void dispose() {
    _detachStream();
    super.dispose();
  }

  void _detachStream() {
    if (_stream != null && _listener != null) {
      _stream!.removeListener(_listener!);
    }
    _stream = null;
    _listener = null;
  }

  Map<String, String>? _headersFor(String url) {
    final uri = Uri.tryParse(url);
    final host = uri?.host.toLowerCase() ?? '';
    if (host.isEmpty) return null;
    if (!(host == 'weibo.com' || host.endsWith('.weibo.com'))) return null;
    final cookie = context.read<Repo>().cookie();
    if (cookie == null || cookie.isEmpty) return null;
    return {'Cookie': cookie, 'User-Agent': 'Mozilla/5.0'};
  }

  void _resolveNaturalSize() {
    _detachStream();
    if (widget.onResolvedSize == null || widget.largeUrl.isEmpty) return;
    final provider = NetworkImage(
      widget.largeUrl,
      headers: _headersFor(widget.largeUrl),
    );
    final stream = provider.resolve(createLocalImageConfiguration(context));
    final listener = ImageStreamListener((info, _) {
      widget.onResolvedSize?.call(info.image.width, info.image.height);
    }, onError: (_, _) {});
    stream.addListener(listener);
    _stream = stream;
    _listener = listener;
  }

  @override
  Widget build(BuildContext context) {
    final hasSeparateThumb =
        widget.thumbUrl.isNotEmpty && widget.thumbUrl != widget.largeUrl;
    final largeUrl = widget.largeUrl;
    if (largeUrl.isEmpty) {
      return const ColoredBox(color: Color(0xFF111111));
    }
    return Stack(
      fit: StackFit.expand,
      children: [
        if (hasSeparateThumb && !_largeLoaded)
          RemoteImage(
            url: widget.thumbUrl,
            fit: widget.fit,
            placeholderColor: const Color(0xFF111111),
            filterQuality: FilterQuality.medium,
          ),
        Image.network(
          largeUrl,
          fit: widget.fit,
          headers: _headersFor(largeUrl),
          filterQuality: FilterQuality.medium,
          gaplessPlayback: true,
          frameBuilder: (context, child, frame, wasSynchronouslyLoaded) {
            if (wasSynchronouslyLoaded || frame != null) {
              if (!_largeLoaded) {
                WidgetsBinding.instance.addPostFrameCallback((_) {
                  if (mounted && !_largeLoaded) {
                    setState(() => _largeLoaded = true);
                  }
                });
              }
              return child;
            }
            if (hasSeparateThumb) {
              return const SizedBox.shrink();
            }
            return const ColoredBox(
              color: Color(0xFF111111),
              child: Center(
                child: ActivityIndicator(size: 22, color: Color(0x99FFFFFF)),
              ),
            );
          },
          errorBuilder: (context, error, stack) {
            if (hasSeparateThumb) {
              return RemoteImage(
                url: widget.thumbUrl,
                fit: widget.fit,
                placeholderColor: const Color(0xFF111111),
                filterQuality: FilterQuality.medium,
              );
            }
            return const ColoredBox(
              color: Color(0xFF111111),
              child: Center(
                child: GlyphIcon(
                  Glyphs.eyeOff,
                  size: 24,
                  color: Color(0x99FFFFFF),
                ),
              ),
            );
          },
        ),
      ],
    );
  }
}

/// Hero 展开/收起穿梭层：实时插值超椭圆圆角并保底显示已缓存图像，杜绝首帧闪烁与跳变。
class _ImageHeroShuttle extends StatelessWidget {
  const _ImageHeroShuttle({
    required this.animation,
    required this.flightDirection,
    required this.fromHeroContext,
    required this.toHeroContext,
    required this.largeUrl,
    required this.thumbUrl,
    required this.sourceCornerRadius,
  });

  final Animation<double> animation;
  final HeroFlightDirection flightDirection;
  final BuildContext fromHeroContext;
  final BuildContext toHeroContext;
  final String largeUrl;
  final String thumbUrl;
  final double sourceCornerRadius;

  @override
  Widget build(BuildContext context) {
    final fromHero = fromHeroContext.widget as Hero;
    final toHero = toHeroContext.widget as Hero;
    final thumbChild = flightDirection == HeroFlightDirection.push
        ? fromHero.child
        : toHero.child;
    final fullChild = flightDirection == HeroFlightDirection.push
        ? toHero.child
        : fromHero.child;

    return AnimatedBuilder(
      animation: animation,
      builder: (context, child) {
        final raw = animation.value.clamp(0.0, 1.0);
        final t = flightDirection == HeroFlightDirection.push
            ? Curves.easeOutCubic.transform(raw)
            : Curves.easeInCubic.transform(raw);
        final radius = lerpDouble(sourceCornerRadius, 0.0, t) ?? 0.0;
        if (radius <= 0.1) return child!;
        return ClipRSuperellipse(
          borderRadius: BorderRadius.circular(radius),
          child: child,
        );
      },
      child: Stack(
        fit: StackFit.expand,
        children: [
          thumbChild,
          if (flightDirection == HeroFlightDirection.pop) fullChild,
        ],
      ),
    );
  }
}

class _LiveControls extends StatelessWidget {
  const _LiveControls({
    required this.state,
    required this.playing,
    required this.muted,
    required this.onTogglePlay,
    required this.onToggleMute,
  });

  final _LiveState state;
  final bool playing;
  final bool muted;
  final VoidCallback onTogglePlay;
  final VoidCallback onToggleMute;

  @override
  Widget build(BuildContext context) {
    final label = switch (state) {
      _LiveState.loading => '实况加载中',
      _LiveState.failed => '实况失败 · 重试',
      _LiveState.ready => playing ? '实况播放中' : '实况',
      _LiveState.idle => '实况',
    };
    final activeColor = context.colorScheme.primary;
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        GestureDetector(
          onTap: onTogglePlay,
          behavior: HitTestBehavior.opaque,
          child: Container(
            height: 36,
            padding: const EdgeInsets.symmetric(horizontal: 12),
            decoration: ShapeDecoration(
              color: playing
                  ? activeColor.withValues(alpha: 0.85)
                  : const Color(0x8A141414),
              shape: AppShape.full,
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (state == _LiveState.loading)
                  const ActivityIndicator(size: 14, color: Color(0xFFFFFFFF))
                else
                  const GlyphIcon(
                    HoboGlyphs.livePhoto,
                    size: 16,
                    color: Color(0xFFFFFFFF),
                  ),
                const SizedBox(width: 6),
                Text(
                  label,
                  style: AppTextStyle.caption1.of(context).copyWith(
                    fontSize: 12.5,
                    fontWeight: FontWeight.w600,
                    color: const Color(0xFFFFFFFF),
                  ),
                ),
              ],
            ),
          ),
        ),
        if (state == _LiveState.ready) ...[
          const SizedBox(width: 8),
          GestureDetector(
            onTap: onToggleMute,
            behavior: HitTestBehavior.opaque,
            child: Container(
              width: 36,
              height: 36,
              alignment: Alignment.center,
              decoration: const ShapeDecoration(
                color: Color(0x8A141414),
                shape: AppShape.full,
              ),
              child: GlyphIcon(
                muted ? HoboGlyphs.volumeOff : HoboGlyphs.volumeOn,
                size: 17,
                color: const Color(0xFFFFFFFF),
              ),
            ),
          ),
        ],
      ],
    );
  }
}

/// 看图页底部的正文简略框：最多三行，点一下跳到这条微博的正文。
class _CaptionBox extends StatelessWidget {
  const _CaptionBox({required this.text, required this.onTap});

  final String text;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Semantics(
      button: true,
      label: '查看微博正文',
      child: GestureDetector(
        onTap: onTap,
        behavior: HitTestBehavior.opaque,
        child: Container(
          padding: const EdgeInsets.fromLTRB(12, 10, 12, 11),
          decoration: const ShapeDecoration(
            color: Color(0x8F0B0B0B),
            shape: AppShape.md,
          ),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(
                child: Text(
                  text,
                  maxLines: 3,
                  overflow: TextOverflow.ellipsis,
                  style: AppTextStyle.subheadline
                      .of(context)
                      .copyWith(
                        color: const Color(0xF2FFFFFF),
                        height: 1.35,
                      ),
                ),
              ),
              const SizedBox(width: 8),
              const Padding(
                padding: EdgeInsets.only(top: 2),
                child: GlyphIcon(
                  HoboGlyphs.openExternal,
                  size: 14,
                  color: Color(0x8FFFFFFF),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _PhotoLikePill extends StatelessWidget {
  const _PhotoLikePill({
    required this.liked,
    required this.busy,
    required this.onTap,
  });

  final bool liked;
  final bool busy;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    const activeColor = Color(0xFFFF6B4A);
    return Semantics(
      button: true,
      label: liked ? '取消赞图片' : '赞这张图片',
      child: GestureDetector(
        onTap: onTap,
        behavior: HitTestBehavior.opaque,
        child: Container(
          height: 36,
          padding: const EdgeInsets.symmetric(horizontal: 13),
          decoration: ShapeDecoration(
            color: liked
                ? activeColor.withValues(alpha: 0.24)
                : const Color(0x8A141414),
            shape: AppShape.full,
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (busy)
                const ActivityIndicator(size: 14, color: Color(0xFFFFFFFF))
              else
                GlyphIcon(
                  liked ? HoboGlyphs.like : HoboGlyphs.likeOutline,
                  size: 16,
                  color: liked ? activeColor : const Color(0xFFFFFFFF),
                ),
              const SizedBox(width: 6),
              Text(
                liked ? '已赞' : '赞',
                style: AppTextStyle.caption1.of(context).copyWith(
                  fontSize: 12.5,
                  fontWeight: FontWeight.w600,
                  color: liked ? activeColor : const Color(0xFFFFFFFF),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _TopBar extends StatelessWidget {
  const _TopBar({
    required this.index,
    required this.total,
    required this.pic,
    required this.saving,
    this.progressLabel,
    required this.onSave,
    required this.onMore,
  });

  final int index;
  final int total;
  final Pic pic;
  final bool saving;
  final String? progressLabel;
  final VoidCallback onSave;
  final VoidCallback onMore;

  @override
  Widget build(BuildContext context) {
    final top = MediaQuery.paddingOf(context).top;
    return Container(
      padding: EdgeInsets.fromLTRB(8, top + 4, 8, 12),
      decoration: const BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [Color(0xB3000000), Color(0x00000000)],
        ),
      ),
      child: Row(
        children: [
          IconButton(
            onPressed: () => Navigator.of(context).maybePop(),
            icon: const GlyphIcon(
              Glyphs.close,
              size: 24,
              color: Color(0xFFFFFFFF),
            ),
          ),
          const Spacer(),
          Text(
            progressLabel ?? '${index + 1} / $total',
            style: AppTextStyle.footnote.of(context).copyWith(
              fontSize: 13,
              color: const Color(0xFFFFFFFF),
            ),
          ),
          const Spacer(),
          IconButton(
            // 保持可点：prism 的按钮在 onPressed 于 null / 非 null 之间来回切时，
            // 会在自己 build 的过程中把状态控制器改脏，触发框架断言。重复点击由
            // _saveCurrent 里的 _saving 挡住。
            onPressed: onSave,
            icon: saving
                ? const ActivityIndicator(size: 20, color: Color(0xFFFFFFFF))
                : const GlyphIcon(
                    HoboGlyphs.download,
                    size: 22,
                    color: Color(0xFFFFFFFF),
                  ),
            tooltip: pic.isLive ? '保存实况图' : '保存图片',
          ),
          if (pic.isLive || total > 1)
            IconButton(
              onPressed: onMore,
              icon: const GlyphIcon(
                HoboGlyphs.more,
                size: 22,
                color: Color(0xFFFFFFFF),
              ),
              tooltip: '更多选项',
            )
          else
            IconButton(
              onPressed: () => _copyLink(context),
              icon: const GlyphIcon(
                HoboGlyphs.link,
                size: 22,
                color: Color(0xFFFFFFFF),
              ),
              tooltip: '复制图片链接',
            ),
        ],
      ),
    );
  }

  void _copyLink(BuildContext context) {
    Clipboard.setData(ClipboardData(text: pic.large));
    showHoboToast(context, '图片链接已复制');
  }
}
