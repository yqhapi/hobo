/// 「我的赞 / 查看点赞」的数据模型与分页解析。
///
/// 覆盖官方客户端里的三个点赞视图：
/// 1. **赞过的微博**：桌面端 `weibo.com/ajax/statuses/likelist?uid=<uid>&page=<n>`
///    （`page` 型分页，无 `total`/`hasMore`，按原始条目空页或整页重复停止），
///    以及 m 站容器 `230869<uid>_-_mix` 兜底；
/// 2. **赞过的视频**：桌面端 `weibo.com/ajax/profile/getLikeList?uid=<uid>&cursor=<c>`
///    （`cursor` 游标分页，首屏 `0`，`next_cursor == -1` 到底）；
/// 3. **赞过的图片**：优先 m 站相册容器
///    `m.weibo.cn/api/container/getIndex?containerid=231826<uid>_-_mobile_profile_album_-_photo_-_melike`
///    （每张图都内嵌完整 `mblog`，看图页可直接展示原微博正文并跳转原博，`since_id` 翻页）；
///    不可用时依次兜底「赞过的微博流抽图」与 `107803<uid>_-_photolike`。
library;

import 'json.dart';
import 'models.dart';

/// 一页「赞过的微博」的解析结果。
class LikedStatusesPage {
  const LikedStatusesPage({
    required this.items,
    required this.rawCount,
    required this.skipped,
    required this.nextCursor,
    required this.reachedEnd,
    required this.repeated,
  });

  final List<Status> items;
  final int rawCount;
  final int skipped;
  final String? nextCursor;
  final bool reachedEnd;
  final bool repeated;

  bool get hasMore => nextCursor != null;
}

/// 一页「赞过的视频」的解析结果。
class LikedVideosPage {
  const LikedVideosPage({
    required this.items,
    required this.rawCount,
    required this.skipped,
    required this.nextCursor,
    required this.reachedEnd,
    required this.repeated,
    this.privacyRestricted = false,
  });

  final List<Status> items;
  final int rawCount;
  final int skipped;
  final String? nextCursor;
  final bool reachedEnd;
  final bool repeated;

  /// 看别人主页的赞过视频时，对方隐藏了点赞动态（`attitude_privacy > 0` 且非本人）。
  final bool privacyRestricted;

  bool get hasMore => nextCursor != null;
}

/// 「赞过的图片」里的单张图片。
class LikedPhoto {
  const LikedPhoto({
    required this.pid,
    required this.thumb,
    required this.large,
    this.live = '',
    this.mid = '',
    this.objectId = '',
    this.status,
  });

  /// 图片去重键（优先 `pic_id`，拿不到时退回 URL 文件名）。
  final String pid;
  final String thumb;
  final String large;

  /// 实况图视频播放地址；普通图片为空串。
  final String live;

  /// 图片所属微博 id；`107803_-_photolike` 的 `card_type: 35` 不下发该字段，
  /// 此时为空串，仅看图与保存；有值时看图页支持跳转原微博。
  final String mid;

  /// 单图对象 id（如 `1042018:...`），用于直接取消/重新点赞这张单图。
  final String objectId;

  /// 从赞过的微博流兜底抽取时可直接带上原微博快照。
  final Status? status;

  bool get isLive => live.isNotEmpty;

  Pic toPic({String? heroTag}) => Pic(
    thumb: thumb,
    large: large,
    live: live,
    heroTag: heroTag ?? '',
    pid: pid,
    objectId: objectId,
    statusId: mid,
  );

  Map<String, dynamic> toCacheJson() => {
    'pid': pid,
    'thumb': thumb,
    'large': large,
    if (live.isNotEmpty) 'live': live,
    if (mid.isNotEmpty) 'mid': mid,
    if (objectId.isNotEmpty) 'object_id': objectId,
    if (status != null) 'status': status!.toJson(),
  };

  static LikedPhoto? fromCacheJson(Map<String, dynamic>? o) {
    if (o == null) return null;
    final pid = o.str('pid').trim();
    if (pid.isEmpty) return null;
    final thumb = o.str('thumb').trim();
    final large = o.str('large').trim();
    if (thumb.isEmpty && large.isEmpty) return null;
    return LikedPhoto(
      pid: pid,
      thumb: thumb.isNotEmpty ? thumb : large,
      large: large.isNotEmpty ? large : thumb,
      live: o.str('live').trim(),
      mid: o.str('mid').trim(),
      objectId: o.str('object_id').trim(),
      status: Status.from(o.obj('status')),
    );
  }
}

/// 一页「赞过的图片」的解析结果。
class LikedPhotosPage {
  const LikedPhotosPage({
    required this.photos,
    required this.rawCount,
    required this.nextCursor,
    required this.reachedEnd,
    required this.repeated,
    this.total = 0,
  });

  final List<LikedPhoto> photos;
  final int rawCount;
  final String? nextCursor;
  final bool reachedEnd;
  final bool repeated;

  /// 接口返回的总数（如 `data.count`）；拿不到时为 0。
  final int total;

  bool get hasMore => nextCursor != null;
}

/// 解析桌面端 `weibo.com/ajax/statuses/likelist` 的一页响应。
///
/// 实测响应结构：`{"ok": 1, "data": {"list": [微博...]}}`，无 `total` 与 `hasMore`；
/// 越界页返回 `list: []`。列表中可能夹杂已删除（`deleted: 1`、无 `user`）的条目，
/// 只计入 [LikedStatusesPage.skipped]，不提前判死翻页游标。
LikedStatusesPage parseLikedStatusesPage(
  Map<String, dynamic>? root, {
  required int page,
  Set<String> known = const {},
}) {
  final entries = _likeStatusEntriesOf(root);
  final items = <Status>[];
  final seen = <String>{};
  var skipped = 0;

  for (final entry in entries) {
    final o = jObj(entry);
    if (o == null) {
      skipped++;
      continue;
    }
    final inner = o.obj('mblog') ?? o.obj('status') ?? o;
    if (_isDeletedLikeEntry(inner)) {
      skipped++;
      continue;
    }
    final status = Status.from(inner) ?? Status.from(o);
    if (status == null || _isEmptyUnavailableStatus(status)) {
      skipped++;
      continue;
    }
    if (!seen.add(status.id)) continue;
    items.add(status.liked ? status : status.copyWith(liked: true));
  }

  final repeated =
      entries.isNotEmpty &&
      items.isNotEmpty &&
      !items.any((status) => !known.contains(status.id));
  final reachedEnd = entries.isEmpty;

  return LikedStatusesPage(
    items: items,
    rawCount: entries.length,
    skipped: skipped,
    nextCursor: reachedEnd || repeated ? null : '${page + 1}',
    reachedEnd: reachedEnd,
    repeated: repeated,
  );
}

/// 解析 m 站 `230869<uid>_-_mix`（或 `230869<uid>`）容器的一页点赞微博。
LikedStatusesPage parseMobileLikedStatusesPage(
  Map<String, dynamic>? root, {
  required int page,
  Set<String> known = const {},
}) {
  if (root == null) {
    return const LikedStatusesPage(
      items: [],
      rawCount: 0,
      skipped: 0,
      nextCursor: null,
      reachedEnd: true,
      repeated: false,
    );
  }
  if (root.intOf('ok', 1) == -100) {
    return const LikedStatusesPage(
      items: [],
      rawCount: 0,
      skipped: 0,
      nextCursor: null,
      reachedEnd: true,
      repeated: false,
    );
  }

  final data = root.obj('data');
  final cards = data?.arr('cards') ?? const [];
  final rawMblogs = <Map<String, dynamic>>[];

  void collect(List<dynamic> list) {
    for (final raw in list) {
      final card = jObj(raw);
      if (card == null) continue;
      final mblog = card.obj('mblog');
      if (mblog != null) rawMblogs.add(mblog);
      final group = card.arr('card_group');
      if (group != null) collect(group);
    }
  }

  collect(cards);

  final items = <Status>[];
  final seen = <String>{};
  var skipped = 0;

  for (final mblog in rawMblogs) {
    if (_isDeletedLikeEntry(mblog)) {
      skipped++;
      continue;
    }
    final status = Status.from(mblog);
    if (status == null || _isEmptyUnavailableStatus(status)) {
      skipped++;
      continue;
    }
    if (!seen.add(status.id)) continue;
    items.add(status.liked ? status : status.copyWith(liked: true));
  }

  final nextPage = data?.obj('cardlistInfo')?.intOf('page', 0) ?? 0;
  final repeated =
      rawMblogs.isNotEmpty &&
      items.isNotEmpty &&
      !items.any((status) => !known.contains(status.id));
  final reachedEnd = rawMblogs.isEmpty || (nextPage > 0 && nextPage <= page);
  final next = nextPage > page ? '$nextPage' : '${page + 1}';

  return LikedStatusesPage(
    items: items,
    rawCount: rawMblogs.length,
    skipped: skipped,
    nextCursor: reachedEnd || repeated ? null : next,
    reachedEnd: reachedEnd,
    repeated: repeated,
  );
}

/// 解析桌面端 `weibo.com/ajax/profile/getLikeList`（赞过的视频瀑布流）的一页响应。
///
/// 响应：`{"ok": 1, "data": {"list": [...], "next_cursor": <num|str>, "is_owner": bool, "attitude_privacy": int}}`。
/// 终止条件：`next_cursor == -1`、空列表、游标不前进，或整页重复。
LikedVideosPage parseLikedVideosPage(
  Map<String, dynamic>? root, {
  String? currentCursor,
  Set<String> known = const {},
}) {
  final data = root?.obj('data');
  final entries = data?.arr('list') ?? const [];
  final isOwner = data?.boolean('is_owner') ?? false;
  final attitudePrivacy = data?.intOf('attitude_privacy', 0) ?? 0;

  final items = <Status>[];
  final seen = <String>{};
  var skipped = 0;

  for (final entry in entries) {
    final o = jObj(entry);
    if (o == null) {
      skipped++;
      continue;
    }
    final inner = o.obj('mblog') ?? o.obj('status') ?? o;
    if (_isDeletedLikeEntry(inner)) {
      skipped++;
      continue;
    }
    final status = Status.from(inner) ?? Status.from(o);
    if (status == null || _isEmptyUnavailableStatus(status)) {
      skipped++;
      continue;
    }
    if (!seen.add(status.id)) continue;
    items.add(status.liked ? status : status.copyWith(liked: true));
  }

  final rawNext = (data?.str('next_cursor') ?? '').trim();
  final cursorEnded =
      rawNext.isEmpty ||
      rawNext == '-1' ||
      (currentCursor != null &&
          currentCursor.isNotEmpty &&
          currentCursor != '0' &&
          rawNext == currentCursor);
  final repeated =
      entries.isNotEmpty &&
      items.isNotEmpty &&
      !items.any((status) => !known.contains(status.id));
  final reachedEnd = entries.isEmpty || cursorEnded;
  final privacyRestricted = !isOwner && entries.isEmpty && attitudePrivacy > 0;

  return LikedVideosPage(
    items: items,
    rawCount: entries.length,
    skipped: skipped,
    nextCursor: reachedEnd || repeated ? null : rawNext,
    reachedEnd: reachedEnd,
    repeated: repeated,
    privacyRestricted: privacyRestricted,
  );
}

/// 解析 m 站 `api/container/getIndex?containerid=231826<uid>_-_mobile_profile_album_-_photo_-_melike`
/// 的一页点赞图片（每张图内嵌完整 `mblog`，`cardlistInfo.since_id` 游标翻页）。
LikedPhotosPage parseMelikePhotosPage(
  Map<String, dynamic>? root, {
  String? currentCursor,
  Set<String> known = const {},
}) {
  final data = root?.obj('data');
  final cardlistInfo = data?.obj('cardlistInfo');
  final total =
      cardlistInfo?.intOf('total', 0) ?? data?.intOf('count', 0) ?? 0;
  final rawPics = <Map<String, dynamic>>[];

  void collectPics(List<dynamic>? list) {
    if (list == null) return;
    for (final raw in list) {
      final o = jObj(raw);
      if (o != null) rawPics.add(o);
    }
  }

  void collectCards(List<dynamic>? cards) {
    if (cards == null) return;
    for (final raw in cards) {
      final card = jObj(raw);
      if (card == null) continue;
      collectPics(card.arr('pics'));
      collectCards(card.arr('card_group'));
    }
  }

  collectCards(data?.arr('cards'));
  collectPics(data?.arr('pics'));

  final photos = <LikedPhoto>[];
  final seen = <String>{};
  for (final pic in rawPics) {
    final parsed = _parseLikedPhoto(pic);
    if (parsed == null) continue;
    if (!seen.add(parsed.pid)) continue;
    photos.add(parsed);
  }

  final rawNext = (cardlistInfo?.str('since_id') ?? '').trim();
  final cursorEnded =
      rawNext.isEmpty ||
      rawNext == '0' ||
      (currentCursor != null &&
          currentCursor.isNotEmpty &&
          rawNext == currentCursor);
  final repeated =
      rawPics.isNotEmpty &&
      photos.isNotEmpty &&
      !photos.any((photo) => !known.contains(photo.pid));
  final reachedEnd = rawPics.isEmpty || photos.isEmpty || cursorEnded;

  return LikedPhotosPage(
    photos: photos,
    rawCount: rawPics.length,
    nextCursor: reachedEnd || repeated ? null : rawNext,
    reachedEnd: reachedEnd,
    repeated: repeated,
    total: total,
  );
}

/// 解析 m 站 `api/container/getSecond?containerid=107803<uid>_-_photolike` 的一页点赞图片。
///
/// 实测：
/// - 正常页返回 `ok: 1, data: { count, cards: [{ card_type: 35, pics: [...] }], cardlistInfo: { page } }`；
/// - 翻过最后一页时返回 `ok: 0, data: { count, pics: [], cardlistInfo: { page: N+1 } }`（无 `cards`）。
/// 所以不能只看 `cardlistInfo.page`，必须以实际条目为空或整页重复作为终止条件。
LikedPhotosPage parseLikedPhotosPage(
  Map<String, dynamic>? root, {
  required int page,
  Set<String> known = const {},
}) {
  final data = root?.obj('data');
  final total = data?.intOf('count', 0) ?? 0;
  final rawPics = <Map<String, dynamic>>[];

  void collectPics(List<dynamic>? list) {
    if (list == null) return;
    for (final raw in list) {
      final o = jObj(raw);
      if (o != null) rawPics.add(o);
    }
  }

  void collectCards(List<dynamic>? cards) {
    if (cards == null) return;
    for (final raw in cards) {
      final card = jObj(raw);
      if (card == null) continue;
      collectPics(card.arr('pics'));
      collectCards(card.arr('card_group'));
    }
  }

  collectCards(data?.arr('cards'));
  collectPics(data?.arr('pics'));

  final photos = <LikedPhoto>[];
  final seen = <String>{};

  for (final pic in rawPics) {
    final parsed = _parseLikedPhoto(pic);
    if (parsed == null) continue;
    if (!seen.add(parsed.pid)) continue;
    photos.add(parsed);
  }

  final nextPage = data?.obj('cardlistInfo')?.intOf('page', 0) ?? 0;
  final repeated =
      rawPics.isNotEmpty &&
      photos.isNotEmpty &&
      !photos.any((photo) => !known.contains(photo.pid));
  final reachedEnd = rawPics.isEmpty || photos.isEmpty;
  final next = nextPage > page ? '$nextPage' : '${page + 1}';

  return LikedPhotosPage(
    photos: photos,
    rawCount: rawPics.length,
    nextCursor: reachedEnd || repeated ? null : next,
    reachedEnd: reachedEnd,
    repeated: repeated,
    total: total,
  );
}

/// 从一组赞过的微博中抽取图片，作为 `107803_-_photolike` 不可用时的兜底数据源。
List<LikedPhoto> extractLikedPhotosFromStatuses(
  Iterable<Status> statuses, {
  Set<String> known = const {},
}) {
  final out = <LikedPhoto>[];
  final seen = Set<String>.from(known);
  for (final status in statuses) {
    final pics = status.pics.isNotEmpty
        ? status.pics
        : (status.retweeted?.pics ?? const <Pic>[]);
    for (final pic in pics) {
      final key = _photoKeyFromUrls(pic.large, pic.thumb);
      if (key.isEmpty || !seen.add(key)) continue;
      out.add(
        LikedPhoto(
          pid: key,
          thumb: _httpsUrl(pic.thumb),
          large: _httpsUrl(pic.large),
          live: pic.live,
          mid: status.id,
          objectId: pic.objectId,
          status: status,
        ),
      );
    }
  }
  return out;
}

/// 从一组赞过的微博中筛出含视频的条目，作为 `getLikeList` 不可用时的兜底。
List<Status> filterVideoStatuses(Iterable<Status> statuses) {
  return [
    for (final status in statuses)
      if (status.video != null || status.retweeted?.video != null) status,
  ];
}

LikedPhoto? _parseLikedPhoto(Map<String, dynamic> o) {
  final rawPid = firstNonEmpty([o.str('pic_id'), o.str('pid')]).trim();
  final rawThumb = firstNonEmpty([
    o.str('pic_middle'),
    o.str('pic_small'),
    o.str('pic'),
    o.str('url'),
    o.str('pic_ori'),
    o.str('pic_big'),
  ]).trim();
  final rawLarge = firstNonEmpty([
    o.str('pic_ori'),
    o.str('pic_mw2000'),
    o.str('pic_big'),
    o.str('pic_middle'),
    o.str('pic_small'),
    o.str('pic'),
    o.str('url'),
  ]).trim();

  final pid = rawPid.isNotEmpty
      ? rawPid
      : _photoKeyFromUrls(rawLarge, rawThumb);
  if (pid.isEmpty) return null;

  final thumb = rawThumb.isNotEmpty
      ? _httpsUrl(rawThumb)
      : 'https://wx1.sinaimg.cn/orj360/$pid.jpg';
  final large = rawLarge.isNotEmpty
      ? _httpsUrl(rawLarge)
      : 'https://wx1.sinaimg.cn/large/$pid.jpg';
  final live = liveVideoUrl(o);

  final mblog = o.obj('mblog');
  final status = mblog == null ? null : Status.from(mblog);
  final mid = firstNonEmpty([
    status?.id ?? '',
    o.str('mid'),
    mblog?.str('idstr') ?? '',
    mblog?.str('mid') ?? '',
    mblog?.str('id') ?? '',
  ]).trim();

  return LikedPhoto(
    pid: pid,
    thumb: thumb,
    large: large,
    live: live,
    mid: mid,
    objectId: o.str('object_id').trim(),
    status: status,
  );
}

String _photoKeyFromUrls(String primary, String fallback) {
  for (final candidate in [primary, fallback]) {
    final trimmed = candidate.trim();
    if (trimmed.isEmpty) continue;
    final clean = trimmed.split('?').first;
    final slash = clean.lastIndexOf('/');
    final file = slash >= 0 ? clean.substring(slash + 1) : clean;
    final dot = file.lastIndexOf('.');
    final base = dot > 0 ? file.substring(0, dot) : file;
    if (base.isNotEmpty) return base;
  }
  return '';
}

String _httpsUrl(String raw) {
  final trimmed = raw.trim();
  if (trimmed.startsWith('//')) return 'https:$trimmed';
  if (trimmed.startsWith('http://')) return 'https://${trimmed.substring(7)}';
  return trimmed;
}

bool _isDeletedLikeEntry(Map<String, dynamic> o) {
  final deleted = o.str('deleted').trim();
  if (deleted == '1' || deleted.toLowerCase() == 'true') return true;
  if (o.boolean('deleted')) return true;
  return false;
}

bool _isEmptyUnavailableStatus(Status status) {
  return status.user == null &&
      status.plainText.trim().isEmpty &&
      status.media.isEmpty &&
      status.retweeted == null;
}

List<dynamic> _likeStatusEntriesOf(Map<String, dynamic>? root) {
  if (root == null) return const [];
  final data = root.obj('data');
  return data?.arr('list') ??
      data?.arr('statuses') ??
      root.arr('data') ??
      root.arr('statuses') ??
      const [];
}
