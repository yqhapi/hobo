/// 本地存储：会话、多账号、草稿、浏览历史、收藏、关注标记、私信已读位置。
///
/// 对应 Kotlin 版 `data/Store.kt`：每个领域一个 JSON 文件，写入先落临时文件再改名，
/// 免得进程被杀时留下半截 JSON。
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;

import 'cookie_vault.dart';
import 'follow_tags.dart';
import 'json.dart';
import 'library_search.dart';
import 'likes_paging.dart';
import 'models.dart';
import 'super_topic.dart';

/// 一条信息流上次渲染过的样子：微博列表、翻页游标，以及停在哪儿。
///
/// 只存最近一次（按账号 + 栏目分格）。恢复它就不再发首屏请求，用户下拉刷新
/// 才回源——这样「上次刷到的那条」一定还在列表里，而不是拿新首屏的前 20 条
/// 硬套旧下标。
class FeedSnapshot {
  const FeedSnapshot({
    required this.items,
    required this.anchorId,
    required this.index,
    required this.offset,
    this.cursor,
    this.page = 1,
    this.atEnd = false,
  });

  final List<Status> items;
  final String anchorId;
  final int index;
  final int offset;
  final String? cursor;
  final int page;
  final bool atEnd;
}

class Store {
  Store._(this._dir);

  static Future<Store> open(Directory dir) async {
    final store = Store._(dir);
    await dir.create(recursive: true);
    return store;
  }

  final Directory _dir;

  /// 内存缓存：避免列表滚动或构建期高频读取 chat-seen / accounts / favorites 时反复同步读盘。
  final Map<String, Object?> _cache = {};

  /// 按文件名串行化的异步落盘队列：写入立即更新内存，实际磁盘 I/O 不阻塞 UI 线程。
  final Map<String, Future<void>> _writeQueues = {};

  File _file(String name) => File(p.join(_dir.path, name));

  Object? _readJson(String name) {
    if (_cache.containsKey(name)) return _cache[name];
    final file = _file(name);
    if (!file.existsSync()) {
      _cache[name] = null;
      return null;
    }
    try {
      final decoded = jsonDecode(file.readAsStringSync());
      _cache[name] = decoded;
      return decoded;
    } on Object {
      _cache[name] = null;
      return null;
    }
  }

  void _enqueueDiskOp(String name, Future<void> Function() op) {
    final previous = _writeQueues[name] ?? Future<void>.value();
    final next = previous.then((_) async {
      try {
        await op();
      } on Object {
        // 落盘失败只影响下次启动，不阻塞当前操作。
      }
    });
    _writeQueues[name] = next;
    unawaited(next);
  }

  void _write(String name, Object value, {bool flush = false}) {
    _cache[name] = value;
    final String encoded;
    try {
      encoded = jsonEncode(value);
    } on Object {
      return;
    }
    final file = _file(name);
    final tmp = File('${file.path}.tmp');
    _enqueueDiskOp(name, () async {
      if (!await _dir.exists()) return;
      await tmp.writeAsString(encoded, flush: flush);
      try {
        await tmp.rename(file.path);
      } on FileSystemException {
        if (await file.exists()) await file.delete();
        await tmp.rename(file.path);
      }
    });
  }

  /// 等待所有挂起的异步磁盘写入完成（测试与关键路径收尾用）。
  Future<void> flushWrites() async {
    await Future.wait(_writeQueues.values.toList());
  }

  List<Map<String, dynamic>> _readArray(String name) {
    final raw = _readJson(name);
    if (raw is! List) return const [];
    final out = <Map<String, dynamic>>[];
    for (final item in raw) {
      if (item is Map) {
        out.add({for (final e in item.entries) e.key.toString(): e.value});
      }
    }
    return out;
  }

  Map<String, dynamic> _readObject(String name) {
    final raw = _readJson(name);
    if (raw is! Map) return <String, dynamic>{};
    return {for (final e in raw.entries) e.key.toString(): e.value};
  }

  // ---- 会话 ----

  Session? session() {
    final o = _readObject('session.json');
    if (o.isEmpty) return null;
    final cookies = _cookieMap(o['cookies']);
    var cookie = o['cookie']?.toString() ?? '';
    if (cookie.isEmpty) {
      cookie = CookieVault.header(cookies, 'm.weibo.cn');
    }
    // 只有 SUB 在才算登录：服务端删掉 SUB 以后剩下的都是空壳。
    if (!cookie.contains('SUB=')) return null;
    return Session(
      cookie: cookie,
      uid: o['uid']?.toString() ?? '',
      savedAt: _toInt(o['savedAt']),
      gsid: o['gsid']?.toString() ?? '',
      gsidAt: _toInt(o['gsidAt']),
      accessToken: o['accessToken']?.toString() ?? '',
      expires: _toInt(o['expires']),
      source: o['source']?.toString() ?? 'web',
      loginType: o.containsKey('loginType')
          ? _toInt(o['loginType'])
          : ((o['gsid']?.toString() ?? '').isNotEmpty ? 4 : 1),
      cookies: cookies,
    );
  }

  void saveSession(String cookie, {
    String uid = '',
    Map<String, String>? cookies,
  }) {
    final table = (cookies != null && cookies.isNotEmpty)
        ? cookies
        : CookieVault.seed(cookie);
    _write('session.json', {
      'source': 'web',
      'cookie': cookie,
      'uid': uid,
      'savedAt': DateTime.now().millisecondsSinceEpoch,
      'loginType': 1,
      'cookies': table,
    }, flush: true);
  }

  void saveClientSession({
    required String uid,
    required String gsid,
    required String cookie,
    required String accessToken,
    required int expires,
    Map<String, String>? cookies,
    int? gsidAt,
  }) {
    _write('session.json', {
      'source': 'client',
      'cookie': cookie,
      'uid': uid,
      'gsid': gsid,
      'gsidAt': gsidAt ?? DateTime.now().millisecondsSinceEpoch,
      'accessToken': accessToken,
      'expires': expires,
      'savedAt': DateTime.now().millisecondsSinceEpoch,
      'loginType': 4,
      'cookies': cookies ?? CookieVault.seed(cookie),
    });
  }

  void updateClientSession({
    required String gsid,
    required String cookie,
    required String accessToken,
    required int expires,
    Map<String, String>? cookies,
  }) {
    final o = _readObject('session.json');
    if (o.isEmpty) return;
    o['source'] = 'client';
    o['cookie'] = cookie;
    o['cookies'] = cookies ?? CookieVault.seed(cookie);
    o['loginType'] = 4;
    if (gsid.isNotEmpty) o['gsid'] = gsid;
    o['gsidAt'] = DateTime.now().millisecondsSinceEpoch;
    if (accessToken.isNotEmpty) o['accessToken'] = accessToken;
    if (expires > 0) o['expires'] = expires;
    _write('session.json', o);
  }

  /// 只更新 cookie 表：网页端每次响应都可能滚动下发 `SUB` / `ALF`，收到就落盘，
  /// 同时把多域 cookie 同步写回对应账号记录，切号回来时不会丢 `.weibo.com` 等域。
  void updateCookies(Map<String, String> cookies) {
    final o = _readObject('session.json');
    if (o.isEmpty) return;
    final merged = <String, String>{..._cookieMap(o['cookies']), ...cookies};
    final header = CookieVault.header(merged, 'm.weibo.cn');
    o['cookies'] = merged;
    if (header.isNotEmpty) o['cookie'] = header;
    o['savedAt'] = DateTime.now().millisecondsSinceEpoch;
    _write('session.json', o, flush: true);
    final uid = o['uid']?.toString() ?? '';
    if (uid.isNotEmpty) {
      updateAccountCookies(
        uid,
        merged,
        cookie: header.isNotEmpty ? header : o['cookie']?.toString(),
      );
    }
  }

  void clearSession() {
    _cache['session.json'] = null;
    final file = _file('session.json');
    _enqueueDiskOp('session.json', () async {
      if (await file.exists()) await file.delete();
    });
  }

  /// 容器接口的 `i` 参数：15 位设备号，第一次生成后一直复用。
  String deviceId() {
    final saved = _readObject('device.json')['i']?.toString() ?? '';
    if (saved.isNotEmpty) return saved;
    final suffix = 1000000000000 + (DateTime.now().microsecondsSinceEpoch % 8999999999999);
    final id = '86$suffix';
    _write('device.json', {'i': id});
    return id;
  }

  // ---- 访客身份 ----

  String? visitorCookie() {
    final cookie = _readObject('visitor.json')['cookie']?.toString() ?? '';
    return cookie.isEmpty ? null : cookie;
  }

  void saveVisitorCookie(String cookie) {
    _write('visitor.json', {
      'cookie': cookie,
      'savedAt': DateTime.now().millisecondsSinceEpoch,
    });
  }

  // ---- 多账号 ----

  List<Account> accounts() {
    final out = <Account>[];
    for (final o in _readArray('accounts.json')) {
      final cookies = _cookieMap(o['cookies']);
      var cookie = o['cookie']?.toString() ?? '';
      if (cookie.isEmpty && cookies.isNotEmpty) {
        cookie = CookieVault.header(cookies, 'm.weibo.cn');
      }
      if (cookie.isEmpty) continue;
      out.add(
        Account(
          uid: o['uid']?.toString() ?? '',
          name: o['name']?.toString() ?? '',
          avatar: o['avatar']?.toString() ?? '',
          cookie: cookie,
          gsid: o['gsid']?.toString() ?? '',
          gsidAt: _toInt(o['gsidAt']),
          cookies: cookies,
        ),
      );
    }
    return out;
  }

  void saveAccount(Account account) {
    final existing = _readArray('accounts.json');
    final table = account.cookies.isNotEmpty
        ? account.cookies
        : CookieVault.seed(account.cookie);
    final out = <Map<String, dynamic>>[
      {
        'uid': account.uid,
        'name': account.name,
        'avatar': account.avatar,
        'cookie': account.cookie,
        'gsid': account.gsid,
        'gsidAt': account.gsidAt,
        'cookies': table,
      },
    ];
    for (final old in existing) {
      if (out.length >= 10) break;
      if (old['uid']?.toString() == account.uid) continue;
      out.add(old);
    }
    _write('accounts.json', out, flush: true);
  }

  /// Cookie 续期时同步更新账号表里对应 uid 的多域 Cookie。
  void updateAccountCookies(
    String uid,
    Map<String, String> cookies, {
    String? cookie,
  }) {
    if (uid.isEmpty || cookies.isEmpty) return;
    final existing = _readArray('accounts.json');
    if (existing.isEmpty) return;
    var changed = false;
    final out = <Map<String, dynamic>>[];
    for (final raw in existing) {
      if (raw['uid']?.toString() == uid) {
        final copy = Map<String, dynamic>.from(raw);
        copy['cookies'] = Map<String, String>.from(cookies);
        if (cookie != null && cookie.isNotEmpty) {
          copy['cookie'] = cookie;
        }
        out.add(copy);
        changed = true;
      } else {
        out.add(raw);
      }
    }
    if (changed) _write('accounts.json', out, flush: true);
  }

  void removeAccount(String uid) {
    _write('accounts.json', [
      for (final o in _readArray('accounts.json'))
        if (o['uid']?.toString() != uid) o,
    ], flush: true);
  }

  // ---- 浏览历史 ----

  List<HistoryItem> history() => [
    for (final o in _readArray('history.json'))
      HistoryItem(
        id: o['id']?.toString() ?? '',
        mid: o['mid']?.toString() ?? '',
        text: o['text']?.toString() ?? '',
        user: o['user']?.toString() ?? '',
        time: _toInt(o['time']),
        html: o['html']?.toString() ?? '',
      ),
  ];

  /// 记一条「点开过」的微博：正文用纯文本，html 留给详情页还原表情与链接。
  void addStatusHistory(Status status) {
    addHistory(
      HistoryItem(
        id: status.id,
        mid: status.mid,
        text: status.plainText,
        user: status.user?.name ?? '',
        time: DateTime.now().millisecondsSinceEpoch,
        html: status.textHtml,
      ),
    );
  }

  void addHistory(HistoryItem item) {
    final existing = _readArray('history.json');
    final out = <Map<String, dynamic>>[
      {
        'id': item.id,
        'mid': item.mid,
        'text': item.text,
        'user': item.user,
        'html': item.html,
        'time': DateTime.now().millisecondsSinceEpoch,
      },
    ];
    for (final o in existing) {
      if (out.length >= 100) break;
      if (o['id']?.toString() == item.id) continue;
      out.add(o);
    }
    _write('history.json', out);
  }

  void removeHistory(String id) {
    _write('history.json', [
      for (final o in _readArray('history.json'))
        if (o['id']?.toString() != id) o,
    ]);
  }

  void clearHistory() => _write('history.json', const <Object>[]);

  // ---- 收藏（全局一份，跨账号保留） ----

  List<Status> favorites() {
    final out = <Status>[];
    for (final o in _readArray('favorites.json')) {
      final status = Status.from(o);
      if (status == null) continue;
      out.add(status.favorited ? status : status.copyWith(favorited: true));
    }
    return out;
  }

  bool isFavorite(String id) {
    if (id.isEmpty) return false;
    return _readArray('favorites.json').any((o) => o['id']?.toString() == id);
  }

  void addFavorite(Status status) {
    if (status.id.isEmpty) return;
    final existing = _readArray('favorites.json');
    final out = <Map<String, dynamic>>[
      (status.favorited ? status : status.copyWith(favorited: true)).toJson(),
    ];
    for (final o in existing) {
      if (out.length >= 500) break;
      if (o['id']?.toString() == status.id) continue;
      out.add(o);
    }
    _write('favorites.json', out, flush: true);
  }

  /// 批量合并收藏。在线收藏夹一页二十来条，逐条走 [addFavorite] 会每一条都重写一次
  /// `favorites.json`，低端机上肉眼可见地卡，所以整页只落一次盘。
  void addFavorites(List<Status> statuses) {
    if (statuses.isEmpty) return;
    final existing = _readArray('favorites.json');
    final seen = <String>{
      for (final o in existing) o['id']?.toString() ?? '',
    };
    final out = <Map<String, dynamic>>[];
    for (final status in statuses) {
      if (status.id.isEmpty || !seen.add(status.id)) continue;
      out.add((status.favorited ? status : status.copyWith(favorited: true)).toJson());
    }
    if (out.isEmpty) return;
    for (final o in existing) {
      if (out.length >= 500) break;
      out.add(o);
    }
    _write('favorites.json', out, flush: true);
  }

  void removeFavorite(String id) {
    if (id.isEmpty) return;
    _write('favorites.json', [
      for (final o in _readArray('favorites.json'))
        if (o['id']?.toString() != id) o,
    ], flush: true);
  }

  bool toggleFavorite(Status status) {
    if (isFavorite(status.id)) {
      removeFavorite(status.id);
      return false;
    }
    addFavorite(status);
    return true;
  }

  // ---- 关注标记 ----

  Map<String, dynamic> _readFollowTags() => _readObject('follows.json');

  bool hasFollowTag(String uid) => _readFollowTags().containsKey(uid);

  FollowTag? followTag(String uid) =>
      FollowTag.of(_readFollowTags()[uid]?.toString());

  Map<String, FollowTag> followTags() {
    final out = <String, FollowTag>{};
    for (final entry in _readFollowTags().entries) {
      final tag = FollowTag.of(entry.value?.toString());
      if (tag != null) out[entry.key] = tag;
    }
    return out;
  }

  void setFollowTag(String uid, FollowTag? tag) {
    final o = _readFollowTags();
    o[uid] = tag?.key ?? '';
    _write('follows.json', o);
  }

  // ---- 已关注博主索引（供搜索候选项即时推荐） ----

  ({List<User> users, int updatedAt}) followedUsers(String ownerUid) {
    if (ownerUid.isEmpty) return (users: const [], updatedAt: 0);
    final root = _readObject('followed_users.json');
    final accounts = root['accounts'];
    if (accounts is! Map) return (users: const [], updatedAt: 0);
    final entry = accounts[ownerUid];
    if (entry is! Map) return (users: const [], updatedAt: 0);
    final raw = entry['users'];
    final out = <User>[];
    if (raw is List) {
      for (final item in raw) {
        if (item is! Map) continue;
        final user = User.from({
          for (final e in item.entries) e.key.toString(): e.value,
        });
        if (user != null) {
          out.add(user.following ? user : user.copyWith(following: true));
        }
      }
    }
    return (users: out, updatedAt: _toInt(entry['updatedAt']));
  }

  void saveFollowedUsers(
    String ownerUid,
    List<User> users, {
    int? updatedAt,
  }) {
    if (ownerUid.isEmpty) return;
    final root = _readObject('followed_users.json');
    final accounts = root['accounts'] is Map
        ? {
            for (final e in (root['accounts'] as Map).entries)
              e.key.toString(): e.value,
          }
        : <String, dynamic>{};
    accounts[ownerUid] = {
      'updatedAt': updatedAt ?? DateTime.now().millisecondsSinceEpoch,
      'users': [
        for (final user in users.take(1000))
          (user.following ? user : user.copyWith(following: true)).toJson(),
      ],
    };
    root['accounts'] = accounts;
    _write('followed_users.json', root);
  }

  Map<String, User> taggedUsers() {
    final root = _readObject('followed_users.json');
    final raw = root['tagged'];
    if (raw is! Map) return <String, User>{};
    final out = <String, User>{};
    for (final entry in raw.entries) {
      if (entry.value is! Map) continue;
      final user = User.from({
        for (final e in (entry.value as Map).entries) e.key.toString(): e.value,
      });
      if (user != null) out[user.id] = user;
    }
    return out;
  }

  void saveTaggedUser(User user) {
    if (user.id.isEmpty || user.name.isEmpty) return;
    final root = _readObject('followed_users.json');
    final tagged = root['tagged'] is Map
        ? {
            for (final e in (root['tagged'] as Map).entries)
              e.key.toString(): e.value,
          }
        : <String, dynamic>{};
    tagged[user.id] = user.toJson();
    root['tagged'] = tagged;
    _write('followed_users.json', root);
  }

  void removeTaggedUser(String uid) {
    if (uid.isEmpty) return;
    final root = _readObject('followed_users.json');
    if (root['tagged'] is! Map) return;
    final tagged = {
      for (final e in (root['tagged'] as Map).entries)
        if (e.key.toString() != uid) e.key.toString(): e.value,
    };
    root['tagged'] = tagged;
    _write('followed_users.json', root);
  }

  // ---- 最近访问的超话 ----

  List<SuperTopicSummary> recentSuperTopics() {
    final out = <SuperTopicSummary>[];
    for (final o in _readArray('super_topics.json')) {
      final item = SuperTopicSummary.fromJson(o);
      if (item != null) out.add(item);
    }
    return out;
  }

  void addRecentSuperTopic(SuperTopicSummary topic) {
    if (topic.containerId.isEmpty || topic.title.isEmpty) return;
    final existing = _readArray('super_topics.json');
    final out = <Map<String, dynamic>>[topic.toJson()];
    for (final o in existing) {
      if (out.length >= 30) break;
      if (o['containerId']?.toString().toLowerCase() ==
          topic.containerId.toLowerCase()) {
        continue;
      }
      out.add(o);
    }
    _write('super_topics.json', out);
  }

  void removeRecentSuperTopic(String containerId) {
    final lower = containerId.toLowerCase();
    _write('super_topics.json', [
      for (final o in _readArray('super_topics.json'))
        if (o['containerId']?.toString().toLowerCase() != lower) o,
    ]);
  }

  void clearRecentSuperTopics() => _write('super_topics.json', const <Object>[]);

  // ---- 超话当日签到记录（按账号 + 北京时间日期键保存） ----

  Set<String> checkedInSuperTopics(String uid, String dateKey) {
    if (uid.isEmpty || dateKey.isEmpty) return <String>{};
    final root = _readObject('super_topic_checkins.json');
    final entry = root[uid];
    if (entry is! Map || entry['date']?.toString() != dateKey) {
      return <String>{};
    }
    final raw = entry['ids'];
    if (raw is! List) return <String>{};
    return {
      for (final item in raw)
        if (item.toString().trim().isNotEmpty) item.toString().trim().toLowerCase(),
    };
  }

  void markSuperTopicsCheckedIn(
    String uid,
    Iterable<String> containerIds,
    String dateKey,
  ) {
    if (uid.isEmpty || dateKey.isEmpty) return;
    final clean = <String>[
      for (final raw in containerIds)
        if (raw.trim().isNotEmpty) raw.trim().toLowerCase(),
    ];
    if (clean.isEmpty) return;
    final root = _readObject('super_topic_checkins.json');
    final current = checkedInSuperTopics(uid, dateKey);
    final before = current.length;
    current.addAll(clean);
    final entry = root[uid];
    final sameDate = entry is Map && entry['date']?.toString() == dateKey;
    if (sameDate && current.length == before) return;
    root[uid] = {'date': dateKey, 'ids': current.toList()};
    _write('super_topic_checkins.json', root);
  }

  // ---- 信息流续看快照：按账号 + 栏目存一份列表与位置 ----

  static const _feedSnapshotsFile = 'feed_snapshots.json';

  static String _snapshotOwner(String owner) => owner.isEmpty ? 'guest' : owner;

  /// 读某个账号 / 栏目上次落盘的信息流快照；没有或坏了返回 null。
  FeedSnapshot? feedSnapshot(String owner, String key) {
    final root = _readObject(_feedSnapshotsFile);
    final byOwner = jObj(root[_snapshotOwner(owner)]);
    final raw = jObj(byOwner?[key]);
    if (raw == null) return null;

    final items = <Status>[];
    final list = raw['items'];
    if (list is List) {
      for (final entry in list) {
        final status = Status.from(jObj(entry));
        if (status != null) items.add(status);
      }
    }
    if (items.isEmpty) return null;
    final anchorId = raw['anchorId']?.toString() ?? '';
    if (anchorId.isEmpty) return null;
    var index = _toInt(raw['index']);
    final found = items.indexWhere((status) => status.id == anchorId);
    index = found >= 0 ? found : index.clamp(0, items.length - 1);
    final offset = _toInt(raw['offset']);
    final page = _toInt(raw['page']);
    return FeedSnapshot(
      items: items,
      anchorId: items[index].id,
      index: index,
      offset: offset < 0 ? 0 : offset,
      cursor: raw['cursor']?.toString(),
      page: page < 1 ? 1 : page,
      atEnd: raw['atEnd'] == true,
    );
  }

  /// 写一格快照：保留其它账号 / 栏目的，只覆盖这一格。
  void saveFeedSnapshot(String owner, String key, FeedSnapshot snapshot) {
    final root = Map<String, dynamic>.from(_readObject(_feedSnapshotsFile));
    final ownerKey = _snapshotOwner(owner);
    final byOwner = Map<String, dynamic>.from(
      jObj(root[ownerKey]) ?? const <String, dynamic>{},
    );
    byOwner[key] = {
      'anchorId': snapshot.anchorId,
      'index': snapshot.index < 0 ? 0 : snapshot.index,
      'offset': snapshot.offset < 0 ? 0 : snapshot.offset,
      'cursor': snapshot.cursor,
      'page': snapshot.page < 1 ? 1 : snapshot.page,
      'atEnd': snapshot.atEnd,
      'savedAt': DateTime.now().millisecondsSinceEpoch,
      'items': [for (final status in snapshot.items) status.toJson()],
    };
    root[ownerKey] = byOwner;
    _write(_feedSnapshotsFile, root);
  }

  /// 退出登录 / 清账号时把续看快照一起清掉。
  void clearFeedSnapshots() {
    _cache[_feedSnapshotsFile] = <String, dynamic>{};
    final file = _file(_feedSnapshotsFile);
    _enqueueDiskOp(_feedSnapshotsFile, () async {
      if (await file.exists()) await file.delete();
    });
  }

  // ---- 我的赞与收藏本地索引缓存：按账号 + 栏目独立落盘，支持秒开与全量搜索 ----

  static String _libraryCacheFile(String owner, String bucket) {
    final safeOwner = (owner.isEmpty ? 'guest' : owner).replaceAll(
      RegExp(r'[^a-zA-Z0-9_-]'),
      '_',
    );
    final safeBucket = bucket.replaceAll(RegExp(r'[^a-zA-Z0-9_-]'), '_');
    return 'library_${safeBucket}_$safeOwner.json';
  }

  LibraryStatusCache? libraryStatusCache(String owner, String bucket) {
    final raw = _readObject(_libraryCacheFile(owner, bucket));
    final list = raw['items'];
    if (list is! List || list.isEmpty) return null;
    final items = <Status>[];
    for (final entry in list) {
      final status = Status.from(jObj(entry));
      if (status != null) items.add(status);
    }
    if (items.isEmpty) return null;
    final rawCursor = raw['nextCursor']?.toString().trim() ?? '';
    return LibraryStatusCache(
      items: items,
      nextCursor: rawCursor.isEmpty ? null : rawCursor,
      repeated: raw['repeated'] == true,
      skipped: _toInt(raw['skipped']),
      updatedAt: _toInt(raw['updatedAt']),
    );
  }

  void saveLibraryStatusCache(
    String owner,
    String bucket,
    LibraryStatusCache cache,
  ) {
    final name = _libraryCacheFile(owner, bucket);
    _write(name, {
      'nextCursor': cache.nextCursor,
      'repeated': cache.repeated,
      'skipped': cache.skipped,
      'updatedAt': cache.updatedAt > 0
          ? cache.updatedAt
          : DateTime.now().millisecondsSinceEpoch,
      'items': [for (final status in cache.items) status.toJson()],
    });
  }

  LibraryPhotoCache? libraryPhotoCache(String owner, String bucket) {
    final raw = _readObject(_libraryCacheFile(owner, bucket));
    final list = raw['photos'];
    if (list is! List || list.isEmpty) return null;
    final photos = <LikedPhoto>[];
    for (final entry in list) {
      final photo = LikedPhoto.fromCacheJson(jObj(entry));
      if (photo != null) photos.add(photo);
    }
    if (photos.isEmpty) return null;
    final rawCursor = raw['nextCursor']?.toString().trim() ?? '';
    return LibraryPhotoCache(
      photos: photos,
      nextCursor: rawCursor.isEmpty ? null : rawCursor,
      repeated: raw['repeated'] == true,
      total: _toInt(raw['total']),
      updatedAt: _toInt(raw['updatedAt']),
    );
  }

  void saveLibraryPhotoCache(
    String owner,
    String bucket,
    LibraryPhotoCache cache,
  ) {
    final name = _libraryCacheFile(owner, bucket);
    _write(name, {
      'nextCursor': cache.nextCursor,
      'repeated': cache.repeated,
      'total': cache.total,
      'updatedAt': cache.updatedAt > 0
          ? cache.updatedAt
          : DateTime.now().millisecondsSinceEpoch,
      'photos': [for (final photo in cache.photos) photo.toCacheJson()],
    });
  }

  static Map<String, String> _cookieMap(Object? raw) {
    if (raw is! Map) return <String, String>{};
    final out = <String, String>{};
    for (final entry in raw.entries) {
      final value = entry.value?.toString() ?? '';
      if (value.isNotEmpty) out[entry.key.toString()] = value;
    }
    return out;
  }

  static int _toInt(Object? value) {
    if (value is int) return value;
    if (value is num) return value.toInt();
    return int.tryParse(value?.toString() ?? '') ?? 0;
  }
}
