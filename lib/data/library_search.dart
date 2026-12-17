/// 「我的赞」与「收藏」的本地全量索引缓存模型、增量合并工具与关键词搜索匹配器。
library;

import 'likes_paging.dart';
import 'models.dart';

/// 收藏页搜索时的媒体类型过滤。
enum LibraryMediaFilter {
  all('全部'),
  image('图片'),
  video('视频');

  const LibraryMediaFilter(this.label);

  final String label;
}

/// 持久化在本地的微博/视频列表缓存（支持跨次打开秒开与本地全量搜索）。
class LibraryStatusCache {
  const LibraryStatusCache({
    required this.items,
    this.nextCursor,
    this.repeated = false,
    this.skipped = 0,
    this.updatedAt = 0,
  });

  final List<Status> items;
  final String? nextCursor;
  final bool repeated;
  final int skipped;
  final int updatedAt;

  bool get hasMore => nextCursor != null && nextCursor!.isNotEmpty;
}

/// 持久化在本地的「赞过的图片」缓存（含内嵌 `mblog` 快照，支持按发布人/博文秒搜图片）。
class LibraryPhotoCache {
  const LibraryPhotoCache({
    required this.photos,
    this.nextCursor,
    this.repeated = false,
    this.total = 0,
    this.updatedAt = 0,
  });

  final List<LikedPhoto> photos;
  final String? nextCursor;
  final bool repeated;
  final int total;
  final int updatedAt;

  bool get hasMore => nextCursor != null && nextCursor!.isNotEmpty;
}

/// 将新拉到的头部微博增量合并进已有缓存：
/// - 保留 [fresh] 的最新顺序与最新互动计数；
/// - 拼接 [cached] 中未出现在 [fresh] 里的更早记录，避免刷新第一页把已同步的数百条旧缓存冲掉；
/// - 返回 `overlapped` 表示本次头部是否已与旧缓存衔接上。
({List<Status> items, bool overlapped}) mergeHeadStatuses({
  required List<Status> fresh,
  required List<Status> cached,
}) {
  if (cached.isEmpty) return (items: List<Status>.from(fresh), overlapped: false);
  final freshIds = <String>{};
  final out = <Status>[];
  for (final item in fresh) {
    if (freshIds.add(item.id)) out.add(item);
  }
  var overlapped = false;
  for (final old in cached) {
    if (freshIds.contains(old.id)) {
      overlapped = true;
      continue;
    }
    out.add(old);
  }
  return (items: out, overlapped: overlapped);
}

/// 将新拉到的头部点赞图片增量合并进已有缓存（按 `pid` 去重）。
({List<LikedPhoto> photos, bool overlapped}) mergeHeadPhotos({
  required List<LikedPhoto> fresh,
  required List<LikedPhoto> cached,
}) {
  if (cached.isEmpty) {
    return (photos: List<LikedPhoto>.from(fresh), overlapped: false);
  }
  final freshPids = <String>{};
  final out = <LikedPhoto>[];
  for (final photo in fresh) {
    if (freshPids.add(photo.pid)) out.add(photo);
  }
  var overlapped = false;
  for (final old in cached) {
    if (freshPids.contains(old.pid)) {
      overlapped = true;
      continue;
    }
    out.add(old);
  }
  return (photos: out, overlapped: overlapped);
}

/// 把搜索词按空白拆成多个关键词，去掉开头的 `@`，统一小写（多词采用 AND 匹配）。
List<String> tokenizeLibraryQuery(String raw) {
  final trimmed = raw.trim();
  if (trimmed.isEmpty) return const [];
  final out = <String>[];
  for (final part in trimmed.split(RegExp(r'\s+'))) {
    final token = part.replaceFirst(RegExp(r'^@+'), '').trim().toLowerCase();
    if (token.isNotEmpty) out.add(token);
  }
  return out;
}

/// 判断一条微博（或其转发原博）是否命中搜索词：匹配发布人昵称/备注、正文与视频标题。
bool matchesLibraryStatus(Status status, String query) {
  final tokens = tokenizeLibraryQuery(query);
  if (tokens.isEmpty) return true;
  final haystack = _statusSearchText(status);
  for (final token in tokens) {
    if (!haystack.contains(token)) return false;
  }
  return true;
}

/// 判断一张「赞过的图片」是否命中搜索词（依赖其内嵌的所属微博 `status`）。
bool matchesLibraryPhoto(LikedPhoto photo, String query) {
  final tokens = tokenizeLibraryQuery(query);
  if (tokens.isEmpty) return true;
  final status = photo.status;
  if (status == null) return false;
  final haystack = _statusSearchText(status);
  for (final token in tokens) {
    if (!haystack.contains(token)) return false;
  }
  return true;
}

/// 按媒体类型过滤微博（全部 / 含图片 / 含视频）。
bool matchesMediaFilter(Status status, LibraryMediaFilter filter) {
  return switch (filter) {
    LibraryMediaFilter.all => true,
    LibraryMediaFilter.image =>
      status.pics.isNotEmpty || (status.retweeted?.pics.isNotEmpty ?? false),
    LibraryMediaFilter.video =>
      status.video != null || (status.retweeted?.video != null),
  };
}

String _statusSearchText(Status status) {
  final buf = StringBuffer();
  void append(String? value) {
    if (value == null || value.isEmpty) return;
    buf
      ..write(value.toLowerCase())
      ..write('\n');
  }

  append(status.user?.name);
  append(status.user?.remark);
  append(status.plainText);
  append(status.video?.title);

  final rt = status.retweeted;
  if (rt != null) {
    append(rt.user?.name);
    append(rt.user?.remark);
    append(rt.plainText);
    append(rt.video?.title);
  }
  return buf.toString();
}
