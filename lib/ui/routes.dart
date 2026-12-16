import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:prism_ui/prism_ui.dart';
import 'package:provider/provider.dart';

import '../data/follow_tags.dart';
import '../data/links.dart';
import '../data/models.dart';
import '../data/repo.dart';
import '../data/store.dart';
import '../data/super_topic_id.dart';
import 'nav.dart';
import 'pages/chat_page.dart' as chat;
import 'pages/compose_page.dart';
import 'pages/detail_page.dart';
import 'pages/dock_glass_settings_page.dart';
import 'pages/edit_history_page.dart';
import 'pages/font_settings_page.dart';
import 'pages/hot_search_page.dart';
import 'pages/image_viewer_page.dart';
import 'pages/library_pages.dart';
import 'pages/likes_page.dart';
import 'pages/login_page.dart';
import 'pages/messages_page.dart';
import 'pages/nearby_page.dart';
import 'pages/notice_center_page.dart';
import 'pages/profile_page.dart';
import 'pages/relations_page.dart';
import 'pages/replies_page.dart';
import 'pages/search_page.dart';
import 'pages/settings_page.dart';
import 'pages/super_topic_hub_page.dart';
import 'pages/super_topic_page.dart';
import 'pages/video_page.dart';
import 'pages/vote_page.dart';
import 'pages/web_page.dart';
import 'widgets/common.dart';
import 'widgets/copy_dialog.dart';
import 'widgets/image_actions.dart';
import 'widgets/video_actions.dart';

void openStatus(BuildContext context, Status status) {
  openStatusById(context, status.id, status.mid, status: status);
}

/// 微博详情：平板双栏时进右栏，手机整页推入。
///
/// [status] 是列表里那一条：详情页先拿它把界面铺出来，再在后台回源刷新。
/// 分栏时右栏点开就有内容，不用对着空白的右半边等接口。
void openStatusById(
  BuildContext context,
  String id,
  String mid, {
  Status? status,
}) {
  if (id.isEmpty) return;
  openDetail(
    context,
    DetailPage(statusId: id, mid: mid, status: status),
    selection: id,
  );
}

void openUser(BuildContext context, User user) {
  if (user.id.isEmpty) return;
  openUserById(context, user.id);
}

void openUserById(BuildContext context, String uid) {
  if (uid.isEmpty) return;
  openDetail(context, ProfilePage(uid: uid), selection: uid);
}

void openImages(
  BuildContext context, {
  required List<Pic> pics,
  int index = 0,
  double sourceCornerRadius = AppCorner.md,
  Status? status,
  List<String> statusIds = const [],
  List<Status?> statuses = const [],
}) {
  if (pics.isEmpty) return;
  // 有正文就给看图页底部的简略框：整组图同属一条微博时用 [status]，
  // 个人页相册 / 我的赞图片这类一屏图来自很多条微博的，按张给 [statusIds] / [statuses]。
  final ids = statusIds.isNotEmpty
      ? statusIds
      : statuses.any((s) => s != null && s.id.isNotEmpty)
      ? [for (final s in statuses) s?.id ?? '']
      : status == null
      ? const <String>[]
      : List<String>.filled(pics.length, status.id);
  final hasTarget =
      ids.any((id) => id.isNotEmpty) ||
      statuses.any((s) => s != null && s.id.isNotEmpty) ||
      status != null;
  Navigator.of(context).push<void>(
    ImageViewerRoute(
      pics: pics,
      initialIndex: index.clamp(0, pics.length - 1),
      sourceCornerRadius: sourceCornerRadius,
      status: status,
      statusIds: ids,
      statuses: statuses,
      onOpenStatus: !hasTarget
          ? null
          : (at) {
              if (at >= 0 && at < statuses.length) {
                final item = statuses[at];
                if (item != null && item.id.isNotEmpty) {
                  openStatus(context, item);
                  return;
                }
              }
              if (status != null) {
                openStatusById(context, status.id, status.mid, status: status);
                return;
              }
              final id = at >= 0 && at < ids.length ? ids[at] : '';
              if (id.isNotEmpty) openStatusById(context, id, id);
            },
    ),
  );
}

void openVideo(BuildContext context, VideoInfo video) {
  openVideos(context, [video]);
}

/// 打开播放页并带上整条微博的视频序列：多视频微博从这里左右切、
/// 播完自动接下一段，而不是只能看第一个。
void openVideos(
  BuildContext context,
  List<VideoInfo> videos, {
  int index = 0,
}) {
  if (videos.isEmpty) return;
  final picked = videos[index.clamp(0, videos.length - 1)];
  final playable = [
    for (final video in videos)
      if (video.url.isNotEmpty) video,
  ];
  if (playable.isEmpty) return;
  final start = playable.indexOf(picked);
  pushPage(
    context,
    VideoPage(videos: playable, initialIndex: start < 0 ? 0 : start),
    // 播放页是全屏黑底、还会强制横屏，不进限宽内容列。
    capped: false,
  );
}

void openSearch(BuildContext context, {String query = ''}) {
  pushPage(context, SearchPage(initialQuery: query));
}

/// 打开完整热搜榜。选中某一条时返回它的标题，发现页拿到后直接发起搜索。
Future<String?> openHotBoard(
  BuildContext context, {
  HotBoard board = HotBoard.realtime,
}) {
  return pushPage<String>(context, HotSearchPage(initialBoard: board));
}

void openTopic(BuildContext context, String query) {
  pushPage(context, TopicPage(query: query));
}

Future<void> openSuperTopic(BuildContext context, String containerId) {
  final id = normalizedSuperTopicId(containerId) ?? containerId;
  return openDetail(context, SuperTopicScreen(containerId: id), selection: id);
}

void openSuperTopicHub(BuildContext context) {
  pushPage(context, const SuperTopicHubPage());
}

void openVote(BuildContext context, String voteId, {Status? status}) {
  openDetail(
    context,
    VotePage(voteId: voteId, status: status),
    selection: voteId,
  );
}

Future<void> openWeb(BuildContext context, String url, {String title = '网页'}) {
  if (url.isEmpty) return Future<void>.value();
  return pushPage<void>(context, WebPage(url: url, title: title));
}

void openLogin(BuildContext context, {bool addAccount = false}) {
  pushPage(context, LoginPage(addAccount: addAccount));
}

Future<bool?> openCompose(
  BuildContext context, {
  String initialText = '',
  List<String> initialImages = const [],
  int? draftTime,
}) {
  final repo = context.read<Repo>();
  if (!repo.hasSession()) {
    showHoboToast(context, '纯本地模式不能发微博，登录后可用', level: BannerLevel.warning);
    openLogin(context);
    return Future<bool?>.value();
  }
  return pushPage<bool>(
    context,
    ComposePage(
      initialText: initialText,
      initialImages: initialImages,
      draftTime: draftTime,
    ),
  );
}

void openSettings(BuildContext context) {
  pushPage(context, SettingsPage());
}

void openNoticeCenter(BuildContext context) {
  pushPage(context, const NoticeCenterPage());
}

void openFontSettings(BuildContext context) {
  pushPage(context, const FontSettingsPage());
}

void openDockGlassSettings(BuildContext context) {
  pushPage(context, const DockGlassSettingsPage(), dragBack: false);
}

void openAccounts(BuildContext context) {
  pushPage(context, AccountsPage());
}

void openFavorites(BuildContext context) {
  pushPage(context, FavoritesPage());
}

void openLikes(
  BuildContext context, {
  String uid = '',
  String name = '',
  bool isSelf = true,
  LikesTab initialTab = LikesTab.weibo,
}) {
  pushPage(
    context,
    LikesPage(uid: uid, name: name, isSelf: isSelf, initialTab: initialTab),
  );
}

void openHistory(BuildContext context) {
  pushPage(context, HistoryPage());
}

void openDrafts(BuildContext context) {
  pushPage(context, DraftsPage());
}

void openAbout(BuildContext context) {
  pushPage(context, AboutPage());
}

void openNearby(BuildContext context) {
  pushPage(context, NearbyPage());
}

void openNearbyCities(BuildContext context) {
  pushPage(context, NearbyCitiesPage());
}

void openChat(
  BuildContext context, {
  required String uid,
  required String gid,
  required String name,
  String avatar = '',
}) {
  pushPage(
    context,
    chat.ChatPage(uid: uid, gid: gid, name: name, avatar: avatar),
  );
}

void openMessages(BuildContext context) {
  pushPage(context, MessagesPage());
}

void openRelations(
  BuildContext context, {
  required String uid,
  required String name,
  required RelationKind kind,
}) {
  pushPage(
    context,
    RelationsPage(uid: uid, name: name, kind: kind),
  );
}

void openEditHistory(BuildContext context, String mid) {
  if (mid.isEmpty) return;
  pushPage(context, EditHistoryPage(mid: mid));
}

void openStatusEditHistory(BuildContext context, Status status) {
  openEditHistory(context, status.mid.isNotEmpty ? status.mid : status.id);
}

/// 「共 N 条回复」：展开这一层的全部回复。
void openReplies(
  BuildContext context, {
  required String statusId,
  required String mid,
  required Comment comment,
  String authorId = '',
}) {
  openDetail(
    context,
    RepliesPage(
      statusId: statusId,
      mid: mid,
      comment: comment,
      authorId: authorId,
    ),
    selection: comment.id,
  );
}

void copyText(BuildContext context, String text) {
  Clipboard.setData(ClipboardData(text: text));
  showHoboToast(context, '已复制');
}

/// 一条微博可复制的正文：正文 + 转发的原文，和官方「复制」拼出来的一致。
String statusCopyText(Status status) {
  final body = status.plainText.trim();
  final retweeted = status.retweeted;
  if (retweeted == null) return body;
  final name = retweeted.user?.name ?? '';
  final quoted = retweeted.plainText.trim();
  final line = name.isEmpty ? quoted : '//@$name：$quoted';
  return [body, line].where((part) => part.isNotEmpty).join('\n\n');
}

/// 评论的长按菜单：回复、复制（可框选）。
Future<void> showCommentActions(
  BuildContext context,
  Comment comment, {
  VoidCallback? onReply,
}) async {
  final name = comment.user?.name ?? '';
  await showHoboActionSheet(
    context,
    title: name.isEmpty ? '评论' : '@$name',
    actions: [
      if (onReply != null) ('回复', onReply),
      ('复制评论', () => showHoboCopyDialog(context, comment.plainText)),
    ],
  );
}

/// 正文里的链接最终该进哪个页面。
Future<void> handleLink(BuildContext context, String raw) async {
  var url = raw.trim();
  if (url.isEmpty) return;
  url = unwrapSinaUrl(url) ?? url;
  final resolved = resolveWeiboLink(url) ?? url;
  final repo = context.read<Repo>();

  final superTopic = superTopicId(resolved);
  if (superTopic != null) {
    openSuperTopic(context, superTopic);
    return;
  }
  final statusId = weiboStatusId(resolved);
  if (statusId != null) {
    openStatusById(context, statusId, statusId);
    return;
  }
  final uid = weiboUserId(resolved);
  if (uid != null) {
    openUserById(context, uid);
    return;
  }
  final mention =
      weiboMentionName(resolved) ??
      (url.startsWith('@') && url.length > 1 ? url.substring(1).trim() : null);
  if (mention != null && mention.isNotEmpty) {
    String? found;
    try {
      found = await repo.uidForName(mention);
    } on Object {
      found = null;
    }
    if (context.mounted) {
      if (found != null && found.isNotEmpty) {
        openUserById(context, found);
      } else {
        openSearch(context, query: '@$mention');
      }
    }
    return;
  }
  final topic = weiboTopicQuery(resolved);
  if (topic != null) {
    openTopic(context, topic);
    return;
  }
  final voteId = extractVoteId(resolved);
  if (voteId != null) {
    openVote(context, voteId);
    return;
  }
  if (isImageLink(resolved)) {
    openImages(
      context,
      pics: [Pic(thumb: resolved, large: resolved)],
    );
    return;
  }
  if (isVideoLink(resolved)) {
    openVideo(context, VideoInfo(title: '', cover: '', url: resolved));
    return;
  }
  if (isWeiboShortLink(resolved)) {
    final target = await repo.resolveShortUrl(resolved);
    if (context.mounted) {
      if (target != resolved) {
        await handleLink(context, target);
      } else {
        openWeb(context, resolved);
      }
    }
    return;
  }
  if (context.mounted) openWeb(context, resolved);
}

/// 微博卡片的「更多」：收藏、复制、编辑记录、标记、删除。
Future<void> showStatusActions(BuildContext context, Status status) async {
  final repo = context.read<Repo>();
  final tags = context.read<FollowTags>();
  final store = context.read<Store>();
  final favorited = repo.isFavorited(status.id) || status.favorited;
  final own = repo.session?.uid.isNotEmpty == true &&
      repo.session?.uid == status.user?.id;
  final tag = tags.tagOf(status.user?.id ?? '');
  final actions = <(String, VoidCallback)>[
    (
      favorited ? '取消收藏' : '收藏',
      () async {
        // 本机立刻生效；登录态下顺带写一次微博收藏夹，写失败只提示不回滚。
        final result = await repo.toggleFavorite(status);
        if (!context.mounted) return;
        final label = result.favorited ? '已收藏' : '已取消收藏';
        final error = result.syncError;
        showHoboToast(
          context,
          error == null ? label : '$label，微博收藏失败：$error',
          level: error == null ? BannerLevel.info : BannerLevel.warning,
        );
      },
    ),
    (
      '复制正文',
      () => showHoboCopyDialog(context, statusCopyText(status)),
    ),
    (
      '复制链接',
      () => copyText(context, 'https://m.weibo.cn/detail/${status.id}'),
    ),
    if (status.pics.length > 1)
      (
        '一键保存所有图片（${status.pics.length} 张）',
        () => unawaited(saveAllImagesToGallery(context, status.pics)),
      )
    else if (status.pics.length == 1)
      (
        '保存图片',
        () => unawaited(saveAllImagesToGallery(context, status.pics)),
      )
    else if ((status.retweeted?.pics.length ?? 0) > 1)
      (
        '一键保存原博所有图片（${status.retweeted!.pics.length} 张）',
        () => unawaited(
          saveAllImagesToGallery(context, status.retweeted!.pics),
        ),
      )
    else if (status.retweeted?.pics.length == 1)
      (
        '保存原博图片',
        () => unawaited(
          saveAllImagesToGallery(context, status.retweeted!.pics),
        ),
      ),
    if (status.videos.length > 1)
      (
        '一键保存全部视频（${status.videos.length} 个）',
        () => unawaited(saveAllVideosToGallery(context, status.videos)),
      )
    else if (status.videos.length == 1)
      (
        '保存视频',
        () => unawaited(saveAllVideosToGallery(context, status.videos)),
      )
    else if ((status.retweeted?.videos.length ?? 0) > 1)
      (
        '一键保存原博全部视频（${status.retweeted!.videos.length} 个）',
        () => unawaited(
          saveAllVideosToGallery(context, status.retweeted!.videos),
        ),
      )
    else if (status.retweeted?.videos.length == 1)
      (
        '保存原博视频',
        () => unawaited(
          saveAllVideosToGallery(context, status.retweeted!.videos),
        ),
      ),
    if (status.isEdited)
      (
        '查看编辑历史',
        () => openStatusEditHistory(context, status),
      )
    else if (status.retweeted?.isEdited == true)
      (
        '查看原博编辑历史',
        () => openStatusEditHistory(context, status.retweeted!),
      ),
    if (status.user != null && status.user!.id.isNotEmpty)
      (
        tag == FollowTag.special ? '取消特别关注' : '标记特别关注',
        () {
          final nextTag = tag == FollowTag.special ? null : FollowTag.special;
          tags.set(status.user!.id, nextTag);
          if (nextTag == null) {
            repo.removeTaggedUser(status.user!.id);
          } else {
            repo.rememberTaggedUser(status.user!);
          }
          showHoboToast(
            context,
            tag == FollowTag.special ? '已取消特别关注' : '已标记特别关注',
          );
        },
      ),
    if (own)
      (
        '删除这条微博',
        () async {
          final ok = await showHoboConfirm(
            context,
            title: '删除这条微博？',
            destructive: true,
            confirmText: '删除',
          );
          if (ok != true) return;
          if (!context.mounted) return;
          try {
            await repo.deleteStatus(status.id, mid: status.mid);
            if (context.mounted) showHoboToast(context, '已删除');
          } on Object catch (e) {
            if (context.mounted) {
              showHoboToast(context, e.toString(), level: BannerLevel.error);
            }
          }
        },
      ),
    if (store.isFavorite(status.id))
      ('移出本地收藏', () {
        store.removeFavorite(status.id);
        showHoboToast(context, '已移出收藏');
      }),
  ];
  await showHoboActionSheet(context, title: '更多操作', actions: actions);
}
