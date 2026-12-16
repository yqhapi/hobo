/// 微博接口的数据模型与卡片解析。
///
/// 一对一翻译自 Kotlin 版 `data/Models.kt`：字段容错规则、推广博过滤、图片/视频/
/// 转发/投票的拆解方式都保持一致，UI 只消费这里的结果。
library;

import 'dart:math' as math;

import 'html_text.dart';
import 'json.dart';
import 'links.dart';
import 'super_topic_id.dart';

enum Membership { none, vip, svip }

/// 微博博主铁粉亲密度档位：铁粉（1）/ 金粉（2）/ 钻粉（3）。
enum FanTier {
  iron('铁粉'),
  gold('金粉'),
  diamond('钻粉');

  const FanTier(this.label);

  final String label;
}

/// 铁粉 / 金粉 / 钻粉头衔标识（来自评论区 `comment_badge` 或 `user.fansIcon`）。
class FanBadge {
  const FanBadge({
    required this.tier,
    this.level = 0,
    this.iconUrl = '',
  });

  final FanTier tier;

  /// 档位内等级（铁粉 1~5、金粉 1~4、钻粉 1~4）；0 表示未细分等级。
  final int level;
  final String iconUrl;

  /// 展示文案：如「铁粉」「铁粉3」「金粉2」「钻粉4」。
  String get label => level > 0 ? '${tier.label}$level' : tier.label;

  Map<String, dynamic> toJson() => {
    'tier': tier.index + 1,
    'level': level,
    if (iconUrl.isNotEmpty) 'icon_url': iconUrl,
  };

  @override
  bool operator ==(Object other) =>
      other is FanBadge && other.tier == tier && other.level == level;

  @override
  int get hashCode => Object.hash(tier, level);
}

final _fanTypeLevelPattern = RegExp(r'^(\d+)_(\d+)$');
final _bigFanUrlPattern = RegExp(r'bigfan(\d+)(?:_(\d+))?', caseSensitive: false);
final _loyalFansUrlPattern = RegExp(r'loyal_fans[_-]?(\d+)', caseSensitive: false);
final _digitsPattern = RegExp(r'(\d+)');

FanTier? _fanTierOf(int code) => switch (code) {
  1 => FanTier.iron,
  2 => FanTier.gold,
  3 => FanTier.diamond,
  _ => null,
};

FanBadge? _parseFanTierAndLevel({
  String typeAndLevel = '',
  String iconUrl = '',
  String name = '',
  int? rawTier,
  int? rawLevel,
}) {
  if (rawTier != null) {
    final tier = _fanTierOf(rawTier);
    if (tier != null) {
      return FanBadge(
        tier: tier,
        level: (rawLevel ?? 0).clamp(0, 20),
        iconUrl: iconUrl,
      );
    }
  }
  final tlMatch = _fanTypeLevelPattern.firstMatch(typeAndLevel.trim());
  if (tlMatch != null) {
    final tier = _fanTierOf(int.tryParse(tlMatch[1]!) ?? 0);
    final level = int.tryParse(tlMatch[2]!) ?? 0;
    if (tier != null) {
      return FanBadge(tier: tier, level: level.clamp(0, 20), iconUrl: iconUrl);
    }
  }
  final urlMatch = _bigFanUrlPattern.firstMatch(iconUrl);
  if (urlMatch != null) {
    final tier = _fanTierOf(int.tryParse(urlMatch[1]!) ?? 0);
    final level = int.tryParse(urlMatch[2] ?? '') ?? 0;
    if (tier != null) {
      return FanBadge(tier: tier, level: level.clamp(0, 20), iconUrl: iconUrl);
    }
  }
  final loyalMatch = _loyalFansUrlPattern.firstMatch(iconUrl);
  if (loyalMatch != null) {
    final tier = _fanTierOf(int.tryParse(loyalMatch[1]!) ?? 1) ?? FanTier.iron;
    return FanBadge(tier: tier, iconUrl: iconUrl);
  }
  final cleanName = name.trim();
  if (cleanName.contains('钻粉')) {
    final level = int.tryParse(_digitsPattern.firstMatch(cleanName)?[1] ?? '') ?? 0;
    return FanBadge(tier: FanTier.diamond, level: level.clamp(0, 20), iconUrl: iconUrl);
  }
  if (cleanName.contains('金粉')) {
    final level = int.tryParse(_digitsPattern.firstMatch(cleanName)?[1] ?? '') ?? 0;
    return FanBadge(tier: FanTier.gold, level: level.clamp(0, 20), iconUrl: iconUrl);
  }
  if (cleanName.contains('铁粉') || cleanName.toLowerCase() == 'loyal_fans') {
    final level = int.tryParse(_digitsPattern.firstMatch(cleanName)?[1] ?? '') ?? 0;
    return FanBadge(tier: FanTier.iron, level: level.clamp(0, 20), iconUrl: iconUrl);
  }
  return null;
}

/// 解析 `user.fansIcon`（桌面端 `buildComments` 等接口下发）：
/// 未点亮（`lighting == false`）的粉丝牌不是有效铁粉，必须忽略。
FanBadge? parseFanBadgeFromIcon(Map<String, dynamic>? icon) {
  if (icon == null) return null;
  // 本地缓存序列化形态 `{tier, level, icon_url}`。
  if (icon.has('tier')) {
    return _parseFanTierAndLevel(
      rawTier: icon.intOf('tier'),
      rawLevel: icon.intOf('level'),
      iconUrl: icon.str('icon_url'),
    );
  }
  if (icon.has('lighting') && !icon.boolean('lighting')) return null;
  final name = icon.str('name').trim();
  final iconUrl = firstNonEmpty([icon.str('icon_url'), icon.str('pic_url')]);
  final typeAndLevel = icon.str('type_and_level');
  final isLit = icon.boolean('lighting');
  if (!isLit && name.isEmpty && typeAndLevel.isEmpty) return null;
  return _parseFanTierAndLevel(
    typeAndLevel: typeAndLevel,
    iconUrl: iconUrl,
    name: name,
  );
}

/// 解析评论对象里的 `comment_badge[]`（移动端 `hotflow` / `hotFlowChild` 下发）。
FanBadge? parseFanBadgeFromCommentBadges(List<dynamic>? badges) {
  if (badges == null || badges.isEmpty) return null;
  for (final raw in badges) {
    final o = jObj(raw);
    if (o == null) continue;
    final name = o.str('name').trim();
    final picUrl = firstNonEmpty([o.str('pic_url'), o.str('icon_url')]);
    final typeAndLevel = o.str('type_and_level');
    final ext = o.obj('actionlog')?.str('ext') ?? '';
    final isFans =
        name.toLowerCase() == 'loyal_fans' ||
        name.contains('铁粉') ||
        name.contains('金粉') ||
        name.contains('钻粉') ||
        picUrl.toLowerCase().contains('bigfan') ||
        picUrl.toLowerCase().contains('loyal_fans') ||
        ext.contains('status:fans') ||
        _fanTypeLevelPattern.hasMatch(typeAndLevel.trim());
    if (!isFans) continue;
    final parsed = _parseFanTierAndLevel(
      typeAndLevel: typeAndLevel,
      iconUrl: picUrl,
      name: name,
    );
    if (parsed != null) return parsed;
  }
  return null;
}

/// 主页上的两种关系列表：关注了谁、谁在关注。
enum RelationKind { following, followers }

class User {
  const User({
    required this.id,
    required this.name,
    this.remark = '',
    this.avatar = '',
    this.verified = false,
    this.following = false,
    this.description = '',
    this.verifiedReason = '',
    this.followers = 0,
    this.friends = 0,
    this.statuses = 0,
    this.covers = const [],
    this.specialFollow = false,
    this.mbtype = 0,
    this.mbrank = 0,
    this.svip = false,
    this.fanBadge,
  });

  final String id;
  final String name;
  final String remark;
  final String avatar;
  final bool verified;
  final bool following;
  final String description;

  /// 认证说明（「微博2022最具影响力互联网科技大V」这种），只有黄 V / 蓝 V 才有。
  final String verifiedReason;
  final int followers;
  final int friends;
  final int statuses;

  /// 主页封面原图；官方号常配好几张轮播，接口里用 `;` 拼在一起。
  final List<String> covers;

  /// 当前登录者是否把这个用户设成了「特别关注」。
  final bool specialFollow;
  final int mbtype;
  final int mbrank;
  final bool svip;

  /// 博主视角下的铁粉 / 金粉 / 钻粉头衔标识（如 `user.fansIcon`）。
  final FanBadge? fanBadge;

  Membership get membership {
    if (mbtype <= 2 || mbrank <= 0) return Membership.none;
    return svip ? Membership.svip : Membership.vip;
  }

  User copyWith({
    String? name,
    String? remark,
    String? avatar,
    bool? verified,
    bool? following,
    String? description,
    String? verifiedReason,
    int? followers,
    int? friends,
    int? statuses,
    List<String>? covers,
    bool? specialFollow,
    FanBadge? fanBadge,
  }) {
    return User(
      id: id,
      name: name ?? this.name,
      remark: remark ?? this.remark,
      avatar: avatar ?? this.avatar,
      verified: verified ?? this.verified,
      following: following ?? this.following,
      description: description ?? this.description,
      verifiedReason: verifiedReason ?? this.verifiedReason,
      followers: followers ?? this.followers,
      friends: friends ?? this.friends,
      statuses: statuses ?? this.statuses,
      covers: covers ?? this.covers,
      specialFollow: specialFollow ?? this.specialFollow,
      mbtype: mbtype,
      mbrank: mbrank,
      svip: svip,
      fanBadge: fanBadge ?? this.fanBadge,
    );
  }

  Map<String, dynamic> toJson() => {
    'id': id,
    'screen_name': name,
    if (remark.isNotEmpty) 'remark': remark,
    'avatar_large': avatar,
    'verified': verified,
    'following': following,
    'description': description,
    'verified_reason': verifiedReason,
    'followers_count': followers,
    'follow_count': friends,
    'statuses_count': statuses,
    'special_follow': specialFollow,
    'mbtype': mbtype,
    'mbrank': mbrank,
    'svip': svip ? 1 : 0,
    if (fanBadge != null) 'fansIcon': fanBadge!.toJson(),
  };

  static User? from(Map<String, dynamic>? o) {
    if (o == null) return null;
    final id = firstNonEmpty([o.str('idstr'), o.str('id')]);
    if (id.isEmpty) return null;
    return User(
      id: id,
      name: o.str('screen_name'),
      remark: o.str('remark'),
      avatar: firstNonEmpty([
        o.str('avatar_hd'),
        o.str('avatar_large'),
        o.str('profile_image_url'),
        o.str('avatar'),
      ]),
      verified: o.boolean('verified'),
      following: o.boolean('following'),
      description: o.str('description'),
      verifiedReason: o.str('verified_reason'),
      followers: o.count('followers_count', o.count('followers_count_str')),
      friends: o.intOf(
        'follow_count',
        o.intOf('friends_count', o.count('friends_count_str')),
      ),
      statuses: o.count('statuses_count'),
      covers: coverUrls(o.str('cover_image_phone')),
      specialFollow: o.boolean('special_follow'),
      mbtype: o.intOf('mbtype'),
      mbrank: o.intOf('mbrank'),
      svip: o.intOf('svip') > 0,
      fanBadge: parseFanBadgeFromIcon(o.obj('fansIcon') ?? o.obj('fans_icon')),
    );
  }
}

String firstNonEmpty(List<String> values) {
  for (final value in values) {
    if (value.isNotEmpty) return value;
  }
  return '';
}

/// 追加去重：评论按页翻的时候，热门页之间本来就会重叠，按时间翻的列表还会
/// 被新评论往下挤，同一个 id 会重复出现。返回真正新增了几条。
int appendUnique<T>(List<T> target, Iterable<T> incoming, String Function(T) keyOf) {
  final seen = target.map(keyOf).toSet();
  var added = 0;
  for (final item in incoming) {
    if (!seen.add(keyOf(item))) continue;
    target.add(item);
    added++;
  }
  return added;
}

/// 评论按发布时间从新到旧排序；同一秒的保持原有先后（稳定排序）。
///
/// 「按时间」看评论走的是页码翻页：翻页期间新评论会把旧评论往后挤，后一页里
/// 会混进比上一页更新的评论，单靠「去重再追加」会把它们排到列表末尾。
/// 每次合并完都按时间重排整张表，页码漂移也不会让顺序出错。
List<Comment> sortCommentsByTime(Iterable<Comment> comments) {
  final list = comments.toList();
  final order = List<int>.generate(list.length, (i) => i);
  order.sort((a, b) {
    final ta = weiboTimeMillis(list[a].createdAt);
    final tb = weiboTimeMillis(list[b].createdAt);
    if (ta != null && tb != null) {
      final byTime = tb.compareTo(ta);
      if (byTime != 0) return byTime;
    } else if (ta != null) {
      return -1;
    } else if (tb != null) {
      return 1;
    }
    return a.compareTo(b);
  });
  return [for (final i in order) list[i]];
}

final _coverCrop = RegExp(r'^(https?://[^/]+)/crop\.[^/]+/(.+)$');

/// `cover_image_phone` 给的是 640 方图的裁剪地址，拆开后把裁剪段换成 `large` 拿原图。
List<String> coverUrls(String raw) {
  if (raw.trim().isEmpty) return const [];
  final out = <String>[];
  for (final part in raw.split(';')) {
    final url = part.trim();
    if (!url.startsWith('http')) continue;
    final replaced = url.replaceFirstMapped(
      _coverCrop,
      (m) => '${m[1]}/large/${m[2]}',
    );
    if (!out.contains(replaced)) out.add(replaced);
  }
  return out;
}

class Pic {
  const Pic({
    required this.thumb,
    required this.large,
    this.width = 0,
    this.height = 0,
    this.live = '',
    this.heroTag = '',
  });

  final String thumb;
  final String large;
  final int width;
  final int height;

  /// 实况图（`type=livephoto`）附带的短视频；静图、GIF 都是空串。
  final String live;

  /// 可选的上下文 Hero tag，确保同一张图出现在多张卡片、转发块、评论或相册时互不冲突。
  final String heroTag;

  bool get isLive => live.isNotEmpty;

  Pic withHeroTag(String tag) => Pic(
    thumb: thumb,
    large: large,
    width: width,
    height: height,
    live: live,
    heroTag: tag,
  );
}

/// 实况视频地址：m.weibo.cn 放在 videoSrc，weibo.com 的 pic_infos 放在 video。
/// GIF 也会带 video 字段（mp4），必须按 type=gif 排除，别把 GIF 误判成实况图。
String liveVideoUrl(Map<String, dynamic> pic) {
  final type = pic.str('type').toLowerCase();
  if (type == 'gif') return '';
  final raw = firstNonEmpty([
    pic.str('videoSrc'),
    pic.str('video'),
    pic.str('video_hd'),
  ]);
  if (raw.isEmpty) return '';
  if (type == 'livephoto' ||
      type == 'live_photo' ||
      raw.contains('livephoto')) {
    return livePlayUrl(raw);
  }
  return '';
}

/// 裸 mov 直接请求 403，要先走 video.weibo.com 的播放页拿签名地址。已签名的原样返回。
String livePlayUrl(String raw) {
  final trimmed = raw.trim();
  if (trimmed.isEmpty) return '';
  final absolute = trimmed.startsWith('//') ? 'https:$trimmed' : trimmed;
  if (absolute.contains('livephoto=') ||
      absolute.contains('Expires=') ||
      absolute.contains('ssig=')) {
    return absolute;
  }
  final path = absolute.split('?').first.toLowerCase();
  if (!absolute.contains('sinaimg.cn') || !path.endsWith('.mov')) {
    return absolute;
  }
  return 'https://video.weibo.com/media/play?livephoto=${Uri.encodeComponent(absolute)}';
}

/// 一条微博 / 一条评论的配图。
///
/// 微博在不同接口里给图的字段不一样，按可信度依次尝试：
///
/// 1. `pics[]` —— 正文与部分评论用的数组。**注意**：评论里的 `pics` 有时只放一条
///    视频占位（`url` 是 `https://ss1.sinaimg.cn/orj360/&690`，请求 404），
///    真正的图在 `pic` 里，所以这里要跳过占位项，不能见到 `pics` 就返回；
/// 2. `pic` —— 单张图评论（`m.weibo.cn/comments/hotflow` 的图片评论就是这个结构）；
/// 3. `pic_ids` + `pic_infos` —— weibo.com 那套，`pic_infos` 缺项时按 id 拼地址兜底。
///
/// 去重按**图片文件名**而不是完整 URL：同一张图会以不同尺寸目录
/// （`mw2000` / `large` / `orj360`）和不同 CDN 域名（`wx1` / `wx2` / `wx3` / `ss1`）
/// 各给一次，按 URL 比会把同一张图当成两张，界面上就重复了。
List<Pic> picsOf(Map<String, dynamic> o) {
  final out = <Pic>[];
  final seen = <String>{};

  void add(Pic? pic) {
    if (pic == null) return;
    final key = _picKey(pic.large.isNotEmpty ? pic.large : pic.thumb);
    if (key.isEmpty || !seen.add(key)) return;
    out.add(pic);
  }

  final arr = o.arr('pics');
  if (arr != null) {
    for (final item in arr) {
      final map = jObj(item);
      if (map == null || _isPlaceholderPic(map)) continue;
      add(_picOf(map));
    }
  }

  add(_picOf(o.obj('pic')));

  final ids = o.arr('pic_ids');
  if (ids != null) {
    final infos = o.obj('pic_infos');
    for (final item in ids) {
      final id = jStr(item);
      if (id.isEmpty) continue;
      final parsed = _picOf(infos?.obj(id));
      if (parsed != null) {
        add(parsed);
      } else {
        add(
          Pic(
            thumb: 'https://wx1.sinaimg.cn/orj360/$id.jpg',
            large: 'https://wx1.sinaimg.cn/large/$id.jpg',
          ),
        );
      }
    }
  }
  return out;
}

/// 去重用的键：图片文件名（`0092j2IYgy1ij7ljfblb3j30j60tr7e4.jpg`）。
/// 域名与尺寸目录都不参与比较 —— 它们只是同一张图的不同取法。
String _picKey(String url) {
  if (url.isEmpty) return '';
  final path = Uri.tryParse(url)?.path ?? url;
  return path.split('/').last;
}

/// 视频 / 实况占位：`url` 里没有真实文件名，只有 `&690` 这类占位串，请求必 404。
/// 这类条目交给视频播放器，不该进图片网格。
bool _isPlaceholderPic(Map<String, dynamic> p) {
  final url = firstNonEmpty([
    p.str('url'),
    p.obj('large')?.str('url') ?? '',
    p.obj('largest')?.str('url') ?? '',
    p.obj('original')?.str('url') ?? '',
  ]);
  if (url.isEmpty) return true;
  final path = Uri.tryParse(url)?.path ?? url;
  final name = path.split('/').last;
  // 正常图片名形如 `0092j2IYgy1ij7ljfblb3j30j60tr7e4.jpg`；
  // 占位项是 `&690`，没有扩展名也没有 id。
  return !name.contains('.') || name.startsWith('&');
}

Pic? _picOf(Map<String, dynamic>? p) {
  if (p == null) return null;
  final large = p.obj('large') ?? p.obj('largest') ?? p.obj('original');
  final thumbObj = p.obj('bmiddle') ?? p.obj('thumbnail');
  final url = firstNonEmpty([
    p.str('url'),
    thumbObj?.str('url') ?? '',
    large?.str('url') ?? '',
  ]);
  if (url.isEmpty && large == null) return null;
  final geo = large?.obj('geo') ?? p.obj('geo');
  return Pic(
    thumb: firstNonEmpty([url, large?.str('url') ?? '']),
    large: firstNonEmpty([large?.str('url') ?? '', url]),
    width: geo?.intOf('width') ?? large?.intOf('width') ?? p.intOf('width'),
    height: geo?.intOf('height') ?? large?.intOf('height') ?? p.intOf('height'),
    live: liveVideoUrl(p),
  );
}

/// 微博/新浪系媒体域名：Android 端禁用明文流量（`usesCleartextTraffic="false"`），
/// 桌面端接口（如分组流 `weibo.com/ajax/feed/groupstimeline`）下发的视频直链与部分封面图
/// 仍带 `http://`，统一升级为 `https://` 才能被原生播放器与下载链路正常加载。
const _httpsUpgradeHosts = <String>[
  'weibocdn.com',
  'sinaimg.cn',
  'weibo.com',
  'weibo.cn',
  'miaopai.com',
];

/// 归一化媒体地址：补全协议相对地址 `//...`，并把微博/新浪系 CDN 的 `http://` 升为 `https://`。
String normalizeMediaUrl(String raw) {
  final trimmed = raw.trim();
  if (trimmed.isEmpty) return '';
  if (trimmed.startsWith('//')) return 'https:$trimmed';
  if (!trimmed.toLowerCase().startsWith('http://')) return trimmed;
  final uri = Uri.tryParse(trimmed);
  final host = uri?.host.toLowerCase() ?? '';
  if (_httpsUpgradeHosts.any((h) => host == h || host.endsWith('.$h'))) {
    return 'https://${trimmed.substring(7)}';
  }
  return trimmed;
}

/// 读取带 `Expires=<unix秒>` 签名参数的过期时间戳；没有或格式不合法返回 null。
int? mediaUrlExpiresAt(String url) {
  final uri = Uri.tryParse(url.trim());
  if (uri == null) return null;
  for (final entry in uri.queryParameters.entries) {
    if (entry.key.toLowerCase() == 'expires') {
      final value = int.tryParse(entry.value.trim());
      if (value != null && value > 0) return value;
    }
  }
  return null;
}

/// 判断带 `Expires` 签名的媒体地址是否已经过期（提前 10 秒视为临期失效）。
bool isMediaUrlExpired(String url, {DateTime? now}) {
  final expires = mediaUrlExpiresAt(url);
  if (expires == null) return false;
  final currentSec = (now ?? DateTime.now()).millisecondsSinceEpoch ~/ 1000;
  return expires <= currentSec + 10;
}

/// 视频的一档清晰度。微博的 `media_info` 与 `playback_list` 里同一段视频会给出
/// 好几条地址，这里统一成「标签 + 直链 + 分辨率」。
class VideoQuality {
  const VideoQuality({
    required this.label,
    required this.url,
    this.width = 0,
    this.height = 0,
    this.size = 0,
  });

  final String label;
  final String url;
  final int width;
  final int height;
  final int size;

  /// 选择器里的副标题：`1280×720 · 12.3 MB`。
  String get detail => [
    if (width > 0 && height > 0) '$width×$height',
    if (size > 0) '${(size / (1024 * 1024)).toStringAsFixed(1)} MB',
  ].join(' · ');
}

class VideoInfo {
  const VideoInfo({
    required this.title,
    required this.cover,
    required this.url,
    this.qualities = const [],
    this.statusId = '',
    this.duration = Duration.zero,
    this.index = 0,
  });

  final String title;
  final String cover;
  final String url;

  /// 可选清晰度，从高到低；[url] 是默认那一档。只有一档时播放页不显示切换。
  final List<VideoQuality> qualities;

  /// 所属微博 id：直链签名过期或播放失败时，播放页可据此回源重拉新鲜地址。
  final String statusId;

  /// 视频时长。接口直接给了秒数，拿不到时是 [Duration.zero]。
  final Duration duration;

  /// 在本条微博的视频序列里的位置（0 起）。
  ///
  /// 一条微博可能有多个视频（`mix_media_info` / 多视频微博），回源重拉时用它
  /// 对齐「刚才看的还是同一个视频」，而不是永远回到第一个。
  final int index;

  VideoInfo withIndex(int value) => VideoInfo(
    title: title,
    cover: cover,
    url: url,
    qualities: qualities,
    statusId: statusId,
    duration: duration,
    index: value,
  );

  /// [url] 对应的那一档；对不上时退回第一档。
  VideoQuality? get current {
    for (final quality in qualities) {
      if (quality.url == url) return quality;
    }
    return qualities.isEmpty ? null : qualities.first;
  }

  /// `00:23` 形式的时长文案；没有时长信息时为空串（卡片上就不画角标）。
  String get durationLabel {
    final seconds = duration.inSeconds;
    if (seconds <= 0) return '';
    final m = (seconds ~/ 60).toString().padLeft(2, '0');
    final s = (seconds % 60).toString().padLeft(2, '0');
    return '$m:$s';
  }
}

/// 一条微博里按接口顺序排列的单个媒体（图片或视频）。
///
/// 微博的「多视频 / 图文混排」微博不再走 `pics` + `page_info` 那套老字段，而是给一个
/// 有序的媒体序列：`mix_media_info.items[]`，落魄的访客态接口则把它们塞进 `pics[]`
/// 并用 `type=video` + `videoSrc` 标记。两个形态解析后都归一成这个类型，
/// 卡片的排版顺序与缓存的往返都以它为准。
class StatusMedia {
  const StatusMedia.pic(Pic this.pic) : video = null;
  const StatusMedia.video(VideoInfo this.video) : pic = null;

  final Pic? pic;
  final VideoInfo? video;

  bool get isVideo => video != null;
}

class BigPicInfo {
  const BigPicInfo({required this.url, this.scheme = ''});

  final String url;
  final String scheme;
}

class VoteOption {
  const VoteOption({
    required this.id,
    required this.title,
    this.pic = '',
    this.partNum = '',
    this.partRatio = 0,
    this.selected = false,
  });

  final String id;
  final String title;
  final String pic;
  final String partNum;
  final double partRatio;
  final bool selected;

  /// 保留一位小数，整数比例不带 `.0`。
  String get ratioLabel {
    final tenths = (partRatio * 10).round();
    return tenths % 10 == 0
        ? '${tenths ~/ 10}%'
        : '${tenths ~/ 10}.${tenths % 10}%';
  }
}

class VoteInfo {
  const VoteInfo({
    required this.id,
    required this.title,
    this.sk = '',
    this.status = 1,
    this.isMultiSelect = false,
    this.maxSelect = 1,
    this.endTimeStr = '',
    this.partNum = 0,
    this.parted = false,
    this.options = const [],
    this.author,
  });

  final String id;
  final String title;
  final String sk;
  final int status;
  final bool isMultiSelect;
  final int maxSelect;
  final String endTimeStr;
  final int partNum;
  final bool parted;
  final List<VoteOption> options;
  final User? author;

  bool get isExpired => status == 0;

  /// 接口的截止文案自带「截止时间」前缀；其它形式原样展示。
  String get deadlineLabel {
    final text = endTimeStr.trim();
    if (text.startsWith('截止时间')) {
      return '${text.substring('截止时间'.length).trim()} 截止';
    }
    return text;
  }

  bool get hasVoted => parted || options.any((o) => o.selected);
}

String? extractVoteId(String? text) {
  if (text == null || text.trim().isEmpty) return null;
  final byQuery = RegExp(r'vote_id=([0-9a-zA-Z_\-]+)').firstMatch(text);
  if (byQuery != null) return byQuery[1];
  final byPage = RegExp(r'231716([0-9a-zA-Z_\-]+)').firstMatch(text);
  if (byPage != null) return byPage[1];
  return null;
}

String? extractVoteIdFromUrlStruct(List<dynamic>? arr) {
  if (arr == null) return null;
  for (final item in arr) {
    final o = jObj(item);
    if (o == null) continue;
    for (final field in const [
      'ori_url',
      'long_url',
      'h5_target_url',
      'page_id',
    ]) {
      final id = extractVoteId(o.str(field));
      if (id != null) return id;
    }
  }
  return null;
}

VoteInfo parseVoteInfoJson(
  String voteId,
  String sk,
  Map<String, dynamic> vi, {
  User? fallbackAuthor,
}) {
  User? author = fallbackAuthor;
  final authorObj = vi.obj('launch_userinfo');
  if (authorObj != null) {
    author = User(
      id: authorObj.str('uid'),
      name: authorObj.str('name'),
      avatar: firstNonEmpty([
        authorObj.str('avatar_large'),
        authorObj.str('avatar'),
      ]),
      svip:
          authorObj.str('logo').contains('gold') ||
          authorObj.str('logo').contains('vip'),
    );
  }

  final options = <VoteOption>[];
  final optArr = vi.arr('option_list') ?? vi.arr('vote_list');
  if (optArr != null) {
    for (final item in optArr) {
      final opt = jObj(item);
      if (opt == null) continue;
      final ratio = opt.dbl('part_ratio') ?? 0;
      final normalized = ratio >= 0 && ratio <= 1 ? ratio * 100 : ratio;
      options.add(
        VoteOption(
          id: opt.str('id'),
          title: firstNonEmpty([opt.str('title'), opt.str('content')]),
          pic: opt.str('pic'),
          partNum: opt.str('part_num'),
          partRatio: normalized,
          selected: opt.intOf('selected') > 0,
        ),
      );
    }
  }

  final limited = vi.intOf('limited', vi.intOf('maximum', 1));
  return VoteInfo(
    id: firstNonEmpty([vi.str('id'), voteId]),
    title: firstNonEmpty([vi.str('title'), vi.str('content')]),
    sk: sk,
    status: vi.intOf('status', vi.intOf('state', 1)),
    isMultiSelect: limited > 1 || vi.intOf('is_multi_select') > 0,
    maxSelect: limited,
    endTimeStr: firstNonEmpty([vi.str('end_time_str'), vi.str('show_str')]),
    partNum: vi.intOf('part_num', vi.intOf('part_info')),
    parted: vi.intOf('parted') > 0,
    options: options,
    author: author,
  );
}

/// 微博发布/可见范围：0 公开、1 仅自己、2 密友、3 指定分组、6 仅好友、10 仅粉丝。
class StatusVisibility {
  const StatusVisibility({
    required this.type,
    required this.label,
    this.listId = '',
  });

  final int type;
  final String label;
  final String listId;

  bool get isPublic => type == 0;
}

bool _isVisibilityTitle(String title) {
  return title == '公开' ||
      title == '好友圈' ||
      title == '私密' ||
      title.contains('可见') ||
      title.contains('好友') ||
      title.contains('自己') ||
      title.contains('粉丝') ||
      title.contains('密友') ||
      title.contains('分组');
}

String defaultVisibilityLabel(int type, [String hint = '']) {
  const defaults = {
    0: '公开',
    1: '仅自己可见',
    2: '密友可见',
    3: '指定分组可见',
    6: '仅好友可见',
    10: '仅粉丝可见',
  };
  if (type == 0) return '公开';
  final value = defaults[type] ?? '部分可见';
  return hint.isEmpty ? value : hint;
}

StatusVisibility? parseStatusVisibility(Map<String, dynamic> o) {
  final visObj = o.obj('visible');
  final rawTitle = (o.obj('title')?.str('text') ?? '').trim();
  final visibilityTitle =
      rawTitle.isNotEmpty && _isVisibilityTitle(rawTitle) ? rawTitle : '';

  if (visObj == null) {
    if (visibilityTitle.isEmpty) return null;
    return switch (visibilityTitle) {
      '公开' => const StatusVisibility(type: 0, label: '公开'),
      '仅自己可见' || '私密' => const StatusVisibility(type: 1, label: '仅自己可见'),
      '仅好友可见' || '好友圈' => StatusVisibility(
        type: 6,
        label: visibilityTitle,
      ),
      _ => StatusVisibility(type: -1, label: visibilityTitle),
    };
  }

  final type = visObj.intOf('type');
  final rawListId = firstNonEmpty([
    visObj.str('list_idstr'),
    visObj.str('list_id'),
  ]);
  final listId = rawListId.isNotEmpty && rawListId != '0' ? rawListId : '';
  return StatusVisibility(
    type: type,
    label: defaultVisibilityLabel(type, visibilityTitle),
    listId: listId,
  );
}

class Status {
  const Status({
    required this.id,
    required this.mid,
    required this.textHtml,
    required this.createdAt,
    required this.source,
    this.user,
    this.media = const [],
    this.bigPic,
    this.retweeted,
    this.reposts = 0,
    this.comments = 0,
    this.attitudes = 0,
    this.liked = false,
    this.favorited = false,
    this.region = '',
    this.editCount = 0,
    this.edited = false,
    this.isVote = false,
    this.voteId,
    this.visibility,
  });

  final String id;
  final String mid;
  final String textHtml;
  final String createdAt;
  final String source;
  final User? user;

  /// 按接口顺序排列的媒体序列：图片与视频混在一起，多视频微博就是多条视频。
  final List<StatusMedia> media;
  final BigPicInfo? bigPic;
  final Status? retweeted;
  final int reposts;
  final int comments;
  final int attitudes;
  final bool liked;
  final bool favorited;
  final String region;
  final int editCount;
  final bool edited;
  final bool isVote;
  final String? voteId;
  final StatusVisibility? visibility;

  /// 本条微博的全部配图（不含视频封面），顺序与接口一致。
  List<Pic> get pics => [
    for (final item in media)
      if (item.pic != null) item.pic!,
  ];

  /// 本条微博的全部视频，顺序与接口一致。多视频微博里就是全部那几个。
  List<VideoInfo> get videos => [
    for (final item in media)
      if (item.video != null) item.video!,
  ];

  /// 第一个视频；老的调用点（封面、筛选、分享）都只关心「有没有视频」。
  VideoInfo? get video => videos.isEmpty ? null : videos.first;

  bool get hasVideo => media.any((item) => item.isVideo);

  /// 取第 [index] 个视频：按 [VideoInfo.index] 对齐，对不上时按位置退让。
  VideoInfo? videoAt(int index) {
    final all = videos;
    if (all.isEmpty) return null;
    for (final item in all) {
      if (item.index == index) return item;
    }
    return index >= 0 && index < all.length ? all[index] : all.first;
  }

  /// 是否被编辑过：接口有时只给 `edit_at` / `edited` / `is_edit` 而不带 `edit_count`。
  bool get isEdited => editCount > 0 || edited;

  String get plainText => stripHtml(textHtml);

  Status copyWith({
    bool? liked,
    bool? favorited,
    int? attitudes,
    int? comments,
    int? reposts,
    User? user,
  }) {
    return Status(
      id: id,
      mid: mid,
      textHtml: textHtml,
      createdAt: createdAt,
      source: source,
      user: user ?? this.user,
      media: media,
      bigPic: bigPic,
      retweeted: retweeted,
      reposts: reposts ?? this.reposts,
      comments: comments ?? this.comments,
      attitudes: attitudes ?? this.attitudes,
      liked: liked ?? this.liked,
      favorited: favorited ?? this.favorited,
      region: region,
      editCount: editCount,
      edited: edited,
      isVote: isVote,
      voteId: voteId,
      visibility: visibility,
    );
  }

  Map<String, dynamic> toJson() {
    final pageInfo = <String, dynamic>{
      if (video != null) ...{
        'type': 'video',
        'page_title': video!.title,
        'page_pic': {'url': video!.cover},
        'media_info': {'stream_url_hd': video!.url},
      } else if (bigPic != null) ...{
        'type': 'bigPic',
        'page_pic': {'url': bigPic!.url, 'scheme': bigPic!.scheme},
      },
    };
    return {
      'id': id,
      'mid': mid,
      'text': textHtml,
      'created_at': createdAt,
      'source': source,
      'user': user?.toJson(),
      'pics': [
        for (final pic in pics)
          {
            'url': pic.thumb,
            'large': {'url': pic.large},
            'width': pic.width,
            'height': pic.height,
            if (pic.live.isNotEmpty) 'videoSrc': pic.live,
            if (pic.live.isNotEmpty) 'type': 'livephoto',
          },
      ],
      if (pageInfo.isNotEmpty) 'page_info': pageInfo,
      if (media.isNotEmpty) 'hobo_media': [for (final item in media) _mediaToJson(item)],
      if (retweeted != null) 'retweeted_status': retweeted!.toJson(),
      'reposts_count': reposts,
      'comments_count': comments,
      'attitudes_count': attitudes,
      'liked': liked,
      'favorited': favorited,
      'region_name': region,
      'edit_count': editCount,
      if (isEdited) 'edited': true,
      'is_vote': isVote ? 1 : 0,
      'vote_id': voteId,
    };
  }

  static Status? from(Map<String, dynamic>? o) => _parseStatus(o, 0);
}

Status? _parseStatus(Map<String, dynamic>? o, int depth) {
  if (o == null) return null;
  final id = firstNonEmpty([o.str('idstr'), o.str('id')]);
  if (id.isEmpty) return null;
  final pics = picsOf(o);
  final page = o.obj('page_info');

  final pageVideo = _pageVideo(
    page,
    id,
    coverFallback: pics.isNotEmpty ? pics.first.thumb : '',
    allowLinkPage: pics.isEmpty,
  );

  // 缓存优先：`hobo_media` 是我们自己写的有序媒体，带了清晰度与视频序号，
  // 比从微博原始字段重新推断更准（也就不会把多视频微博还原成一个）。
  final media =
      _mediaFromCache(o) ??
      _buildMedia(o: o, id: id, pics: pics, pageVideo: pageVideo);

  BigPicInfo? bigPic;
  if (page != null &&
      (page.str('type') == 'bigPic' || page.str('object_type') == 'bigPic')) {
    final pagePic = page.obj('page_pic');
    final picUrl = _pagePicUrl(page);
    if (picUrl.isNotEmpty) {
      bigPic = BigPicInfo(
        url: picUrl,
        scheme: firstNonEmpty([
          pagePic?.str('scheme') ?? '',
          page.str('page_url'),
        ]),
      );
    }
  }

  final retweeted = depth < 2
      ? _parseStatus(o.obj('retweeted_status'), depth + 1)
      : null;

  String? voteId;
  if (page != null) {
    final cardInfo = page.obj('card_info');
    final voteObj = cardInfo?.obj('vote_object');
    final rawId = voteObj?.str('id') ?? '';
    voteId = rawId.isEmpty ? null : rawId;
    voteId ??= extractVoteId(page.str('page_url'));
  }
  voteId ??= extractVoteIdFromUrlStruct(o.arr('url_struct'));
  voteId ??= extractVoteId(o.str('text'));

  final isVote =
      o.intOf('is_vote') == 1 ||
      page?.str('object_type') == 'hudongvote' ||
      page?.str('type') == '23' ||
      voteId != null;

  final editCount = o.intOf('edit_count', o.intOf('editCount'));
  final editAt = firstNonEmpty([o.str('edit_at'), o.str('editAt')]).trim();
  final edited =
      editCount > 0 ||
      editAt.isNotEmpty ||
      o.boolean('edited') ||
      o.boolean('is_edit') ||
      o.boolean('isEdit');

  return Status(
    id: id,
    mid: firstNonEmpty([o.str('mid'), id]),
    textHtml: o.str('text'),
    createdAt: normalizeWeiboTime(o.str('created_at')),
    source: stripHtml(o.str('source')),
    user: User.from(o.obj('user')),
    media: media,
    bigPic: bigPic,
    retweeted: retweeted,
    reposts: o.intOf('reposts_count'),
    comments: o.intOf('comments_count'),
    attitudes: o.intOf('attitudes_count'),
    liked: o.boolean('liked') || o.intOf('attitudes_status') == 1,
    favorited: o.boolean('favorited'),
    region: o.str('region_name'),
    editCount: editCount,
    edited: edited,
    isVote: isVote,
    voteId: voteId,
    visibility: parseStatusVisibility(o),
  );
}

bool _hasDirectVideoFields(Map<String, dynamic>? page) {
  if (page == null) return false;
  final media = page.obj('media_info');
  if (media != null) {
    if (media.arr('playback_list')?.isNotEmpty ?? false) return true;
    for (final key in const [
      'stream_url_hd',
      'stream_url',
      'mp4_720p_mp4',
      'mp4_hd_url',
      'mp4_sd_url',
      'mp4_1080p_mp4',
    ]) {
      if (media.str(key).trim().isNotEmpty) return true;
    }
  }
  final urls = page.obj('urls');
  if (urls != null) {
    for (final key in const [
      'mp4_1080p_mp4',
      'mp4_720p_mp4',
      'mp4_hd_mp4',
      'mp4_ld_mp4',
      'hevc_mp4_hd',
      'stream_url_hd',
      'stream_url',
    ]) {
      if (urls.str(key).trim().isNotEmpty) return true;
    }
  }
  return false;
}

/// 把 `page_info`（单视频卡片）解析成视频。
///
/// 两条分支：`type/object_type=video|story` 或带 `media_info` 视频流的卡片直接读流地址；
/// 没有视频流字段但 `page_url` 指向视频页（秒拍 / 外链视频）时退回那个网页地址，
/// 由播放页引导到内置网页打开。[allowLinkPage] 为 false（本条有配图）时不走第二条。
VideoInfo? _pageVideo(
  Map<String, dynamic>? page,
  String id, {
  String coverFallback = '',
  bool allowLinkPage = true,
}) {
  if (page == null) return null;
  final type = page.str('type').toLowerCase();
  final objectType = page.str('object_type').toLowerCase();
  if (type == 'video' ||
      objectType == 'video' ||
      objectType == 'story' ||
      _hasDirectVideoFields(page)) {
    return _videoFromPayload(page, id, coverFallback: coverFallback);
  }
  if (!allowLinkPage) return null;
  final pageUrlRaw = firstNonEmpty([
    page.str('page_url'),
    page.obj('page_pic')?.str('scheme') ?? '',
  ]);
  final pageUrl = unwrapSinaUrl(pageUrlRaw) ?? pageUrlRaw;
  final resolvedTarget = normalizeMediaUrl(resolveWeiboLink(pageUrl) ?? pageUrl);
  if (!isVideoLink(resolvedTarget)) return null;
  return VideoInfo(
    title: firstNonEmpty([page.str('page_title'), page.str('content1')]),
    cover: _pagePicUrl(page),
    url: resolvedTarget,
    statusId: id,
  );
}

/// 从「带 `media_info` / `urls` / `page_pic` 的视频块」解析一个视频。
///
/// `page_info` 与 `mix_media_info.items[].data` 用的是同一套字段，两条路径共用这里，
/// 免得清晰度挑选、签名过期判定在两边写得不一样。
VideoInfo? _videoFromPayload(
  Map<String, dynamic> payload,
  String id, {
  String coverFallback = '',
}) {
  final mediaInfo = payload.obj('media_info');
  final urls = payload.obj('urls');
  final playbackEntries = _parsePlaybackEntries(mediaInfo?.arr('playback_list'));
  final directUrl = _pickDirectVideoUrl(mediaInfo, urls, playbackEntries);
  final fallbackPageUrl = firstNonEmpty([
    mediaInfo?.str('h5_url') ?? '',
    payload.str('page_url'),
    payload.obj('page_pic')?.str('scheme') ?? '',
    payload.str('object_id').isNotEmpty
        ? 'https://video.weibo.com/show?fid=${payload.str('object_id')}'
        : '',
  ]);
  final resolvedUrl = directUrl.isNotEmpty
      ? directUrl
      : normalizeMediaUrl(unwrapSinaUrl(fallbackPageUrl) ?? fallbackPageUrl);
  final cover = firstNonEmpty([_pagePicUrl(payload), coverFallback]);
  if (resolvedUrl.isEmpty && cover.isEmpty) return null;
  final mediaSeconds = mediaInfo?.intOf('duration') ?? 0;
  final seconds = mediaSeconds > 0 ? mediaSeconds : payload.intOf('duration');
  return VideoInfo(
    title: firstNonEmpty([
      payload.str('page_title'),
      payload.str('title'),
      payload.str('content1'),
    ]),
    cover: cover,
    url: resolvedUrl,
    qualities: _videoQualities(mediaInfo, urls, playbackEntries),
    statusId: id,
    duration: Duration(seconds: seconds > 0 ? seconds : 0),
  );
}

/// 访客态的 m.weibo.cn 会把多视频微博摊平成 `pics[]`：每一项还是图片结构，
/// 只是 `type=video` 且 `videoSrc` 指向 mp4。这里把它升级成真正的视频条目，
/// 封面与宽高直接复用同一份 [_picOf] 结果。
VideoInfo? _inlineVideo(Map<String, dynamic> item, String id) {
  final type = item.str('type').toLowerCase();
  if (type != 'video' && item.str('object_type').toLowerCase() != 'video') {
    return null;
  }
  final url = normalizeMediaUrl(
    firstNonEmpty([
      item.str('videoSrc'),
      item.str('video'),
      item.str('video_hd'),
    ]),
  );
  if (url.isEmpty) return null;
  final pic = _picOf(item);
  final width = pic?.width ?? 0;
  final height = pic?.height ?? 0;
  final cover = pic == null ? '' : firstNonEmpty([pic.large, pic.thumb]);
  return VideoInfo(
    title: '',
    cover: cover,
    url: url,
    statusId: id,
    duration: Duration(seconds: item.intOf('duration')),
    qualities: [
      VideoQuality(
        label: _qualityLabelOf(height),
        url: url,
        width: width,
        height: height,
      ),
    ],
  );
}

/// `mix_media_info.items[]`：登录态 / 桌面端下发的有序混排媒体。
///
/// 每项是 `{type: pic|video, data: <图片或视频字段>}`，个别形态把字段直接摊在 item 上，
/// 所以 `data` 缺省时退回 item 自己。
List<StatusMedia>? _mixMediaItems(Map<String, dynamic> o, String id) {
  final items = o.obj('mix_media_info')?.arr('items');
  if (items == null || items.isEmpty) return null;
  final out = <StatusMedia>[];
  for (final raw in items) {
    final item = jObj(raw);
    if (item == null) continue;
    final data = item.obj('data') ?? item;
    final type = firstNonEmpty([
      item.str('type'),
      data.str('type'),
      data.str('object_type'),
    ]).toLowerCase();
    final looksVideo =
        type == 'video' || (type != 'pic' && data.obj('media_info') != null);
    if (looksVideo) {
      final video = _videoFromPayload(data, id);
      if (video != null) {
        out.add(StatusMedia.video(video));
        continue;
      }
    }
    final pic = _picOf(data);
    if (pic != null) out.add(StatusMedia.pic(pic));
  }
  return out.isEmpty ? null : out;
}

/// 把一条微博的媒体整理成有序列表。
///
/// 三种输入形态：
/// 1. `mix_media_info.items[]` —— 真·混排（登录态 / 桌面端）；
/// 2. `pics[]` 里 `type=video` 的条目 —— 访客态把多视频摊平成图片数组；
/// 3. 老的 `pics[]` + `page_info` —— 单视频 / 多图，行为必须与以前一致。
///
/// 去重按封面文件名（[_picKey]）：同一条视频会在 `pics[]`、`page_info`、
/// `mix_media_info` 里各出现一次，按完整 URL 比（尺寸目录 / 签名不同）会当成几条。
List<StatusMedia> _buildMedia({
  required Map<String, dynamic> o,
  required String id,
  required List<Pic> pics,
  required VideoInfo? pageVideo,
}) {
  final out = <StatusMedia>[];
  final seenCovers = <String>{};
  final videoAtCover = <String, int>{};
  final videoAtPath = <String, int>{};

  void addPic(Pic pic) {
    final key = _picKey(pic.large.isNotEmpty ? pic.large : pic.thumb);
    if (key.isEmpty || !seenCovers.add(key)) return;
    out.add(StatusMedia.pic(pic));
  }

  void addVideo(VideoInfo video) {
    final coverKey = _picKey(video.cover);
    final pathKeys = <String>{
      if (video.url.isNotEmpty) _mediaPathKey(video.url),
      for (final quality in video.qualities)
        if (quality.url.isNotEmpty) _mediaPathKey(quality.url),
    }..removeWhere((k) => k.isEmpty);
    // 同一条视频会在 `pics[]`、`page_info`、`mix_media_info` 里各出现一次：
    // 合成一条，而不是丢掉后面那次 —— 后面那版往往带着标题与多清晰度。
    int? existingAt = coverKey.isNotEmpty ? videoAtCover[coverKey] : null;
    if (existingAt == null) {
      for (final key in pathKeys) {
        final found = videoAtPath[key];
        if (found != null) {
          existingAt = found;
          break;
        }
      }
    }
    if (existingAt != null && existingAt < out.length) {
      final merged = _mergeVideo(out[existingAt].video!, video);
      out[existingAt] = StatusMedia.video(merged);
      if (coverKey.isNotEmpty) {
        seenCovers.add(coverKey);
        videoAtCover[coverKey] = existingAt;
      }
      for (final key in pathKeys) {
        videoAtPath[key] = existingAt;
      }
      return;
    }
    if (coverKey.isNotEmpty && seenCovers.contains(coverKey)) return;
    final at = out.length;
    out.add(StatusMedia.video(video));
    if (coverKey.isNotEmpty) {
      seenCovers.add(coverKey);
      videoAtCover[coverKey] = at;
    }
    for (final key in pathKeys) {
      videoAtPath[key] = at;
    }
  }

  final mixed = _mixMediaItems(o, id);
  if (mixed != null) {
    for (final item in mixed) {
      if (item.video != null) {
        addVideo(item.video!);
      } else if (item.pic != null) {
        addPic(item.pic!);
      }
    }
  } else {
    for (final raw in o.arr('pics') ?? const <dynamic>[]) {
      final item = jObj(raw);
      if (item == null || _isPlaceholderPic(item)) continue;
      final inline = _inlineVideo(item, id);
      if (inline != null) {
        addVideo(inline);
        continue;
      }
      final pic = _picOf(item);
      if (pic != null) addPic(pic);
    }
  }

  // 兜底：`pics[]` 覆盖不到的图（桌面端 `pic_ids` + `pic_infos` 形态、去重后的遗漏）。
  for (final pic in pics) {
    addPic(pic);
  }
  if (pageVideo != null) addVideo(pageVideo);

  var index = 0;
  return [
    for (final item in out)
      item.video != null
          ? StatusMedia.video(item.video!.withIndex(index++))
          : item,
  ];
}

/// 同一条视频被不同字段各描述一次时，合成更完整的那一版：
/// 标题、清晰度列表取有的那一侧，地址与清晰度对不上时以清晰度为准。
VideoInfo _mergeVideo(VideoInfo base, VideoInfo extra) {
  final qualities = extra.qualities.length > base.qualities.length
      ? extra.qualities
      : base.qualities;
  var url = firstNonEmpty([base.url, extra.url]);
  if (url.isNotEmpty &&
      qualities.isNotEmpty &&
      !qualities.any((quality) => quality.url == url)) {
    url = qualities.first.url;
  }
  return VideoInfo(
    title: firstNonEmpty([base.title, extra.title]),
    cover: firstNonEmpty([base.cover, extra.cover]),
    url: url,
    qualities: qualities,
    statusId: firstNonEmpty([base.statusId, extra.statusId]),
    duration: base.duration > Duration.zero ? base.duration : extra.duration,
    index: base.index,
  );
}

/// 缓存里的有序媒体：`hobo_media` 由 [Status.toJson] 写入，带清晰度与视频序号。
List<StatusMedia>? _mediaFromCache(Map<String, dynamic> o) {
  final arr = o.arr('hobo_media');
  if (arr == null) return null;
  final out = <StatusMedia>[];
  for (final raw in arr) {
    final item = jObj(raw);
    if (item == null) continue;
    if (item.str('type') == 'video') {
      final url = normalizeMediaUrl(item.str('url'));
      final cover = normalizeMediaUrl(item.str('cover'));
      if (url.isEmpty && cover.isEmpty) continue;
      out.add(
        StatusMedia.video(
          VideoInfo(
            title: item.str('title'),
            cover: cover,
            url: url,
            statusId: firstNonEmpty([item.str('status_id'), o.str('id')]),
            duration: Duration(seconds: item.intOf('duration')),
            index: item.intOf('index'),
            qualities: [
              for (final rawQuality in item.arr('qualities') ?? const <dynamic>[])
                if (jObj(rawQuality) != null)
                  VideoQuality(
                    label: jObj(rawQuality)!.str('label'),
                    url: normalizeMediaUrl(jObj(rawQuality)!.str('url')),
                    width: jObj(rawQuality)!.intOf('width'),
                    height: jObj(rawQuality)!.intOf('height'),
                    size: jObj(rawQuality)!.intOf('size'),
                  ),
            ],
          ),
        ),
      );
      continue;
    }
    final thumb = normalizeMediaUrl(item.str('thumb'));
    final large = normalizeMediaUrl(item.str('large'));
    if (thumb.isEmpty && large.isEmpty) continue;
    out.add(
      StatusMedia.pic(
        Pic(
          thumb: firstNonEmpty([thumb, large]),
          large: firstNonEmpty([large, thumb]),
          width: item.intOf('width'),
          height: item.intOf('height'),
          live: item.str('live'),
          heroTag: item.str('hero'),
        ),
      ),
    );
  }
  return out.isEmpty ? null : out;
}

Map<String, dynamic> _mediaToJson(StatusMedia item) {
  final video = item.video;
  if (video != null) {
    return {
      'type': 'video',
      'title': video.title,
      'cover': video.cover,
      'url': video.url,
      'status_id': video.statusId,
      'duration': video.duration.inSeconds,
      'index': video.index,
      'qualities': [
        for (final quality in video.qualities)
          {
            'label': quality.label,
            'url': quality.url,
            'width': quality.width,
            'height': quality.height,
            'size': quality.size,
          },
      ],
    };
  }
  final pic = item.pic;
  if (pic == null) return const {'type': 'pic'};
  return {
    'type': 'pic',
    'thumb': pic.thumb,
    'large': pic.large,
    'width': pic.width,
    'height': pic.height,
    if (pic.live.isNotEmpty) 'live': pic.live,
    if (pic.heroTag.isNotEmpty) 'hero': pic.heroTag,
  };
}

/// `page_info.page_pic` 在 m.weibo.cn 是对象（`{"url": "..."}`），
/// 在桌面端 `weibo.com/ajax` 里直接是字符串，两种形态都要读到并归一到 HTTPS。
String _pagePicUrl(Map<String, dynamic> page) {
  final picObj = page.obj('page_pic');
  if (picObj != null) return normalizeMediaUrl(picObj.str('url'));
  final raw = page.opt('page_pic');
  if (raw is String) return normalizeMediaUrl(raw);
  return '';
}

class _PlaybackEntry {
  const _PlaybackEntry({
    required this.quality,
    required this.mime,
    required this.codec,
  });

  final VideoQuality quality;
  final String mime;
  final String codec;

  int get shortSide {
    final w = quality.width;
    final h = quality.height;
    if (w > 0 && h > 0) return w < h ? w : h;
    return h;
  }

  bool get isMp4 =>
      mime.contains('mp4') ||
      quality.url.split('?').first.toLowerCase().endsWith('.mp4');

  bool get isHevc =>
      codec.contains('hevc') ||
      codec.contains('hvc1') ||
      codec.contains('hev1') ||
      codec.contains('265');
}

const _nonVideoExtensions = <String>[
  '.jpg',
  '.jpeg',
  '.png',
  '.gif',
  '.webp',
  '.srt',
  '.vtt',
  '.ass',
];

/// 判断 `playback_list` 里的单条记录是否为可播放视频流。
/// 桌面端接口会在 `playback_list` 中混入缩略图雪碧图（`scrubber_hd`、`image/jpeg`、
/// `meta.type=3`）与字幕文件（`zh_media_subtitle`、`application/x-subrip`、`meta.type=4`），
/// 必须过滤掉，避免污染清晰度菜单或被误选为播放地址。
bool _isPlayablePlaybackItem(
  Map<String, dynamic> item,
  Map<String, dynamic> play,
) {
  final meta = item.obj('meta');
  if (meta != null) {
    if (meta.boolean('is_hidden')) return false;
    if (meta.has('type')) {
      final metaType = meta.intOf('type');
      if (metaType != 0 && metaType != 1) return false;
    }
  }
  final url = play.str('url').trim();
  if (url.isEmpty) return false;
  final mime = play.str('mime').trim().toLowerCase();
  if (mime.isNotEmpty &&
      !mime.startsWith('video/') &&
      !mime.contains('mpegurl')) {
    return false;
  }
  final label = play.str('label').trim().toLowerCase();
  if (label.startsWith('scrubber') || label.contains('subtitle')) {
    return false;
  }
  final path = url.split('?').first.split('#').first.toLowerCase();
  if (_nonVideoExtensions.any(path.endsWith)) return false;
  return true;
}

String _playbackQualityLabel(
  Map<String, dynamic> play,
  Map<String, dynamic>? meta,
  int height,
) {
  final rawLabel = play.str('label').trim();
  final desc = firstNonEmpty([
    play.str('quality_desc').trim(),
    meta?.str('quality_desc').trim() ?? '',
  ]);
  final qLabel = firstNonEmpty([
    play.str('quality_label').trim(),
    meta?.str('quality_label').trim() ?? '',
  ]);
  final isInternalCode =
      rawLabel.isEmpty ||
      RegExp(
        r'^(mp4|hevc|h265|dash|flv|hls)_',
        caseSensitive: false,
      ).hasMatch(rawLabel);
  if (!isInternalCode) return rawLabel;
  if (desc.isNotEmpty && qLabel.isNotEmpty) {
    return desc.contains(qLabel) ? desc : '$desc $qLabel';
  }
  return firstNonEmpty([qLabel, desc, _qualityLabelOf(height)]);
}

/// 同一段视频在 `playback_list` 与旧字段 `stream_url_hd` / `mp4_*` 中往往指向同一个
/// 媒体文件，仅 query 里的签名参数不同；去重时按 `host + path` 比较。
String _mediaPathKey(String url) {
  final uri = Uri.tryParse(url.trim());
  if (uri == null || uri.host.isEmpty) return url.trim().toLowerCase();
  return '${uri.host.toLowerCase()}${uri.path.toLowerCase()}';
}

List<_PlaybackEntry> _parsePlaybackEntries(List<dynamic>? arr) {
  if (arr == null) return const [];
  final out = <_PlaybackEntry>[];
  final seen = <String>{};
  for (final raw in arr) {
    final item = jObj(raw);
    final play = item?.obj('play_info');
    if (item == null || play == null) continue;
    if (!_isPlayablePlaybackItem(item, play)) continue;
    final url = normalizeMediaUrl(play.str('url'));
    if (url.isEmpty || !seen.add(url)) continue;
    final height = play.intOf('height');
    out.add(
      _PlaybackEntry(
        quality: VideoQuality(
          label: _playbackQualityLabel(play, item.obj('meta'), height),
          url: url,
          width: play.intOf('width'),
          height: height,
          size: play.intOf('size'),
        ),
        mime: play.str('mime').trim().toLowerCase(),
        codec: play.str('video_codecs').trim().toLowerCase(),
      ),
    );
  }
  return out;
}

/// 从 `playback_list` 里选默认档：优先未过期 MP4，其次尽量不超过 1080p 且优先 H.264，
/// 避免默认拉起 4K 或旧设备不兼容的编码；更高画质仍在清晰度菜单中供切换。
_PlaybackEntry _pickDefaultPlayback(List<_PlaybackEntry> entries) {
  final fresh = entries
      .where((e) => !isMediaUrlExpired(e.quality.url))
      .toList();
  final pool = fresh.isNotEmpty ? fresh : entries;
  final mp4s = pool.where((e) => e.isMp4).toList();
  final candidates = mp4s.isNotEmpty ? mp4s : pool;
  final ranked = [...candidates]
    ..sort((a, b) {
      final bySide = b.shortSide.compareTo(a.shortSide);
      if (bySide != 0) return bySide;
      return b.quality.height.compareTo(a.quality.height);
    });
  final standard = ranked.where((e) => e.shortSide <= 1080).toList();
  final target = standard.isNotEmpty ? standard : ranked;
  // 同为 >=720p 时优先 H.264，兼容性最好；其次任选一档 H.264，
  // 避免部分机型/模拟器缺少 HEVC 解码器导致首帧黑屏或播放报错。
  for (final entry in target) {
    if (!entry.isHevc && entry.shortSide >= 720) return entry;
  }
  for (final entry in target) {
    if (!entry.isHevc) return entry;
  }
  return target.first;
}

/// 挑选默认直链：
/// - 桌面端接口（分组流 `groupstimeline` / 在线收藏 `all_fav`）下发的 `stream_url_hd` 等
///   旧字段既是明文 `http://`，又经常带着已过期的缓存 `Expires`（直连必 403），
///   而同条响应的 `playback_list` 是实时重签的 `https://` 多清晰度流，必须优先使用；
/// - 移动端 `m.weibo.cn` 没有 `playback_list`，仍走 `stream_url_hd` / `urls.*` 并升级 HTTPS。
String _pickDirectVideoUrl(
  Map<String, dynamic>? media,
  Map<String, dynamic>? urls,
  List<_PlaybackEntry> playbackEntries,
) {
  final legacyRaw = <String>[
    media?.str('stream_url_hd') ?? '',
    media?.str('stream_url') ?? '',
    media?.str('mp4_720p_mp4') ?? '',
    media?.str('mp4_hd_url') ?? '',
    media?.str('mp4_sd_url') ?? '',
    urls?.str('mp4_720p_mp4') ?? '',
    urls?.str('mp4_hd_mp4') ?? '',
    urls?.str('mp4_ld_mp4') ?? '',
    urls?.str('hevc_mp4_hd') ?? '',
    urls?.str('stream_url_hd') ?? '',
    urls?.str('stream_url') ?? '',
  ].map((u) => u.trim()).where((u) => u.isNotEmpty).toList();

  if (playbackEntries.isNotEmpty) {
    final preferred = _pickDefaultPlayback(playbackEntries);
    if (legacyRaw.isEmpty) return preferred.quality.url;
    final firstLegacy = legacyRaw.first;
    final firstLegacyNormalized = normalizeMediaUrl(firstLegacy);
    final legacyIsCleartext = firstLegacy.toLowerCase().startsWith('http://');
    final legacyExpired = isMediaUrlExpired(firstLegacyNormalized);
    final legacyExp = mediaUrlExpiresAt(firstLegacyNormalized);
    final playbackExp = mediaUrlExpiresAt(preferred.quality.url);
    final playbackIsFresher =
        legacyExp != null && playbackExp != null && playbackExp > legacyExp + 60;
    final legacyPath = _mediaPathKey(firstLegacyNormalized);
    final coveredByPlayback = playbackEntries.any(
      (e) => _mediaPathKey(e.quality.url) == legacyPath,
    );
    if (legacyIsCleartext ||
        legacyExpired ||
        playbackIsFresher ||
        coveredByPlayback) {
      return preferred.quality.url;
    }
    return firstLegacyNormalized;
  }

  for (final raw in legacyRaw) {
    final normalized = normalizeMediaUrl(raw);
    if (!isMediaUrlExpired(normalized)) return normalized;
  }
  return legacyRaw.isEmpty ? '' : normalizeMediaUrl(legacyRaw.first);
}

/// 同一段视频的几档地址：`playback_list` 带标签与分辨率，`media_info` 的
/// `mp4_*` / `stream_url*` 只有档位名，按媒体路径去重并过滤失效旧链接后从高到低排。
List<VideoQuality> _videoQualities(
  Map<String, dynamic>? media,
  Map<String, dynamic>? urls,
  List<_PlaybackEntry> playbackEntries,
) {
  final out = <VideoQuality>[];
  final seenUrls = <String>{};
  final seenPaths = <String>{};

  void add(VideoQuality quality, {bool legacy = false}) {
    final value = normalizeMediaUrl(quality.url);
    if (value.isEmpty) return;
    final pathKey = _mediaPathKey(value);
    if (legacy) {
      if (seenPaths.contains(pathKey)) return;
      if (isMediaUrlExpired(value) &&
          out.any((existing) => !isMediaUrlExpired(existing.url))) {
        return;
      }
    }
    if (!seenUrls.add(value)) return;
    seenPaths.add(pathKey);
    out.add(
      VideoQuality(
        label: quality.label,
        url: value,
        width: quality.width,
        height: quality.height,
        size: quality.size,
      ),
    );
  }

  for (final entry in playbackEntries) {
    add(entry.quality);
  }

  String pick(String key) => normalizeMediaUrl(
    firstNonEmpty([media?.str(key) ?? '', urls?.str(key) ?? '']),
  );

  add(VideoQuality(label: '超清', url: pick('mp4_1080p_mp4')), legacy: true);
  add(
    VideoQuality(
      label: '高清',
      url: firstNonEmpty([
        pick('mp4_720p_mp4'),
        pick('stream_url_hd'),
        pick('mp4_hd_url'),
        pick('mp4_hd_mp4'),
        pick('hevc_mp4_hd'),
      ]),
    ),
    legacy: true,
  );
  add(
    VideoQuality(
      label: '标清',
      url: firstNonEmpty([
        pick('mp4_sd_url'),
        pick('mp4_ld_mp4'),
        pick('stream_url'),
      ]),
    ),
    legacy: true,
  );

  // 有分辨率的按高度排，其余保持接口顺序（接口本身是从高到低给的）。
  final ranked = out.where((quality) => quality.height > 0).toList()
    ..sort((a, b) => b.height.compareTo(a.height));
  final rest = out.where((quality) => quality.height <= 0).toList();
  return [...ranked, ...rest];
}

String _qualityLabelOf(int height) => switch (height) {
  >= 1080 => '超清',
  >= 720 => '高清',
  >= 480 => '标清',
  > 0 => '流畅',
  _ => '视频',
};

class EditVersion {
  const EditVersion({
    required this.createdAt,
    this.textHtml = '',
    this.pics = const [],
    this.note = '',
    this.source = '',
    this.region = '',
  });

  final String createdAt;
  final String textHtml;
  final List<Pic> pics;

  /// 只改了可见范围的编辑记录没有正文，这里放一行说明。
  final String note;
  final String source;
  final String region;

  String get plainText => note.isNotEmpty ? note : stripHtml(textHtml);

  /// 跨页加载时的去重键。
  String get dedupeKey =>
      '$createdAt|$note|$textHtml|${pics.map((p) => p.large).join(",")}';

  static EditVersion? from(Map<String, dynamic>? o) {
    if (o == null) return null;
    final rawText = firstNonEmpty([o.str('text'), o.str('text_raw')]);
    final note = o.has('history_type') && o.opt('history_type') != null
        ? stripHtml(rawText)
        : '';
    final text = note.isEmpty ? rawText : '';
    final pics = picsOf(o);
    if (note.isEmpty && text.isEmpty && pics.isEmpty) return null;
    return EditVersion(
      createdAt: normalizeWeiboTime(o.str('created_at')),
      textHtml: text,
      pics: pics,
      note: note,
      source: stripHtml(o.str('source')),
      region: o.str('region_name'),
    );
  }
}

/// 一页编辑历史：支持按页续拉以及把服务端业务错误显式带出来。
class EditHistoryPageData {
  const EditHistoryPageData({
    required this.versions,
    required this.total,
    this.hasMore = false,
    this.error,
  });

  final List<EditVersion> versions;
  final int total;
  final bool hasMore;
  final String? error;
}

EditHistoryPageData parseEditHistoryPage(
  Map<String, dynamic> root, {
  int loadedBefore = 0,
}) {
  if (root.has('ok') && root.intOf('ok', 1) != 1) {
    final msg = firstNonEmpty([
      root.str('message'),
      root.str('msg'),
      '无法读取编辑历史',
    ]);
    return EditHistoryPageData(versions: const [], total: 0, error: msg);
  }
  final container = root.arr('statuses') != null
      ? root
      : (root.obj('data') ?? root);
  final arr = container.arr('statuses');
  final out = <EditVersion>[];
  if (arr != null) {
    for (final item in arr) {
      final version = EditVersion.from(jObj(item));
      if (version != null) out.add(version);
    }
  }
  final rawTotal = container.intOf('total', container.intOf('total_number'));
  final total = rawTotal > loadedBefore + out.length
      ? rawTotal
      : loadedBefore + out.length;
  final hasMore = out.isNotEmpty && rawTotal > loadedBefore + out.length;
  return EditHistoryPageData(versions: out, total: total, hasMore: hasMore);
}

class Comment {
  const Comment({
    required this.id,
    this.textHtml = '',
    this.user,
    this.createdAt = '',
    this.likes = 0,
    this.liked = false,
    this.reply,
    this.replies = const [],
    this.replyCount = 0,
    this.source = '',
    this.region = '',
    this.pics = const [],
    this.status,
    this.fanBadge,
  });

  final String id;
  final String textHtml;
  final User? user;
  final String createdAt;
  final int likes;
  final bool liked;
  final Comment? reply;

  /// 这条评论所在的微博。详情页里的评论不需要它，消息中心「收到的评论」
  /// 要靠它显示「评论了你的哪条微博」。
  final Status? status;

  /// 一楼层里内联展示的几条回复，按时间正序。
  final List<Comment> replies;

  /// 这一楼一共多少条回复；[replies] 只是预览。
  final int replyCount;

  /// 评论来源（「来自 湖北」「来自 iPhone客户端」这类），去掉 HTML 后的纯文本。
  final String source;

  /// 评论 IP 属地。
  final String region;

  /// 评论附带的配图。微博的图片评论走 `pic_ids` + `pic_infos`，和正文同一套结构。
  final List<Pic> pics;

  /// 评论者在当前博主下的铁粉 / 金粉 / 钻粉头衔标识。
  final FanBadge? fanBadge;

  String get plainText => stripHtml(textHtml);

  Comment copyWith({
    bool? liked,
    int? likes,
    List<Comment>? replies,
    int? replyCount,
    List<Pic>? pics,
    FanBadge? fanBadge,
  }) {
    return Comment(
      id: id,
      textHtml: textHtml,
      user: user,
      createdAt: createdAt,
      likes: likes ?? this.likes,
      liked: liked ?? this.liked,
      reply: reply,
      replies: replies ?? this.replies,
      replyCount: replyCount ?? this.replyCount,
      source: source,
      region: region,
      pics: pics ?? this.pics,
      status: status,
      fanBadge: fanBadge ?? this.fanBadge,
    );
  }

  /// [withStatus] 只有消息中心会打开：那里的每条评论都挂着一条完整微博，
  /// 评论区几十条一起解析会白白多跑一遍 `_parseStatus`。
  static Comment? from(
    Map<String, dynamic>? o, {
    int depth = 0,
    bool withStatus = false,
  }) {
    if (o == null) return null;
    final id = firstNonEmpty([o.str('idstr'), o.str('idStr'), o.str('id')]);
    if (id.isEmpty) return null;
    final rootId = firstNonEmpty([o.str('rootidstr'), o.str('rootid')]);
    final children = depth < 1 ? o.arr('comments') : null;
    final replies = <Comment>[];
    if (children != null) {
      for (final child in children) {
        final parsed = from(jObj(child), depth: depth + 1);
        if (parsed != null) replies.add(parsed);
      }
    }
    Comment? reply;
    if (depth < 2) {
      final replyObj = o.obj('reply') ?? o.obj('reply_comment');
      if (replyObj != null) {
        final replyId = firstNonEmpty([
          replyObj.str('idstr'),
          replyObj.str('idStr'),
          replyObj.str('id'),
        ]);
        // 楼中楼直接回复顶层评论时，buildComments 的 `reply_comment` 指向 rootid 本身；
        // 只保留「回复楼中另一条子评论」的目标，避免每条子回复都重复写「回复 顶层作者」。
        final isDirectReplyToRoot =
            depth >= 1 &&
            rootId.isNotEmpty &&
            replyId.isNotEmpty &&
            replyId == rootId;
        if (!isDirectReplyToRoot) {
          reply = from(replyObj, depth: 2);
        }
      } else if (depth == 0) {
        final replyText = o.str('reply_text').trim();
        if (replyText.isNotEmpty) {
          reply = Comment(
            id: o.str('reply_id'),
            textHtml: replyText,
          );
        }
      }
    }
    final user = User.from(o.obj('user'));
    final fanBadge =
        parseFanBadgeFromCommentBadges(o.arr('comment_badge')) ??
        user?.fanBadge;
    final rawTotal = o.intOf('total_number', replies.length);
    return Comment(
      id: id,
      textHtml: firstNonEmpty([o.str('text'), o.str('text_raw')]),
      user: user,
      createdAt: normalizeWeiboTime(o.str('created_at')),
      likes: o.has('like_count')
          ? o.intOf('like_count')
          : o.intOf('like_counts'),
      liked: o.boolean('liked') || o.intOf('attitudes_status') == 1,
      reply: reply,
      replies: replies,
      replyCount: math.max(rawTotal, replies.length),
      source: stripHtml(o.str('source')),
      region: o.str('region_name'),
      pics: picsOf(o),
      status: withStatus ? Status.from(o.obj('status')) : null,
      fanBadge: fanBadge,
    );
  }
}

/// 解析桌面端 `weibo.com/ajax/statuses/buildComments` 返回的一页评论或楼中楼回复。
CommentPage parseBuildCommentsPage(
  Map<String, dynamic>? root, {
  int depth = 0,
  String cursorPrefix = '',
}) {
  if (root == null) return const CommentPage([], '', 0);
  final arr = root.arr('data') ?? root.obj('data')?.arr('data');
  final items = <Comment>[];
  if (arr != null) {
    for (final raw in arr) {
      final comment = Comment.from(jObj(raw), depth: depth);
      if (comment != null) items.add(comment);
    }
  }
  final rawMax = firstNonEmpty([
    root.str('max_id_str'),
    root.str('max_id'),
    root.obj('data')?.str('max_id_str') ?? '',
    root.obj('data')?.str('max_id') ?? '',
  ]);
  final nextMax = (rawMax.isEmpty || rawMax == '0')
      ? ''
      : (cursorPrefix.isEmpty ? rawMax : '$cursorPrefix$rawMax');
  final maxIdType = root.has('max_id_type')
      ? root.intOf('max_id_type')
      : (root.obj('data')?.intOf('max_id_type') ?? 0);
  final total = depth > 0 ? root.intOf('total_number') : 0;
  return CommentPage(items, nextMax, maxIdType, total > 0 ? total : 0);
}

class FeedPage {
  const FeedPage(this.items, this.sinceId, {this.hasMore});

  final List<Status> items;
  final String? sinceId;

  /// 只有页码翻页的源会填：接口直接说这一页之后还有没有。
  final bool? hasMore;

  bool get isEmpty => items.isEmpty;
}

/// 主页「相册」里的一张照片。
///
/// 数据来自网页版 `ajax/profile/getImageWall`：接口只给 `pid`，图片地址按固定
/// 规则拼；`timeline_year` / `timeline_month` 只在一个月的第一张上出现，后面
/// 都是空串，分组时按「遇到新的月份才换组」处理（见 [groupAlbumPhotos]）。
class AlbumPhoto {
  const AlbumPhoto({
    required this.pid,
    this.mid = '',
    this.type = 'pic',
    this.year = 0,
    this.month = 0,
  });

  final String pid;

  /// 照片所属的微博 id，视频封面点开时用它进详情。
  final String mid;

  /// 接口的 `type`：普通照片是 `pic`，视频封面是 `video`。
  final String type;
  final int year;
  final int month;

  bool get isVideo => type == 'video';

  /// 九宫格缩略图：360 宽足够铺一列。
  String get thumb => _imageUrl('orj360');

  /// 看图页用的原图。
  String get large => _imageUrl('large');

  String _imageUrl(String size) => 'https://wx1.sinaimg.cn/$size/$pid.jpg';

  Pic toPic() => Pic(thumb: thumb, large: large);

  static AlbumPhoto? from(Map<String, dynamic>? o) {
    if (o == null) return null;
    final pid = o.str('pid').trim();
    if (pid.isEmpty) return null;
    return AlbumPhoto(
      pid: pid,
      mid: o.str('mid'),
      type: o.str('type').trim().toLowerCase(),
      year: int.tryParse(o.str('timeline_year')) ?? 0,
      month: int.tryParse(o.str('timeline_month')) ?? 0,
    );
  }
}

class AlbumPage {
  const AlbumPage(this.photos, this.sinceId);

  final List<AlbumPhoto> photos;

  /// 下一页的游标（接口的 `since_id`），为空表示到底。
  final String? sinceId;
}

/// 相册按月分组后的一段：标题是「2026年11月」，或第一段没有月份时的「更早」。
class AlbumSection {
  AlbumSection(this.title, this.photos);

  final String title;
  final List<AlbumPhoto> photos;
}

/// 按接口给的月份标记把照片切开：标记只出现一次，后面的空串都属于当前月份。
List<AlbumSection> groupAlbumPhotos(Iterable<AlbumPhoto> photos) {
  final sections = <AlbumSection>[];
  for (final photo in photos) {
    final titled = photo.year > 0 && photo.month > 0;
    final title = titled ? '${photo.year}年${photo.month}月' : '';
    if (sections.isEmpty) {
      sections.add(AlbumSection(title.isEmpty ? '更早' : title, [photo]));
    } else if (title.isNotEmpty && title != sections.last.title) {
      sections.add(AlbumSection(title, [photo]));
    } else {
      sections.last.photos.add(photo);
    }
  }
  return sections;
}

/// 评论排序：热门榜（游标翻页）与按时间（页码翻页）。
enum CommentSort { hot, time }

class CommentPage {
  const CommentPage(this.items, this.maxId, this.maxIdType, [this.nextPage = 0]);

  final List<Comment> items;
  final String maxId;
  final int maxIdType;
  final int nextPage;
}

class HotItem {
  const HotItem({
    required this.title,
    this.scheme = '',
    this.label = '',
    this.rank = 0,
  });

  final String title;
  final String scheme;
  final String label;
  final int rank;
}

/// 热搜的榜单，`filterType` 就是容器认的 `filter_type`。
enum HotBoard {
  realtime('全部热搜', 'realtimehot'),
  fun('文娱', 'fun'),
  social('社会', 'social'),
  life('生活', 'lifenav'),
  mine('个性化', 'mineband');

  const HotBoard(this.label, this.filterType);

  final String label;
  final String filterType;

  String get singleTitle =>
      label.endsWith('热搜') ? label : '$label热搜';

  static HotBoard? fromFilterType(String key) {
    for (final board in values) {
      if (board.filterType == key) return board;
    }
    return null;
  }
}

class TopicItem {
  const TopicItem({
    required this.title,
    this.desc1 = '',
    this.desc2 = '',
    this.scheme = '',
    this.containerId,
    this.avatar = '',
  });

  final String title;
  final String desc1;
  final String desc2;
  final String scheme;
  final String? containerId;
  final String avatar;
}

/// 消息中心「收到的赞」的一条：谁赞了你的微博，或赞了你的评论。
///
/// `m.weibo.cn/message/attitude` 只返回微博被赞（含 `status`）；
/// 桌面端 `weibo.com/ajax/message/attitudes` 同时返回微博被赞与评论被赞
/// （评论被赞带 `comment` 对象，原微博挂在 `comment.status` 下）。
class LikeNotice {
  const LikeNotice({
    required this.id,
    this.user,
    this.status,
    this.comment,
    this.createdAt = '',
    this.source = '',
  });

  final String id;
  final User? user;

  /// 被赞的那条微博（评论被赞时为该评论所属的原微博）；微博被删或不可见时为空。
  final Status? status;

  /// 被赞的那条评论；微博被赞时为空。
  final Comment? comment;
  final String createdAt;
  final String source;

  /// 是否为评论被赞。
  bool get isCommentLike => comment != null;

  /// 点击通知时应跳转的目标微博。
  Status? get targetStatus => status ?? comment?.status;

  static LikeNotice? from(Map<String, dynamic>? o) {
    if (o == null) return null;
    final id = firstNonEmpty([o.str('idstr'), o.str('idStr'), o.str('id')]);
    if (id.isEmpty) return null;
    final commentObj = o.obj('comment');
    Comment? comment;
    if (commentObj != null) {
      comment = Comment.from(commentObj, withStatus: true);
      if (comment == null) {
        final fallbackText = firstNonEmpty([
          commentObj.str('text'),
          commentObj.str('text_raw'),
        ]);
        if (fallbackText.isNotEmpty || commentObj.boolean('deleted')) {
          comment = Comment(
            id: firstNonEmpty([
              commentObj.str('idstr'),
              commentObj.str('idStr'),
              commentObj.str('id'),
              'comment_$id',
            ]),
            textHtml: fallbackText,
            user: User.from(commentObj.obj('user')),
            createdAt: normalizeWeiboTime(commentObj.str('created_at')),
            pics: picsOf(commentObj),
            status: Status.from(commentObj.obj('status')),
          );
        }
      }
    }
    final status =
        comment?.status ??
        Status.from(commentObj?.obj('status') ?? o.obj('status'));
    return LikeNotice(
      id: id,
      user: User.from(o.obj('user')),
      status: status,
      comment: comment,
      createdAt: normalizeWeiboTime(o.str('created_at')),
      source: stripHtml(o.str('source')),
    );
  }
}

/// 通知列表的一页。
///
/// 移动端接口按 `page=N` 翻页，翻到底回的是 `"data": false`，所以「空且 [hasMore]
/// 为 false」就是到底了；桌面端游标接口（如 `weibo.com/ajax/message/attitudes`）
/// 会把下一页游标填进 [nextCursor]。
class NoticeBatch<T> {
  const NoticeBatch(this.items, {this.hasMore = false, this.nextCursor});

  final List<T> items;
  final bool hasMore;
  final String? nextCursor;
}

/// 解析桌面端 `weibo.com/ajax/message/attitudes` 一页响应（同时包含微博赞与评论赞）。
NoticeBatch<LikeNotice> parseDesktopLikesPage(
  Map<String, dynamic> root, {
  String? currentCursor,
}) {
  final data = root.obj('data');
  final arr = data?.arr('attitudes');
  if (arr == null || arr.isEmpty) {
    return const NoticeBatch<LikeNotice>([]);
  }
  final items = <LikeNotice>[];
  for (final raw in arr) {
    final parsed = LikeNotice.from(jObj(raw));
    if (parsed != null) items.add(parsed);
  }
  final rawNext = firstNonEmpty([
    data?.str('next_cursor_str') ?? '',
    data?.str('next_cursor') ?? '',
  ]).trim();
  final nextCursor =
      rawNext.isEmpty || rawNext == '0' || rawNext == currentCursor
      ? null
      : rawNext;
  return NoticeBatch<LikeNotice>(
    items,
    hasMore: nextCursor != null,
    nextCursor: nextCursor,
  );
}

class MessageItem {
  const MessageItem({
    required this.id,
    required this.text,
    required this.createdAt,
    this.user,
    this.unread = 0,
    this.scheme = '',
    this.gid = '',
  });

  final String id;
  final String text;
  final String createdAt;
  final User? user;
  final int unread;
  final String scheme;

  /// 群聊会话的 gid；一对一私信为空串。
  final String gid;
}

/// 会话 scheme 里的群聊 id：一对一私信是 `/message/chat?uid=`，群聊是 `?gid=`。
String chatGidOf(String scheme) {
  final questionAt = scheme.indexOf('?');
  if (questionAt < 0) return '';
  final query = scheme.substring(questionAt + 1);
  for (final part in query.split('&')) {
    if (part.startsWith('gid=')) {
      final value = part.substring(4);
      if (value.isNotEmpty) return value;
    }
  }
  return '';
}

class ChatMessage {
  const ChatMessage({
    required this.id,
    this.text = '',
    this.senderId = '',
    this.recipientId = '',
    this.createdAt = '',
    this.mediaType = 0,
    this.dmType = 0,
    this.imageUrl = '',
    this.thumbUrl = '',
    this.width = 0,
    this.height = 0,
    this.pending = false,
    this.failed = false,
  });

  final String id;
  final String text;
  final String senderId;
  final String recipientId;
  final String createdAt;
  final int mediaType;
  final int dmType;
  final String imageUrl;
  final String thumbUrl;
  final int width;
  final int height;

  /// 本地乐观发送的那条：服务端回来的消息两者都是 false。
  final bool pending;
  final bool failed;

  bool get isImage =>
      mediaType == 1 && (imageUrl.isNotEmpty || thumbUrl.isNotEmpty);

  bool get isNotice => dmType == 9;

  ChatMessage copyWith({bool? pending, bool? failed}) {
    return ChatMessage(
      id: id,
      text: text,
      senderId: senderId,
      recipientId: recipientId,
      createdAt: createdAt,
      mediaType: mediaType,
      dmType: dmType,
      imageUrl: imageUrl,
      thumbUrl: thumbUrl,
      width: width,
      height: height,
      pending: pending ?? this.pending,
      failed: failed ?? this.failed,
    );
  }

  static ChatMessage? from(Map<String, dynamic>? o) {
    if (o == null) return null;
    final id = o.str('id');
    if (id.isEmpty) return null;
    final attachment = o.obj('attachment');
    final original = attachment?.obj('original_image');
    final fromUser = o.obj('from_user');
    return ChatMessage(
      id: id,
      text: o.str('text'),
      senderId: firstNonEmpty([o.str('sender_id'), fromUser?.str('id') ?? '']),
      recipientId: o.str('recipient_id'),
      createdAt: normalizeWeiboTime(o.str('created_at')),
      mediaType: o.intOf('media_type'),
      dmType: o.intOf('dm_type'),
      imageUrl: original?.str('url') ?? '',
      thumbUrl: attachment?.obj('thumbnail')?.str('url') ?? '',
      width: original?.intOf('width') ?? 0,
      height: original?.intOf('height') ?? 0,
    );
  }
}

class ChatPage {
  const ChatPage({
    required this.messages,
    required this.users,
    required this.title,
    required this.total,
  });

  final List<ChatMessage> messages;
  final Map<String, User> users;
  final String title;
  final int total;

  static const empty = ChatPage(messages: [], users: {}, title: '', total: 0);

  /// 群聊接口返回旧→新，这里统一翻成最新在前，界面只认一种顺序。
  static ChatPage parse(Map<String, dynamic> data, {required bool isGroup}) {
    final messages = <ChatMessage>[];
    final arr = data.arr('msgs');
    if (arr != null) {
      for (final item in arr) {
        final message = ChatMessage.from(jObj(item));
        if (message != null) messages.add(message);
      }
    }
    if (isGroup) {
      final reversed = messages.reversed.toList();
      messages
        ..clear()
        ..addAll(reversed);
    }
    final users = <String, User>{};
    final userObj = data.obj('users');
    if (userObj != null) {
      for (final entry in userObj.entries) {
        final user = User.from(jObj(entry.value));
        if (user != null) users[entry.key] = user;
      }
    }
    return ChatPage(
      messages: messages,
      users: users,
      title: data.str('title'),
      total: data.intOf('total_number'),
    );
  }
}

class FollowGroup {
  const FollowGroup(this.gid, this.title);

  final String gid;
  final String title;
}

class Account {
  const Account({
    required this.uid,
    required this.name,
    required this.avatar,
    required this.cookie,
    this.gsid = '',
    this.gsidAt = 0,
    this.cookies = const {},
  });

  final String uid;
  final String name;
  final String avatar;
  final String cookie;

  /// 客户端登录拿到的会话 id；网页登录的账号为空。
  final String gsid;
  final int gsidAt;

  /// 完整多域 cookie 表（`.weibo.cn` / `.weibo.com` / `passport.weibo.cn`）；
  /// 老版本只存了单串 [cookie]，此处为空时按 `CookieVault.seed(cookie)` 兜底兼容。
  final Map<String, String> cookies;

  Account copyWith({
    String? name,
    String? avatar,
    String? cookie,
    String? gsid,
    int? gsidAt,
    Map<String, String>? cookies,
  }) {
    return Account(
      uid: uid,
      name: name ?? this.name,
      avatar: avatar ?? this.avatar,
      cookie: cookie ?? this.cookie,
      gsid: gsid ?? this.gsid,
      gsidAt: gsidAt ?? this.gsidAt,
      cookies: cookies ?? this.cookies,
    );
  }
}

class Draft {
  const Draft(this.text, this.time, {this.images = const []});

  final String text;
  final int time;

  /// 草稿附带的本地图片路径（持久化在应用数据目录 `draft_images/` 下）。
  final List<String> images;
}

class HistoryItem {
  const HistoryItem({
    required this.id,
    required this.mid,
    required this.text,
    required this.user,
    required this.time,
    this.html = '',
  });

  final String id;
  final String mid;
  final String text;
  final String user;
  final int time;

  /// 详情页正文的原始 HTML，历史列表靠它还原表情与链接。
  final String html;
}

/// 登录态。[cookies] 是「域名 → 该域名下的 cookie」表。
class Session {
  const Session({
    required this.cookie,
    required this.uid,
    required this.savedAt,
    this.gsid = '',
    this.gsidAt = 0,
    this.accessToken = '',
    this.expires = 0,
    this.source = 'web',
    this.loginType = 0,
    this.cookies = const {},
  });

  final String cookie;
  final String uid;
  final int savedAt;
  final String gsid;
  final int gsidAt;
  final String accessToken;
  final int expires;
  final String source;
  final int loginType;
  final Map<String, String> cookies;

  /// 有没有 `SUB` 才是真的登录了。
  bool get loggedIn => cookie.contains('SUB=');

  Session copyWith({String? cookie, Map<String, String>? cookies}) {
    return Session(
      cookie: cookie ?? this.cookie,
      uid: uid,
      savedAt: savedAt,
      gsid: gsid,
      gsidAt: gsidAt,
      accessToken: accessToken,
      expires: expires,
      source: source,
      loginType: loginType,
      cookies: cookies ?? this.cookies,
    );
  }
}

class Config {
  const Config(this.uid, this.st, this.loggedIn);

  final String uid;
  final String st;
  final bool loggedIn;

  static const empty = Config('', '', false);
}

/// 服务端塞进时间线的推广博：`mark` 里带 `reallog_mark_ad` / `WeiboAD`。
bool isPromotedStatus(Map<String, dynamic> o) {
  final mark = o.str('mark');
  return mark.contains('reallog_mark_ad') || mark.contains('WeiboAD');
}

bool _shouldSkipPromoted(Map<String, dynamic> o, String? allowPromotedUid) {
  if (!isPromotedStatus(o)) return false;
  if (allowPromotedUid == null || allowPromotedUid.isEmpty) return true;
  final user = o.obj('user');
  final authorId = firstNonEmpty([user?.str('idstr') ?? '', user?.str('id') ?? '']);
  // 博主主页里博主自己发的商业/粉丝头条博也会带推广 mark，本人主页不该隐藏。
  return authorId != allowPromotedUid;
}

List<Status> statusesOf(List<dynamic>? arr, {String? allowPromotedUid}) {
  if (arr == null) return const [];
  final items = <Status>[];
  for (final item in arr) {
    final o = jObj(item);
    if (o == null || _shouldSkipPromoted(o, allowPromotedUid)) continue;
    final status = Status.from(o);
    if (status != null) items.add(status);
  }
  return items;
}

/// 热搜榜条目：广告位的 `itemid` 带 `is_ad_pos`，整条跳过，排名自然顺延。
List<HotItem> parseHotItems(Map<String, dynamic>? root) {
  final cards = root?.obj('data')?.arr('cards');
  if (cards == null) return const [];
  final out = <HotItem>[];
  for (final card in cards) {
    final group = jObj(card)?.arr('card_group');
    if (group == null) continue;
    for (final item in group) {
      final g = jObj(item);
      if (g == null) continue;
      if (g.str('itemid').contains('is_ad_pos')) continue;
      final title = firstNonEmpty([g.str('desc'), g.str('title_sub')]);
      if (title.isEmpty) continue;
      out.add(
        HotItem(
          title: title,
          scheme: g.str('scheme'),
          label: g.str('card_type_name'),
          rank: out.length + 1,
        ),
      );
    }
  }
  return out;
}

/// 时间线卡片 → 微博列表（`cards[].mblog` 与任意层级 `card_group[].mblog` 都认）。
///
/// `cardlistInfo` 优先取 `since_id`；部分博主主页接口只回 `page`（如 `page: 2`）
/// 而不给 `since_id`，此时返回 `page:N` 游标，避免第一页就误判到底。
FeedPage parseCards(
  Map<String, dynamic>? root, {
  String? allowPromotedUid,
  int currentPage = 1,
}) {
  final data = root?.obj('data');
  final items = <Status>[];
  final seen = <String>{};

  void collect(List<dynamic>? list, int depth) {
    if (list == null || depth > 4) return;
    for (final entry in list) {
      final o = jObj(entry);
      if (o == null) continue;
      final mblog = o.obj('mblog');
      if (mblog != null && !_shouldSkipPromoted(mblog, allowPromotedUid)) {
        final status = Status.from(mblog);
        if (status != null && seen.add(status.id)) items.add(status);
      }
      final group = o.arr('card_group');
      if (group != null) collect(group, depth + 1);
    }
  }

  collect(data?.arr('cards'), 0);
  final info = data?.obj('cardlistInfo');
  final since = info?.str('since_id') ?? '';
  String? cursor;
  if (since.isNotEmpty && since != '0') {
    cursor = since;
  } else {
    final nextPage = info?.intOf('page', 0) ?? 0;
    if (items.isNotEmpty && nextPage > currentPage) {
      cursor = 'page:$nextPage';
    }
  }
  return FeedPage(items, cursor);
}

/// 解析桌面端博主主页接口 `weibo.com/ajax/statuses/mymblog` 的一页数据。
///
/// 相比移动端旧接口 `107603`，桌面端返回的列表更完整、每页条数更多，且自带稳定的
/// `since_id` 游标（编码为 `desktop:<page>:<since_id>` 供翻页续拉）。
FeedPage parseDesktopUserStatuses(
  Map<String, dynamic>? root, {
  required String uid,
  required int page,
  String? currentSinceId,
}) {
  final data = root?.obj('data');
  if (data == null) return const FeedPage([], null, hasMore: false);
  final rawList = data.arr('list');
  final items = statusesOf(rawList, allowPromotedUid: uid);
  final nextSince = data.str('since_id').trim();
  final hasMore =
      (rawList?.isNotEmpty ?? false) &&
      nextSince.isNotEmpty &&
      nextSince != '0' &&
      nextSince != (currentSinceId ?? '').trim();
  return FeedPage(
    items,
    hasMore ? 'desktop:${page + 1}:$nextSince' : null,
    hasMore: hasMore,
  );
}

/// 用户搜索结果：用户挂在 `cards[].card_group[].user`，简介/粉丝数可能只在 desc 上。
List<User> parseUserCards(Map<String, dynamic>? root) {
  final data = root?.obj('data');
  if (data == null) return const [];
  final users = <String, User>{};
  final cards = data.arr('cards');
  if (cards == null) return const [];

  User? searchUserOf(Map<String, dynamic> item) {
    final user = User.from(item.obj('user'));
    if (user == null) return null;
    final description = firstNonEmpty([item.str('desc1'), user.description]);
    var followers = user.followers;
    if (followers <= 0) {
      final raw = item.str('desc2');
      final at = raw.indexOf('粉丝');
      final value = at >= 0 ? raw.substring(at + 2) : '';
      followers = parseCount(value.replaceAll(RegExp(r'^[：:\s]+'), '')) ?? 0;
    }
    return user.copyWith(description: description, followers: followers);
  }

  for (final card in cards) {
    final o = jObj(card);
    if (o == null) continue;
    final single = searchUserOf(o);
    if (single != null) users.putIfAbsent(single.id, () => single);
    final group = o.arr('card_group');
    if (group == null) continue;
    for (final item in group) {
      final inner = jObj(item);
      if (inner == null) continue;
      final user = searchUserOf(inner);
      if (user != null) users.putIfAbsent(user.id, () => user);
    }
  }
  return users.values.toList();
}

/// 关注 / 粉丝列表：只认 `card_type` 11 且没有 `card_style` 的那几张。
List<User> parseRelationUsers(Map<String, dynamic>? root) {
  final data = root?.obj('data');
  if (data == null) return const [];
  final cards = data.arr('cards');
  if (cards == null) return const [];
  final users = <String, User>{};
  for (final card in cards) {
    final o = jObj(card);
    if (o == null) continue;
    if (o.intOf('card_type') != 11 ||
        (o.has('card_style') && o.opt('card_style') != null)) {
      continue;
    }
    final single = User.from(o.obj('user'));
    if (single != null) users.putIfAbsent(single.id, () => single);
    final group = o.arr('card_group');
    if (group == null) continue;
    for (final item in group) {
      final inner = jObj(item);
      if (inner == null) continue;
      final user = User.from(inner.obj('user'));
      if (user == null) continue;
      users.putIfAbsent(
        user.id,
        () => user.copyWith(
          description: firstNonEmpty([inner.str('desc1'), user.description]),
        ),
      );
    }
  }
  return users.values.toList();
}

/// 话题搜索结果：`card_group` 里 `title_sub` 是 `#话题#`，desc 是阅读与讨论数。
List<TopicItem> parseTopicCards(Map<String, dynamic>? root) {
  final data = root?.obj('data');
  if (data == null) return const [];
  final cards = data.arr('cards');
  if (cards == null) return const [];
  final topics = <String, TopicItem>{};
  for (final card in cards) {
    final o = jObj(card);
    if (o == null) continue;
    final group = o.arr('card_group');
    if (group == null) continue;
    for (final item in group) {
      final inner = jObj(item);
      if (inner == null) continue;
      final title = inner
          .str('title_sub')
          .replaceAll(RegExp(r'^#+|#+$'), '')
          .replaceAll('\u00a0', ' ')
          .trim();
      if (title.isEmpty) continue;
      final scheme = inner.str('scheme');
      final containerId =
          superTopicId(inner.str('containerid')) ?? superTopicId(scheme);
      final key = containerId ?? (scheme.isEmpty ? title : scheme);
      if (topics.containsKey(key)) continue;
      topics[key] = TopicItem(
        title: title,
        desc1: inner.str('desc1'),
        desc2: inner.str('desc2'),
        scheme: scheme,
        containerId: containerId,
      );
    }
  }
  return topics.values.toList();
}

/// 关注分组表：只认「我的分组」下的项，固定组（特别关注等）另有入口。
List<FollowGroup> parseFollowGroups(Map<String, dynamic>? root) {
  final categories = root?.arr('groups');
  if (categories == null) return const [];
  final groups = <String, FollowGroup>{};
  for (final category in categories) {
    final o = jObj(category);
    if (o == null || o.str('title') != '我的分组') continue;
    final items = o.arr('group');
    if (items == null) continue;
    for (final item in items) {
      final g = jObj(item);
      if (g == null) continue;
      final gid = firstNonEmpty([g.str('gid'), g.str('id')]);
      final title = g.str('title');
      if (gid.isEmpty || title.isEmpty) continue;
      if (title == '特别关注' || title == '互相关注' || title == '悄悄关注') {
        continue;
      }
      groups.putIfAbsent(gid, () => FollowGroup(gid, title));
    }
  }
  return groups.values.toList();
}

class NearbyPlace {
  const NearbyPlace(this.name, this.lat, this.lon);

  final String name;
  final double lat;
  final double lon;
}

final _nearbyScheme = RegExp(r'qiehuan_\d+_([\d.]+)_([\d.]+)');

/// 城市链接里的坐标：`qiehuan_<id>_<经度>_<纬度>`。
List<NearbyPlace> parseNearbyPlaces(Map<String, dynamic>? root) {
  final cards = root?.obj('data')?.arr('cards');
  if (cards == null) return const [];
  final places = <String, NearbyPlace>{};

  void add(String? name, String? scheme) {
    if (name == null || scheme == null || name.isEmpty || scheme.isEmpty) {
      return;
    }
    String decoded;
    try {
      decoded = Uri.decodeComponent(scheme);
    } on Object {
      decoded = scheme;
    }
    final match = _nearbyScheme.firstMatch(decoded);
    if (match == null) return;
    final lon = double.tryParse(match[1]!);
    final lat = double.tryParse(match[2]!);
    if (lon == null || lat == null) return;
    if (lon == 0 && lat == 0) return;
    final label = name.trim();
    places.putIfAbsent(label, () => NearbyPlace(label, lat, lon));
  }

  for (final card in cards) {
    final groups = jObj(card)?.arr('card_group');
    if (groups == null) continue;
    for (final group in groups) {
      final o = jObj(group);
      if (o == null) continue;
      final tags = o.obj('profile_tag')?.arr('tags');
      if (tags != null) {
        for (final tag in tags) {
          final t = jObj(tag);
          if (t == null) continue;
          add(t.str('display_name'), t.str('tag_scheme'));
        }
      }
      final items = o.arr('group');
      if (items == null) continue;
      for (final item in items) {
        final i = jObj(item);
        if (i == null) continue;
        add(i.str('title_sub'), i.str('scheme'));
      }
    }
  }
  return places.values.toList();
}

/// 微博时间 → 毫秒时间戳。
///
/// 认毫秒数、`EEE MMM dd HH:mm:ss Z yyyy`，以及 m.weibo.cn 那几种人读格式：
/// `刚刚` / `3分钟前` / `今天 10:23` / `昨天 10:23` / `11-19 10:23` / `2025-11-19`。
int? weiboTimeMillis(String? raw) {
  if (raw == null) return null;
  final text = raw.trim();
  if (text.isEmpty) return null;
  final numeric = int.tryParse(text);
  if (numeric != null) return numeric;
  final absolute = _parseWeiboDate(text);
  if (absolute != null) return absolute.millisecondsSinceEpoch;
  return _parseRelativeWeiboDate(text)?.millisecondsSinceEpoch;
}

/// 接口给的 `created_at` 可能是「1小时前」这种相对串：解析时立刻换算成绝对时间戳，
/// 否则列表在内存里放几小时后还写着「1小时前」。
String normalizeWeiboTime(String raw) {
  final millis = weiboTimeMillis(raw);
  return millis == null ? raw : '$millis';
}

/// 微博时间 → 相对时间。
String formatWeiboTime(String? raw) {
  if (raw == null || raw.trim().isEmpty) return '';
  final millis = weiboTimeMillis(raw);
  if (millis == null) return raw;
  final diff = DateTime.now().millisecondsSinceEpoch - millis;
  if (diff < 60000) return '刚刚';
  if (diff < 3600000) return '${diff ~/ 60000}分钟前';
  if (diff < 86400000) return '${diff ~/ 3600000}小时前';
  final date = DateTime.fromMillisecondsSinceEpoch(millis);
  final now = DateTime.now();
  final month = date.month.toString().padLeft(2, '0');
  final day = date.day.toString().padLeft(2, '0');
  if (date.year == now.year) return '$month-$day';
  return '${date.year}-$month-$day';
}

/// 准确发布时间：今天只给 `10:23`，今年给 `11-19 10:23`，跨年带年份。
String formatWeiboTimeExact(String? raw) {
  final millis = weiboTimeMillis(raw);
  if (millis == null) return '';
  final date = DateTime.fromMillisecondsSinceEpoch(millis);
  final now = DateTime.now();
  final clock =
      '${date.hour.toString().padLeft(2, '0')}:'
      '${date.minute.toString().padLeft(2, '0')}';
  if (date.year == now.year && date.month == now.month && date.day == now.day) {
    return clock;
  }
  final month = date.month.toString().padLeft(2, '0');
  final day = date.day.toString().padLeft(2, '0');
  if (date.year == now.year) return '$month-$day $clock';
  return '${date.year}-$month-$day $clock';
}

/// 卡片上写的是「刚刚 / N分钟前 / N小时前」这类相对时间时，才需要再补一条准确时间。
bool isRelativeWeiboTime(String? raw) {
  final millis = weiboTimeMillis(raw);
  if (millis == null) return false;
  return DateTime.now().millisecondsSinceEpoch - millis < 86400000;
}

/// `刚刚` / `N秒前` / `N分钟前` / `N小时前` / `今天 10:23` / `11-19 10:23`。
DateTime? _parseRelativeWeiboDate(String text) {
  final now = DateTime.now();
  if (text == '刚刚' || text == '现在') return now;

  final relative = RegExp(r'^(\d+)\s*(秒|分钟|小时|天)前$').firstMatch(text);
  if (relative != null) {
    final value = int.tryParse(relative[1]!) ?? 0;
    final unit = switch (relative[2]) {
      '秒' => Duration(seconds: value),
      '分钟' => Duration(minutes: value),
      '小时' => Duration(hours: value),
      _ => Duration(days: value),
    };
    return now.subtract(unit);
  }

  final day = RegExp(r'^(今天|昨天|前天)\s*(\d{1,2}):(\d{2})$').firstMatch(text);
  if (day != null) {
    final back = switch (day[1]) {
      '昨天' => 1,
      '前天' => 2,
      _ => 0,
    };
    final base = DateTime(
      now.year,
      now.month,
      now.day,
    ).subtract(Duration(days: back));
    return DateTime(
      base.year,
      base.month,
      base.day,
      int.parse(day[2]!),
      int.parse(day[3]!),
    );
  }

  final monthDay = RegExp(
    r'^(\d{1,2})-(\d{1,2})(?:\s+(\d{1,2}):(\d{2}))?$',
  ).firstMatch(text);
  if (monthDay != null) {
    final month = int.parse(monthDay[1]!);
    final dayOfMonth = int.parse(monthDay[2]!);
    final hour = int.tryParse(monthDay[3] ?? '') ?? 0;
    final minute = int.tryParse(monthDay[4] ?? '') ?? 0;
    var date = DateTime(now.year, month, dayOfMonth, hour, minute);
    // 1 月里看到 12-31，说的是去年。
    if (date.isAfter(now.add(const Duration(days: 1)))) {
      date = DateTime(now.year - 1, month, dayOfMonth, hour, minute);
    }
    return date;
  }

  final full = RegExp(
    r'^(\d{4})-(\d{1,2})-(\d{1,2})(?:[ T](\d{1,2}):(\d{2})(?::(\d{2}))?)?$',
  ).firstMatch(text);
  if (full != null) {
    return DateTime(
      int.parse(full[1]!),
      int.parse(full[2]!),
      int.parse(full[3]!),
      int.tryParse(full[4] ?? '') ?? 0,
      int.tryParse(full[5] ?? '') ?? 0,
      int.tryParse(full[6] ?? '') ?? 0,
    );
  }
  return null;
}

const _months = {
  'jan': 1,
  'feb': 2,
  'mar': 3,
  'apr': 4,
  'may': 5,
  'jun': 6,
  'jul': 7,
  'aug': 8,
  'sep': 9,
  'oct': 10,
  'nov': 11,
  'dec': 12,
};

DateTime? _parseWeiboDate(String text) {
  final parts = text.split(RegExp(r'\s+'));
  if (parts.length < 6) return null;
  // Mon Nov 17 10:23:45 +0800 2025
  final month = _months[parts[1].toLowerCase()];
  final day = int.tryParse(parts[2]);
  final time = parts[3].split(':');
  if (month == null || day == null || time.length < 3) return null;
  final hour = int.tryParse(time[0]);
  final minute = int.tryParse(time[1]);
  final second = int.tryParse(time[2]);
  final year = int.tryParse(parts[5]);
  if (hour == null || minute == null || second == null || year == null) {
    return null;
  }
  var offset = Duration.zero;
  final zone = parts[4];
  if (zone.length == 5 && (zone.startsWith('+') || zone.startsWith('-'))) {
    final zoneHour = int.tryParse(zone.substring(1, 3)) ?? 0;
    final zoneMinute = int.tryParse(zone.substring(3, 5)) ?? 0;
    offset = Duration(hours: zoneHour, minutes: zoneMinute);
    if (zone.startsWith('-')) offset = -offset;
  }
  final local = DateTime.utc(year, month, day, hour, minute, second);
  return local.subtract(offset);
}
