/// 业务数据层：时间线、详情、评论、互动、发布、私信、用户、搜索、超话、投票。
///
/// 一对一翻译自 Kotlin 版 `data/Repo.kt`。接口地址、参数、分页游标、容错规则都保持一致；
/// 唯一的原则性差异是这里的「登录态续命」靠响应里的 `Set-Cookie`，不再有客户端容器登录。
library;

import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';

import 'api.dart';
import 'composer_models.dart';
import 'cookie_vault.dart';
import 'emotions.dart';
import 'favorites_paging.dart';
import 'follow_tags.dart';
import 'followed_search.dart';
import 'json.dart';
import 'like_gate.dart';
import 'likes_paging.dart';
import 'links.dart';
import 'models.dart';
import 'settings.dart';
import 'store.dart';
import 'super_topic.dart';
import 'super_topic_id.dart';

const _stTtlMs = 10 * 60 * 1000;
const _webHeartbeatMs = 6 * 60 * 60 * 1000;
const _likeCooldownMs = 1500;
const _specialUidsTtlMs = 5 * 60 * 1000;
const _followGroupsTtlMs = 10 * 60 * 1000;
const _followedUsersTtlMs = 15 * 60 * 1000;
const _followedSyncMaxPages = 10;
const _groupFeedPageSize = 25;
const _relationPageSize = 20;
const _specialScanPages = 4;
const _specialPageSize = 12;
const _specialDirectMaxUsers = 15;
const _specialMembersMaxPages = 10;
const _specialRefreshBudgetMs = 15000;
const _visitorRetryMs = 60000;
const _tagFeedConcurrency = 4;
const _tagFeedPageSize = 20;
const _tagFeedCatchupRounds = 3;
const _tagCursorEnd = '';

const _guestBlocked = '纯本地模式看不了这里，登录后可用';
const _loginRequired = '纯本地模式不能这样操作，登录后可用';

/// 收藏的写接口在 weibo.com 的 ajax 上，不在 m.weibo.cn：
/// `m.weibo.cn/api/favorites/create|destroy` 一律 404（Cobo 1.1.19 当年撞的就是这堵墙）。
/// `destoryFavorites` 的拼写是微博自己写错的，改成「正确」的反而 404。
const _favoriteCreateUrl = 'https://weibo.com/ajax/statuses/createFavorites';
const _favoriteDestroyUrl = 'https://weibo.com/ajax/statuses/destoryFavorites';

/// 这两个接口按来源页校验，`weibo.com/` 不够，必须是收藏页。
const _favoriteReferer = 'https://weibo.com/fav';

/// 写操作被微博风控拦下、要求先过人机验证（`ok:0` + `error_type:captcha`，
/// 或消息里明确要求验证）。现代 m.weibo.cn 通过 `extra` 下发网易易盾 / 极验的
/// `captcha_id`，验证通过后把返回的 `validate` / `captcha_id` / `validate_type`
/// 随原请求重发；老形态仍兼容 `_code`。
class VerificationRequired extends ApiException {
  VerificationRequired(
    super.message, [
    super.errno,
    this.captchaId = '',
    this.validateType = '',
    this.verifyUrl = '',
  ]);

  /// 网易易盾 / 极验验证码 id（响应中的 `extra` 或 `captcha_id` 字段）。
  final String captchaId;

  /// 验证渠道：`yidun` 或 `geetest`；有 `captchaId` 时默认 `yidun`。
  final String validateType;

  /// 服务端附带的网页验证跳转地址（如 `btn.url` / `url`），供网页兜底使用。
  final String verifyUrl;

  bool get hasCaptchaId => captchaId.trim().isNotEmpty;
}

/// 解析一次写接口返回体：要求人机验证时返回异常对象，否则返回 null。
///
/// m.weibo.cn 的通用拦截器认的是 `error_type === 'captcha'`（`msg` 是提示文案，
/// `extra` 是易盾 `captcha_id`），老接口则直接回「请完成验证」这类 `msg`，两种都收进来。
VerificationRequired? parseVerificationRequired(Map<String, dynamic> root) {
  if (root.intOf('ok', 0) == 1) return null;
  final message = firstNonEmpty([root.str('msg'), root.str('title')]);
  final type = root.str('error_type').trim().toLowerCase();
  if (type != 'captcha') {
    // 有些成功响应只回 `data` 不写 `ok`；只有明确要求验证的文案才算。
    if (root.has('data') || !message.contains('验证')) return null;
  }
  final dataObj = root.obj('data');
  final captchaId = firstNonEmpty([
    root.str('extra').trim(),
    dataObj?.str('extra').trim() ?? '',
    root.str('captcha_id').trim(),
    dataObj?.str('captcha_id').trim() ?? '',
  ]);
  final rawValidateType = firstNonEmpty([
    root.str('validate_type').trim(),
    dataObj?.str('validate_type').trim() ?? '',
  ]).toLowerCase();
  final validateType = rawValidateType.isNotEmpty
      ? rawValidateType
      : (captchaId.isNotEmpty ? 'yidun' : '');
  final verifyUrl = firstNonEmpty([
    root.obj('btn')?.str('url').trim() ?? '',
    root.str('url').trim(),
    dataObj?.str('url').trim() ?? '',
  ]);
  return VerificationRequired(
    message.isEmpty ? '请完成验证' : message,
    root.str('errno'),
    captchaId,
    validateType,
    verifyUrl,
  );
}

/// m.weibo.cn「我的收藏」容器：网页版 / 官方客户端里真正收藏过的微博。
/// 收藏列表：`containerid=230267` 实测只回「这里还没有内容」，现在走 weibo.com 的 ajax。
const _favoriteListUrl = 'https://weibo.com/ajax/favorites/all_fav';

/// 「我的赞」网页端接口：
/// - `likelist`：赞过的微博（page 型分页，每页约 18~20 条）；
/// - `getLikeList`：赞过的视频瀑布流（cursor 游标分页，首屏 0，-1 到底）。
const _likeListUrl = 'https://weibo.com/ajax/statuses/likelist';
const _likeVideoListUrl = 'https://weibo.com/ajax/profile/getLikeList';
const _likeFallbackPrefix = 'fallback:';
const _likeMobilePrefix = 'mobile:';
const _likeSecondPrefix = 'second:';

/// 超话签到接口：实测在网页登录态（无需 gsid）下可稳定完成签到并实时更新服务端状态。
const _superTopicCheckInUrl = 'https://weibo.com/p/aj/general/button';
const _superTopicCheckInApi = 'http://i.huati.weibo.com/aj/super/checkin';

/// 「收藏」按钮的结果：[favorited] 是本地状态，[syncError] 非空说明微博收藏夹那次没写成功。
class FavoriteToggle {
  const FavoriteToggle(this.favorited, [this.syncError]);

  final bool favorited;
  final String? syncError;
}

/// 微博搜索结果的排序：综合 `type=1`、实时 `type=61`、热门 `type=60`。
enum SearchSort {
  comprehensive('综合', 1),
  latest('最新', 61),
  hot('最热', 60);

  const SearchSort(this.label, this.type);

  final String label;
  final int type;
}

/// 话题详情页顶部分类标签，对应搜索频道 `100103type=X`。
enum TopicChannel {
  comprehensive('综合', 1),
  latest('实时', 61),
  pictures('图片', 63),
  videos('视频', 64),
  following('关注', 62),
  hot('热门', 60);

  const TopicChannel(this.label, this.type);

  final String label;
  final int type;
}

/// 「特别关注」组合翻页游标：远端特别关注分组（`groupstimeline`）与本机额外标记用户的
/// 游标一起编码，保证两路都能持续往下翻且不会丢失截断点之后的内容。
class SpecialFeedCursor {
  const SpecialFeedCursor({
    required this.mode,
    this.gid = '',
    this.remote,
    this.local = const {},
    this.friends,
  });

  final String mode; // 'group' | 'users' | 'friends'
  final String gid;
  final String? remote;
  final Map<String, String> local;
  final String? friends;

  String encode() => jsonEncode({
    'm': mode,
    if (gid.isNotEmpty) 'gid': gid,
    if (remote != null && remote!.isNotEmpty) 'r': remote,
    if (local.isNotEmpty) 'l': local,
    if (friends != null && friends!.isNotEmpty) 'f': friends,
  });

  static SpecialFeedCursor? parse(String? raw) {
    if (raw == null || raw.isEmpty) return null;
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! Map) return null;
      final mode = decoded['m']?.toString() ?? '';
      if (mode.isEmpty) return null;
      final localRaw = decoded['l'];
      final local = <String, String>{};
      if (localRaw is Map) {
        for (final entry in localRaw.entries) {
          local[entry.key.toString()] = entry.value?.toString() ?? '';
        }
      }
      final remoteStr = decoded['r']?.toString() ?? '';
      final friendsStr = decoded['f']?.toString() ?? '';
      return SpecialFeedCursor(
        mode: mode,
        gid: decoded['gid']?.toString() ?? '',
        remote: remoteStr.isEmpty ? null : remoteStr,
        local: local,
        friends: friendsStr.isEmpty ? null : friendsStr,
      );
    } on Object {
      return null;
    }
  }
}

/// 合并远端特别关注分组页与本机标记用户的微博，并按时间切点推进本机用户游标：
/// - 远端分组还有下一页时，以远端本页最旧一条的 id 为切点，保留所有 `id >= cut` 的条目，
///   避免本机用户更早的微博提前抢排在远端下一页之前；
/// - 远端已经到底时，按页大小继续输出本机剩余条目，直到两边全部到底才返回 null 游标。
FeedPage mergeSpecialGroupAndLocal({
  required String gid,
  required List<Status> remoteItems,
  required String? remoteNext,
  required List<String> localUids,
  required Map<String, List<Status>> localFetched,
  required Map<String, String> prevLocalCursor,
  required Set<String> localDone,
  int pageSize = _tagFeedPageSize,
}) {
  final merged = <String, (Status, String?)>{};
  for (final status in remoteItems) {
    merged.putIfAbsent(status.id, () => (status, null));
  }
  for (final entry in localFetched.entries) {
    for (final status in entry.value) {
      merged.putIfAbsent(status.id, () => (status, entry.key));
    }
  }
  final ordered = merged.values.toList()
    ..sort(
      (a, b) =>
          (int.tryParse(b.$1.id) ?? 0).compareTo(int.tryParse(a.$1.id) ?? 0),
    );

  final List<(Status, String?)> page;
  if (remoteNext != null && remoteNext.isNotEmpty && remoteItems.isNotEmpty) {
    final cut = _oldestStatusId(remoteItems);
    page = cut == null
        ? ordered
        : [
            for (final entry in ordered)
              if ((int.tryParse(entry.$1.id) ?? 0) >= cut) entry,
          ];
  } else if (remoteNext != null && remoteNext.isNotEmpty) {
    page = ordered.take(pageSize).toList();
  } else {
    page = ordered.take(pageSize).toList();
  }

  final emittedOldest = <String, String>{};
  final emittedCount = <String, int>{};
  for (final (status, uid) in page) {
    if (uid == null) continue;
    emittedOldest[uid] = status.id;
    emittedCount[uid] = (emittedCount[uid] ?? 0) + 1;
  }

  final nextLocal = <String, String>{};
  var hasMoreLocal = false;
  for (final uid in localUids) {
    final total = localFetched[uid]?.length ?? 0;
    final sent = emittedCount[uid] ?? 0;
    final oldest = emittedOldest[uid];
    final old = prevLocalCursor[uid];
    if (localDone.contains(uid) && sent >= total) {
      nextLocal[uid] = _tagCursorEnd;
    } else if (oldest != null) {
      nextLocal[uid] = oldest;
      hasMoreLocal = true;
    } else if (old != null) {
      nextLocal[uid] = old;
      if (old != _tagCursorEnd) hasMoreLocal = true;
    } else if (total > 0 || !localDone.contains(uid)) {
      hasMoreLocal = true;
    }
  }

  final hasMoreRemote = remoteNext != null && remoteNext.isNotEmpty;
  final nextCursor = (hasMoreRemote || hasMoreLocal)
      ? SpecialFeedCursor(
          mode: 'group',
          gid: gid,
          remote: hasMoreRemote ? remoteNext : null,
          local: nextLocal,
        ).encode()
      : null;

  return FeedPage(
    [for (final (status, _) in page) status],
    nextCursor,
    hasMore: nextCursor != null,
  );
}

/// 解析 `desktop:<page>:<sinceId>` 游标；非桌面游标返回 null。
({int page, String sinceId})? parseDesktopUserCursor(String? cursor) {
  final trimmed = (cursor ?? '').trim();
  if (!trimmed.startsWith('desktop:')) return null;
  final rest = trimmed.substring('desktop:'.length);
  final colon = rest.indexOf(':');
  if (colon <= 0) return null;
  final page = int.tryParse(rest.substring(0, colon));
  final sinceId = rest.substring(colon + 1);
  if (page == null || page < 2 || sinceId.isEmpty) return null;
  return (page: page, sinceId: sinceId);
}

/// 「本地关注」的翻页游标：uid → 这个人翻到的 since_id，空串表示没有更早的微博了。
String encodeTagCursor(Map<String, String> next) => jsonEncode(next);

Map<String, String> parseTagCursor(String? cursor) {
  if (cursor == null || cursor.isEmpty) return const {};
  try {
    final decoded = jsonDecode(cursor);
    if (decoded is! Map) return const {};
    return {
      for (final entry in decoded.entries)
        entry.key.toString(): entry.value?.toString() ?? '',
    };
  } on Object {
    return const {};
  }
}

class Repo extends ChangeNotifier {
  Repo({
    required this.store,
    required this.settings,
    required this.followTags,
  }) {
    session = store.session();
    visitorCookie = store.visitorCookie();
    for (final status in store.favorites()) {
      localFavoriteIds[status.id] = true;
    }
    Api.cookieSink = _absorbCookies;
  }

  final Store store;
  final Settings settings;
  final FollowTags followTags;

  Session? session;
  Config? _cachedConfig;
  String? _configCookie;
  int _cachedConfigAt = 0;

  /// 访客 cookie：没登录时所有只读请求都带它。
  String? visitorCookie;
  int _visitorAt = 0;
  Future<String>? _visitorPending;

  /// 全局本地收藏状态：跨账号与纯本地模式共用，切号与登出都保留。
  final Map<String, bool> localFavoriteIds = {};
  int favoritesVersion = 0;

  /// 微博收藏夹那一侧的版本号：每写成功一次 +1，收藏页据此强制重拉。
  int onlineFavoritesVersion = 0;

  /// 超话当日签到状态的版本号：每次签到成功或同步服务端已签状态 +1。
  int superTopicCheckInVersion = 0;
  String _superTopicCheckInKey = '';
  Set<String> _checkedInSuperTopics = <String>{};

  final Map<String, bool> deletedStatusIds = {};
  int deletedVersion = 0;

  String? _avatarCacheKey;
  String _avatarCache = '';

  List<EmojiSection> _cachedEmotionSections = const [];
  String? _cachedEmotionCookie;
  List<User> _cachedMentionFriends = const [];
  String? _cachedMentionUid;
  List<TopicSuggestion> _cachedHotspotTopics = const [];

  String _followedUsersOwner = '';
  Map<String, User> _followedUsers = <String, User>{};
  int _followedUsersAt = 0;
  bool _followedUsersDirty = false;
  Future<List<User>>? _followedSyncPending;
  bool _taggedUsersLoaded = false;
  Map<String, User> _taggedUsers = <String, User>{};

  List<FollowGroup> _cachedFollowGroups = const [];
  int _cachedFollowGroupsAt = 0;
  String? _cachedSpecialGid;
  int _cachedSpecialGidAt = 0;
  Set<String> _specialUids = const {};
  int _specialUidsAt = 0;

  final Map<String, VoteInfo> _voteCache = {};
  final Map<String, String> _statusVoteIdCache = {};
  final Map<String, String> _uidByNameCache = {};
  final Map<String, int> _likeBusy = {};

  /// 点赞被服务端限流后的退避闸门，见 [LikeGate]。
  final _likeGate = LikeGate();

  /// 刚被微博限流过、还在冷却期。界面据此直接提示，不再走「先点亮再回弹」。
  bool get likeBlocked => _likeGate.blocked;

  bool _disposed = false;

  @override
  void dispose() {
    _disposed = true;
    Api.cookieSink = null;
    super.dispose();
  }

  void _notify() {
    if (!_disposed) notifyListeners();
  }

  /// 读数据用的 cookie：登录了就是账号的，纯本地模式下是访客的。
  String? cookie() => session?.cookie ?? visitorCookie;

  bool hasSession() => session?.loggedIn == true;

  /// 纯本地模式：没有登录账号，只读浏览。
  bool get guest => !hasSession();

  bool isFavorited(String id) => id.isNotEmpty && localFavoriteIds[id] == true;

  bool isDeleted(String id) => id.isNotEmpty && deletedStatusIds[id] == true;

  bool toggleLocalFavorite(Status status) {
    final nowFavorited = store.toggleFavorite(status);
    if (nowFavorited) {
      localFavoriteIds[status.id] = true;
    } else {
      localFavoriteIds.remove(status.id);
    }
    favoritesVersion++;
    _notify();
    return nowFavorited;
  }

  String _loginCookie() {
    final active = session;
    if (active == null || !active.loggedIn) throw ApiException(_loginRequired);
    return active.cookie;
  }

  /// 只读请求的统一入口：纯本地模式下换访客 cookie，被拒（HTTP 432 / `ok:-100`）重领一次。
  Future<Map<String, dynamic>> _get(
    String url,
    String? cookie, {
    bool force = false,
  }) async {
    final active = session;
    if (active != null || (cookie != null && cookie != visitorCookie)) {
      return Api.get(url, cookie, force: force);
    }
    final first = cookie ?? await _visitorFor(null);
    Map<String, dynamic>? root;
    try {
      root = await Api.get(url, first, force: force);
    } on ApiHttpException catch (e) {
      if (e.code != 432) rethrow;
      root = null;
    }
    if (root != null && root.intOf('ok', 1) != -100) return root;
    final fresh = await _visitorFor(first);
    if (fresh == first) throw ApiException(_guestBlocked);
    final retry = await Api.get(url, fresh, force: true);
    if (retry.intOf('ok', 1) == -100) throw ApiException(_guestBlocked);
    return retry;
  }

  Future<String> _visitorFor(String? stale) {
    final pending = _visitorPending;
    if (pending != null) return pending;
    final current = visitorCookie;
    if (current != null && current != stale) return Future.value(current);
    if (current != null &&
        DateTime.now().millisecondsSinceEpoch - _visitorAt < _visitorRetryMs) {
      return Future.value(current);
    }
    final future = () async {
      try {
        final fresh = await Api.genVisitor();
        store.saveVisitorCookie(fresh);
        visitorCookie = fresh;
        _visitorAt = DateTime.now().millisecondsSinceEpoch;
        return fresh;
      } finally {
        _visitorPending = null;
      }
    }();
    _visitorPending = future;
    return future;
  }

  /// 把响应里的 `Set-Cookie` 合进当前会话；纯本地模式下落到访客 cookie 上。
  void _absorbCookies(Uri url, List<String> setCookies) {
    if (setCookies.isEmpty) return;
    final active = session;
    if (active == null) {
      final seed = CookieVault.seed(visitorCookie ?? '', '.${url.host}');
      final merged = CookieVault.absorb(seed, url, setCookies);
      final header = CookieVault.header(merged, 'm.weibo.cn');
      if (header.isEmpty || header == visitorCookie) return;
      visitorCookie = header;
      store.saveVisitorCookie(header);
      return;
    }
    final base = active.cookies.isEmpty
        ? CookieVault.seed(active.cookie)
        : active.cookies;
    final merged = CookieVault.absorb(base, url, setCookies);
    if (mapEquals(merged, base)) return;
    store.updateCookies(merged);
    final header = CookieVault.header(merged, 'm.weibo.cn');
    if (!header.contains('SUB=')) {
      // 服务端把 SUB 删了就是这个账号被登出了，内存里也立刻降级。
      session = null;
      _notify();
      return;
    }
    session = active.copyWith(
      cookies: merged,
      cookie: header.isEmpty ? active.cookie : header,
    );
    _clearAccountScopedCaches();
    // 滚动下发 Cookie 属于静默续期，账号身份未变，不必触发全局 UI 重建。
  }

  Future<void> injectCookies([Map<String, String>? cookies]) async {
    final table = cookies ?? session?.cookies ?? const <String, String>{};
    if (table.isEmpty) return;
    await CookieVault.inject(table);
  }

  void _clearAccountScopedCaches() {
    _cachedConfig = null;
    _configCookie = null;
    _cachedConfigAt = 0;
    _cachedEmotionSections = const [];
    _cachedEmotionCookie = null;
    _cachedMentionFriends = const [];
    _cachedMentionUid = null;
    _cachedHotspotTopics = const [];
    _followedUsersOwner = '';
    _followedUsers = <String, User>{};
    _followedUsersAt = 0;
    _followedUsersDirty = false;
    _followedSyncPending = null;
  }

  Future<Config> _configFor(String cookie, {bool force = false}) async {
    final fresh =
        DateTime.now().millisecondsSinceEpoch - _cachedConfigAt < _stTtlMs;
    final cached = _cachedConfig;
    if (!force && fresh && cached != null && _configCookie == cookie) {
      return cached;
    }
    final root = await Api.get(
      'https://m.weibo.cn/api/config',
      cookie,
      force: true,
    );
    final data = root.obj('data');
    final config = Config(
      data?.str('uid') ?? '',
      data?.str('st') ?? '',
      data?.boolean('login') == true || (data?.str('uid') ?? '').isNotEmpty,
    );
    _cachedConfig = config;
    _configCookie = cookie;
    _cachedConfigAt = DateTime.now().millisecondsSinceEpoch;
    return config;
  }

  Future<Config> config({bool force = false}) async {
    final cookie = session?.cookie;
    if (cookie == null) return Config.empty;
    return _configFor(cookie, force: force);
  }

  Future<String> st() async => (await config()).st;

  Future<Account?> loginWithCookie(
    String cookie, {
    Map<String, String>? cookies,
  }) async {
    final cfg = await _configFor(cookie, force: true);
    if (!cfg.loggedIn || cfg.uid.isEmpty) return null;
    User? user;
    try {
      user = await profileFor(cookie, cfg.uid, force: true);
    } on Object {
      user = null;
    }
    await resetAccountCaches();
    settings.applyLocalMode(false);
    final table = (cookies != null && cookies.isNotEmpty)
        ? Map<String, String>.from(cookies)
        : CookieVault.seed(cookie);
    store.saveSession(cookie, uid: cfg.uid, cookies: table);
    session = store.session();
    _cachedConfig = cfg;
    _configCookie = cookie;
    _cachedConfigAt = DateTime.now().millisecondsSinceEpoch;
    final persistedCookies = session?.cookies ?? table;
    await injectCookies(persistedCookies);
    final account = Account(
      uid: cfg.uid,
      name: user?.name ?? '',
      avatar: user?.avatar ?? '',
      cookie: cookie,
      cookies: persistedCookies,
    );
    store.saveAccount(account);
    _notify();
    return account;
  }

  /// 冷启动时顺手续一次网页登录态：像浏览器一样真的打开一次页面，让微博重发 `SUB`。
  Future<void> refreshSessionIfStale() async {
    final active = session;
    if (active == null) return;
    if (active.loggedIn &&
        DateTime.now().millisecondsSinceEpoch - active.savedAt >
            _webHeartbeatMs) {
      try {
        await Api.getHtml('https://m.weibo.cn/', active.cookie);
      } on Object {
        // 心跳失败不影响使用。
      }
    }
    await injectCookies(session?.cookies);
  }

  Future<void> enterLocalMode() async {
    final hadSession = session != null;
    if (hadSession) {
      await resetAccountCaches(clearSnapshotsAndScrolls: true);
      store.clearFeedSnapshots();
      store.clearSession();
      session = null;
      await CookieVault.clearWebViewCookies();
    }
    settings.applyLocalMode(true);
    if (hadSession) _notify();
    await visitorForStartup();
  }

  /// 纯本地模式下尽量先领一个访客身份，首页才不会一路 432。
  Future<void> visitorForStartup() async {
    try {
      await _visitorFor(null);
    } on Object {
      // 领不到就等首次请求时再试。
    }
  }

  Future<void> resetAccountCaches({
    bool clearSnapshotsAndScrolls = false,
  }) async {
    Api.cache?.clear();
    if (clearSnapshotsAndScrolls) {
      settings.clearFeedScrolls();
    }
    settings.clearGroupFeedTab();
    _avatarCacheKey = null;
    _avatarCache = '';
    _cachedFollowGroups = const [];
    _cachedFollowGroupsAt = 0;
    _cachedSpecialGid = null;
    _cachedSpecialGidAt = 0;
    _specialUids = const {};
    _specialUidsAt = 0;
    _cachedConfig = null;
    _configCookie = null;
    _cachedConfigAt = 0;
    _cachedEmotionSections = const [];
    _cachedEmotionCookie = null;
    _cachedMentionFriends = const [];
    _cachedMentionUid = null;
    _cachedHotspotTopics = const [];
    _followedUsersOwner = '';
    _followedUsers = <String, User>{};
    _followedUsersAt = 0;
    _followedUsersDirty = false;
    _followedSyncPending = null;
    _voteCache.clear();
    _statusVoteIdCache.clear();
    _superTopicCheckInKey = '';
    _checkedInSuperTopics = <String>{};
  }

  Future<void> updateSession(
    String cookie,
    String uid, {
    Map<String, String>? cookies,
  }) async {
    await resetAccountCaches();
    settings.applyLocalMode(false);
    final table = (cookies != null && cookies.isNotEmpty)
        ? Map<String, String>.from(cookies)
        : CookieVault.seed(cookie);
    store.saveSession(cookie, uid: uid, cookies: table);
    session = store.session();
    await injectCookies(session?.cookies);
    _notify();
  }

  Future<void> switchAccount(Account account) async {
    await resetAccountCaches();
    settings.applyLocalMode(false);
    final table = account.cookies.isNotEmpty
        ? Map<String, String>.from(account.cookies)
        : CookieVault.seed(account.cookie);
    store.saveSession(account.cookie, uid: account.uid, cookies: table);
    session = store.session();
    await injectCookies(session?.cookies);
    _notify();
  }

  Future<void> logout() async {
    await resetAccountCaches(clearSnapshotsAndScrolls: true);
    store.clearFeedSnapshots();
    store.clearSession();
    session = null;
    await CookieVault.clearWebViewCookies();
    _notify();
  }

  // ---- 时间线 ----

  Future<FeedPage> container(
    String cid, {
    String? sinceId,
    Map<String, String> extra = const {},
    bool force = false,
    String? cookie,
    String? allowPromotedUid,
  }) async {
    final trimmed = (sinceId ?? '').trim();
    final int? pageNum = trimmed.startsWith('page:')
        ? int.tryParse(trimmed.substring('page:'.length))
        : null;
    final params = <String, String?>{
      'containerid': cid,
      if (pageNum != null && pageNum > 1)
        'page': '$pageNum'
      else if (trimmed.isNotEmpty && pageNum == null)
        'since_id': trimmed,
      ...extra,
    };
    final root = await _get(
      Api.url('https://m.weibo.cn/api/container/getIndex', params),
      cookie ?? this.cookie(),
      force: force,
    );
    final currentPage = pageNum ?? (int.tryParse(extra['page'] ?? '') ?? 1);
    final page = parseCards(
      root,
      allowPromotedUid: allowPromotedUid,
      currentPage: currentPage,
    );
    if (page.items.isEmpty && root.intOf('ok', 1) != 1) {
      if (root.intOf('ok', 1) == -100 && currentPage > 1) {
        return const FeedPage([], null, hasMore: false);
      }
      final message = root.str('msg', '加载失败');
      if (message.contains('还没有内容') || message.contains('暂无')) {
        return const FeedPage([], null);
      }
      throw ApiException(message);
    }
    return page;
  }

  /// 「关注」流：走 `/feed/friends`，游标是 `max_id`。
  Future<FeedPage> friends({String? maxId, bool force = false}) async {
    final page = await _statusFeed(
      'https://m.weibo.cn/feed/friends',
      maxId,
      force,
    );
    if (hasSession() && page.items.isNotEmpty) {
      final own = session?.uid ?? '';
      _rememberFollowedUsers([
        for (final status in page.items)
          if (status.user != null &&
              status.user!.id.isNotEmpty &&
              status.user!.id != own &&
              status.user!.following)
            status.user!,
      ]);
    }
    return page;
  }

  Future<FeedPage> circle({String? maxId, bool force = false}) =>
      _statusFeed('https://m.weibo.cn/feed/circle', maxId, force);

  /// 「特别关注」流：
  /// 1. 优先走微博官方的「特别关注」分组时间线（`groupFeed(gid)`），自带完整 `max_id`
  ///    分页，不会像扫关注流前 4 页那样漏掉冷门/低频博主或卡在 24 条；
  /// 2. 若本机还手动标记了额外特别关注用户，按各自游标补齐并按时间切点合并去重；
  /// 3. 分组接口不可用时回退到支持分页的 [_byUsers]。
  Future<FeedPage> special({String? maxId, bool force = false}) async {
    final localTagged = followTags.uids(FollowTag.special);
    final parsed = SpecialFeedCursor.parse(maxId);

    if (parsed != null && parsed.mode == 'group' && parsed.gid.isNotEmpty) {
      return _specialGroupPage(
        gid: parsed.gid,
        remoteCursor: parsed.remote,
        localCursor: parsed.local,
        localTagged: localTagged,
        force: force,
      );
    }
    if (parsed != null && (parsed.mode == 'users' || parsed.mode == 'friends')) {
      final uids = <String>{
        ...await _specialFollowUids(false),
        ...localTagged,
      };
      return _byUsers(uids, maxId, force);
    }

    // 首屏：优先用远端「特别关注」分组时间线。
    String? gid;
    if (hasSession()) {
      try {
        gid = await _specialGroupId(force: force);
      } on Object {
        gid = null;
      }
    }
    if (gid != null && gid.isNotEmpty) {
      try {
        return await _specialGroupPage(
          gid: gid,
          remoteCursor: null,
          localCursor: const {},
          localTagged: localTagged,
          force: force,
          isFirstPage: true,
        );
      } on Object {
        // 远端分组接口不可用时回退到关注流/个人主页筛选路径。
      }
    }

    final uids = <String>{
      ...await _specialFollowUids(force),
      ...localTagged,
    };
    return _byUsers(uids, maxId, force);
  }

  Future<FeedPage> _specialGroupPage({
    required String gid,
    required String? remoteCursor,
    required Map<String, String> localCursor,
    required List<String> localTagged,
    required bool force,
    bool isFirstPage = false,
  }) async {
    final remoteFuture = (isFirstPage || (remoteCursor != null && remoteCursor.isNotEmpty))
        ? groupFeed(gid, maxId: remoteCursor)
        : Future.value(const FeedPage([], null));

    // 只为「本机手动标记但不在远端特别关注分组里」的用户补拉主页流，避免重复请求。
    var localOnly = const <String>[];
    if (localTagged.isNotEmpty) {
      Set<String> remoteMembers;
      try {
        remoteMembers = await _specialFollowUids(false);
      } on Object {
        remoteMembers = const {};
      }
      localOnly = [
        for (final uid in localTagged)
          if (!remoteMembers.contains(uid)) uid,
      ];
    }

    if (localOnly.isEmpty) {
      final remote = await remoteFuture;
      final next = remote.sinceId;
      if (next == null || next.isEmpty) {
        return FeedPage(remote.items, null, hasMore: false);
      }
      return FeedPage(
        remote.items,
        SpecialFeedCursor(mode: 'group', gid: gid, remote: next).encode(),
        hasMore: true,
      );
    }

    final remote = await remoteFuture;
    final pulled = await _pullUsersBatch(
      localOnly,
      positions: localCursor,
      force: force,
      cookie: cookie(),
    );
    return mergeSpecialGroupAndLocal(
      gid: gid,
      remoteItems: remote.items,
      remoteNext: remote.sinceId,
      localUids: localOnly,
      localFetched: pulled.fetched,
      prevLocalCursor: localCursor,
      localDone: pulled.done,
    );
  }

  Future<FeedPage> secret({String? maxId, bool force = false}) =>
      _byUsers(followTags.uids(FollowTag.secret).toSet(), maxId, force);

  Future<FeedPage> _statusFeed(
    String base,
    String? maxId,
    bool force, {
    String? cookie,
    Map<String, String?> extra = const {},
  }) async {
    final params = <String, String?>{
      if (maxId != null && maxId.isNotEmpty) 'max_id': maxId,
      ...extra,
    };
    final root = await _get(
      Api.url(base, params),
      cookie ?? this.cookie(),
      force: force,
    );
    final data = root.obj('data');
    if (data == null) {
      if (root.intOf('ok', 1) == 1) return const FeedPage([], null);
      final message = root.str('msg', '加载失败');
      if (message.contains('还没有内容') || message.contains('暂无')) {
        return const FeedPage([], null);
      }
      throw ApiException(message);
    }
    final arr = data.arr('statuses');
    final items = statusesOf(arr);
    final next = _firstNonEmpty([data.str('max_id'), data.str('since_id')]);
    return FeedPage(items, next.isEmpty ? null : next);
  }

  /// 账号里的自建关注分组（网页版 `ajax/feed/allGroups`）。
  Future<List<FollowGroup>> followGroups({bool force = false}) async {
    if (guest) return const [];
    final fresh =
        DateTime.now().millisecondsSinceEpoch - _cachedFollowGroupsAt <
        _followGroupsTtlMs;
    if (!force && fresh) return _cachedFollowGroups;
    final root = await Api.getDesktop(
      Api.url(
        'https://weibo.com/ajax/feed/allGroups',
        const {'is_new_segment': '1', 'fetch_hot': '1'},
      ),
      _desktopCookieOrFallback(),
    );
    final groups = parseFollowGroups(root);
    _cachedFollowGroups = groups;
    _cachedFollowGroupsAt = DateTime.now().millisecondsSinceEpoch;
    return groups;
  }

  /// 某个关注分组的时间线（网页版 `ajax/feed/groupstimeline`）。
  Future<FeedPage> groupFeed(String gid, {String? maxId}) async {
    if (gid.isEmpty) return const FeedPage([], null);
    final params = <String, String?>{
      'list_id': gid,
      'refresh': '4',
      'fast_refresh': '1',
      'count': '$_groupFeedPageSize',
      if (maxId != null && maxId.isNotEmpty) 'max_id': maxId,
    };
    final Map<String, dynamic> root;
    try {
      root = await Api.getDesktop(
        Api.url('https://weibo.com/ajax/feed/groupstimeline', params),
        _desktopCookieOrFallback(),
      );
    } on ApiHttpException catch (e) {
      if (e.body.contains('列表不存在')) {
        throw ApiException('这个分组已经不存在了，在「更多」里换一个');
      }
      rethrow;
    }
    final items = statusesOf(
      root.arr('statuses') ?? root.obj('data')?.arr('statuses'),
    );
    if (items.isEmpty && root.intOf('ok', 1) != 1) {
      final message = _firstNonEmpty([
        root.str('msg'),
        root.str('message'),
        '加载失败',
      ]);
      if (message.contains('还没有') || message.contains('暂无')) {
        return const FeedPage([], null);
      }
      throw ApiException(message);
    }
    final cursor = _firstNonEmpty([
      root.str('max_id_str'),
      root.str('max_id'),
      root.obj('data')?.str('max_id_str') ?? '',
      root.obj('data')?.str('max_id') ?? '',
      root.obj('data')?.str('since_id') ?? '',
    ]);
    return FeedPage(
      items,
      cursor.isEmpty || cursor == '0' ? null : cursor,
    );
  }

  /// 「本地关注」：把本机打了「本地」标记的人的主页时间线合并成一条能一直往下翻的流。
  Future<FeedPage> localFollows({String? maxId, bool force = false}) async {
    final uids = followTags.uids(FollowTag.local);
    if (uids.isEmpty) return const FeedPage([], null);
    return _userSetFeed(
      uids,
      maxId: maxId,
      force: force,
      cookie: _localFollowCookie(),
      rememberTagged: true,
    );
  }

  Future<({Map<String, List<Status>> fetched, Set<String> done})> _pullUsersBatch(
    List<String> uids, {
    required Map<String, String> positions,
    required bool force,
    required String? cookie,
  }) async {
    final deadline = DateTime.now().millisecondsSinceEpoch +
        _specialRefreshBudgetMs;
    final fetched = <String, List<Status>>{};
    final pending = <String, String?>{};
    final done = <String>{};
    for (final uid in uids) {
      if (positions[uid] == _tagCursorEnd) {
        done.add(uid);
      } else {
        pending[uid] = positions[uid];
      }
    }

    Future<void> pull(List<String> targets) async {
      for (var i = 0; i < targets.length; i += _tagFeedConcurrency) {
        if (DateTime.now().millisecondsSinceEpoch > deadline) break;
        final slice = targets.skip(i).take(_tagFeedConcurrency).toList();
        await Future.wait([
          for (final uid in slice)
            () async {
              final since = pending[uid];
              FeedPage page;
              try {
                page = await container(
                  '107603$uid',
                  sinceId: since,
                  extra: {'type': 'uid', 'value': uid},
                  force: force,
                  cookie: cookie,
                  allowPromotedUid: uid,
                );
              } on Object {
                return;
              }
              final cutoff = int.tryParse(since ?? '');
              final items = cutoff == null
                  ? page.items
                  : page.items
                        .where(
                          (s) =>
                              (int.tryParse(s.id) ?? -9223372036854775808) <
                              cutoff,
                        )
                        .toList();
              fetched.putIfAbsent(uid, () => []).addAll(items);
              if (page.sinceId == null || page.sinceId!.isEmpty) {
                done.add(uid);
                pending.remove(uid);
              } else {
                pending[uid] = page.sinceId;
              }
            }(),
        ]);
      }
    }

    final alive = uids.where((uid) => !done.contains(uid)).toList();
    await pull(alive);
    for (var round = 1; round < _tagFeedCatchupRounds; round++) {
      final cut = _tagFeedCut(fetched, _tagFeedPageSize);
      if (cut == null) break;
      final behind = alive.where((uid) {
        if (done.contains(uid)) return false;
        final oldest = _oldestStatusId(fetched[uid]) ?? 9223372036854775807;
        return oldest > cut;
      }).toList();
      if (behind.isEmpty) break;
      await pull(behind);
    }
    return (fetched: fetched, done: done);
  }

  /// 按每个用户各自的时间线游标并发拉取、合并去重并持续翻页。
  Future<FeedPage> _userSetFeed(
    List<String> uids, {
    String? maxId,
    bool force = false,
    String? cookie,
    bool rememberTagged = false,
  }) async {
    if (uids.isEmpty) return const FeedPage([], null);
    final positions = parseTagCursor(maxId);
    final pulled = await _pullUsersBatch(
      uids,
      positions: positions,
      force: force,
      cookie: cookie,
    );
    final fetched = pulled.fetched;
    final done = pulled.done;

    final merged = <String, (Status, String)>{};
    for (final entry in fetched.entries) {
      for (final status in entry.value) {
        merged.putIfAbsent(status.id, () => (status, entry.key));
      }
    }
    final ordered = merged.values.toList()
      ..sort(
        (a, b) =>
            (int.tryParse(b.$1.id) ?? 0).compareTo(int.tryParse(a.$1.id) ?? 0),
      );
    final page = ordered.take(_tagFeedPageSize).toList();
    if (page.isEmpty) return const FeedPage([], null);
    if (rememberTagged) {
      for (final (status, _) in page) {
        final user = status.user;
        if (user != null &&
            user.id.isNotEmpty &&
            followTags.tagOf(user.id) != null) {
          rememberTaggedUser(user);
        }
      }
    }

    final emittedOldest = <String, String>{};
    final emittedCount = <String, int>{};
    for (final (status, uid) in page) {
      emittedOldest[uid] = status.id;
      emittedCount[uid] = (emittedCount[uid] ?? 0) + 1;
    }
    final cursor = <String, String>{};
    var hasMore = false;
    for (final uid in uids) {
      final total = fetched[uid]?.length ?? 0;
      final sent = emittedCount[uid] ?? 0;
      final oldest = emittedOldest[uid];
      final old = positions[uid];
      if (done.contains(uid) && sent >= total) {
        cursor[uid] = _tagCursorEnd;
      } else if (oldest != null) {
        cursor[uid] = oldest;
        hasMore = true;
      } else if (old != null) {
        cursor[uid] = old;
        if (old != _tagCursorEnd) hasMore = true;
      } else if (total > 0 || !done.contains(uid)) {
        hasMore = true;
      }
    }
    return FeedPage(
      page.map((entry) => entry.$1).toList(),
      hasMore ? encodeTagCursor(cursor) : null,
      hasMore: hasMore,
    );
  }

  String? _localFollowCookie() {
    if (guest) return cookie();
    final selected = settings.localFollowUid;
    if (selected.isEmpty) return cookie();
    for (final account in store.accounts()) {
      if (account.uid == selected && account.cookie.isNotEmpty) {
        return account.cookie;
      }
    }
    return cookie();
  }

  /// 把一组人的微博拼成一条可连续翻页的流：
  /// - 成员数较少（悄悄关注 / 少量特别关注）直接并发拉取各自时间线并按人维护游标；
  /// - 成员数较多时按关注流逐页筛选，保留上游 `max_id` 游标继续翻页，不再截断丢弃。
  Future<FeedPage> _byUsers(
    Set<String> uids,
    String? maxId,
    bool force, {
    String? cookie,
  }) async {
    if (uids.isEmpty) return const FeedPage([], null);
    final parsed = SpecialFeedCursor.parse(maxId);
    final useFriendsScan =
        parsed?.mode == 'friends' ||
        (parsed == null && uids.length > _specialDirectMaxUsers);
    if (!useFriendsScan) {
      final inner = parsed?.mode == 'users' ? encodeTagCursor(parsed!.local) : maxId;
      final page = await _userSetFeed(
        uids.toList(),
        maxId: inner,
        force: force,
        cookie: cookie ?? this.cookie(),
      );
      if (page.sinceId == null || page.sinceId!.isEmpty) {
        return FeedPage(page.items, null, hasMore: false);
      }
      return FeedPage(
        page.items,
        SpecialFeedCursor(
          mode: 'users',
          local: parseTagCursor(page.sinceId),
        ).encode(),
        hasMore: true,
      );
    }

    final kept = <String, Status>{};
    var cursor = parsed?.mode == 'friends' ? parsed!.friends : maxId;
    var scanned = 0;
    final deadline = DateTime.now().millisecondsSinceEpoch +
        _specialRefreshBudgetMs;
    while (scanned < _specialScanPages && kept.length < _specialPageSize) {
      if (scanned > 0 && DateTime.now().millisecondsSinceEpoch > deadline) {
        break;
      }
      final page = await _statusFeed(
        'https://m.weibo.cn/feed/friends',
        cursor,
        force && scanned == 0,
        cookie: cookie ?? this.cookie(),
      );
      scanned++;
      for (final status in page.items) {
        final user = status.user;
        if (user == null) continue;
        if (uids.contains(user.id)) kept[status.id] = status;
      }
      final next = page.sinceId;
      if (next == null || next.isEmpty || next == cursor) {
        cursor = null;
        break;
      }
      cursor = next;
    }
    final items = kept.values.toList()
      ..sort(
        (a, b) =>
            (int.tryParse(b.id) ?? 0).compareTo(int.tryParse(a.id) ?? 0),
      );
    final nextCursor = (cursor != null && cursor.isNotEmpty)
        ? SpecialFeedCursor(mode: 'friends', friends: cursor).encode()
        : null;
    return FeedPage(items, nextCursor, hasMore: nextCursor != null);
  }

  /// 特别关注名单：weibo.com 分组表里「特别关注」那一组，翻全多页名单。
  Future<Set<String>> _specialFollowUids(bool force) async {
    final fresh =
        DateTime.now().millisecondsSinceEpoch - _specialUidsAt <
        _specialUidsTtlMs;
    if (!force && fresh) return _specialUids;
    final ids = <String>{};
    String? gid;
    try {
      gid = await _specialGroupId(force: force);
    } on Object {
      gid = null;
    }
    if (gid != null && gid.isNotEmpty) {
      for (var page = 1; page <= _specialMembersMaxPages; page++) {
        try {
          final root = await _get(
            Api.url(
              'https://m.weibo.cn/api/container/getIndex',
              {'containerid': '231093_-_selfgroupfollow_-_$gid', 'page': '$page'},
            ),
            cookie(),
            force: force && page == 1,
          );
          final before = ids.length;
          _collectUserIds(root, ids);
          if (ids.length == before) break;
        } on Object {
          break;
        }
      }
      if (ids.isEmpty) {
        try {
          final root = await Api.getDesktop(
            'https://weibo.com/ajax/feed/groupstimeline?list_id=$gid',
            _desktopCookieOrFallback(),
          );
          for (final item in root.arr('statuses') ?? const []) {
            final uid = jObj(item)?.obj('user')?.str('id') ?? '';
            if (uid.isNotEmpty) ids.add(uid);
          }
        } on Object {
          // 同上。
        }
      }
    }
    _specialUids = ids;
    _specialUidsAt = DateTime.now().millisecondsSinceEpoch;
    return ids;
  }

  Future<String?> _specialGroupId({bool force = false}) async {
    final fresh =
        DateTime.now().millisecondsSinceEpoch - _cachedSpecialGidAt <
        _followGroupsTtlMs;
    if (!force && fresh && _cachedSpecialGid != null) {
      return _cachedSpecialGid;
    }
    final root = await Api.getDesktop(
      Api.url(
        'https://weibo.com/ajax/feed/allGroups',
        const {'is_new_segment': '1', 'fetch_hot': '1'},
      ),
      _desktopCookieOrFallback(),
    );
    String? found;
    for (final category in root.arr('groups') ?? const []) {
      final items = jObj(category)?.arr('group');
      if (items == null) continue;
      for (final item in items) {
        final o = jObj(item);
        if (o == null) continue;
        if (o.str('title') == '特别关注') {
          final gid = firstNonEmpty([o.str('gid'), o.str('id')]);
          if (gid.isNotEmpty) {
            found = gid;
            break;
          }
        }
      }
      if (found != null) break;
    }
    _cachedSpecialGid = found;
    _cachedSpecialGidAt = DateTime.now().millisecondsSinceEpoch;
    return found;
  }

  void _collectUserIds(Object? node, Set<String> into) {
    if (node is Map) {
      final o = jObj(node);
      if (o != null) {
        final uid = o.obj('user')?.str('id') ?? '';
        if (uid.isNotEmpty) into.add(uid);
        for (final entry in o.entries) {
          if (entry.key == 'user') continue;
          _collectUserIds(entry.value, into);
        }
      }
    } else if (node is List) {
      for (final item in node) {
        _collectUserIds(item, into);
      }
    }
  }

  Future<List<HotItem>> hot({
    HotBoard board = HotBoard.realtime,
    bool force = false,
  }) async {
    final cid =
        '106003type=25&t=3&disable_hot=1&filter_type=${board.filterType}';
    final root = await _get(
      Api.url(
        'https://m.weibo.cn/api/container/getIndex',
        {'containerid': cid},
      ),
      cookie(),
      force: force,
    );
    return parseHotItems(root);
  }

  /// 搜索联想词：接口要 `X-XSRF-TOKEN` 与 cookie 配套，不带令牌只会回「请求失败」。
  Future<List<String>> suggest(String keyword) async {
    final url = Api.url(
      'https://m.weibo.cn/api/search/suggest',
      {'keyword': keyword},
    );
    var activeCookie = cookie();
    if (activeCookie == null) return const [];
    var st = (await _configFor(activeCookie)).st;
    Map<String, dynamic>? data;
    for (var attempt = 0; attempt < 3; attempt++) {
      if (attempt > 0) {
        await Future<void>.delayed(const Duration(milliseconds: 150));
      }
      try {
        data = (await Api.getWithSt(url, activeCookie, st)).obj('data');
        if (data != null) break;
      } on ApiHttpException catch (e) {
        if (e.code != 432 || session != null) return const [];
        activeCookie = await _visitorFor(activeCookie);
        st = (await _configFor(activeCookie, force: true)).st;
      }
    }
    final arr = data?.arr('suggestion');
    if (arr == null) return const [];
    final out = <String>[];
    for (final item in arr) {
      final text = jObj(item)?.str('suggestion') ?? '';
      if (text.isNotEmpty && !out.contains(text)) out.add(text);
    }
    return out;
  }

  Future<SuperTopicPage> superTopic(
    String containerId, {
    String? sinceId,
  }) async {
    final id = superTopicId(containerId);
    if (id == null) throw ApiException('无效的超话地址');
    final cursor = (sinceId ?? '').isEmpty ? null : sinceId;
    if (cursor != null && !RegExp(r'^\d+$').hasMatch(cursor)) {
      throw ApiException('无效的超话翻页参数');
    }
    return superTopicTab(id, '${id}_-_feed', cursor: cursor);
  }

  Future<SuperTopicPage> superTopicTab(
    String baseContainerId,
    String tabContainerId, {
    String? cursor,
  }) async {
    final id = superTopicId(baseContainerId);
    if (id == null) throw ApiException('无效的超话地址');
    if (!hasSession()) throw ApiException('超话需要登录后查看', '-100');
    final trimmed = tabContainerId.trim();
    final tabId = trimmed.toLowerCase().startsWith(id)
        ? trimmed
        : '${id}_-_feed';
    final pageCursor = (cursor ?? '').isEmpty ? null : cursor;
    final int? pageNumber;
    if (pageCursor != null && pageCursor.startsWith('page:')) {
      final parsed = int.tryParse(pageCursor.substring(5));
      pageNumber = (parsed ?? 1) < 2 ? 2 : parsed;
      if (parsed == null) throw ApiException('无效的超话翻页参数');
    } else {
      pageNumber = null;
    }
    final params = <String, String?>{
      'containerid': tabId,
      if (pageNumber != null) 'page': '$pageNumber' else 'since_id': pageCursor,
    };
    final Map<String, dynamic> root;
    try {
      root = await _get(
        Api.url('https://m.weibo.cn/api/container/getIndex', params),
        _loginCookie(),
        force: true,
      );
    } on ApiHttpException catch (e) {
      if (e.code == 432) throw ApiException('超话需要登录后查看', '432');
      throw ApiException('超话加载失败（HTTP ${e.code}）');
    } on ApiException catch (e) {
      if (e.errno == '-100' || e.message == _guestBlocked) {
        throw ApiException('超话需要登录后查看', '-100');
      }
      throw ApiException('超话加载失败');
    }
    var page = tabId.toLowerCase() == '${id}_-_feed'
        ? parseSuperTopicPage(root, id)
        : parseSuperTopicPage(
            root,
            id,
            tabContainerId: tabId,
            currentPage: pageNumber ?? 1,
          );
    if (page.info.checkedIn) {
      _recordSuperTopicsCheckedIn([id]);
    } else if (isSuperTopicCheckedInToday(id)) {
      page = SuperTopicPage(
        info: page.info.copyWith(checkedIn: true),
        items: page.items,
        nextCursor: page.nextCursor,
        tabs: page.tabs,
      );
    }
    if (tabId.toLowerCase().endsWith('_-_video') && page.items.isNotEmpty) {
      return _hydrateSuperTopicVideos(page);
    }
    return page;
  }

  /// 当前账号今日（北京时间）是否已在本地确认签到过该超话。
  bool isSuperTopicCheckedInToday(String containerId) {
    final id = normalizedSuperTopicId(containerId);
    if (id == null) return false;
    return _todayCheckedInSuperTopics().contains(id);
  }

  Set<String> _todayCheckedInSuperTopics() {
    final uid = session?.uid ?? '';
    if (uid.isEmpty) return const <String>{};
    final dateKey = beijingDateKey();
    final key = '$uid:$dateKey';
    if (_superTopicCheckInKey != key) {
      _superTopicCheckInKey = key;
      _checkedInSuperTopics = store.checkedInSuperTopics(uid, dateKey);
    }
    return _checkedInSuperTopics;
  }

  void _recordSuperTopicsCheckedIn(
    Iterable<String> containerIds, {
    bool notify = false,
  }) {
    final uid = session?.uid ?? '';
    if (uid.isEmpty) return;
    final clean = <String>[
      for (final raw in containerIds) ?normalizedSuperTopicId(raw),
    ];
    if (clean.isEmpty) return;
    final dateKey = beijingDateKey();
    final current = _todayCheckedInSuperTopics();
    final before = current.length;
    current.addAll(clean);
    store.markSuperTopicsCheckedIn(uid, clean, dateKey);
    if (notify || current.length != before) {
      superTopicCheckInVersion++;
      if (notify) _notify();
    }
  }

  SuperTopicListPage _syncFollowedSuperTopicCheckIns(SuperTopicListPage page) {
    final signed = <String>[
      for (final item in page.items)
        if (item.checkedIn == true) item.containerId,
    ];
    if (signed.isNotEmpty) {
      _recordSuperTopicsCheckedIn(signed);
    }
    final today = _todayCheckedInSuperTopics();
    if (today.isEmpty) return page;
    final items = [
      for (final item in page.items)
        item.checkedIn != true && today.contains(item.containerId)
            ? item.copyWith(checkedIn: true)
            : item,
    ];
    return SuperTopicListPage(items: items, nextCursor: page.nextCursor);
  }

  /// 超话签到：走 `weibo.com/p/aj/general/button` 代理调用 `i.huati.weibo.com/aj/super/checkin`。
  ///
  /// 首次缺少或过期 `XSRF-TOKEN` 时自动预热一次 `weibo.com/` 再重试，与在线收藏同一套路。
  Future<SuperTopicCheckInResult> checkInSuperTopic(String containerId) async {
    final id = superTopicId(containerId);
    if (id == null) throw ApiException('无效的超话地址');
    if (!hasSession()) throw ApiException(_loginRequired);

    var warmed = _desktopXsrf().isNotEmpty;
    if (!warmed) {
      await _warmDesktopXsrf(_desktopCookie());
      warmed = true;
    }

    while (true) {
      try {
        final target = Api.url(_superTopicCheckInUrl, {
          'ajwvr': '6',
          'api': _superTopicCheckInApi,
          'texta': '签到',
          'textb': '已签到',
          'status': '0',
          'id': id,
          'location': 'page_100808_super_index',
          'timezone': 'GMT+0800',
          'lang': 'zh-cn',
          'plat': 'Win32',
          'ua': Api.desktopUa,
          'screen': '1920*1080',
          '__rnd': '${DateTime.now().millisecondsSinceEpoch}',
        });
        final root = await Api.getDesktop(
          target,
          _desktopCookie(),
          referer: 'https://weibo.com/p/$id/super_index',
          xsrfToken: _desktopXsrf(),
          origin: 'https://weibo.com',
        );
        final result = parseSuperTopicCheckIn(root, id);
        _recordSuperTopicsCheckedIn([id], notify: true);
        Api.cache?.invalidate(
          Api.url('https://m.weibo.cn/api/container/getIndex', {
            'containerid': '100803_-_followsuper',
          }),
          cookie(),
        );
        return result;
      } on ApiHttpException catch (e) {
        if (!warmed && (e.code == 400 || e.code == 403)) {
          warmed = true;
          await _warmDesktopXsrf(_desktopCookie());
          continue;
        }
        final decoded = _decodeBody(e.body);
        throw ApiException(
          _firstNonEmpty([
            decoded?.str('msg') ?? '',
            decoded?.str('message') ?? '',
            '签到失败（HTTP ${e.code}）',
          ]),
        );
      } on ApiException catch (e) {
        if (e.message == '响应不是 JSON') {
          if (!warmed) {
            warmed = true;
            await _warmDesktopXsrf(_desktopCookie());
            continue;
          }
          throw ApiException('签到失败，请重新登录微博账号后再试');
        }
        rethrow;
      }
    }
  }

  /// 超话「视频」流的卡片缺头图与可播放地址，按 mid 并发补全完整微博。
  Future<SuperTopicPage> _hydrateSuperTopicVideos(SuperTopicPage page) async {
    final hydrated = <Status>[];
    for (var i = 0; i < page.items.length; i += 6) {
      final slice = page.items.skip(i).take(6);
      final results = await Future.wait([
        for (final item in slice)
          () async {
            if (item.video != null && (item.user?.avatar ?? '').isNotEmpty) {
              return item;
            }
            try {
              return await detail(item.id) ?? item;
            } on Object {
              return item;
            }
          }(),
      ]);
      hydrated.addAll(results);
    }
    return SuperTopicPage(
      info: page.info,
      items: hydrated,
      nextCursor: page.nextCursor,
      tabs: page.tabs,
    );
  }

  /// 我关注的超话列表：优先 m.weibo.cn 容器 `100803_-_followsuper`，
  /// 首页为空或失败时回退到桌面端 `ajax/profile/topicContent`。
  Future<SuperTopicListPage> followedSuperTopics({
    String? cursor,
    bool force = false,
  }) async {
    if (!hasSession()) throw ApiException('超话需要登录后查看', '-100');
    final trimmed = (cursor ?? '').trim();
    if (trimmed.startsWith('desktop:')) {
      final page = int.tryParse(trimmed.substring('desktop:'.length)) ?? 2;
      return _followedSuperTopicsDesktop(page: page);
    }
    final int? pageNumber = trimmed.startsWith('page:')
        ? (int.tryParse(trimmed.substring('page:'.length)) ?? 2)
        : null;
    final params = <String, String?>{
      'containerid': '100803_-_followsuper',
      if (pageNumber != null)
        'page': '$pageNumber'
      else if (trimmed.isNotEmpty)
        'since_id': trimmed,
    };
    try {
      final root = await _get(
        Api.url('https://m.weibo.cn/api/container/getIndex', params),
        _loginCookie(),
        force: force,
      );
      final parsed = _syncFollowedSuperTopicCheckIns(
        parseSuperTopicList(root, currentPage: pageNumber ?? 1),
      );
      if (parsed.items.isNotEmpty || trimmed.isNotEmpty) return parsed;
    } on ApiException catch (e) {
      if (e.errno == '-100' || e.errno == '432') rethrow;
      if (trimmed.isNotEmpty) rethrow;
    } on Object {
      if (trimmed.isNotEmpty) rethrow;
    }
    return _followedSuperTopicsDesktop(page: 1);
  }

  Future<SuperTopicListPage> _followedSuperTopicsDesktop({
    required int page,
  }) async {
    final root = await Api.getDesktop(
      Api.url('https://weibo.com/ajax/profile/topicContent', {
        'tabid': '231093_-_chaohua',
        'page': '$page',
      }),
      _loginCookie(),
    );
    final parsed = _syncFollowedSuperTopicCheckIns(
      parseSuperTopicList(root, currentPage: page),
    );
    final next = parsed.nextCursor != null ? 'desktop:${page + 1}' : null;
    return SuperTopicListPage(items: parsed.items, nextCursor: next);
  }

  /// 超话广场 / 热门超话。
  Future<SuperTopicListPage> hotSuperTopics({
    String? cursor,
    bool force = false,
  }) async {
    final trimmed = (cursor ?? '').trim();
    final int? pageNumber = trimmed.startsWith('page:')
        ? (int.tryParse(trimmed.substring('page:'.length)) ?? 2)
        : null;
    const candidates = ['100803_-_page_hot_list', '100803'];
    Object? lastError;
    for (final cid in candidates) {
      final params = <String, String?>{
        'containerid': cid,
        if (pageNumber != null)
          'page': '$pageNumber'
        else if (trimmed.isNotEmpty)
          'since_id': trimmed,
      };
      try {
        final root = await _get(
          Api.url('https://m.weibo.cn/api/container/getIndex', params),
          cookie(),
          force: force,
        );
        final parsed = parseSuperTopicList(root, currentPage: pageNumber ?? 1);
        if (parsed.items.isNotEmpty) return parsed;
      } on Object catch (e) {
        lastError = e;
      }
      if (trimmed.isNotEmpty) break;
    }
    if (lastError != null) throw lastError;
    return const SuperTopicListPage(items: []);
  }

  Future<List<TopicItem>> searchSuperTopics(String query) async {
    if (!hasSession()) throw ApiException('超话需要登录后查看', '-100');
    try {
      final topics = await _searchIndex(
        '100103type=1&q=$query',
        page: 1,
        force: true,
        parse: parseSuperTopicSearch,
      );
      final out = <TopicItem>[];
      for (final topic in topics) {
        if (topic.title == '超话') {
          final id = topic.containerId;
          if (id == null) throw ApiException('超话身份缺失');
          final page = await superTopic(id);
          out.add(
            TopicItem(
              title: page.info.title,
              desc1: topic.desc1,
              desc2: topic.desc2,
              scheme: topic.scheme,
              containerId: topic.containerId,
              avatar: topic.avatar.isNotEmpty ? topic.avatar : page.info.avatar,
            ),
          );
        } else {
          out.add(topic);
        }
      }
      return out;
    } on ApiHttpException catch (e) {
      if (e.code == 432) throw ApiException('超话需要登录后查看', '432');
      throw ApiException('超话搜索失败（HTTP ${e.code}）');
    } on ApiException catch (e) {
      if (e.errno == '432') throw ApiException('超话需要登录后查看', '432');
      if (e.errno == '-100' || e.message == _guestBlocked) {
        throw ApiException('超话需要登录后查看', '-100');
      }
      throw ApiException('超话搜索失败');
    }
  }

  Future<FeedPage> search(
    String query, {
    int page = 1,
    bool force = true,
    SearchSort sort = SearchSort.comprehensive,
  }) {
    final cid = '100103type=${sort.type}&q=$query';
    return container(
      cid,
      extra: page > 1 ? {'page': '$page'} : const {},
      force: force,
    );
  }

  Future<FeedPage> topicChannelFeed(
    String query,
    TopicChannel channel, {
    String? cursor,
    bool force = false,
  }) async {
    final page = math.max(1, int.tryParse(cursor ?? '') ?? 1);
    final cid = '100103type=${channel.type}&q=$query';
    final res = await container(
      cid,
      extra: page > 1 ? {'page': '$page'} : const {},
      force: force,
    );
    return FeedPage(res.items, res.items.isNotEmpty ? '${page + 1}' : null);
  }

  Future<List<User>> searchUsers(
    String query, {
    int page = 1,
    bool force = true,
  }) => _searchIndex(
    '100103type=3&q=$query&t=0',
    page: page,
    force: force,
    parse: parseUserCards,
  );

  Future<List<TopicItem>> searchTopics(
    String query, {
    int page = 1,
    bool force = true,
  }) => _searchIndex(
    '100103type=38&q=$query&t=0',
    page: page,
    force: force,
    parse: parseTopicCards,
  );

  Future<List<T>> _searchIndex<T>(
    String cid, {
    required int page,
    required bool force,
    required List<T> Function(Map<String, dynamic>?) parse,
  }) async {
    final root = await _get(
      Api.url(
        'https://m.weibo.cn/api/container/getIndex',
        {
          'containerid': cid,
          'page_type': 'searchall',
          'page': '${math.max(1, page)}',
        },
      ),
      cookie(),
      force: force,
    );
    final items = parse(root);
    if (items.isEmpty && root.intOf('ok', 1) != 1) {
      final message = root.str('msg', '搜索失败');
      if (message.contains('还没有内容') || message.contains('暂无')) {
        return const [];
      }
      throw ApiException(message);
    }
    return items;
  }

  Future<Status?> detail(String id, {bool force = false}) async {
    final root = await _get(
      Api.url('https://m.weibo.cn/statuses/show', {'id': id}),
      cookie(),
      force: force,
    );
    final parsed = Status.from(root.obj('data'));
    if (parsed == null) return null;
    final favorited = isFavorited(id);
    return parsed.favorited == favorited
        ? parsed
        : parsed.copyWith(favorited: favorited);
  }

  /// 桌面端微博详情（`weibo.com/ajax/statuses/show`）：与分组流 `groupstimeline` 同源，
  /// 包含 `playback_list` 多清晰度实时签名 HTTPS 视频流。
  Future<Status?> detailDesktop(String id) async {
    final cleanId = id.trim();
    if (cleanId.isEmpty) return null;
    final target = Api.url('https://weibo.com/ajax/statuses/show', {
      'id': cleanId,
    });
    final loggedIn = hasSession();
    var warmed = !loggedIn || _desktopXsrf().isNotEmpty;
    while (true) {
      String? cookieHeader;
      String? xsrf;
      if (loggedIn) {
        cookieHeader = _desktopCookieOrFallback();
        final token = _desktopXsrf();
        xsrf = token.isEmpty ? null : token;
      } else {
        cookieHeader = cookie();
        if (cookieHeader == null || cookieHeader.isEmpty) {
          cookieHeader = await _visitorFor(null);
        }
      }
      try {
        final root = await Api.getDesktop(
          target,
          cookieHeader,
          xsrfToken: xsrf,
        );
        if (root.has('ok') && root.intOf('ok', 1) != 1) return null;
        final payload = root.obj('data') ?? root;
        final parsed = Status.from(payload);
        if (parsed == null) return null;
        final favorited = isFavorited(cleanId);
        return parsed.favorited == favorited
            ? parsed
            : parsed.copyWith(favorited: favorited);
      } on ApiHttpException catch (e) {
        if (loggedIn && !warmed && (e.code == 400 || e.code == 403)) {
          warmed = true;
          try {
            await _warmDesktopXsrf(_desktopCookie());
          } on Object {
            return null;
          }
          continue;
        }
        return null;
      } on Object {
        return null;
      }
    }
  }

  /// 为视频播放与下载回源刷新新鲜签名流：移动端 `statuses/show` 与桌面端
  /// `weibo.com/ajax/statuses/show` 双源互备，保证分组页多清晰度与好友圈/移动端视频
  /// 都能快速拿到未过期的可播直链。
  Future<Status?> refreshStatusForVideo(
    String id, {
    bool preferDesktop = false,
  }) async {
    final cleanId = id.trim();
    if (cleanId.isEmpty) return null;

    bool hasFreshVideo(Status? s) {
      if (s == null) return false;
      final vids = [...s.videos, ...?s.retweeted?.videos];
      return vids.any((v) => v.url.isNotEmpty && !isMediaUrlExpired(v.url));
    }

    Future<Status?> tryMobile() async {
      try {
        return await detail(cleanId, force: true);
      } on Object {
        return null;
      }
    }

    Future<Status?> tryDesktop() => detailDesktop(cleanId);

    final first = preferDesktop ? await tryDesktop() : await tryMobile();
    if (hasFreshVideo(first)) return first;
    final second = preferDesktop ? await tryMobile() : await tryDesktop();
    if (hasFreshVideo(second)) return second;
    return first ?? second;
  }

  Future<List<EditVersion>> editHistory(String mid, {int page = 1}) async {
    final result = await editHistoryPage(mid, page: page);
    return result.versions;
  }

  /// 分页拉取一条微博的编辑历史（`weibo.com/ajax/statuses/editHistory`）。
  ///
  /// 登录态下走桌面端 cookie 与 `XSRF-TOKEN`，首次缺令牌被 400/403 或非 JSON 拦下时
  /// 自动预热一次 `weibo.com/` 再重试；未登录时尝试访客态，被拒则返回明确提示。
  Future<EditHistoryPageData> editHistoryPage(
    String mid, {
    int page = 1,
    int loadedBefore = 0,
  }) async {
    if (mid.isEmpty) {
      return const EditHistoryPageData(versions: [], total: 0);
    }
    final target = Api.url('https://weibo.com/ajax/statuses/editHistory', {
      'mid': mid,
      'page': '${math.max(1, page)}',
    });
    final loggedIn = hasSession();
    var warmed = !loggedIn || _desktopXsrf().isNotEmpty;
    while (true) {
      String cookieHeader;
      String? xsrf;
      if (loggedIn) {
        cookieHeader = _desktopCookie();
        final token = _desktopXsrf();
        xsrf = token.isEmpty ? null : token;
      } else {
        cookieHeader = cookie() ?? '';
        if (cookieHeader.isEmpty) {
          cookieHeader = await _visitorFor(null);
        }
      }
      try {
        final root = await Api.getDesktop(
          target,
          cookieHeader,
          xsrfToken: xsrf,
        );
        final parsed = parseEditHistoryPage(root, loadedBefore: loadedBefore);
        if (parsed.error != null) {
          throw ApiException(parsed.error!);
        }
        return parsed;
      } on ApiHttpException catch (e) {
        if (loggedIn && !warmed && (e.code == 400 || e.code == 403)) {
          warmed = true;
          await _warmDesktopXsrf(_desktopCookie());
          continue;
        }
        final decoded = _decodeBody(e.body);
        final msg = _firstNonEmpty([
          decoded?.str('message') ?? '',
          decoded?.str('msg') ?? '',
        ]);
        if (msg.isNotEmpty) throw ApiException(msg);
        if (!loggedIn && (e.code == 403 || e.code == 432)) {
          throw ApiException('查看编辑历史需要登录后再试');
        }
        rethrow;
      } on ApiException catch (e) {
        if (loggedIn && !warmed && e.message == '响应不是 JSON') {
          warmed = true;
          await _warmDesktopXsrf(_desktopCookie());
          continue;
        }
        if (!loggedIn && e.message == '响应不是 JSON') {
          throw ApiException('查看编辑历史需要登录后再试');
        }
        rethrow;
      }
    }
  }

  Future<String> resolveShortUrl(String url) async {
    try {
      return await Api.resolveRedirect(url, cookie());
    } on Object {
      return url;
    }
  }

  Future<String?> resolveStatusVoteId(String statusId, String textHtml) async {
    final cached = _statusVoteIdCache[statusId];
    if (cached != null) return cached;
    final short = RegExp(r'https?://t\.cn/[a-zA-Z0-9]+').firstMatch(textHtml);
    if (short != null) {
      final redirected = await resolveShortUrl(short.group(0)!);
      final vid = extractVoteId(redirected);
      if (vid != null) {
        _statusVoteIdCache[statusId] = vid;
        return vid;
      }
    }
    String? resolved;
    try {
      final root = await Api.getDesktop(
        'https://weibo.com/ajax/statuses/show?id=$statusId',
        cookie(),
      );
      final page = root.obj('page_info');
      final voteObj = page?.obj('card_info')?.obj('vote_object');
      resolved = voteObj?.str('id') ?? extractVoteId(page?.str('page_url'));
      resolved ??= extractVoteIdFromUrlStruct(root.arr('url_struct'));
      if (resolved != null && resolved.isEmpty) resolved = null;
    } on Object {
      resolved = null;
    }
    if (resolved != null) _statusVoteIdCache[statusId] = resolved;
    return resolved;
  }

  Future<VoteInfo> fetchVote(String voteId, {bool force = false}) async {
    if (!force) {
      final cached = _voteCache[voteId];
      if (cached != null) return cached;
    }
    final html = await Api.getHtml(
      'https://vote.weibo.com/h5/index/index?vote_id=$voteId',
      cookie(),
    );
    final match = RegExp(
      r"window\.__DATA__\s*=\s*(\{.*?\})\s*\|\|\s*''\s*;",
      dotAll: true,
    ).firstMatch(html);
    if (match == null) throw ApiException('无法解析投票页面数据');
    Map<String, dynamic> root;
    try {
      final decoded = jsonDecode(match[1]!);
      if (decoded is! Map) throw const FormatException();
      root = {for (final e in decoded.entries) e.key.toString(): e.value};
    } on Object {
      throw ApiException('投票数据格式错误');
    }
    final sk = root.str('sk');
    final vi = root.obj('vote_info');
    if (vi == null) throw ApiException('未找到投票信息');
    final parsed = parseVoteInfoJson(voteId, sk, vi);
    _voteCache[voteId] = parsed;
    return parsed;
  }

  Future<VoteInfo> castVote(
    String voteId,
    List<String> optionIds,
    String sk,
  ) async {
    if (optionIds.isEmpty) throw ApiException('请选择投票选项');
    final cookie = _loginCookie();
    final root = await Api.postVote(
      'https://vote.weibo.com/vote/h5/aj/vote/index',
      {
        'vote_id': voteId,
        'vote_optionids': optionIds.join(','),
        'sk': sk,
      },
      cookie: cookie,
      referer: 'https://vote.weibo.com/h5/index/index?vote_id=$voteId',
    );
    final code = root.intOf('code');
    if (code != 1) {
      throw ApiException(
        _firstNonEmpty([root.str('msg'), '投票失败 ($code)']),
      );
    }
    final vi = root.obj('data')?.obj('vote_info');
    if (vi != null) {
      final parsed = parseVoteInfoJson(voteId, sk, vi);
      _voteCache[voteId] = parsed;
      return parsed;
    }
    return fetchVote(voteId, force: true);
  }

  Future<VoteInfo> uncastVote(String voteId, String sk) async {
    final cookie = _loginCookie();
    final root = await Api.postVote(
      'https://vote.weibo.com/vote/h5/aj/cancelvote/index',
      {'vote_id': voteId, 'sk': sk},
      cookie: cookie,
      referer: 'https://vote.weibo.com/h5/index/index?vote_id=$voteId',
    );
    final code = root.intOf('code');
    if (code != 1) {
      throw ApiException(
        _firstNonEmpty([root.str('msg'), '取消投票失败 ($code)']),
      );
    }
    final vi = root.obj('data')?.obj('vote_info');
    if (vi != null) {
      final parsed = parseVoteInfoJson(voteId, sk, vi);
      _voteCache[voteId] = parsed;
      return parsed;
    }
    return fetchVote(voteId, force: true);
  }

  static const _buildCommentsUrl =
      'https://weibo.com/ajax/statuses/buildComments';

  Future<CommentPage> comments(
    String id, {
    required String mid,
    String uid = '',
    CommentSort sort = CommentSort.hot,
    String? maxId,
    int maxIdType = 0,
    int page = 1,
    bool force = false,
  }) async {
    final targetId = mid.isEmpty ? id : mid;
    if (sort == CommentSort.time) {
      final hasCursor = maxId != null && maxId.isNotEmpty;
      // 只有已经在旧版页码流翻页（page > 1 且无游标）时留在旧接口；
      // 首屏与游标翻页统一优先走 `buildComments?flow=1`：按时间倒序且保留完整
      // 楼中楼（`comments[]`、`total_number`）与铁粉标识（`fansIcon`）。
      if (page <= 1 || hasCursor) {
        try {
          return await _desktopBuildComments(
            id: targetId,
            uid: uid,
            flow: 1,
            maxId: hasCursor ? maxId : null,
            maxIdType: maxIdType,
            fetchLevel: 0,
          );
        } on Object {
          if (hasCursor) rethrow;
          // 首屏桌面接口受阻时平滑回退到移动端旧接口。
        }
      }
      return _legacyTimeComments(id, page: page, force: force);
    }
    final params = <String, String?>{
      'id': id,
      'mid': targetId,
      if (maxId == null || maxId.isEmpty)
        'max_id_type': '0'
      else ...{'max_id': maxId, 'max_id_type': '$maxIdType'},
    };
    final root = await _get(
      Api.url('https://m.weibo.cn/comments/hotflow', params),
      cookie(),
      force: force,
    );
    final data = root.obj('data');
    if (data == null) return const CommentPage([], '', 0);
    final items = <Comment>[];
    for (final item in data.arr('data') ?? const []) {
      final comment = Comment.from(jObj(item));
      if (comment != null) items.add(comment);
    }
    return CommentPage(
      items,
      _nextCursor(data.str('max_id')),
      data.intOf('max_id_type'),
    );
  }

  Future<CommentPage> _legacyTimeComments(
    String id, {
    required int page,
    required bool force,
  }) async {
    final root = await _get(
      Api.url('https://m.weibo.cn/api/comments/show', {
        'id': id,
        'page': '${math.max(1, page)}',
      }),
      cookie(),
      force: force,
    );
    final data = root.obj('data');
    if (data == null) return const CommentPage([], '', 0);
    final items = <Comment>[];
    for (final item in data.arr('data') ?? const []) {
      final comment = Comment.from(jObj(item));
      if (comment != null) items.add(comment);
    }
    final last = data.intOf('max');
    return CommentPage(
      items,
      '',
      0,
      items.isNotEmpty && page < last ? page + 1 : 0,
    );
  }

  Future<CommentPage> _desktopBuildComments({
    required String id,
    String uid = '',
    int flow = 1,
    String? maxId,
    int maxIdType = 0,
    required int fetchLevel,
    String cursorPrefix = '',
  }) async {
    final params = <String, String?>{
      if (fetchLevel == 0) 'flow': '$flow',
      'is_reload': '1',
      'id': id,
      'is_show_bulletin': '2',
      'is_mix': fetchLevel > 0 ? '1' : '0',
      'count': '20',
      'fetch_level': '$fetchLevel',
      if (uid.isNotEmpty) 'uid': uid,
      if (maxId != null && maxId.isNotEmpty) ...{
        'max_id': maxId,
        'max_id_type': '$maxIdType',
      } else if (fetchLevel > 0)
        'max_id': '0',
    };
    final target = Api.url(_buildCommentsUrl, params);
    final loggedIn = hasSession();
    var warmed = !loggedIn;
    for (var attempt = 0; attempt < 2; attempt++) {
      String cookieHeader;
      String? xsrf;
      if (loggedIn) {
        cookieHeader = _desktopCookie();
        final token = _desktopXsrf();
        xsrf = token.isEmpty ? null : token;
      } else {
        cookieHeader = cookie() ?? '';
        if (cookieHeader.isEmpty) {
          cookieHeader = await _visitorFor(null);
        }
      }
      try {
        final root = await Api.getDesktop(
          target,
          cookieHeader,
          xsrfToken: xsrf,
        );
        if (root.intOf('ok', 0) == 1) {
          return parseBuildCommentsPage(
            root,
            depth: fetchLevel > 0 ? 1 : 0,
            cursorPrefix: cursorPrefix,
          );
        }
        if (loggedIn && !warmed) {
          warmed = true;
          await _warmDesktopXsrf(cookieHeader);
          continue;
        }
        throw ApiException(
          _firstNonEmpty([root.str('msg'), root.str('message'), '评论加载失败']),
        );
      } on ApiHttpException catch (e) {
        if (loggedIn && !warmed && (e.code == 400 || e.code == 403)) {
          warmed = true;
          await _warmDesktopXsrf(cookieHeader);
          continue;
        }
        rethrow;
      } on ApiException catch (e) {
        if (loggedIn && !warmed && e.message == '响应不是 JSON') {
          warmed = true;
          await _warmDesktopXsrf(cookieHeader);
          continue;
        }
        rethrow;
      }
    }
    throw ApiException('评论加载失败');
  }

  /// 楼中楼：优先走 `comments/hotFlowChild`，若首屏为空或失败则回退桌面端
  /// `buildComments?fetch_level=1`（新发表的按时间排序评论经常还未进热流索引）。
  Future<CommentPage> commentReplies(
    String cid, {
    String uid = '',
    String? maxId,
    int maxIdType = 0,
    bool force = false,
  }) async {
    final trimmed = (maxId ?? '').trim();
    if (trimmed.startsWith('desktop:')) {
      return _desktopBuildComments(
        id: cid,
        uid: uid,
        maxId: trimmed.substring('desktop:'.length),
        maxIdType: maxIdType,
        fetchLevel: 1,
        cursorPrefix: 'desktop:',
      );
    }
    final isFirstPage = trimmed.isEmpty || trimmed == '0';
    try {
      final root = await _get(
        Api.url('https://m.weibo.cn/comments/hotFlowChild', {
          'cid': cid,
          'max_id': isFirstPage ? '0' : trimmed,
          'max_id_type': '$maxIdType',
        }),
        cookie(),
        force: force,
      );
      final items = <Comment>[];
      for (final item in root.arr('data') ?? const []) {
        final comment = Comment.from(jObj(item), depth: 1);
        if (comment != null) items.add(comment);
      }
      final total = root.intOf('total_number');
      if (items.isNotEmpty || !isFirstPage) {
        return CommentPage(
          items,
          _nextCursor(root.str('max_id')),
          root.intOf('max_id_type'),
          total > 0 ? total : 0,
        );
      }
    } on Object {
      if (!isFirstPage) rethrow;
    }
    try {
      return await _desktopBuildComments(
        id: cid,
        uid: uid,
        fetchLevel: 1,
        cursorPrefix: 'desktop:',
      );
    } on Object {
      return const CommentPage([], '', 0);
    }
  }

  /// `max_id` 回来是 `0` 就是没有下一页了：热门榜拿它当结束标记，不是游标。
  /// 当成空串交给上层，按钮才会显示「没有更多」，而不是再请求一次首页。
  static String _nextCursor(String raw) => raw == '0' ? '' : raw;

  /// 正文里的 @ 只有昵称，按可靠程度依次解析出 uid：
  /// 1. weibo.com 桌面精准昵称接口（无搜索误匹配）；
  /// 2. m.weibo.cn `/n/<昵称>` 302 跳转提取 `/u/<uid>`；
  /// 3. m.weibo.cn 用户搜索兜底（精确匹配优先）。
  Future<String?> uidForName(String name) async {
    final clean = name.trim().replaceFirst(RegExp(r'^@+'), '');
    if (clean.isEmpty) return null;
    final cached = _uidByNameCache[clean];
    if (cached != null && cached.isNotEmpty) return cached;

    String? remember(String? uid) {
      if (uid != null && uid.isNotEmpty && RegExp(r'^\d+$').hasMatch(uid)) {
        _uidByNameCache[clean] = uid;
        return uid;
      }
      return null;
    }

    // 1. 桌面端按 screen_name 精准查资料。
    try {
      final root = await Api.getDesktop(
        Api.url('https://weibo.com/ajax/profile/info', {'screen_name': clean}),
        cookie(),
      );
      final user = root.obj('data')?.obj('user');
      final id = firstNonEmpty([user?.str('idstr') ?? '', user?.str('id') ?? '']);
      final hit = remember(id);
      if (hit != null) return hit;
    } on Object {
      // 访客态或接口波动时落到下一层。
    }

    // 2. `/n/<昵称>` 跳转目标里直接带 `/u/<uid>`。
    try {
      final redirected = await Api.resolveRedirect(
        'https://m.weibo.cn/n/${Uri.encodeComponent(clean)}',
        cookie(),
      );
      final hit = remember(weiboUserId(redirected));
      if (hit != null) return hit;
    } on Object {
      // 同上。
    }

    // 3. 移动端用户搜索兜底：同时扫 card.user 与 card_group[].user。
    try {
      final root = await _get(
        Api.url('https://m.weibo.cn/api/container/getIndex', {
          'containerid': '100103type=3&q=${Uri.encodeQueryComponent(clean)}',
        }),
        cookie(),
      );
      final cards = root.obj('data')?.arr('cards');
      if (cards == null) return null;
      final lowerClean = clean.toLowerCase();
      String? ciMatch;
      String? fallback;
      void inspectUser(Map<String, dynamic>? user) {
        if (user == null) return;
        final id = firstNonEmpty([user.str('idstr'), user.str('id')]);
        if (id.isEmpty) return;
        final screenName = user.str('screen_name');
        if (screenName == clean) {
          ciMatch = id;
        } else if (ciMatch == null && screenName.toLowerCase() == lowerClean) {
          ciMatch = id;
        }
        fallback ??= id;
      }

      for (final card in cards) {
        final obj = jObj(card);
        if (obj == null) continue;
        final directUser = obj.obj('user');
        if (directUser != null) {
          if (directUser.str('screen_name') == clean) {
            final hit = remember(
              firstNonEmpty([directUser.str('idstr'), directUser.str('id')]),
            );
            if (hit != null) return hit;
          }
          inspectUser(directUser);
        }
        final group = obj.arr('card_group');
        if (group == null) continue;
        for (final item in group) {
          final user = jObj(item)?.obj('user');
          if (user == null) continue;
          if (user.str('screen_name') == clean) {
            final hit = remember(
              firstNonEmpty([user.str('idstr'), user.str('id')]),
            );
            if (hit != null) return hit;
          }
          inspectUser(user);
        }
      }
      return remember(ciMatch ?? fallback);
    } on Object {
      return null;
    }
  }

  Future<Map<String, dynamic>> _postJson(
    String url,
    Map<String, String> form,
  ) async {
    final cookie = _loginCookie();
    var st = await this.st();
    Map<String, dynamic> root;
    try {
      root = await Api.post(url, {...form, 'st': st}, cookie: cookie, st: st);
    } on ApiHttpException catch (e) {
      if (!_isCsrfHttp(e)) rethrow;
      st = (await config(force: true)).st;
      root = await Api.post(url, {...form, 'st': st}, cookie: cookie, st: st);
    }
    if (root.intOf('ok', 0) != 1 &&
        (root.str('msg').toLowerCase().contains('st') || _isCsrfBody(root))) {
      st = (await config(force: true)).st;
      root = await Api.post(url, {...form, 'st': st}, cookie: cookie, st: st);
    }
    return root;
  }

  bool _isCsrfBody(Map<String, dynamic> root) =>
      root.str('errno') == '100006' || root.str('msg').contains('非法');

  bool _isCsrfHttp(ApiHttpException e) =>
      e.code == 403 || e.body.contains('100006') || e.body.contains('请求非法');

  Future<bool> _postOk(String url, Map<String, String> form) async {
    final root = await _postJson(url, form);
    if (root.intOf('ok', 0) != 1) {
      // errno 要一起带出去：调用方靠它区分「点赞太频繁」和其它失败。
      throw ApiException(root.str('msg', '操作失败'), root.str('errno'));
    }
    return true;
  }

  Future<bool> likeComment(String id, {required bool liked}) async {
    // 网页版现在走 api/likes/update|destroy（id + type=comment）。旧的
    // comment/like 在服务端是「回 ok:1 但不落库」的空实现；新接口对一部分
    // 账号会回 errno 20000（未知错误），所以两个都试，谁成功算谁的。
    try {
      final root = await _postJson(
        liked
            ? 'https://m.weibo.cn/api/likes/destroy'
            : 'https://m.weibo.cn/api/likes/update',
        {'id': id, 'type': 'comment'},
      );
      if (root.intOf('ok', 0) == 1) return true;
    } on ApiException {
      // 落到下面的旧接口。
    } on ApiHttpException {
      // 404 / 403 这类也退回旧接口。
    }
    return _postOk(
      liked
          ? 'https://m.weibo.cn/comment/dislike'
          : 'https://m.weibo.cn/comment/like',
      {'id': id},
    );
  }

  Future<bool> like(String id, {required bool liked}) async {
    // 微博被限流后会把窗口一直往后推，所以撞上以后先自己停手，
    // 而不是让用户每点一次就再去撞一次。
    if (_likeGate.blocked) {
      throw ApiException('点赞太频繁，稍后再试');
    }
    final now = DateTime.now().millisecondsSinceEpoch;
    final last = _likeBusy[id];
    if (last != null && now - last < _likeCooldownMs) {
      throw ApiException('点得太快了，稍等一下');
    }
    _likeBusy[id] = now;
    try {
      final ok = await _postOk(
        liked
            ? 'https://m.weibo.cn/api/attitudes/destroy'
            : 'https://m.weibo.cn/api/attitudes/create',
        liked ? {'id': id} : {'id': id, 'attitude': 'heart'},
      );
      Api.cache?.invalidate(
        Api.url('https://m.weibo.cn/statuses/show', {'id': id}),
        cookie(),
      );
      _likeGate.onAccepted();
      return ok;
    } on ApiException catch (e) {
      _likeBusy.remove(id);
      // 20016 = 「update weibo too fast」：服务端限流，退避。
      if (e.errno == '20016') {
        _likeGate.onRejected();
      }
      rethrow;
    } on Object {
      _likeBusy.remove(id);
      rethrow;
    }
  }

  /// 只动本机那份星标（换机恢复、纯本地模式用）；界面上的收藏按钮走 [toggleFavorite]。
  Future<bool> favorite(String id, {required bool favorited}) async {
    if (favorited) {
      store.removeFavorite(id);
      localFavoriteIds.remove(id);
      favoritesVersion++;
      _notify();
      return true;
    }
    final status = await detail(id);
    if (status == null) throw ApiException('微博不存在');
    store.addFavorite(status);
    localFavoriteIds[id] = true;
    favoritesVersion++;
    _notify();
    return true;
  }

  /// 桌面端 cookie：`XSRF-TOKEN` 只种在 `.weibo.com` 下面，所以按 weibo.com 拼。
  String _desktopCookie() {
    final active = session;
    if (active == null || !active.loggedIn) throw ApiException(_loginRequired);
    final merged = CookieVault.desktopAuthHeader(active.cookies, 'weibo.com');
    return merged.isEmpty ? active.cookie : merged;
  }

  String? _desktopCookieOrFallback() {
    final active = session;
    if (active != null && active.loggedIn) {
      final merged = CookieVault.desktopAuthHeader(active.cookies, 'weibo.com');
      return merged.isEmpty ? active.cookie : merged;
    }
    return cookie();
  }

  String _desktopXsrf() {
    final active = session;
    if (active == null) return '';
    final raw =
        CookieVault.cookieValue(active.cookies, 'weibo.com', 'XSRF-TOKEN') ?? '';
    if (raw.isEmpty) return '';
    // cookie 里存的是 URL 编码过的，请求头要的是解码后的原值。
    try {
      return Uri.decodeComponent(raw);
    } on Object {
      return raw;
    }
  }

  /// weibo.com 的 `XSRF-TOKEN` 不见得种着（网页登录过的会话也常常只有 SUB/SUBP）。
  /// 缺了就先去打一次网页首页，让服务端用 `Set-Cookie` 把它发下来，[Repo._absorbCookies]
  /// 会顺手并进会话。
  Future<void> _warmDesktopXsrf(String cookie) async {
    try {
      await Api.getHtml('https://weibo.com/', cookie);
    } on Object {
      // 种不下来就让写接口自己回 403，界面会把原因带出来。
    }
  }

  /// 收藏接口失败时把服务端那句话捞出来：业务错误也是 HTTP 400 + `{"ok":0,"message":"…"}`，
  /// 直接甩一句 HTTP 400 谁也看不懂。
  String _favoriteError(Map<String, dynamic>? root, String fallback) {
    final message = root?.str('message') ?? '';
    if (message.isNotEmpty) return message;
    final msg = root?.str('msg') ?? '';
    return msg.isEmpty ? fallback : msg;
  }

  Map<String, dynamic>? _decodeBody(String body) {
    if (body.trim().isEmpty) return null;
    try {
      final decoded = jsonDecode(body);
      if (decoded is Map) {
        return {for (final e in decoded.entries) e.key.toString(): e.value};
      }
    } on Object {
      // 不是 JSON 就算了，错误提示退回兜底文案。
    }
    return null;
  }

  Future<Map<String, dynamic>> _postFavorite(
    String id, {
    required bool favorited,
  }) {
    return Api.postDesktopJson(
      favorited ? _favoriteCreateUrl : _favoriteDestroyUrl,
      jsonEncode({'id': id}),
      cookie: _desktopCookie(),
      xsrfToken: _desktopXsrf(),
      referer: _favoriteReferer,
    );
  }

  /// 收藏 / 取消收藏一次，直接落到微博的收藏夹（不是本机那份星标）。
  ///
  /// 第一次写如果被 400/403 挡回来，先补一次 XSRF 令牌再重试一遍：网页登录留下的
  /// 会话里常常没有这个 cookie，第一次写大概率是「令牌还没种下来」。
  Future<bool> setOnlineFavorite(String id, {required bool favorited}) async {
    if (id.isEmpty) throw ApiException('微博不存在');
    var warmed = _desktopXsrf().isNotEmpty;
    if (!warmed) {
      await _warmDesktopXsrf(_desktopCookie());
      warmed = true;
    }
    while (true) {
      try {
        final root = await _postFavorite(id, favorited: favorited);
        if (root.intOf('ok', 0) == 1 || root.has('data')) {
          Api.cache?.clear();
          onlineFavoritesVersion++;
          _notify();
          return true;
        }
        throw ApiException(_favoriteError(root, '收藏失败'));
      } on ApiHttpException catch (e) {
        // 令牌缺失/过期时服务端回 400/403；补一次再试，别让用户点两下。
        if (warmed) {
          throw ApiException(_favoriteError(_decodeBody(e.body), '收藏失败'));
        }
        warmed = true;
        await _warmDesktopXsrf(_desktopCookie());
      }
    }
  }

  /// 「收藏」按钮的完整动作：先落本机（界面立刻有反馈），登录态下再写一次微博收藏夹。
  ///
  /// 写失败不回滚本机：用户点的是收藏，本机那份不该因为服务端拦了一下就丢掉；
  /// 失败原因交给界面提示，同时说明「本机已经收下了」。
  Future<FavoriteToggle> toggleFavorite(Status status) async {
    final favorited = toggleLocalFavorite(status);
    if (!_shouldSyncFavorites()) return FavoriteToggle(favorited);
    try {
      await setOnlineFavorite(status.id, favorited: favorited);
      return FavoriteToggle(favorited);
    } on Object catch (e) {
      final message = e.toString().trim();
      return FavoriteToggle(favorited, message.isEmpty ? '收藏失败' : message);
    }
  }

  /// 纯本地模式、或设置里关掉了同步时，收藏只写本机。
  bool _shouldSyncFavorites() =>
      (session?.loggedIn ?? false) && settings.favoriteSync;

  /// 上一页收藏的 id。收藏夹按时间倒序，服务端深页翻不动时会把同一页原样再回
  /// 一遍；调用方不一定有办法把「已经上过屏的 id」传进来（信息流栏目里就没有），
  /// 所以在 Repo 里也留一份，至少能认出「这一页和上一页一模一样」。
  Set<String> _prevFavoriteIds = const {};

  /// 微博收藏夹（在线收藏）。和 [favorites] 那份本机星标不是一回事：这里拿的是
  /// 网页版 / 官方客户端里真正收藏过的微博。
  ///
  /// 走 `weibo.com/ajax/favorites/all_fav`：m.weibo.cn 的 `containerid=230267` 实测只回
  /// 「这里还没有内容」，它已经不是收藏夹了。分页按 `page` 走，一页 20 条。
  ///
  /// 「还有没有下一页」交给 [parseFavoritePage]：按服务端**原始条目数**判断，
  /// 不再用解析成功的条数——一页里混进一条被删 / 仅粉丝可见的收藏就会让游标提前
  /// 判死，比它更旧的收藏一律拉不到。
  ///
  /// 拉回来的条目顺手镜像进本机表，这样卡片上的星标和「取消收藏」对得上；
  /// 这里**不要**动 [favoritesVersion]，否则收藏页会因为自己的刷新而无限重拉。
  ///
  /// [force] 只是给调用方留的统一签名（收藏夹不进 `CacheStore`，每次都现拉）；
  /// [known] 是调用方已经上过屏的 id，用来识别服务端把同一页又回了一遍。
  Future<FavoritePage> onlineFavorites({
    String? cursor,
    bool force = false,
    Set<String> known = const {},
  }) async {
    if (session?.loggedIn != true) throw ApiException(_loginRequired);
    final page = int.tryParse(cursor ?? '') ?? 1;
    if (page <= 1) _prevFavoriteIds = const {};
    final uid = await ownUid();
    final root = await Api.getDesktop(
      Api.url(_favoriteListUrl, {'uid': uid, 'page': '$page'}),
      _desktopCookie(),
      referer: _favoriteReferer,
    );
    // 一条都认不出来时不要装成「收藏夹是空的」：`ok:1` + 陌生键位也是有可能的，
    // 那种情况必须报错，否则界面会写「已到收藏夹最早一条，共 0 条」。
    final data = root.obj('data');
    final hasEntries =
        root.arr('data') != null ||
        data?.arr('statuses') != null ||
        data?.arr('list') != null ||
        data?.arr('favorites') != null ||
        root.arr('statuses') != null;
    if (!hasEntries) {
      throw ApiException(_favoriteError(root, '收藏没拉到'));
    }
    final result = parseFavoritePage(
      root,
      page: page,
      known: {...known, ..._prevFavoriteIds},
    );
    final items = result.items;
    _prevFavoriteIds = {for (final status in items) status.id};
    if (items.isNotEmpty) {
      store.addFavorites(items);
      // 星标读的是这张内存表，镜像完顺手填上，卡片才不至于显示成「未收藏」。
      for (final status in items) {
        localFavoriteIds[status.id] = true;
      }
    }
    return result;
  }

  /// 信息流「收藏」栏目：登录态直接读微博收藏夹，和顶栏收藏页读的是同一份。
  ///
  /// 早先这里是 `favorites()`——只有本机那份星标，于是两个都叫「收藏」的地方给出
  /// 两套内容：顶栏是微博收藏夹（几百条、能翻到很早），栏目里只有用本 App 点过
  /// 的那些。用户看起来就是「旧收藏同步不过来」。纯本地模式照旧只有本机。
  Future<FeedPage> favoriteFeed({String? cursor, bool force = false}) async {
    if (session?.loggedIn != true) {
      return FeedPage(store.favorites(), null, hasMore: false);
    }
    final page = await onlineFavorites(cursor: cursor, force: force);
    return FeedPage(page.items, page.nextCursor, hasMore: page.hasMore);
  }

  /// 解析查看点赞的目标 uid：传空时读当前登录账号，纯本地模式下看自己必须先登录。
  Future<String> _resolveLikesUid(String? uid) async {
    final trimmed = (uid ?? '').trim();
    if (trimmed.isNotEmpty) return trimmed;
    if (session?.loggedIn != true) throw ApiException(_guestBlocked);
    final self = await ownUid();
    if (self.isEmpty) throw ApiException('拿不到当前账号信息，请重新登录');
    return self;
  }

  /// 带一次 XSRF 预热重试的桌面端 GET：登录态下刚种下的 `.weibo.com` Cookie
  /// 常常缺 `XSRF-TOKEN`，第一次被 400/403 或非 JSON 挡回时先打一次网页首页再试。
  Future<Map<String, dynamic>> _getDesktopWithWarmup(
    String target, {
    required String referer,
  }) async {
    var warmed = false;
    for (var attempt = 0; attempt < 2; attempt++) {
      final cookieHeader = _desktopCookie();
      final xsrf = _desktopXsrf();
      try {
        final root = await Api.getDesktop(
          target,
          cookieHeader,
          referer: referer,
          xsrfToken: xsrf.isEmpty ? null : xsrf,
        );
        if (root.intOf('ok', 0) == 1 && root.obj('data') != null) {
          return root;
        }
        if (!warmed) {
          warmed = true;
          await _warmDesktopXsrf(cookieHeader);
          continue;
        }
        throw ApiException(
          _firstNonEmpty([root.str('message'), root.str('msg'), '加载失败']),
        );
      } on ApiHttpException catch (e) {
        if (!warmed && (e.code == 400 || e.code == 403)) {
          warmed = true;
          await _warmDesktopXsrf(cookieHeader);
          continue;
        }
        rethrow;
      } on ApiException catch (e) {
        if (!warmed && e.message == '响应不是 JSON') {
          warmed = true;
          await _warmDesktopXsrf(cookieHeader);
          continue;
        }
        rethrow;
      }
    }
    throw ApiException('加载失败');
  }

  /// 赞过的微博：
  /// - 登录态优先走桌面端 `weibo.com/ajax/statuses/likelist?uid=<uid>&page=<n>`；
  /// - 桌面接口不可用或访客看他人公开点赞时，回退到 m 站 `230869<uid>_-_mix`。
  Future<LikedStatusesPage> likedStatuses({
    String? uid,
    String? cursor,
    bool force = false,
    Set<String> known = const {},
  }) async {
    final targetUid = await _resolveLikesUid(uid);
    final rawCursor = (cursor ?? '').trim();
    if (rawCursor.startsWith(_likeMobilePrefix)) {
      final page =
          int.tryParse(rawCursor.substring(_likeMobilePrefix.length)) ?? 1;
      return _likedStatusesMobile(
        targetUid,
        page: page,
        force: force,
        known: known,
      );
    }

    final page = int.tryParse(rawCursor) ?? 1;
    if (session?.loggedIn == true) {
      try {
        final root = await _getDesktopWithWarmup(
          Api.url(_likeListUrl, {
            'uid': targetUid,
            'page': '$page',
            'with_total': 'true',
          }),
          referer: 'https://weibo.com/u/$targetUid',
        );
        return parseLikedStatusesPage(root, page: page, known: known);
      } on Object {
        if (page > 1) rethrow;
      }
    }
    return _likedStatusesMobile(
      targetUid,
      page: page,
      force: force,
      known: known,
    );
  }

  Future<LikedStatusesPage> _likedStatusesMobile(
    String uid, {
    required int page,
    required bool force,
    Set<String> known = const {},
  }) async {
    final root = await _get(
      Api.url('https://m.weibo.cn/api/container/getIndex', {
        'containerid': '230869${uid}_-_mix',
        if (page > 1) 'page': '$page',
      }),
      cookie(),
      force: force,
    );
    final parsed = parseMobileLikedStatusesPage(root, page: page, known: known);
    return LikedStatusesPage(
      items: parsed.items,
      rawCount: parsed.rawCount,
      skipped: parsed.skipped,
      nextCursor: parsed.nextCursor == null
          ? null
          : '$_likeMobilePrefix${parsed.nextCursor}',
      reachedEnd: parsed.reachedEnd,
      repeated: parsed.repeated,
    );
  }

  /// 赞过的视频：
  /// - 登录态优先走桌面端专用瀑布流 `weibo.com/ajax/profile/getLikeList?uid=<uid>&cursor=<c>`；
  /// - 若桌面接口不可用或访客态，则按批从「赞过的微博」流里筛出视频微博兜底。
  Future<LikedVideosPage> likedVideos({
    String? uid,
    String? cursor,
    bool force = false,
    Set<String> known = const {},
  }) async {
    final targetUid = await _resolveLikesUid(uid);
    final rawCursor = (cursor ?? '').trim();
    if (rawCursor.startsWith(_likeFallbackPrefix)) {
      final inner = rawCursor.substring(_likeFallbackPrefix.length);
      return _likedVideosFromStatuses(
        targetUid,
        cursor: inner.isEmpty ? null : inner,
        force: force,
        known: known,
      );
    }

    if (session?.loggedIn == true) {
      final current = rawCursor.isEmpty ? '0' : rawCursor;
      try {
        final root = await _getDesktopWithWarmup(
          Api.url(_likeVideoListUrl, {'uid': targetUid, 'cursor': current}),
          referer: 'https://weibo.com/u/$targetUid',
        );
        return parseLikedVideosPage(
          root,
          currentCursor: current,
          known: known,
        );
      } on Object {
        if (rawCursor.isNotEmpty) rethrow;
      }
    }
    return _likedVideosFromStatuses(
      targetUid,
      cursor: null,
      force: force,
      known: known,
    );
  }

  Future<LikedVideosPage> _likedVideosFromStatuses(
    String uid, {
    required String? cursor,
    required bool force,
    Set<String> known = const {},
  }) async {
    final collected = <Status>[];
    final seen = Set<String>.from(known);
    var current = cursor;
    var skipped = 0;
    var rawCount = 0;
    var reachedEnd = false;
    var repeated = false;

    for (var step = 0; step < 3; step++) {
      final page = await likedStatuses(
        uid: uid,
        cursor: current,
        force: force && step == 0,
        known: seen,
      );
      rawCount += page.rawCount;
      skipped += page.skipped;
      for (final status in page.items) {
        seen.add(status.id);
      }
      final videos = filterVideoStatuses(page.items);
      collected.addAll(videos);
      current = page.nextCursor;
      reachedEnd = page.reachedEnd;
      repeated = page.repeated;
      if (collected.isNotEmpty || current == null) break;
    }

    return LikedVideosPage(
      items: collected,
      rawCount: rawCount,
      skipped: skipped,
      nextCursor: current == null ? null : '$_likeFallbackPrefix$current',
      reachedEnd: reachedEnd,
      repeated: repeated,
    );
  }

  /// 赞过的图片：
  /// 1. 优先走 m 站 `231826<uid>_-_mobile_profile_album_-_photo_-_melike`（每张图都内嵌完整
  ///    `mblog`，看图页可直接展示原微博正文并点击跳转原博，支持实况图与 `since_id` 翻页）；
  /// 2. 首屏若不可用或被登录门控，登录态下退回到「赞过的微博流」抽图（同样带完整原博）；
  /// 3. 仍无内容时再退回 `107803<uid>_-_photolike`（`getSecond` 纯图片流）。
  Future<LikedPhotosPage> likedPhotos({
    String? uid,
    String? cursor,
    bool force = false,
    Set<String> known = const {},
  }) async {
    final targetUid = await _resolveLikesUid(uid);
    final rawCursor = (cursor ?? '').trim();
    if (rawCursor.startsWith(_likeFallbackPrefix)) {
      final inner = rawCursor.substring(_likeFallbackPrefix.length);
      return _likedPhotosFromStatuses(
        targetUid,
        cursor: inner.isEmpty ? null : inner,
        force: force,
        known: known,
      );
    }
    if (rawCursor.startsWith(_likeSecondPrefix)) {
      final page =
          int.tryParse(rawCursor.substring(_likeSecondPrefix.length)) ?? 1;
      return _likedPhotosSecond(
        targetUid,
        page: page,
        force: force,
        known: known,
      );
    }

    final firstPage = rawCursor.isEmpty;
    var needFallback = false;
    try {
      final root = await _get(
        Api.url('https://m.weibo.cn/api/container/getIndex', {
          'containerid':
              '231826${targetUid}_-_mobile_profile_album_-_photo_-_melike',
          if (!firstPage) 'since_id': rawCursor,
        }),
        cookie(),
        force: force,
      );
      if (root.intOf('ok', 1) == -100) {
        if (firstPage) {
          needFallback = true;
        } else {
          return const LikedPhotosPage(
            photos: [],
            rawCount: 0,
            nextCursor: null,
            reachedEnd: true,
            repeated: false,
          );
        }
      } else {
        final parsed = parseMelikePhotosPage(
          root,
          currentCursor: rawCursor,
          known: known,
        );
        if (firstPage && parsed.photos.isEmpty) {
          needFallback = true;
        } else {
          return parsed;
        }
      }
    } on Object {
      if (firstPage) {
        needFallback = true;
      } else {
        rethrow;
      }
    }

    if (needFallback && session?.loggedIn == true) {
      try {
        final fromStatuses = await _likedPhotosFromStatuses(
          targetUid,
          cursor: null,
          force: force,
          known: known,
        );
        if (fromStatuses.photos.isNotEmpty) return fromStatuses;
      } on Object {
        // 微博流抽图失败则继续尝试纯图片相册。
      }
    }
    return _likedPhotosSecond(
      targetUid,
      page: 1,
      force: force,
      known: known,
    );
  }

  Future<LikedPhotosPage> _likedPhotosSecond(
    String uid, {
    required int page,
    required bool force,
    Set<String> known = const {},
  }) async {
    final root = await _get(
      Api.url('https://m.weibo.cn/api/container/getSecond', {
        'containerid': '107803${uid}_-_photolike',
        'page': '$page',
        'count': '24',
      }),
      cookie(),
      force: force,
    );
    if (root.intOf('ok', 1) == -100) {
      return const LikedPhotosPage(
        photos: [],
        rawCount: 0,
        nextCursor: null,
        reachedEnd: true,
        repeated: false,
      );
    }
    final parsed = parseLikedPhotosPage(root, page: page, known: known);
    return LikedPhotosPage(
      photos: parsed.photos,
      rawCount: parsed.rawCount,
      nextCursor: parsed.nextCursor == null
          ? null
          : '$_likeSecondPrefix${parsed.nextCursor}',
      reachedEnd: parsed.reachedEnd,
      repeated: parsed.repeated,
      total: parsed.total,
    );
  }

  Future<LikedPhotosPage> _likedPhotosFromStatuses(
    String uid, {
    required String? cursor,
    required bool force,
    Set<String> known = const {},
  }) async {
    final collected = <LikedPhoto>[];
    final seenPhotos = Set<String>.from(known);
    final seenStatuses = <String>{};
    var current = cursor;
    var rawCount = 0;
    var reachedEnd = false;
    var repeated = false;

    for (var step = 0; step < 3; step++) {
      final page = await likedStatuses(
        uid: uid,
        cursor: current,
        force: force && step == 0,
        known: seenStatuses,
      );
      rawCount += page.rawCount;
      for (final status in page.items) {
        seenStatuses.add(status.id);
      }
      final fresh = extractLikedPhotosFromStatuses(
        page.items,
        known: seenPhotos,
      );
      for (final photo in fresh) {
        seenPhotos.add(photo.pid);
      }
      collected.addAll(fresh);
      current = page.nextCursor;
      reachedEnd = page.reachedEnd;
      repeated = page.repeated;
      if (collected.length >= 12 || current == null) break;
    }

    return LikedPhotosPage(
      photos: collected,
      rawCount: rawCount,
      nextCursor: current == null ? null : '$_likeFallbackPrefix$current',
      reachedEnd: reachedEnd,
      repeated: repeated,
    );
  }

  Future<bool> follow(
    String uid, {
    required bool follow,
    User? user,
    String captchaCode = '',
    Map<String, String> verification = const {},
  }) async {
    final cookie = _loginCookie();
    final url = follow
        ? 'https://m.weibo.cn/api/friendships/create'
        : 'https://m.weibo.cn/api/friendships/destory';
    Map<String, String> form(String st) {
      final out = <String, String>{'uid': uid, 'st': st};
      for (final entry in verification.entries) {
        final key = entry.key.trim();
        final value = entry.value.trim();
        if (key.isNotEmpty && value.isNotEmpty) out[key] = value;
      }
      if (captchaCode.trim().isNotEmpty && !out.containsKey('_code')) {
        out['_code'] = captchaCode.trim();
      }
      if (verification.isNotEmpty && !out.containsKey('_spr')) {
        out['_spr'] = 'screen:390x844';
      }
      return out;
    }
    var st = await this.st();
    var root = await Api.post(url, form(st), cookie: cookie, st: st);
    if (!root.has('data') &&
        root.intOf('ok', 0) != 1 &&
        root.str('msg').toLowerCase().contains('st')) {
      st = (await config(force: true)).st;
      root = await Api.post(
        url,
        form(st),
        cookie: cookie,
        st: st,
      );
    }
    final verify = parseVerificationRequired(root);
    if (verify != null) throw verify;
    final ok = root.has('data') || root.intOf('ok', 0) == 1;
    if (!ok) {
      throw ApiException(root.str('msg', '操作失败'), root.str('errno'));
    }
    if (follow) {
      _ensureTaggedLoaded();
      final known = user ?? _taggedUsers[uid];
      if (known != null && known.name.isNotEmpty) {
        rememberFollowedUser(known.copyWith(following: true));
      } else {
        _followedUsersDirty = true;
      }
    } else {
      _evictFollowedUser(uid);
    }
    Api.cache?.invalidate(
      Api.url(
        'https://m.weibo.cn/api/container/getIndex',
        {'type': 'uid', 'value': uid},
      ),
      cookie,
    );
    _notify();
    return true;
  }

  /// 微博的图片验证码：拿当前登录态去取，界面上显示后让用户输入。
  Future<List<int>> captchaImage() => Api.captchaImage(_loginCookie());

  Future<bool> comment(String id, String mid, String text) async {
    final ok = await _postOk(
      'https://m.weibo.cn/api/comments/create',
      {'id': id, 'mid': mid.isEmpty ? id : mid, 'content': text},
    );
    Api.cache?.clear();
    return ok;
  }

  Future<Comment> replyComment(
    String id,
    String mid,
    String cid,
    String text,
  ) async {
    final root = await _postJson(
      'https://m.weibo.cn/api/comments/reply',
      {
        'id': id,
        'mid': mid.isEmpty ? id : mid,
        'cid': cid,
        'content': text,
      },
    );
    if (root.intOf('ok', 0) != 1) {
      throw ApiException(root.str('msg', '回复失败'));
    }
    Api.cache?.clear();
    final comment = Comment.from(root.obj('data'), depth: 1);
    if (comment == null) throw ApiException('回复失败');
    return comment;
  }

  Future<bool> repost(
    String id,
    String mid,
    String text, {
    int visible = 0,
  }) async {
    final form = <String, String>{
      'id': id,
      'mid': mid.isEmpty ? id : mid,
      'content': text,
      if (visible != 0) 'visible': '$visible',
    };
    final ok = await _postOk('https://m.weibo.cn/api/statuses/repost', form);
    Api.cache?.clear();
    return ok;
  }

  Future<bool> publish(
    String text,
    List<String> picIds, {
    int visible = 0,
  }) async {
    final form = <String, String>{
      'content': text,
      'visible': '$visible',
      if (picIds.isNotEmpty) 'pic_ids': picIds.join(','),
    };
    final ok = await _postOk('https://m.weibo.cn/api/statuses/update', form);
    Api.cache?.clear();
    _notify();
    return ok;
  }

  Future<bool> deleteStatus(String id, {String mid = ''}) async {
    final targetMid = mid.isEmpty ? id : mid;
    final ok = await _postOk('https://m.weibo.cn/profile/delMyblog', {
      'mid': targetMid,
    });
    store.removeFavorite(id);
    if (targetMid != id) store.removeFavorite(targetMid);
    var changed = localFavoriteIds.remove(id) != null;
    if (targetMid != id && localFavoriteIds.remove(targetMid) != null) {
      changed = true;
    }
    if (changed) favoritesVersion++;
    deletedStatusIds[id] = true;
    if (targetMid.isNotEmpty) deletedStatusIds[targetMid] = true;
    deletedVersion++;
    Api.cache?.clear();
    _notify();
    return ok;
  }

  Future<List<EmojiSection>> emotions() async {
    final activeCookie = cookie() ?? '';
    if (_cachedEmotionSections.isNotEmpty &&
        _cachedEmotionCookie == activeCookie) {
      return _cachedEmotionSections;
    }
    List<EmojiSection> sections;
    try {
      final root = await Api.getDesktop(
        'https://weibo.com/ajax/statuses/config',
        activeCookie,
      );
      sections = parseWeiboEmotions(root);
    } on Object {
      sections = const [];
    }
    if (sections.isNotEmpty) {
      _cachedEmotionSections = sections;
      _cachedEmotionCookie = activeCookie;
      return sections;
    }
    return fallbackEmojiSections;
  }

  Future<List<User>> mentionCandidates(String query) async {
    final friends = await _loadMentionFriends();
    final trimmed = query.trim();
    if (trimmed.isEmpty) return friends.take(20).toList();
    final merged = <String, User>{};
    for (final user in friends) {
      if (user.name.toLowerCase().contains(trimmed.toLowerCase())) {
        merged.putIfAbsent(user.id, () => user);
      }
    }
    try {
      final searched = await searchUsers(trimmed, page: 1, force: false);
      for (final user in searched) {
        merged.putIfAbsent(user.id, () => user);
      }
    } on Object {
      // 搜索挂了就只用好友列表。
    }
    return merged.values.take(20).toList();
  }

  Future<List<User>> _loadMentionFriends() async {
    final uid = session?.uid ?? '';
    if (_cachedMentionFriends.isNotEmpty && _cachedMentionUid == uid) {
      return _cachedMentionFriends;
    }
    final activeCookie = cookie();
    if (activeCookie == null) return const [];
    var result = <User>[];
    try {
      final root = await _get(
        Api.url('https://m.weibo.cn/api/friendships/friends', {'page': '1'}),
        activeCookie,
        force: false,
      );
      final arr = root.obj('data')?.arr('users') ?? const [];
      result = [
        for (final item in arr)
          if (User.from(jObj(item)) case final user?) user,
      ];
    } on Object {
      result = const [];
    }
    if (result.isEmpty && uid.isNotEmpty) {
      try {
        result = await relations(uid, RelationKind.following, page: 1, force: false);
      } on Object {
        result = const [];
      }
    }
    if (result.isNotEmpty) {
      _cachedMentionFriends = result;
      _cachedMentionUid = uid;
    }
    return result;
  }

  Future<List<TopicSuggestion>> topicCandidates(String query) async {
    final trimmed = query.trim().replaceAll(RegExp(r'^#+|#+$'), '');
    final activeCookie = cookie();
    if (trimmed.isEmpty) {
      if (_cachedHotspotTopics.isNotEmpty) return _cachedHotspotTopics;
      var topics = <TopicSuggestion>[];
      try {
        final root = await _get(
          'https://m.weibo.cn/api/suggest/hotspot',
          activeCookie,
          force: false,
        );
        topics = parseHotspotTopics(root);
      } on Object {
        topics = const [];
      }
      if (topics.isEmpty) {
        try {
          final hotItems = await hot(board: HotBoard.realtime, force: false);
          topics = [
            for (final item in hotItems.take(20))
              TopicSuggestion(item.title, desc: item.label),
          ];
        } on Object {
          topics = const [];
        }
      }
      if (topics.isNotEmpty) _cachedHotspotTopics = topics;
      return topics.take(20).toList();
    }
    final out = <String, TopicSuggestion>{};
    try {
      final root = await _get(
        Api.url(
          'https://m.weibo.cn/api/suggest/shotspot',
          {'keyword': trimmed},
        ),
        activeCookie,
        force: false,
      );
      for (final topic in parseHotspotTopics(root)) {
        out.putIfAbsent(topic.title, () => topic);
      }
    } on Object {
      // 联想挂了还有搜索兜底。
    }
    if (out.isEmpty) {
      try {
        final topics = await searchTopics(trimmed, page: 1, force: false);
        for (final topic in topics) {
          final clean = topic.title.replaceAll(RegExp(r'^#+|#+$'), '');
          if (clean.isNotEmpty) {
            out.putIfAbsent(clean, () => TopicSuggestion(clean, desc: topic.desc1));
          }
        }
      } on Object {
        // 同上。
      }
    }
    out.putIfAbsent(trimmed, () => TopicSuggestion(trimmed, desc: '新话题'));
    return out.values.take(20).toList();
  }

  Future<String> uploadImage(
    List<int> bytes, {
    String mime = 'image/jpeg',
  }) async {
    final cookie = _loginCookie();
    final fileName = mime.contains('png')
        ? 'pic.png'
        : mime.contains('gif')
        ? 'pic.gif'
        : mime.contains('webp')
        ? 'pic.webp'
        : 'pic.jpg';
    Future<Map<String, dynamic>> send(String token) => Api.upload(
      'https://m.weibo.cn/api/statuses/uploadPic',
      bytes: bytes,
      fileName: fileName,
      mime: mime,
      cookie: cookie,
      st: token,
    );
    var st = await this.st();
    Map<String, dynamic> root;
    try {
      root = await send(st);
    } on ApiHttpException catch (e) {
      if (!_isCsrfHttp(e)) rethrow;
      st = (await config(force: true)).st;
      root = await send(st);
    }
    if (root.str('pic_id').isEmpty &&
        (root.str('msg').toLowerCase().contains('st') || _isCsrfBody(root))) {
      st = (await config(force: true)).st;
      root = await send(st);
    }
    final id = root.str('pic_id');
    if (id.isEmpty) throw ApiException(root.str('msg', '图片上传失败'), root.str('errno'));
    return id;
  }

  Future<List<MessageItem>> messages(int page, {bool force = false}) async {
    final root = await _get(
      Api.url('https://m.weibo.cn/message/msglist', {'page': '$page'}),
      cookie(),
      force: force,
    );
    final arr = root.arr('data');
    if (arr == null) return const [];
    final out = <MessageItem>[];
    for (final item in arr) {
      final o = jObj(item);
      if (o == null) continue;
      out.add(
        MessageItem(
          id: o.str('id'),
          text: o.str('text'),
          createdAt: normalizeWeiboTime(o.str('created_at')),
          user: User.from(o.obj('user')),
          unread: o.intOf('unread'),
          scheme: o.str('scheme'),
          gid: chatGidOf(o.str('scheme')),
        ),
      );
    }
    return out;
  }

  /// 消息中心统一入口：`message/mentionsAt`、`message/mentionsCmt`、
  /// `message/cmt`、`message/attitude` 都是 `page=N` 翻页，翻到底时
  /// `data` 从数组变成 `false`（不是空数组，别按长度判断）。
  Future<NoticeBatch<T>> _notices<T>(
    String target,
    int page,
    T? Function(Map<String, dynamic>) parse, {
    bool force = false,
  }) async {
    final root = await _get(
      Api.url(target, {'page': '$page'}),
      cookie(),
      force: force,
    );
    if (root.intOf('ok', 0) != 1) {
      throw ApiException(
        firstNonEmpty([root.str('msg'), '通知加载失败']),
        root.str('errno'),
      );
    }
    final arr = root.arr('data');
    if (arr == null || arr.isEmpty) return NoticeBatch<T>(<T>[]);
    final items = <T>[];
    for (final item in arr) {
      final parsed = parse(jObj(item) ?? const {});
      if (parsed != null) items.add(parsed);
    }
    return NoticeBatch<T>(items, hasMore: items.isNotEmpty);
  }

  /// @我的微博。
  Future<NoticeBatch<Status>> atMe(int page, {bool force = false}) => _notices(
    'https://m.weibo.cn/message/mentionsAt',
    page,
    Status.from,
    force: force,
  );

  /// @我的评论：别人在评论里 @ 了你。
  Future<NoticeBatch<Comment>> atComments(int page, {bool force = false}) =>
      _notices(
        'https://m.weibo.cn/message/mentionsCmt',
        page,
        (o) => Comment.from(o, withStatus: true),
        force: force,
      );

  /// 收到的评论：别人评论了你的微博。
  Future<NoticeBatch<Comment>> commentsToMe(int page, {bool force = false}) =>
      _notices(
        'https://m.weibo.cn/message/cmt',
        page,
        (o) => Comment.from(o, withStatus: true),
        force: force,
      );

  static const _desktopLikesUrl = 'https://weibo.com/ajax/message/attitudes';
  static const _desktopLikesReferer = 'https://weibo.com/like/inbox';

  /// 收到的赞（含微博被赞与评论被赞）。
  ///
  /// `m.weibo.cn/message/attitude` 只返回微博被赞，不含自己的评论被点赞；
  /// 网页端 `weibo.com/ajax/message/attitudes` 同时返回微博赞与评论赞，按
  /// `max_id` / `next_cursor` 游标翻页。首屏优先走网页端，若桌面会话受阻则回退移动端。
  Future<NoticeBatch<LikeNotice>> likesToMe(
    int page, {
    String? cursor,
    bool force = false,
  }) async {
    final trimmedCursor = cursor?.trim() ?? '';
    final useDesktop =
        hasSession() && (page <= 1 || trimmedCursor.isNotEmpty);
    if (useDesktop) {
      try {
        return await _desktopLikesToMe(
          maxId: page <= 1 ? null : trimmedCursor,
        );
      } on Object {
        // 续页已经处于桌面游标流时，不能混用移动端页码接口，直接把错误交给上层。
        if (page > 1) rethrow;
      }
    }
    return _notices(
      'https://m.weibo.cn/message/attitude',
      page,
      LikeNotice.from,
      force: force,
    );
  }

  Future<NoticeBatch<LikeNotice>> _desktopLikesToMe({String? maxId}) async {
    final target = Api.url(_desktopLikesUrl, {
      if (maxId != null && maxId.isNotEmpty) 'max_id': maxId,
    });
    var warmed = false;
    for (var attempt = 0; attempt < 2; attempt++) {
      final cookieHeader = _desktopCookie();
      final xsrf = _desktopXsrf();
      try {
        final root = await Api.getDesktop(
          target,
          cookieHeader,
          referer: _desktopLikesReferer,
          xsrfToken: xsrf.isEmpty ? null : xsrf,
        );
        if (root.intOf('ok', 0) == 1) {
          return parseDesktopLikesPage(root, currentCursor: maxId);
        }
        if (!warmed) {
          warmed = true;
          await _warmDesktopXsrf(cookieHeader);
          continue;
        }
        throw ApiException(
          _favoriteError(root, '通知加载失败'),
          root.str('errno'),
        );
      } on ApiHttpException catch (e) {
        if (!warmed && (e.code == 400 || e.code == 403)) {
          warmed = true;
          await _warmDesktopXsrf(cookieHeader);
          continue;
        }
        rethrow;
      } on ApiException catch (e) {
        if (!warmed && e.message == '响应不是 JSON') {
          warmed = true;
          await _warmDesktopXsrf(cookieHeader);
          continue;
        }
        rethrow;
      }
    }
    throw ApiException('通知加载失败');
  }

  /// 聊天记录：接口给的是最新在前，群聊接口给的是旧→新，这里统一成最新在前。
  Future<ChatPage> chat({
    String uid = '',
    String gid = '',
    String? maxId,
    String? sinceId,
    int count = 20,
    bool force = false,
  }) async {
    final isGroup = gid.isNotEmpty;
    final params = <String, String?>{
      isGroup ? 'gid' : 'uid': isGroup ? gid : uid,
      'count': '$count',
      'max_id': maxId,
      'since_id': sinceId,
      if (sinceId != null) 'is_continuous': '1',
    };
    final root = await _get(
      Api.url(
        isGroup
            ? 'https://m.weibo.cn/api/groupchat/list'
            : 'https://m.weibo.cn/api/chat/list',
        params,
      ),
      cookie(),
      force: force,
    );
    if (root.intOf('ok', 1) == 0) {
      // errno 要带出去：20003 是对方注销，界面据此不再给「重试」。
      throw ApiException(
        root.str('msg', '聊天记录加载失败'),
        root.str('errno'),
      );
    }
    final data = root.obj('data');
    if (data == null) return ChatPage.empty;
    return ChatPage.parse(data, isGroup: isGroup);
  }

  Future<ChatMessage?> sendChat(
    String uid,
    String text, {
    String gid = '',
  }) => _sendChatForm(
    gid.isNotEmpty
        ? 'https://m.weibo.cn/api/groupchat/send'
        : 'https://m.weibo.cn/api/chat/send',
    gid.isNotEmpty
        ? {'gid': gid, 'content': text}
        : {'uid': uid, 'content': text},
  );

  Future<ChatMessage?> sendChatImage(
    String uid,
    String fids, {
    String gid = '',
  }) => _sendChatForm(
    gid.isNotEmpty
        ? 'https://m.weibo.cn/api/groupchat/send'
        : 'https://m.weibo.cn/api/chat/send',
    gid.isNotEmpty
        ? {'gid': gid, 'content': '', 'media_type': '1', 'fids': fids}
        : {'uid': uid, 'content': '', 'media_type': '1', 'fids': fids},
  );

  Future<ChatMessage?> _sendChatForm(
    String url,
    Map<String, String> form,
  ) async {
    final root = await _postJson(url, form);
    if (root.intOf('ok', 0) != 1) {
      // 关注门槛这类业务拦截，人话在 extra 里，msg 只有「出错了，未知错误」。
      throw ApiException(
        _firstNonEmpty([root.str('extra'), root.str('msg', '发送失败')]),
        root.str('errno'),
      );
    }
    final msgs = root.obj('data')?.arr('msgs');
    return ChatMessage.from(msgs == null || msgs.isEmpty ? null : jObj(msgs.first));
  }

  /// 上传私信图片，返回 `fids`。
  Future<String> uploadChatImage(
    String uid,
    List<int> bytes, {
    String gid = '',
    String mime = 'image/jpeg',
  }) async {
    final cookie = _loginCookie();
    final name = 'chat.${mime.split('/').last}';
    Future<Map<String, dynamic>> send(String token) => Api.upload(
      'https://m.weibo.cn/api/chat/upload',
      bytes: bytes,
      fileName: name,
      mime: mime,
      cookie: cookie,
      st: token,
      field: 'file',
      extra: gid.isNotEmpty ? {'tochatid': gid} : {'tuid': uid},
    );
    var st = await this.st();
    Map<String, dynamic> root;
    try {
      root = await send(st);
    } on ApiHttpException catch (e) {
      if (!_isCsrfHttp(e)) rethrow;
      st = (await config(force: true)).st;
      root = await send(st);
    }
    if (root.intOf('ok', 0) != 1 &&
        (root.str('msg').toLowerCase().contains('st') || _isCsrfBody(root))) {
      st = (await config(force: true)).st;
      root = await send(st);
    }
    final fids = root.obj('data')?.str('fids') ?? '';
    if (fids.isEmpty) {
      throw ApiException(
        root.str('msg', '图片上传失败'),
        root.str('errno'),
      );
    }
    return fids;
  }

  Future<User?> profileFor(
    String? cookie,
    String uid, {
    bool force = false,
  }) async {
    final url = Api.url(
      'https://m.weibo.cn/api/container/getIndex',
      {'type': 'uid', 'value': uid},
    );
    User? pick(Map<String, dynamic> root) =>
        User.from(root.obj('data')?.obj('userInfo'));

    final first = pick(await _get(url, cookie, force: force));
    if (first != null) {
      _syncFollowedFromProfile(first, cookie);
      return first;
    }
    if (!force) {
      final second = pick(await _get(url, cookie, force: true));
      if (second != null) {
        _syncFollowedFromProfile(second, cookie);
        return second;
      }
      final alt = Api.url(
        'https://m.weibo.cn/api/container/getIndex',
        {'containerid': '100505$uid'},
      );
      final third = pick(await _get(alt, cookie, force: true));
      if (third != null) _syncFollowedFromProfile(third, cookie);
      return third;
    }
    return null;
  }

  void _syncFollowedFromProfile(User user, String? usedCookie) {
    if (!hasSession() || usedCookie != session?.cookie) return;
    if (user.id.isEmpty || user.id == session?.uid) return;
    if (user.following) {
      rememberFollowedUser(user);
    } else {
      _ensureFollowedLoaded();
      if (_followedUsers.containsKey(user.id)) {
        _evictFollowedUser(user.id);
      }
    }
  }

  Future<User?> profile(String uid, {bool force = false}) =>
      profileFor(cookie(), uid, force: force);

  Future<String> ownUid() async {
    final uid = session?.uid ?? '';
    if (uid.isNotEmpty) return uid;
    return (await config()).uid;
  }

  /// 当前账号的头像地址。账号表在磁盘上，按「uid + 登录时间」缓存，
  /// 免得每个顶栏 / 底栏重建都读一次 `accounts.json`。
  String ownAvatar() {
    final active = session;
    final uid = active?.uid ?? '';
    final key = '$uid:${active?.savedAt ?? 0}';
    if (_avatarCacheKey == key) return _avatarCache;
    _avatarCacheKey = key;
    _avatarCache = '';
    if (uid.isEmpty) return _avatarCache;
    for (final account in store.accounts()) {
      if (account.uid == uid) {
        _avatarCache = account.avatar;
        break;
      }
    }
    return _avatarCache;
  }

  /// 博主主页微博流：
  /// - 登录态下优先走桌面端 `weibo.com/ajax/statuses/mymblog`（更完整、每页 20 条、
  ///   不漏掉移动端 H5 `107603` 偶发隐藏/跳页的微博，且保留博主自己的置顶/商业博）；
  /// - 桌面接口不可用或访客态时走移动端 `107603{uid}`，同时兼容 `since_id` 与 `page:N` 翻页。
  Future<FeedPage> userStatuses(
    String uid, {
    String? sinceId,
    bool force = false,
  }) async {
    final trimmed = (sinceId ?? '').trim();
    final desktopCursor = parseDesktopUserCursor(trimmed);
    if (desktopCursor != null) {
      return _userStatusesDesktop(
        uid,
        page: desktopCursor.page,
        sinceId: desktopCursor.sinceId,
      );
    }
    if (trimmed.isEmpty && hasSession()) {
      try {
        final page = await _userStatusesDesktop(uid, page: 1);
        if (page.items.isNotEmpty) return page;
      } on Object {
        // 桌面接口被拒或波动时自动回退到移动端 107603。
      }
    }
    return container(
      '107603$uid',
      sinceId: sinceId,
      extra: {'type': 'uid', 'value': uid},
      force: force,
      allowPromotedUid: uid,
    );
  }

  Future<FeedPage> _userStatusesDesktop(
    String uid, {
    required int page,
    String? sinceId,
  }) async {
    final target = Api.url('https://weibo.com/ajax/statuses/mymblog', {
      'uid': uid,
      'page': '$page',
      'feature': '0',
      if (sinceId != null && sinceId.isNotEmpty) 'since_id': sinceId,
    });
    var warmed = false;
    for (var attempt = 0; attempt < 2; attempt++) {
      final cookieHeader = _desktopCookie();
      final xsrf = _desktopXsrf();
      try {
        final root = await Api.getDesktop(
          target,
          cookieHeader,
          referer: 'https://weibo.com/u/$uid',
          xsrfToken: xsrf.isEmpty ? null : xsrf,
        );
        if (root.intOf('ok', 0) == 1 && root.obj('data') != null) {
          return parseDesktopUserStatuses(
            root,
            uid: uid,
            page: page,
            currentSinceId: sinceId,
          );
        }
        if (!warmed) {
          warmed = true;
          await _warmDesktopXsrf(cookieHeader);
          continue;
        }
        throw ApiException(
          _firstNonEmpty([root.str('message'), root.str('msg'), '加载失败']),
        );
      } on ApiHttpException catch (e) {
        if (!warmed && (e.code == 400 || e.code == 403)) {
          warmed = true;
          await _warmDesktopXsrf(cookieHeader);
          continue;
        }
        rethrow;
      } on ApiException catch (e) {
        if (!warmed && e.message == '响应不是 JSON') {
          warmed = true;
          await _warmDesktopXsrf(cookieHeader);
          continue;
        }
        rethrow;
      }
    }
    throw ApiException('加载失败');
  }

  /// 主页「精选」：这个人的热门微博（`231002{uid}_-_HOTMBLOG`）。
  ///
  /// 接口按页码翻页，`cardlistInfo.page` 给的是下一页的页码；未登录时翻页会回
  /// `ok:-100`（要登录），这时当到底处理，不要一直重试。
  Future<FeedPage> userFeatured(
    String uid, {
    int page = 1,
    bool force = false,
  }) async {
    final root = await _get(
      Api.url('https://m.weibo.cn/api/container/getIndex', {
        'containerid': '231002${uid}_-_HOTMBLOG',
        if (page > 1) 'page': '$page',
      }),
      cookie(),
      force: force,
    );
    if (root.intOf('ok', 1) == -100) {
      return const FeedPage([], null, hasMore: false);
    }
    final result = parseCards(root);
    final next = root.obj('data')?.obj('cardlistInfo')?.intOf('page', 0) ?? 0;
    final hasMore = result.items.isNotEmpty && next > page;
    return FeedPage(result.items, result.sinceId, hasMore: hasMore);
  }

  /// 主页「视频」：只列视频微博（`231567{uid}`），游标同样是 `since_id`。
  Future<FeedPage> userVideos(
    String uid, {
    String? sinceId,
    bool force = false,
  }) => container('231567$uid', sinceId: sinceId, force: force);

  /// 主页「相册」：网页版的图片墙（`ajax/profile/getImageWall`）。
  ///
  /// 这个接口只认 `weibo.com` 的 Referer，手机端 Referer 会回 403，所以走
  /// [Api.getDesktop]。第一页带上 `has_album=true` 才会把相册封面一起带回来；
  /// 翻页游标就是响应里的 `since_id`。
  Future<AlbumPage> userPhotos(
    String uid, {
    String? sinceId,
    bool force = false,
  }) async {
    final first = sinceId == null || sinceId.isEmpty;
    final url = Api.url('https://weibo.com/ajax/profile/getImageWall', {
      'uid': uid,
      if (first) 'has_album': 'true' else 'sinceid': sinceId,
    });
    var cookie = this.cookie() ?? '';
    if (cookie.isEmpty) cookie = await _visitorFor(null);
    final Map<String, dynamic> root;
    try {
      root = await Api.getDesktop(url, cookie);
    } on ApiHttpException catch (e) {
      if (e.code == 403 || e.code == 432) {
        throw ApiException('相册打不开，登录之后再试一次');
      }
      rethrow;
    }
    final data = root.obj('data');
    if (data == null) {
      final message = _firstNonEmpty([root.str('msg'), root.str('message')]);
      if (message.contains('登录')) {
        throw ApiException('相册需要登录后查看');
      }
      return const AlbumPage([], null);
    }
    final photos = <AlbumPhoto>[];
    for (final item in data.arr('list') ?? const []) {
      final photo = AlbumPhoto.from(jObj(item));
      if (photo != null) photos.add(photo);
    }
    final next = data.str('since_id');
    return AlbumPage(photos, next.isEmpty || next == sinceId ? null : next);
  }

  /// 关注 / 粉丝列表：自己的走 `selffollowed` / `selffans`，别人的走 `231051`。
  Future<List<User>> relations(
    String uid,
    RelationKind kind, {
    required int page,
    bool force = false,
  }) async {
    final own = uid.isNotEmpty && uid == await ownUid();
    final cid = switch (kind) {
      RelationKind.following =>
        own ? '231093_-_selffollowed' : '231051_-_followers_-_$uid',
      RelationKind.followers =>
        own ? '231016_-_selffans' : '231051_-_fans_-_$uid',
    };
    final current = math.max(1, page);
    final params = <String, String?>{
      'containerid': cid,
      if (kind == RelationKind.following)
        'page': '$current'
      else
        'since_id': '${(current - 1) * _relationPageSize}',
    };
    final root = await _get(
      Api.url('https://m.weibo.cn/api/container/getIndex', params),
      cookie(),
      force: force,
    );
    final users = parseRelationUsers(root);
    if (own && kind == RelationKind.following && users.isNotEmpty) {
      _rememberFollowedUsers([
        for (final user in users)
          user.following ? user : user.copyWith(following: true),
      ]);
    }
    return users;
  }

  // ---- 已关注博主索引与搜索候选推荐 ----

  void _ensureFollowedLoaded() {
    final uid = session?.uid ?? '';
    if (uid.isEmpty) {
      _followedUsersOwner = '';
      _followedUsers = <String, User>{};
      _followedUsersAt = 0;
      return;
    }
    if (_followedUsersOwner == uid) return;
    _followedUsersOwner = uid;
    final stored = store.followedUsers(uid);
    _followedUsers = {for (final user in stored.users) user.id: user};
    _followedUsersAt = stored.updatedAt;
    _followedUsersDirty = false;
  }

  void _ensureTaggedLoaded() {
    if (_taggedUsersLoaded) return;
    _taggedUsersLoaded = true;
    _taggedUsers = store.taggedUsers();
  }

  /// 记下一位当前账号已关注的博主（供搜索候选项即时匹配）。
  void rememberFollowedUser(User user, {bool persist = true}) {
    _rememberFollowedUsers([user], persist: persist);
  }

  void _rememberFollowedUsers(Iterable<User> users, {bool persist = true}) {
    final ownerUid = session?.uid ?? '';
    if (ownerUid.isEmpty) return;
    _ensureFollowedLoaded();
    var changed = false;
    for (final raw in users) {
      if (raw.id.isEmpty || raw.name.isEmpty || raw.id == ownerUid) continue;
      final normalized = raw.following ? raw : raw.copyWith(following: true);
      final prev = _followedUsers[normalized.id];
      final merged = prev == null
          ? normalized
          : mergeUserSnapshot(prev, normalized);
      if (prev == null ||
          prev.name != merged.name ||
          prev.remark != merged.remark ||
          prev.avatar != merged.avatar ||
          prev.verified != merged.verified ||
          prev.description != merged.description ||
          prev.verifiedReason != merged.verifiedReason ||
          prev.specialFollow != merged.specialFollow ||
          prev.followers != merged.followers) {
        _followedUsers[merged.id] = merged;
        changed = true;
      }
    }
    if (changed && persist) {
      store.saveFollowedUsers(
        ownerUid,
        _followedUsers.values.toList(),
        updatedAt: _followedUsersAt > 0
            ? _followedUsersAt
            : DateTime.now().millisecondsSinceEpoch,
      );
    }
  }

  void _evictFollowedUser(String uid, {bool persist = true}) {
    final ownerUid = session?.uid ?? '';
    if (ownerUid.isEmpty || uid.isEmpty) return;
    _ensureFollowedLoaded();
    if (_followedUsers.remove(uid) == null) return;
    if (persist) {
      store.saveFollowedUsers(
        ownerUid,
        _followedUsers.values.toList(),
        updatedAt: _followedUsersAt > 0
            ? _followedUsersAt
            : DateTime.now().millisecondsSinceEpoch,
      );
    }
  }

  /// 记下一位本机打了「特别 / 悄悄 / 本地」关注标记的博主快照。
  void rememberTaggedUser(User user) {
    if (user.id.isEmpty || user.name.isEmpty) return;
    _ensureTaggedLoaded();
    final prev = _taggedUsers[user.id];
    final merged = prev == null ? user : mergeUserSnapshot(prev, user);
    _taggedUsers[user.id] = merged;
    store.saveTaggedUser(merged);
  }

  /// 清除本机关注标记时移除对应快照（若微博账号仍关注对方，在线缓存不受影响）。
  void removeTaggedUser(String uid) {
    if (uid.isEmpty) return;
    _ensureTaggedLoaded();
    if (_taggedUsers.remove(uid) != null) {
      store.removeTaggedUser(uid);
    }
  }

  Iterable<User> _knownFollowedSnapshot() {
    _ensureFollowedLoaded();
    _ensureTaggedLoaded();
    final out = <String, User>{};
    if (hasSession()) {
      out.addAll(_followedUsers);
    }
    for (final entry in _taggedUsers.entries) {
      if (followTags.tagOf(entry.key) == null) continue;
      final prev = out[entry.key];
      out[entry.key] = prev == null
          ? entry.value
          : mergeUserSnapshot(prev, entry.value);
    }
    return out.values;
  }

  /// 后台预热当前账号的已关注博主列表（分页拉取并落盘），供搜索框 0ms 本地联想。
  Future<List<User>> warmFollowedUsers({bool force = false}) {
    if (!hasSession()) return Future.value(const []);
    _ensureFollowedLoaded();
    final fresh =
        !_followedUsersDirty &&
        _followedUsers.isNotEmpty &&
        DateTime.now().millisecondsSinceEpoch - _followedUsersAt <
            _followedUsersTtlMs;
    if (!force && fresh) {
      return Future.value(_followedUsers.values.toList());
    }
    final pending = _followedSyncPending;
    if (pending != null) return pending;
    final future = _syncFollowedUsers(force: force);
    _followedSyncPending = future;
    future.whenComplete(() {
      if (identical(_followedSyncPending, future)) {
        _followedSyncPending = null;
      }
    });
    return future;
  }

  Future<List<User>> _syncFollowedUsers({required bool force}) async {
    final activeCookie = session?.cookie;
    if (activeCookie == null) return const [];
    final ownerUid = await ownUid();
    if (ownerUid.isEmpty) return const [];

    final fetched = <String, User>{};
    var useRelationsFallback = false;
    var reachedEnd = false;

    for (var page = 1; page <= _followedSyncMaxPages; page++) {
      List<User> batch = const [];
      if (!useRelationsFallback) {
        try {
          final root = await _get(
            Api.url('https://m.weibo.cn/api/friendships/friends', {
              'page': '$page',
            }),
            activeCookie,
            force: force && page == 1,
          );
          final arr = root.obj('data')?.arr('users') ?? const [];
          batch = [
            for (final item in arr)
              if (User.from(jObj(item)) case final user?)
                user.following ? user : user.copyWith(following: true),
          ];
        } on Object {
          batch = const [];
        }
        if (page == 1 && batch.isEmpty) {
          useRelationsFallback = true;
        }
      }
      if (useRelationsFallback) {
        try {
          final users = await relations(
            ownerUid,
            RelationKind.following,
            page: page,
            force: force && page == 1,
          );
          batch = [
            for (final user in users)
              user.following ? user : user.copyWith(following: true),
          ];
        } on Object {
          break;
        }
      }
      if (batch.isEmpty) {
        reachedEnd = true;
        break;
      }
      var added = 0;
      for (final user in batch) {
        if (user.id.isEmpty || user.name.isEmpty || user.id == ownerUid) {
          continue;
        }
        if (!fetched.containsKey(user.id)) added++;
        final prev = fetched[user.id];
        fetched[user.id] = prev == null
            ? user
            : mergeUserSnapshot(prev, user);
      }
      if (added == 0) {
        reachedEnd = true;
        break;
      }
    }

    // 同步期间如果切换了账号或退出登录，丢弃这批旧账号结果。
    if (!hasSession() || (session?.uid ?? '') != ownerUid) return const [];

    _ensureFollowedLoaded();
    if (fetched.isNotEmpty) {
      if (reachedEnd) {
        final next = <String, User>{};
        for (final entry in fetched.entries) {
          final prev = _followedUsers[entry.key];
          next[entry.key] = prev == null
              ? entry.value
              : mergeUserSnapshot(prev, entry.value);
        }
        _followedUsers = next;
      } else {
        for (final entry in fetched.entries) {
          final prev = _followedUsers[entry.key];
          _followedUsers[entry.key] = prev == null
              ? entry.value
              : mergeUserSnapshot(prev, entry.value);
        }
      }
      _followedUsersAt = DateTime.now().millisecondsSinceEpoch;
      _followedUsersDirty = false;
      store.saveFollowedUsers(
        ownerUid,
        _followedUsers.values.toList(),
        updatedAt: _followedUsersAt,
      );
      if (_cachedMentionFriends.isEmpty || _cachedMentionUid != ownerUid) {
        _cachedMentionFriends = _followedUsers.values.take(40).toList();
        _cachedMentionUid = ownerUid;
      }
    }
    return _followedUsers.values.toList();
  }

  /// 本地即时匹配已关注博主（0ms，不发网络请求）：覆盖在线关注缓存与本机关注标记。
  List<User> matchFollowedUsersLocally(String query, {int limit = 5}) {
    return matchFollowedCandidates(
      query: query,
      followed: _knownFollowedSnapshot(),
      tagOf: followTags.tagOf,
      limit: limit,
    );
  }

  /// 完整匹配已关注博主：结合预热的关注列表与用户搜索结果（补齐超出缓存页数的关注，
  /// 并顺手清理在网页端已取关的旧缓存）。
  Future<List<User>> matchFollowedUsers(String query, {int limit = 5}) async {
    final clean = normalizeFollowedQuery(query);
    if (clean.isEmpty) return const [];

    var remoteHits = const <User>[];
    if (hasSession()) {
      final results = await Future.wait<Object?>([
        warmFollowedUsers().catchError((_) => const <User>[]),
        searchUsers(
          clean,
          page: 1,
          force: false,
        ).catchError((_) => const <User>[]),
      ]);
      final searched = (results[1] as List<User>?) ?? const <User>[];
      final own = session?.uid ?? '';
      final followedRemote = <User>[];
      for (final user in searched) {
        if (user.id.isEmpty || user.id == own) continue;
        if (user.following) {
          followedRemote.add(user);
        } else if (followTags.tagOf(user.id) != null) {
          followedRemote.add(user);
        } else {
          _ensureFollowedLoaded();
          if (_followedUsers.containsKey(user.id)) {
            _evictFollowedUser(user.id);
          }
        }
      }
      if (followedRemote.isNotEmpty) {
        _rememberFollowedUsers([
          for (final user in followedRemote)
            if (user.following) user,
        ]);
      }
      remoteHits = followedRemote;
    }

    return matchFollowedCandidates(
      query: clean,
      followed: _knownFollowedSnapshot(),
      remoteHits: remoteHits,
      tagOf: followTags.tagOf,
      limit: limit,
    );
  }

  Future<FeedPage> favorites({String? cursor, bool force = false}) async =>
      FeedPage(store.favorites(), null);

  /// 解析同城分页游标：格式 `p=<页码>|<原max_id>`（兼容旧版裸 `max_id`）。
  /// `m.weibo.cn/api/feed/trendtop` 翻页时会返回相同 `max_id`，靠递增 `page` 并跳过缓存
  /// 持续拉取新内容，避免第 3 页命中第 2 页磁盘缓存导致提前到底。
  static ({int page, String? rawMaxId}) parseNearbyCursor(String? cursor) {
    if (cursor == null || cursor.isEmpty) {
      return (page: 1, rawMaxId: null);
    }
    if (cursor.startsWith('p=')) {
      final sep = cursor.indexOf('|');
      final pageStr = sep < 0 ? cursor.substring(2) : cursor.substring(2, sep);
      final raw = sep < 0 ? '' : cursor.substring(sep + 1);
      final page = math.max(1, int.tryParse(pageStr) ?? 1);
      return (page: page, rawMaxId: raw.isEmpty ? null : raw);
    }
    return (page: 2, rawMaxId: cursor);
  }

  Future<FeedPage> nearby(
    String lat,
    String lon, {
    String? maxId,
    bool force = false,
  }) async {
    final parsed = parseNearbyCursor(maxId);
    final page = await _statusFeed(
      'https://m.weibo.cn/api/feed/trendtop',
      parsed.rawMaxId,
      force || parsed.page > 1,
      extra: {
        'containerid': '102803_2222',
        'lat': lat,
        'lon': lon,
        if (parsed.page > 1) 'page': '${parsed.page}',
      },
    );
    if (page.items.isEmpty) return const FeedPage([], null);
    final nextRaw = page.sinceId ?? parsed.rawMaxId ?? '';
    return FeedPage(page.items, 'p=${parsed.page + 1}|$nextRaw');
  }

  Future<List<NearbyPlace>> nearbyCities({bool force = false}) async {
    final root = await _get(
      Api.url('https://m.weibo.cn/api/container/getIndex', {
        'containerid': '2306860024_____8008631000000000000',
        'needlocation': '1',
        'extparam': 'city',
      }),
      cookie(),
      force: force,
    );
    return parseNearbyPlaces(root);
  }

  void clearLocalHistory() => store.clearHistory();
}

String _firstNonEmpty(List<String> values) {
  for (final value in values) {
    if (value.isNotEmpty) return value;
  }
  return '';
}

int? _oldestStatusId(List<Status>? items) {
  if (items == null || items.isEmpty) return null;
  int? oldest;
  for (final item in items) {
    final id = int.tryParse(item.id);
    if (id == null) continue;
    oldest = oldest == null ? id : math.min(oldest, id);
  }
  return oldest;
}

/// 合并后的第 [size] 条微博 id，作为这一页的时间切点。
int? _tagFeedCut(Map<String, List<Status>> fetched, int size) {
  if (size <= 0) return null;
  final ids = fetched.values
      .expand((items) => items)
      .map((s) => int.tryParse(s.id))
      .whereType<int>()
      .toList()
    ..sort((a, b) => b.compareTo(a));
  if (ids.length < size) return null;
  return ids[size - 1];
}
