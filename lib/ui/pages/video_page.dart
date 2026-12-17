import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:prism_ui/icons/icons.dart';
import 'package:prism_ui/prism_ui.dart';
import 'package:provider/provider.dart';
import 'package:video_player/video_player.dart';

import '../../data/api.dart';
import '../../data/media_saver.dart';
import '../../data/models.dart';
import '../../data/repo.dart';
import '../../data/settings.dart';
import '../routes.dart';
import '../theme.dart' show formatCount;
import '../widgets/common.dart';
import '../widgets/glyphs.dart';
import '../widgets/video_seek_bar.dart';

/// 长按倍速的目标倍率：常规档按住加速到 2.0x，已设为 2.0x 时进一步加速到 3.0x。
double longPressBoostRate(VideoSpeed base) => base.rate < 2.0 ? 2.0 : 3.0;

/// 格式化播放倍速文案（例如 `2.0x`、`3.0x`）。
String formatPlaybackRate(double rate) {
  if ((rate - rate.roundToDouble()).abs() < 0.01) {
    return '${rate.toStringAsFixed(1)}x';
  }
  return '${rate}x';
}

/// 判断地址是否像是可直接交给原生播放器解码的视频流。
/// 微博视频页（`video.weibo.com/show?fid=...`）和第三方视频网页返回 false，
/// 由播放页引导到内置网页打开。
bool isDirectVideoMediaUrl(String url) {
  final trimmed = url.trim();
  if (trimmed.isEmpty) return false;
  final lower = trimmed.toLowerCase();
  final path = lower.split('?').first.split('#').first;
  if (path.endsWith('.mp4') ||
      path.endsWith('.m4v') ||
      path.endsWith('.mov') ||
      path.endsWith('.m3u8') ||
      path.endsWith('.webm')) {
    return true;
  }
  const nonVideo = [
    '.jpg',
    '.jpeg',
    '.png',
    '.gif',
    '.webp',
    '.srt',
    '.vtt',
    '.ass',
  ];
  if (nonVideo.any(path.endsWith)) return false;
  final uri = Uri.tryParse(trimmed);
  final host = uri?.host.toLowerCase() ?? '';
  if ((host.endsWith('.weibocdn.com') || host.endsWith('.sinaimg.cn')) &&
      (lower.contains('kid=unistore,video') ||
          lower.contains('label=mp4_') ||
          lower.contains('label=hevc_') ||
          lower.contains('label=flv_'))) {
    return true;
  }
  return false;
}

/// 在真正拉起 ExoPlayer 之前判断是否应当先回源刷新新鲜签名地址：
/// 信息流续看快照 / 收藏 / 历史里的视频链接往往带已过期的 `Expires`，
/// 先直接刷新能省掉 10~25 秒逐个档位 403 重试的黑屏缓冲。
bool shouldRefreshVideoBeforePlayback(
  VideoInfo video,
  VideoQuality? selected, {
  DateTime? now,
}) {
  if (video.statusId.trim().isEmpty) return false;
  final primary = normalizeMediaUrl(selected?.url ?? video.url);
  if (primary.isEmpty || !isDirectVideoMediaUrl(primary)) return true;
  if (isMediaUrlExpired(primary, now: now)) return true;
  return false;
}

/// 回源拿到新鲜清晰度列表后，尽量对齐用户刚才选中（或偏好）的那一档清晰度。
VideoQuality? matchQualityAfterRefresh(
  VideoInfo fresh,
  VideoQuality? preferred,
) {
  if (preferred == null || fresh.qualities.isEmpty) return fresh.current;
  final targetLabel = preferred.label.trim();
  if (targetLabel.isNotEmpty) {
    for (final q in fresh.qualities) {
      if (q.label.trim() == targetLabel) return q;
    }
  }
  if (preferred.height > 0) {
    for (final q in fresh.qualities) {
      if (q.height == preferred.height) return q;
    }
  }
  return fresh.current;
}

/// 单次播放器初始化尝试：包含目标地址、请求头与命中的清晰度档位。
class VideoPlaybackAttempt {
  const VideoPlaybackAttempt({
    required this.url,
    required this.referer,
    required this.userAgent,
    this.quality,
  });

  final String url;
  final String referer;
  final String userAgent;
  final VideoQuality? quality;
}

/// 为一次视频加载规划尝试顺序：
/// - 始终先把微博系明文 `http://` 归一化为 `https://`（兼容旧收藏/历史里留存的地址）；
/// - 针对当前档位依次尝试 `m.weibo.cn` 与 `weibo.com` Referer；
/// - 首次加载（[allowFallback] = true）时，把其余未过期清晰度档位也排进候选，
///   任一单档 403 / 签名过期 / 编码不支持时自动回退到可播档位。
List<VideoPlaybackAttempt> buildVideoPlaybackAttempts(
  VideoInfo video,
  VideoQuality? selected, {
  required bool allowFallback,
  DateTime? now,
}) {
  final out = <VideoPlaybackAttempt>[];
  final seen = <String>{};

  void addPair(String rawUrl, VideoQuality? quality, {bool withDesktop = false}) {
    final normalized = normalizeMediaUrl(rawUrl);
    if (!isDirectVideoMediaUrl(normalized)) return;
    final candidates = <String>[
      if (normalized.toLowerCase().startsWith('http://'))
        'https://${normalized.substring(7)}',
      normalized,
    ];
    for (final url in candidates) {
      if (seen.add('$url|m')) {
        out.add(
          VideoPlaybackAttempt(
            url: url,
            referer: 'https://m.weibo.cn/',
            userAgent: Api.webUa,
            quality: quality,
          ),
        );
      }
      if (withDesktop && seen.add('$url|w')) {
        out.add(
          VideoPlaybackAttempt(
            url: url,
            referer: 'https://weibo.com/',
            userAgent: Api.desktopUa,
            quality: quality,
          ),
        );
      }
    }
  }

  final primaryUrl = selected?.url ?? video.url;
  addPair(primaryUrl, selected, withDesktop: true);

  if (!allowFallback) return out;

  final freshQualities = <VideoQuality>[];
  final expiredQualities = <VideoQuality>[];
  for (final quality in video.qualities) {
    if (isMediaUrlExpired(quality.url, now: now)) {
      expiredQualities.add(quality);
    } else {
      freshQualities.add(quality);
    }
  }
  for (final quality in [...freshQualities, ...expiredQualities]) {
    addPair(quality.url, quality);
  }
  if (video.url.isNotEmpty) {
    addPair(video.url, video.current);
  }
  return out;
}

/// 视频播放。微博 CDN 只认带 Referer 的请求，所以给播放器带上请求头；
/// 如果拿到的不是直链（视频页 / 第三方站点），退回内置浏览器。
///
/// [videos] 是整条微博的视频序列：多视频微博（`mix_media_info` / 多视频）点任意一格
/// 进来都在这里，可以按序号切、播完自动接下一段。
///
/// 两条硬规矩（都是实测踩出来的）：
///
/// 1. 横屏视频要能全屏：进全屏时把系统方向锁到横屏、隐藏状态栏与导航条，
///    只留一层浮在画面上的控件；返回键先退全屏，再按才离开本页。
/// 2. 进度条必须自己声明横向拖动。本页是 prism 的 `CardPageRoute`，整页外面挂着
///    `DragBackRouteMixin` 的横向拖拽识别器；进度条原来只有 `onTapDown`，
///    手指一横向移动就没有任何成员接管，竞技场里只剩跟手返回，
///    于是「拖进度条」变成「把整页往右拖」。声明了横向拖动之后，
///    进度条在命中测试里更深、先进竞技场，拖动归它、页面不动。
class VideoPage extends StatefulWidget {
  const VideoPage({
    super.key,
    required this.videos,
    this.initialIndex = 0,
    this.status,
  });

  final List<VideoInfo> videos;
  final int initialIndex;

  /// 可选：打开时已知的所属微博快照，用于直接展示点赞状态与点赞数。
  final Status? status;

  @override
  State<VideoPage> createState() => _VideoPageState();
}

class _VideoPageState extends State<VideoPage> {
  VideoPlayerController? _controller;
  bool _loading = true;
  String? _error;

  /// 整条微博的视频序列与当前第几个。空列表兜一条空视频，后面的错误分支照旧提示。
  late final List<VideoInfo> _videos = widget.videos.isEmpty
      ? const [VideoInfo(title: '', cover: '', url: '')]
      : List<VideoInfo>.from(widget.videos);
  late int _index = widget.initialIndex.clamp(0, _videos.length - 1);
  VideoInfo get _video => _videos[_index];

  /// 播完自动接下一段时防止重入。
  bool _advancing = false;
  late VideoQuality? _quality = _video.current;
  late VideoSpeed _speed = VideoSpeed.normal;

  /// 记录当前正在播放的有效直链与请求头，下载时直接复用并避开过期的快照地址。
  String? _activeUrl;
  String? _activeQualityUrl;
  String _activeReferer = 'https://m.weibo.cn/';
  String _activeUserAgent = Api.webUa;
  bool _activeUseCookie = true;

  /// 防止连续切条/切清晰度时旧的异步初始化结果覆盖新状态。
  int _initEpoch = 0;

  /// 长按临时倍速；松手或取消时清零并恢复到 [_speed]。
  double? _boostRate;
  bool _saving = false;
  double _saveProgress = 0;

  /// 全屏中：方向锁横屏、系统栏隐藏、顶栏与底栏都浮在画面上。
  bool _fullscreen = false;

  /// 全屏时控件静止几秒自动淡出，点一下画面再叫回来。
  bool _controlsVisible = true;
  Timer? _hideTimer;

  // 当前视频对应微博的点赞状态（点赞后同步进入「我的赞 → 视频」）。
  bool _liked = false;
  int _likeCount = 0;
  bool _liking = false;
  String _loadedLikeStatusId = '';

  /// 当前主题亮度：本页是纯黑底，离开时要把状态栏图标改回主题那一档。
  Brightness _themeBrightness = Brightness.light;

  String get _url => normalizeMediaUrl(_quality?.url ?? _video.url);

  String get _likeStatusId {
    final fromVideo = _video.statusId.trim();
    if (fromVideo.isNotEmpty) return fromVideo;
    return widget.status?.id.trim() ?? '';
  }

  @override
  void initState() {
    super.initState();
    // 倍速跟着设置走：上一篇调过的档，下一篇打开还是它。
    _speed = context.read<Settings>().videoSpeed;
    final initialStatus = widget.status;
    if (initialStatus != null &&
        initialStatus.id.isNotEmpty &&
        (_video.statusId.isEmpty || initialStatus.id == _video.statusId)) {
      _liked = initialStatus.liked;
      _likeCount = initialStatus.attitudes;
      _loadedLikeStatusId = initialStatus.id;
    }
    WidgetsBinding.instance.addPostFrameCallback((_) {
      unawaited(_init());
      unawaited(_ensureLikeState());
    });
  }

  Future<void> _ensureLikeState() async {
    final statusId = _likeStatusId;
    if (statusId.isEmpty || statusId == _loadedLikeStatusId) return;
    _loadedLikeStatusId = statusId;
    try {
      final status = await context.read<Repo>().detail(statusId);
      if (!mounted || status == null || _likeStatusId != statusId) return;
      setState(() {
        _liked = status.liked;
        _likeCount = status.attitudes;
      });
    } on Object {
      // 拉不到详情不影响视频播放与手动点赞。
    }
  }

  Future<void> _toggleLike() async {
    final statusId = _likeStatusId;
    if (statusId.isEmpty || _liking) return;
    final repo = context.read<Repo>();
    if (!repo.hasSession()) {
      showHoboToast(context, '登录后可点赞', level: BannerLevel.warning);
      openLogin(context);
      return;
    }
    final prevLiked = _liked;
    final prevCount = _likeCount;
    if (!prevLiked && context.read<Settings>().confirmLike) {
      final ok = await showHoboConfirm(
        context,
        title: '确认点赞？',
        confirmText: '点赞',
      );
      if (ok != true || !mounted) return;
    }
    HapticFeedback.lightImpact();
    setState(() {
      _liking = true;
      _liked = !prevLiked;
      _likeCount = (prevCount + (prevLiked ? -1 : 1)).clamp(0, 1 << 30);
    });
    try {
      await repo.like(statusId, liked: prevLiked);
      if (mounted) {
        showHoboToast(context, prevLiked ? '已取消赞' : '已赞');
      }
    } on Object catch (e) {
      if (mounted) {
        setState(() {
          _liked = prevLiked;
          _likeCount = prevCount;
        });
        showHoboToast(context, e.toString(), level: BannerLevel.error);
      }
    } finally {
      if (mounted) setState(() => _liking = false);
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _themeBrightness = Theme.of(context).brightness;
  }

  @override
  void dispose() {
    _hideTimer?.cancel();
    // 页面被回退时可能还在全屏里：把方向和系统栏还回去，别让下一页面卡在横屏。
    if (_fullscreen) _restoreSystemChrome();
    // 本页把状态栏图标改成了白色，回退后要恢复成当前主题那一档
    // （prism 只在主题变化时下发一次，不会替我们收尾）。
    SystemChrome.setSystemUIOverlayStyle(
      _themeBrightness == Brightness.dark
          ? SystemUiOverlayStyle.light
          : SystemUiOverlayStyle.dark,
    );
    _controller?.dispose();
    super.dispose();
  }

  void _restoreSystemChrome() {
    unawaited(
      SystemChrome.setPreferredOrientations(DeviceOrientation.values),
    );
    unawaited(SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge));
  }

  bool _preferDesktopRefresh(VideoInfo video) =>
      video.qualities.length > 2 ||
      video.qualities.any((q) => q.height >= 1080 || q.width >= 1920);

  Future<VideoInfo?> _refreshVideoInfo() async {
    final statusId = _video.statusId.trim();
    if (statusId.isEmpty) return null;
    try {
      final status = await context.read<Repo>().refreshStatusForVideo(
        statusId,
        preferDesktop: _preferDesktopRefresh(_video),
      );
      if (status != null && mounted && _likeStatusId == statusId) {
        setState(() {
          _liked = status.liked;
          _likeCount = status.attitudes;
          _loadedLikeStatusId = status.id;
        });
      }
      final freshList = status?.videos.isNotEmpty == true
          ? status!.videos
          : (status?.retweeted?.videos ?? const <VideoInfo>[]);
      if (freshList.length == _videos.length) {
        for (var i = 0; i < freshList.length; i++) {
          if (freshList[i].url.isNotEmpty) {
            _videos[i] = freshList[i];
          }
        }
      }
      final fresh =
          status?.videoAt(_video.index) ??
          status?.retweeted?.videoAt(_video.index) ??
          status?.video ??
          status?.retweeted?.video;
      if (fresh == null || fresh.url.isEmpty) return null;
      return fresh;
    } on Object {
      return null;
    }
  }

  /// 切到本条的另一个视频：先停旧控制器，再按新地址走一次 [_init]。
  ///
  /// 全屏中切条不退出全屏，方向锁与系统栏保持不动，看起来像播放列表翻页。
  Future<void> _switchTo(int index) async {
    if (index < 0 || index >= _videos.length || index == _index) {
      _advancing = false;
      return;
    }
    final previous = _controller;
    _hideTimer?.cancel();
    setState(() {
      _controller = null;
      _activeUrl = null;
      _activeQualityUrl = null;
      _index = index;
      _quality = _video.current;
      _error = null;
      _loading = true;
      _boostRate = null;
    });
    await previous?.dispose();
    if (!mounted) return;
    unawaited(_ensureLikeState());
    await _init();
    if (mounted) setState(() => _advancing = false);
  }

  /// 当前这段播完了：还有下一段就自动接上（整条微博连着看完）。
  void _onControllerTick() {
    final controller = _controller;
    if (controller == null || !controller.value.isCompleted) return;
    if (_advancing || _index + 1 >= _videos.length) return;
    _advancing = true;
    unawaited(_switchTo(_index + 1));
  }

  Future<bool> _init({
    Duration? startAt,
    bool play = true,
    bool allowRefresh = true,
  }) async {
    final epoch = ++_initEpoch;
    final switching = _controller != null;

    // 快照 / 收藏 / 历史里的视频地址签名往往已过期：直接先回源拿新鲜地址，
    // 不让 ExoPlayer 对每个过期清晰度白等 3 秒多才 403。
    if (allowRefresh && shouldRefreshVideoBeforePlayback(_video, _quality)) {
      final preferred = _quality;
      final fresh = await _refreshVideoInfo();
      if (!mounted || epoch != _initEpoch) return false;
      if (fresh != null && fresh.url.isNotEmpty) {
        setState(() {
          _videos[_index] = fresh;
          _quality = switching
              ? matchQualityAfterRefresh(fresh, preferred)
              : fresh.current;
        });
        return _init(startAt: startAt, play: play, allowRefresh: false);
      }
    }

    final attempts = buildVideoPlaybackAttempts(
      _video,
      _quality,
      allowFallback: !switching,
    );
    if (attempts.isEmpty) {
      if (!switching && allowRefresh && _video.statusId.isNotEmpty) {
        final fresh = await _refreshVideoInfo();
        if (!mounted || epoch != _initEpoch) return false;
        if (fresh != null) {
          setState(() {
            _videos[_index] = fresh;
            _quality = fresh.current;
          });
          return _init(startAt: startAt, play: play, allowRefresh: false);
        }
      }
      setState(() {
        _loading = false;
        _error = '这一条不是视频直链';
      });
      return false;
    }

    final repo = context.read<Repo>();
    final cookie = repo.cookie();
    final primaryNormalized = normalizeMediaUrl(_quality?.url ?? _video.url);
    var primaryProbed = 0;
    var primarySkipped = 0;
    Object? lastError;

    for (final attempt in attempts) {
      if (!mounted || epoch != _initEpoch) return false;

      // 未刷新前如果轮到了已过期的兜底档位，不再硬塞给 ExoPlayer，立刻转入回源刷新。
      if (!switching &&
          allowRefresh &&
          _video.statusId.isNotEmpty &&
          isMediaUrlExpired(attempt.url)) {
        break;
      }

      // 轻量 2 字节预检：100ms 内识别 403/404 过期或失效链接，并把明文跳转升级成 HTTPS。
      var useCookie = cookie != null && cookie.isNotEmpty;
      var probe = await Api.probeVideoUrl(
        attempt.url,
        cookie: useCookie ? cookie : null,
        referer: attempt.referer,
        userAgent: attempt.userAgent,
      );
      if (!mounted || epoch != _initEpoch) return false;
      if (probe.shouldSkip && useCookie) {
        final noCookieProbe = await Api.probeVideoUrl(
          attempt.url,
          referer: attempt.referer,
          userAgent: attempt.userAgent,
        );
        if (!mounted || epoch != _initEpoch) return false;
        if (!noCookieProbe.shouldSkip) {
          probe = noCookieProbe;
          useCookie = false;
        }
      }

      final isPrimary = attempt.url == primaryNormalized;
      if (isPrimary) primaryProbed++;
      if (probe.shouldSkip) {
        lastError = ApiHttpException(probe.statusCode, '');
        if (isPrimary) {
          primarySkipped++;
          // 主清晰度的移动端/桌面端 Referer 均明确 403/404 时，说明整组签名已失效，
          // 立刻跳出刷新，不再浪费时间挨个探测其它同样失效的清晰度。
          if (!switching &&
              allowRefresh &&
              _video.statusId.isNotEmpty &&
              primarySkipped >= 2 &&
              (probe.statusCode == 403 ||
                  probe.statusCode == 404 ||
                  probe.statusCode == 410)) {
            break;
          }
        }
        continue;
      }

      final playUrl = probe.finalUrl;
      final controller = VideoPlayerController.networkUrl(
        Uri.parse(playUrl),
        httpHeaders: {
          'Referer': attempt.referer,
          'User-Agent': attempt.userAgent,
          if (useCookie) 'Cookie': cookie!,
        },
      );
      try {
        await controller.initialize().timeout(const Duration(seconds: 15));
        if (!mounted || epoch != _initEpoch) {
          await controller.dispose();
          return false;
        }
        final previous = _controller;
        setState(() {
          _controller = controller;
          if (attempt.quality != null) _quality = attempt.quality;
          _activeUrl = playUrl;
          _activeQualityUrl = normalizeMediaUrl(
            attempt.quality?.url ?? _video.url,
          );
          _activeReferer = attempt.referer;
          _activeUserAgent = attempt.userAgent;
          _activeUseCookie = useCookie;
          _boostRate = null;
          _loading = false;
          _error = null;
        });
        await previous?.dispose();
        // 换清晰度会新建控制器，倍速得重新设一遍。
        await controller.setPlaybackSpeed(_speed.rate);
        // 播完自动接下一段：多视频微博从第一段一路看完，不必回卡片点第二次。
        controller.addListener(_onControllerTick);
        if (startAt != null && startAt > Duration.zero) {
          await controller.seekTo(startAt);
        }
        if (play) await controller.play();
        return true;
      } on Object catch (e) {
        lastError = e;
        await controller.dispose();
        if (!mounted || epoch != _initEpoch) return false;
      }
    }

    // 首次加载或切换清晰度因签名过期/404 失败时，回源拉一次最新详情再重试一轮。
    if (allowRefresh && _video.statusId.isNotEmpty && primaryProbed >= 0) {
      final preferred = _quality;
      final fresh = await _refreshVideoInfo();
      if (!mounted || epoch != _initEpoch) return false;
      if (fresh != null && fresh.url.isNotEmpty) {
        setState(() {
          _videos[_index] = fresh;
          _quality = switching
              ? matchQualityAfterRefresh(fresh, preferred)
              : fresh.current;
        });
        return _init(startAt: startAt, play: play, allowRefresh: false);
      }
    }

    // 换清晰度失败时保留原来那一档，别把正在看的画面弄没。
    if (!mounted || epoch != _initEpoch) return false;
    if (_controller != null) {
      setState(() => _loading = false);
      showHoboToast(context, '切换清晰度失败：$lastError', level: BannerLevel.error);
      return false;
    }
    setState(() {
      _loading = false;
      _error = lastError?.toString() ?? '视频加载失败';
    });
    return false;
  }

  void _toggle() {
    final controller = _controller;
    if (controller == null) return;
    _endLongPressSpeed();
    setState(() {
      if (controller.value.isPlaying) {
        controller.pause();
      } else {
        controller.play();
      }
    });
  }

  void _startLongPressSpeed() {
    final controller = _controller;
    if (controller == null || _loading) return;
    if (!controller.value.isInitialized || !controller.value.isPlaying) return;
    final target = longPressBoostRate(_speed);
    HapticFeedback.lightImpact();
    setState(() => _boostRate = target);
    unawaited(controller.setPlaybackSpeed(target));
  }

  void _endLongPressSpeed() {
    if (_boostRate == null) return;
    setState(() => _boostRate = null);
    final controller = _controller;
    if (controller != null && controller.value.isInitialized) {
      unawaited(controller.setPlaybackSpeed(_speed.rate));
    }
  }

  // ---------------------------------------------------------------------------
  // 全屏
  // ---------------------------------------------------------------------------

  /// 重置「控件自动隐藏」计时。非全屏时控件永远可见，只把计时器停掉。
  void _bumpControls() {
    _hideTimer?.cancel();
    if (!_controlsVisible) setState(() => _controlsVisible = true);
    if (!_fullscreen) return;
    _hideTimer = Timer(const Duration(seconds: 4), () {
      if (!mounted || !_fullscreen) return;
      setState(() => _controlsVisible = false);
    });
  }

  /// 全屏下点画面：有控件就收起，没有就叫回来。
  void _toggleControls() {
    if (!_fullscreen) return;
    _hideTimer?.cancel();
    setState(() => _controlsVisible = !_controlsVisible);
    if (_controlsVisible) _bumpControls();
  }

  void _onScrubChanged(bool scrubbing) {
    _hideTimer?.cancel();
    // 松手之后重新开始倒计时，别在拖到一半时把控件淡掉。
    if (!scrubbing) _bumpControls();
  }

  Future<void> _setFullscreen(bool value) async {
    if (_fullscreen == value) return;
    _hideTimer?.cancel();
    setState(() {
      _fullscreen = value;
      _controlsVisible = true;
    });
    if (value) {
      // 只有横向视频才转屏：竖视频（9:16）硬转成横的只会越看越小。
      final aspect = _controller?.value.aspectRatio ?? 16 / 9;
      if (aspect > 1.05) {
        await SystemChrome.setPreferredOrientations(const [
          DeviceOrientation.landscapeLeft,
          DeviceOrientation.landscapeRight,
        ]);
      }
      await SystemChrome.setEnabledSystemUIMode(SystemUiMode.immersiveSticky);
      if (mounted) _bumpControls();
    } else {
      await SystemChrome.setPreferredOrientations(DeviceOrientation.values);
      await SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
      if (mounted) _bumpControls();
    }
  }

  // ---------------------------------------------------------------------------
  // 清晰度 / 倍速 / 保存
  // ---------------------------------------------------------------------------

  Future<void> _pickQuality() async {
    final qualities = _video.qualities;
    if (qualities.length < 2) return;
    final picked = await showHoboChoices<VideoQuality>(
      context,
      title: '清晰度',
      choices: [
        for (final quality in qualities)
          HoboChoice(
            value: quality,
            label: quality.label,
            subtitle: quality.detail.isEmpty ? null : quality.detail,
            selected: normalizeMediaUrl(quality.url) == _url,
          ),
      ],
    );
    if (picked == null || !mounted || normalizeMediaUrl(picked.url) == _url) {
      return;
    }
    final position = _controller?.value.position ?? Duration.zero;
    final wasPlaying = _controller?.value.isPlaying ?? true;
    final previous = _quality;
    setState(() {
      _quality = picked;
      _loading = true;
    });
    final ok = await _init(startAt: position, play: wasPlaying);
    if (!ok && mounted) setState(() => _quality = previous);
  }

  /// 播放列表：把这条微博的几段视频按序号列出来，直接跳到某一段。
  Future<void> _pickVideo() async {
    if (_videos.length < 2) return;
    final picked = await showHoboChoices<int>(
      context,
      title: '这条微博共 ${_videos.length} 个视频',
      choices: [
        for (var i = 0; i < _videos.length; i++)
          HoboChoice(
            value: i,
            label: _videos[i].title.isEmpty ? '视频 ${i + 1}' : _videos[i].title,
            subtitle: [
              '第 ${i + 1} 个',
              if (_videos[i].durationLabel.isNotEmpty) _videos[i].durationLabel,
            ].join(' · '),
            selected: i == _index,
          ),
      ],
    );
    if (picked == null || !mounted) return;
    await _switchTo(picked);
  }

  bool get _hasPrevious => _index > 0;

  bool get _hasNext => _index + 1 < _videos.length;

  void _step(int delta) => unawaited(_switchTo(_index + delta));

  Future<void> _pickSpeed() async {
    final picked = await showHoboChoices<VideoSpeed>(
      context,
      title: '播放速度',
      choices: [
        for (final speed in VideoSpeed.values)
          HoboChoice(
            value: speed,
            label: speed.label,
            subtitle: speed == VideoSpeed.normal ? '原速' : null,
            selected: speed == _speed,
          ),
      ],
    );
    if (picked == null || !mounted || picked == _speed) return;
    setState(() => _speed = picked);
    // 记进设置：退出播放器后再进来还是这一档。
    context.read<Settings>().applyVideoSpeed(picked);
    await _controller?.setPlaybackSpeed(picked.rate);
  }

  Future<void> _save() async {
    if (_saving) return;
    setState(() {
      _saving = true;
      _saveProgress = 0;
    });
    final repo = context.read<Repo>();
    final cookie = repo.cookie();
    try {
      var targetUrl = (_activeUrl != null && _activeQualityUrl == _url)
          ? _activeUrl!
          : _url;
      var referer = _activeReferer;
      var userAgent = _activeUserAgent;
      var useCookie = _activeUseCookie;
      var refreshed = false;

      // 正在缓冲或快照地址已过期时，下载前先回源拿新鲜链接，避免直接撞 403/404。
      if ((targetUrl.isEmpty || isMediaUrlExpired(targetUrl)) &&
          _video.statusId.isNotEmpty) {
        final preferred = _quality;
        final fresh = await _refreshVideoInfo();
        refreshed = true;
        if (mounted && fresh != null && fresh.url.isNotEmpty) {
          final matched = matchQualityAfterRefresh(fresh, preferred);
          setState(() {
            _videos[_index] = fresh;
            if (_controller == null) _quality = matched;
          });
          targetUrl = normalizeMediaUrl(matched?.url ?? fresh.url);
          referer = 'https://m.weibo.cn/';
          userAgent = Api.webUa;
          useCookie = true;
        }
      }

      Future<void> tryDownload(String url) => MediaSaver.saveVideo(
        url,
        cookie: useCookie ? cookie : null,
        referer: referer,
        userAgent: userAgent,
        onProgress: (received, total) {
          if (!mounted || total <= 0) return;
          setState(() => _saveProgress = received / total);
        },
      );

      try {
        await tryDownload(targetUrl);
      } on Object catch (firstError) {
        final retryable =
            firstError is ApiException ||
            (firstError is ApiHttpException &&
                (firstError.code == 403 ||
                    firstError.code == 404 ||
                    firstError.code == 410));
        if (!retryable) rethrow;
        // 403 / 404 / 签名失效：回源刷新并依次尝试新鲜档位。
        final candidates = <String>[];
        if (!refreshed && _video.statusId.isNotEmpty) {
          final preferred = _quality;
          final fresh = await _refreshVideoInfo();
          if (fresh != null && fresh.url.isNotEmpty) {
            final matched = matchQualityAfterRefresh(fresh, preferred);
            if (mounted) {
              setState(() {
                _videos[_index] = fresh;
                if (_controller == null) _quality = matched;
              });
            }
            final freshPrimary = normalizeMediaUrl(matched?.url ?? fresh.url);
            if (freshPrimary.isNotEmpty) candidates.add(freshPrimary);
            for (final q in fresh.qualities) {
              final u = normalizeMediaUrl(q.url);
              if (u.isNotEmpty && !candidates.contains(u)) candidates.add(u);
            }
          }
        }
        for (final q in _video.qualities) {
          final u = normalizeMediaUrl(q.url);
          if (u.isNotEmpty &&
              u != targetUrl &&
              !isMediaUrlExpired(u) &&
              !candidates.contains(u)) {
            candidates.add(u);
          }
        }
        if (candidates.isEmpty) rethrow;
        Object? lastErr = firstError;
        var ok = false;
        referer = 'https://m.weibo.cn/';
        userAgent = Api.webUa;
        useCookie = true;
        for (final candidate in candidates) {
          try {
            await tryDownload(candidate);
            ok = true;
            break;
          } on Object catch (e) {
            lastErr = e;
          }
        }
        if (!ok) throw lastErr!;
      }

      if (mounted) showHoboToast(context, '已保存视频到相册');
    } on Object catch (e) {
      if (mounted) {
        showHoboToast(context, '保存失败：$e', level: BannerLevel.error);
      }
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  // ---------------------------------------------------------------------------
  // 构建
  // ---------------------------------------------------------------------------

  @override
  Widget build(BuildContext context) {
    final controller = _controller;
    final topInset = MediaQuery.paddingOf(context).top;
    return AnnotatedRegion<SystemUiOverlayStyle>(
      // 整页纯黑：状态栏 / 导航条图标必须用亮色，否则深色图标和背景糊成一片，
      // 看起来就像「进了播放页状态栏没了」。离开时在 dispose 里还原。
      value: const SystemUiOverlayStyle(
        statusBarColor: Color(0x00000000),
        statusBarIconBrightness: Brightness.light,
        statusBarBrightness: Brightness.dark,
        systemNavigationBarColor: Color(0xFF000000),
        systemNavigationBarIconBrightness: Brightness.light,
        systemNavigationBarDividerColor: Color(0x00000000),
      ),
      child: PopScope(
        // 全屏时先把返回键吃掉：第一下退全屏，第二下才关页面。
        canPop: !_fullscreen,
        onPopInvokedWithResult: (didPop, _) {
          if (!didPop && _fullscreen) unawaited(_setFullscreen(false));
        },
        child: ColoredBox(
          color: const Color(0xFF000000),
          child: Stack(
            children: [
              Positioned.fill(child: _buildVideo()),
              Positioned(
                left: 0,
                right: 0,
                top: 0,
                child: _chrome(
                  Listener(
                    onPointerDown: (_) => _bumpControls(),
                    child: _buildTopBar(context),
                  ),
                ),
              ),
              if (_boostRate != null)
                Positioned(
                  left: 0,
                  right: 0,
                  top: topInset + 58,
                  child: IgnorePointer(
                    child: Center(child: _BoostSpeedBadge(rate: _boostRate!)),
                  ),
                ),
              if (controller != null)
                Positioned(
                  left: 0,
                  right: 0,
                  bottom: 0,
                  child: _chrome(
                    Listener(
                      onPointerDown: (_) => _bumpControls(),
                      child: _Controls(
                        controller: controller,
                        speed: _speed,
                        boostRate: _boostRate,
                        fullscreen: _fullscreen,
                        onPickSpeed: _pickSpeed,
                        onToggle: _toggle,
                        onToggleFullscreen: () =>
                            unawaited(_setFullscreen(!_fullscreen)),
                        onScrubChanged: _onScrubChanged,
                        playlist: _videos.length > 1,
                        onPrevious: _hasPrevious ? () => _step(-1) : null,
                        onNext: _hasNext ? () => _step(1) : null,
                        canLike: _likeStatusId.isNotEmpty,
                        liked: _liked,
                        likeCount: _likeCount,
                        onToggleLike: _toggleLike,
                      ),
                    ),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }

  /// 全屏时给顶栏 / 底栏套一层淡入淡出；非全屏原样返回，不做多余的重建。
  Widget _chrome(Widget child) {
    if (!_fullscreen) return child;
    return AnimatedOpacity(
      opacity: _controlsVisible ? 1 : 0,
      duration: const Duration(milliseconds: 180),
      curve: Curves.easeOut,
      child: IgnorePointer(ignoring: !_controlsVisible, child: child),
    );
  }

  Widget _buildTopBar(BuildContext context) {
    final padding = MediaQuery.paddingOf(context);
    return Container(
      padding: EdgeInsets.fromLTRB(
        8 + padding.left,
        padding.top + 4,
        8 + padding.right,
        12,
      ),
      decoration: const BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [Color(0x99000000), Color(0x00000000)],
        ),
      ),
      child: Row(
        children: [
          IconButton(
            onPressed: () {
              if (_fullscreen) {
                unawaited(_setFullscreen(false));
              } else {
                Navigator.of(context).maybePop();
              }
            },
            tooltip: _fullscreen ? '退出全屏' : '返回',
            icon: const GlyphIcon(
              Glyphs.chevronBack,
              size: 24,
              color: Color(0xFFFFFFFF),
            ),
          ),
          Expanded(
            child: Row(
              children: [
                Flexible(
                  child: Text(
                    _saving
                        ? '正在下载 ${(_saveProgress * 100).round()}%'
                        : (_video.title.isEmpty ? '视频' : _video.title),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: AppTextStyle.footnote.of(context).copyWith(
                      fontSize: 14,
                      color: const Color(0xFFFFFFFF),
                    ),
                  ),
                ),
                // 多视频微博：标题后面挂一个「第几个 / 共几个」，点了就是播放列表。
                if (_videos.length > 1) ...[
                  const SizedBox(width: 6),
                  GestureDetector(
                    onTap: _pickVideo,
                    behavior: HitTestBehavior.opaque,
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 7,
                        vertical: 2,
                      ),
                      decoration: const ShapeDecoration(
                        color: Color(0x33FFFFFF),
                        shape: AppShape.full,
                      ),
                      child: Text(
                        '${_index + 1}/${_videos.length}',
                        style: AppTextStyle.caption1.of(context).copyWith(
                          fontSize: 11,
                          fontWeight: FontWeight.w600,
                          color: const Color(0xFFFFFFFF),
                        ),
                      ),
                    ),
                  ),
                ],
              ],
            ),
          ),
          if (_videos.length > 1)
            IconButton(
              onPressed: _pickVideo,
              tooltip: '本微博的视频列表',
              icon: const GlyphIcon(
                HoboGlyphs.list,
                size: 20,
                color: Color(0xFFFFFFFF),
              ),
            ),
          if (_video.qualities.length > 1)
            TextButton(
              onPressed: _pickQuality,
              child: Text(
                _quality?.label ?? '清晰度',
                style: AppTextStyle.footnote.of(context).copyWith(
                  fontSize: 13,
                  color: const Color(0xFFFFFFFF),
                ),
              ),
            ),
          IconButton(
            onPressed: _save,
            tooltip: '保存视频',
            icon: _saving
                ? const ActivityIndicator(size: 20, color: Color(0xFFFFFFFF))
                : const GlyphIcon(
                    HoboGlyphs.download,
                    size: 20,
                    color: Color(0xFFFFFFFF),
                  ),
          ),
          IconButton(
            onPressed: () =>
                openWeb(context, _url, title: _video.title),
            tooltip: '用网页打开',
            icon: const GlyphIcon(
              HoboGlyphs.link,
              size: 20,
              color: Color(0xFFFFFFFF),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildVideo() {
    final controller = _controller;
    if (controller == null) {
      if (_loading) {
        return const Center(
          child: ActivityIndicator(size: 28, color: Color(0xFFFFFFFF)),
        );
      }
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(28),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                _error ?? '视频加载失败',
                textAlign: TextAlign.center,
                style: AppTextStyle.footnote.of(context).copyWith(
                  color: const Color(0xFFFFFFFF),
                ),
              ),
              const SizedBox(height: 12),
              TextButton(
                onPressed: () =>
                    openWeb(context, _url, title: _video.title),
                child: const Text('用网页打开'),
              ),
            ],
          ),
        ),
      );
    }
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      // 全屏里单击是「叫出 / 收起控件」，普通模式还是播放暂停。
      onTap: _fullscreen ? _toggleControls : _toggle,
      onLongPressStart: (_) {
        _bumpControls();
        _startLongPressSpeed();
      },
      onLongPressEnd: (_) => _endLongPressSpeed(),
      onLongPressCancel: _endLongPressSpeed,
      child: Center(
        child: AspectRatio(
          aspectRatio: controller.value.aspectRatio == 0
              ? 16 / 9
              : controller.value.aspectRatio,
          // 播放状态要跟着控制器走：换清晰度后 play() 不会触发本页重建，
          // 不监听的话暂停图标会一直挂在那儿。
          child: ValueListenableBuilder<VideoPlayerValue>(
            valueListenable: controller,
            builder: (context, value, child) => Stack(
              fit: StackFit.expand,
              children: [
                child!,
                if (!value.isPlaying) const Center(child: _PlayOverlay()),
                if (_loading)
                  const Center(
                    child: ActivityIndicator(
                      size: 28,
                      color: Color(0xFFFFFFFF),
                    ),
                  ),
              ],
            ),
            child: VideoPlayer(controller),
          ),
        ),
      ),
    );
  }
}

class _BoostSpeedBadge extends StatelessWidget {
  const _BoostSpeedBadge({required this.rate});

  final double rate;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 7),
      decoration: const ShapeDecoration(
        color: Color(0xB3000000),
        shape: AppShape.full,
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          const GlyphIcon(
            HoboGlyphs.fastForward,
            size: 16,
            color: Color(0xFFFFFFFF),
          ),
          const SizedBox(width: 6),
          Text(
            '${formatPlaybackRate(rate)} 倍速播放中',
            style: AppTextStyle.caption1.of(context).copyWith(
              fontSize: 12.5,
              fontWeight: FontWeight.w600,
              color: const Color(0xFFFFFFFF),
            ),
          ),
        ],
      ),
    );
  }
}

class _PlayOverlay extends StatelessWidget {
  const _PlayOverlay();

  @override
  Widget build(BuildContext context) {
    return Container(
      width: 60,
      height: 60,
      alignment: Alignment.center,
      decoration: const ShapeDecoration(
        color: Color(0x73000000),
        shape: AppShape.full,
      ),
      child: const Padding(
        padding: EdgeInsets.only(left: 4),
        child: GlyphIcon(HoboGlyphs.play, size: 26, color: Color(0xFFFFFFFF)),
      ),
    );
  }
}

/// 底部控制条：一条整宽的进度条 + 一排按钮。
///
/// 进度条单独占一整行（原来是夹在时间文字中间、高 4dp 的一小段），
/// 既给了手指一个像样的落点，也顺手把「点了没反应」修掉：
/// 命中区 32dp、按下立刻跳到对应位置、横向拖动持续跟手。
class _Controls extends StatefulWidget {
  const _Controls({
    required this.controller,
    required this.speed,
    this.boostRate,
    required this.onPickSpeed,
    required this.onToggle,
    required this.onToggleFullscreen,
    required this.fullscreen,
    required this.onScrubChanged,
    this.playlist = false,
    this.onPrevious,
    this.onNext,
    this.canLike = false,
    this.liked = false,
    this.likeCount = 0,
    this.onToggleLike,
  });

  final VideoPlayerController controller;
  final VideoSpeed speed;
  final double? boostRate;
  final VoidCallback onPickSpeed;
  final VoidCallback onToggle;
  final VoidCallback onToggleFullscreen;
  final bool fullscreen;
  final ValueChanged<bool> onScrubChanged;

  /// 这条微博有多个视频：显示上一个 / 下一个，到头的那一侧置灰。
  final bool playlist;
  final VoidCallback? onPrevious;
  final VoidCallback? onNext;
  final bool canLike;
  final bool liked;
  final int likeCount;
  final VoidCallback? onToggleLike;

  @override
  State<_Controls> createState() => _ControlsState();
}

class _ControlsState extends State<_Controls> {
  /// 同一时刻只发一次 seekTo，后来的目标覆盖前一个。
  /// 拖得快的时候每一帧都 await 一次 seekTo 会把解码器排队排死，
  /// 表现就是「条停了、画面也停了」。
  Duration? _queuedSeek;
  bool _draining = false;

  @override
  void dispose() {
    _draining = false;
    super.dispose();
  }

  void _seek(Duration target) {
    if (!widget.controller.value.isInitialized) return;
    _queuedSeek = target;
    if (_draining) return;
    _draining = true;
    unawaited(_drainSeeks());
  }

  Future<void> _drainSeeks() async {
    while (_queuedSeek != null) {
      if (!mounted) {
        _draining = false;
        return;
      }
      final next = _queuedSeek!;
      _queuedSeek = null;
      try {
        await widget.controller.seekTo(next);
      } on Object {
        break;
      }
    }
    _draining = false;
  }

  @override
  Widget build(BuildContext context) {
    final padding = MediaQuery.paddingOf(context);
    return Container(
      padding: EdgeInsets.fromLTRB(
        // 进度条两端离屏幕边缘留出 20dp：Android 的手势导航会把从屏幕边缘
        // 起手的横向滑动判成「返回」，起点太靠边就会被系统抢走。
        16 + padding.left,
        4,
        16 + padding.right,
        padding.bottom + 10,
      ),
      decoration: const BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.bottomCenter,
          end: Alignment.topCenter,
          colors: [Color(0xB3000000), Color(0x00000000)],
        ),
      ),
      child: ValueListenableBuilder<VideoPlayerValue>(
        valueListenable: widget.controller,
        builder: (context, value, _) {
          final duration = value.duration;
          return Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 4),
                child: VideoSeekBar(
                  position: value.position,
                  duration: duration,
                  onSeek: _seek,
                  onScrubChanged: widget.onScrubChanged,
                ),
              ),
              Row(
                children: [
                  _iconButton(
                    value.isPlaying ? HoboGlyphs.pause : HoboGlyphs.play,
                    value.isPlaying ? '暂停' : '播放',
                    widget.onToggle,
                  ),
                  const SizedBox(width: 2),
                  Text(
                    '${_time(value.position)} / ${_time(duration)}',
                    style: AppTextStyle.caption1.of(context).copyWith(
                      fontSize: 11.5,
                      color: const Color(0xFFFFFFFF),
                    ),
                  ),
                  const Spacer(),
                  if (widget.playlist) ...[
                    _playlistButton(
                      Glyphs.chevronBack,
                      '上一个视频',
                      widget.onPrevious,
                    ),
                    _playlistButton(
                      Glyphs.chevronForward,
                      '下一个视频',
                      widget.onNext,
                    ),
                    const SizedBox(width: 4),
                  ],
                  if (widget.canLike && widget.onToggleLike != null) ...[
                    _buildLikeButton(),
                    const SizedBox(width: 4),
                  ],
                  _buildSpeedPill(),
                  const SizedBox(width: 6),
                  _iconButton(
                    widget.fullscreen
                        ? HoboGlyphs.fullscreenExit
                        : HoboGlyphs.fullscreen,
                    widget.fullscreen ? '退出全屏' : '全屏',
                    widget.onToggleFullscreen,
                  ),
                ],
              ),
            ],
          );
        },
      ),
    );
  }

  Widget _buildLikeButton() {
    const activeColor = Color(0xFFFF6B4A);
    final label = widget.likeCount > 0 ? formatCount(widget.likeCount) : '赞';
    return Semantics(
      button: true,
      label: widget.liked ? '取消赞 $label' : '点赞 $label',
      child: GestureDetector(
        onTap: widget.onToggleLike,
        behavior: HitTestBehavior.opaque,
        child: Container(
          height: 30,
          padding: const EdgeInsets.symmetric(horizontal: 10),
          alignment: Alignment.center,
          decoration: ShapeDecoration(
            color: widget.liked
                ? activeColor.withValues(alpha: 0.22)
                : const Color(0x33FFFFFF),
            shape: AppShape.full,
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              GlyphIcon(
                widget.liked ? HoboGlyphs.like : HoboGlyphs.likeOutline,
                size: 16,
                color: widget.liked ? activeColor : const Color(0xFFFFFFFF),
              ),
              const SizedBox(width: 4),
              Text(
                label,
                style: AppTextStyle.caption1.of(context).copyWith(
                  fontSize: 11.5,
                  fontWeight: FontWeight.w600,
                  color: widget.liked ? activeColor : const Color(0xFFFFFFFF),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildSpeedPill() {
    return GestureDetector(
      onTap: widget.onPickSpeed,
      behavior: HitTestBehavior.opaque,
      child: Container(
        height: 30,
        constraints: const BoxConstraints(minWidth: 46),
        padding: const EdgeInsets.symmetric(horizontal: 10),
        alignment: Alignment.center,
        decoration: ShapeDecoration(
          color: widget.boostRate != null
              ? context.colorScheme.primary.withValues(alpha: 0.85)
              : const Color(0x33FFFFFF),
          shape: AppShape.full,
        ),
        child: Text(
          widget.boostRate != null
              ? formatPlaybackRate(widget.boostRate!)
              : widget.speed.label,
          style: AppTextStyle.caption1.of(context).copyWith(
            fontSize: 11,
            fontWeight: FontWeight.w600,
            color: const Color(0xFFFFFFFF),
          ),
        ),
      ),
    );
  }

  Widget _iconButton(Glyph glyph, String label, VoidCallback onTap) {
    return Semantics(
      button: true,
      label: label,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: onTap,
        child: SizedBox(
          width: 40,
          height: 40,
          child: Center(
            child: GlyphIcon(glyph, size: 22, color: const Color(0xFFFFFFFF)),
          ),
        ),
      ),
    );
  }

  /// 上一个 / 下一个：到头的那一侧置灰但仍然占位，避免按钮位置左右跳。
  Widget _playlistButton(Glyph glyph, String label, VoidCallback? onTap) {
    return Semantics(
      button: true,
      enabled: onTap != null,
      label: label,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: onTap,
        child: SizedBox(
          width: 32,
          height: 40,
          child: Center(
            child: Opacity(
              opacity: onTap == null ? 0.3 : 1,
              child: GlyphIcon(
                glyph,
                size: 20,
                color: const Color(0xFFFFFFFF),
              ),
            ),
          ),
        ),
      ),
    );
  }

  static String _time(Duration duration) {
    final minutes = duration.inMinutes;
    final seconds = duration.inSeconds % 60;
    return '$minutes:${seconds.toString().padLeft(2, '0')}';
  }
}
