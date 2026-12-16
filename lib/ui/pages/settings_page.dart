import 'package:flutter/widgets.dart';
import 'package:prism_ui/icons/icons.dart';
import 'package:prism_ui/prism_ui.dart';
import 'package:provider/provider.dart';

import '../../data/api.dart';
import '../../data/app_icon.dart';
import '../../data/font_scale.dart';
import '../../data/image_disk_cache.dart';
import '../../data/models.dart';
import '../../data/notice_center.dart';
import '../../data/repo.dart';
import '../../data/settings.dart';
import '../../data/store.dart';
import '../../data/update.dart';
import '../routes.dart';
import '../widgets/app_icon.dart';
import '../widgets/capsule.dart';
import '../widgets/comment_tile.dart';
import '../widgets/common.dart';
import '../widgets/glyphs.dart';
import '../widgets/remote_image.dart';
import '../widgets/update_dialog.dart';

/// 设置。分组照 Kotlin 版：外观 / 浏览 / 互动 / 更新 / 数据 / 账号 / 关于。
class SettingsPage extends StatefulWidget {
  const SettingsPage({super.key});

  @override
  State<SettingsPage> createState() => _SettingsPageState();
}

class _SettingsPageState extends State<SettingsPage> {
  bool _checkingUpdate = false;

  @override
  Widget build(BuildContext context) {
    final settings = context.watch<Settings>();
    final repo = context.watch<Repo>();
    final session = repo.session;
    return HoboPage(
      title: '设置',
      leading: const HoboBackButton(),
      body: ListView(
        padding: EdgeInsets.fromLTRB(
          0,
          pageTopInset(context),
          0,
          pageBottomInset(context),
        ),
        children: [
          _AccountCard(
            session: session,
            onLogin: () => openLogin(context),
            onAccounts: () => openAccounts(context),
            onProfile: session == null
                ? null
                : () => openUserById(context, session.uid),
          ),
          HoboSection(
            title: '外观',
            children: [
              HoboRow(
                title: '深色模式',
                subtitle: switch (settings.darkMode) {
                  1 => '浅色',
                  2 => '深色',
                  _ => '跟随系统',
                },
                leading: const GlyphIcon(HoboGlyphs.moon, size: 20),
                showChevron: true,
                onPressed: () => _pickDarkMode(settings),
              ),
              HoboRow(
                title: '字体与字号',
                subtitle: _fontSummary(settings),
                leading: const GlyphIcon(HoboGlyphs.textSize, size: 20),
                showChevron: true,
                onPressed: () => openFontSettings(context),
              ),
              HoboRow(
                title: '强调色',
                subtitle: _accentLabel(settings.accentColor),
                leading: const GlyphIcon(HoboGlyphs.palette, size: 20),
                showChevron: true,
                onPressed: () => _pickAccent(settings),
              ),
              HoboRow(
                title: '卡片跟随壁纸取色',
                subtitle: '用壁纸色调给页面和卡片上色（Android 12+）',
                leading: const GlyphIcon(HoboGlyphs.palette, size: 20),
                trailing: Switch(
                  value: settings.monetCards,
                  onChanged: settings.applyMonetCards,
                ),
              ),
              HoboRow(
                title: '模糊效果',
                subtitle: '顶栏与玻璃面的实时模糊',
                leading: const GlyphIcon(Glyphs.eye, size: 20),
                trailing: Switch(
                  value: settings.blurEffects,
                  onChanged: settings.applyBlurEffects,
                ),
              ),
              HoboRow(
                title: '底栏液态玻璃样式',
                subtitle: dockGlassSummary(
                  blurEffects: settings.blurEffects,
                  style: settings.dockGlassStyle,
                  frost: settings.dockFrostAmount,
                  refraction: settings.dockRefractionAmount,
                ),
                leading: const GlyphIcon(Glyphs.eye, size: 20),
                showChevron: true,
                onPressed: () => openDockGlassSettings(context),
              ),
              // 这一行要"开关也点得动、整行也能点开三选一"：`HoboRow` 自己带
              // `onPressed` 时，里面的 `PressSurface` 会在按下时先抢走点击，
              // 尾部开关永远收不到。所以开关留给 `Switch`，整行的手势留在外面。
              GestureDetector(
                behavior: HitTestBehavior.opaque,
                onTap: () => _pickTabletLayout(settings),
                child: HoboRow(
                  title: '平板模式',
                  subtitle: _tabletSummary(context, settings),
                  leading: const GlyphIcon(HoboGlyphs.tablet, size: 20),
                  trailing: Switch(
                    value: context.usesNavigationRail,
                    onChanged: (on) => settings.applyTabletLayout(
                      on ? TabletLayout.tablet : TabletLayout.phone,
                    ),
                  ),
                  showChevron: true,
                ),
              ),
              HoboRow(
                title: '应用图标',
                subtitle: settings.iconShape.label,
                leading: HoboAppIcon(size: 22, shape: settings.iconShape),
                showChevron: true,
                onPressed: () => _pickIconShape(settings),
              ),
            ],
          ),
          HoboSection(
            title: '浏览',
            children: [
              HoboRow(
                title: '微博页栏目',
                subtitle: settings.visibleFeedTabs == null
                    ? '全部栏目'
                    : '已选 ${settings.visibleFeedTabs!.length} 个栏目',
                leading: const GlyphIcon(HoboGlyphs.list, size: 20),
                showChevron: true,
                onPressed: () => _pickFeedTabs(settings),
              ),
              HoboRow(
                title: '本地关注取数账号',
                subtitle: settings.localFollowUid.isEmpty
                    ? '跟随当前账号'
                    : _accountName(repo, settings.localFollowUid),
                leading: const GlyphIcon(HoboGlyphs.person, size: 20),
                showChevron: true,
                onPressed: () => _pickLocalFollowAccount(repo, settings),
              ),
              HoboRow(
                title: '附近城市',
                subtitle: settings.nearbyCustom
                    ? settings.nearbyPlaceName
                    : '跟随设备定位',
                leading: const GlyphIcon(HoboGlyphs.location, size: 20),
                showChevron: true,
                onPressed: () => openNearby(context),
              ),
              HoboRow(
                title: '热搜榜',
                subtitle: settings.hotBoards.isEmpty
                    ? '已隐藏'
                    : settings.hotBoards.map((b) => b.label).join('、'),
                leading: const GlyphIcon(HoboGlyphs.trending, size: 20),
                showChevron: true,
                onPressed: () => _pickHotBoards(settings),
              ),
              HoboRow(
                title: '看图默认画质',
                subtitle: settings.imageBrowseQuality.label,
                leading: const GlyphIcon(HoboGlyphs.image, size: 20),
                showChevron: true,
                onPressed: () => _pickImageQuality(settings),
              ),
              HoboRow(
                title: '视频倍速',
                subtitle: settings.videoSpeed == VideoSpeed.normal
                    ? '原速播放'
                    : '默认 ${settings.videoSpeed.label}',
                leading: const GlyphIcon(HoboGlyphs.play, size: 20),
                showChevron: true,
                onPressed: () => _pickVideoSpeed(settings),
              ),
            ],
          ),
          HoboSection(
            title: '互动',
            children: [
              HoboRow(
                title: '点赞前确认',
                subtitle: '点爱心后先问一句，避免手滑',
                leading: const GlyphIcon(HoboGlyphs.like, size: 20),
                trailing: Switch(
                  value: settings.confirmLike,
                  onChanged: settings.applyConfirmLike,
                ),
              ),
              HoboRow(
                title: '收藏同步到微博',
                subtitle: '收藏时同时写进微博收藏夹，网页版也看得到',
                leading: const GlyphIcon(HoboGlyphs.star, size: 20),
                trailing: Switch(
                  value: settings.favoriteSync,
                  onChanged: settings.applyFavoriteSync,
                ),
              ),
              HoboRow(
                title: '底栏「我」显示头像',
                leading: const GlyphIcon(HoboGlyphs.person, size: 20),
                trailing: Switch(
                  value: settings.profileTabAvatar,
                  onChanged: settings.applyProfileTabAvatar,
                ),
              ),
              HoboRow(
                title: '长按「我」快捷切号',
                leading: const GlyphIcon(HoboGlyphs.people, size: 20),
                trailing: Switch(
                  value: settings.quickSwitchAccount,
                  onChanged: settings.applyQuickSwitchAccount,
                ),
              ),
            ],
          ),
          // 通知：评论 / 赞的通知都在通知中心里，这里只管开关与频率。
          Builder(
            builder: (context) {
              final center = context.watch<NoticeCenter>();
              final unread = center.unreadCount;
              return HoboSection(
                title: '通知',
                footer: '通知按账号记在本机：看过的不再计入未读，退出登录后清空。',
                children: [
                  HoboRow(
                    title: '通知中心',
                    subtitle: unread > 0
                        ? '$unread 条未读 · 评论 ${center.unreadOf(NoticeKind.comment)} · '
                              '赞 ${center.unreadOf(NoticeKind.like)}'
                        : (repo.hasSession()
                              ? '评论与赞都集中在这里'
                              : '登录后才会收到通知'),
                    leading: const GlyphIcon(HoboGlyphs.messages, size: 20),
                    showChevron: true,
                    onPressed: () => openNoticeCenter(context),
                  ),
                  HoboRow(
                    title: '评论通知',
                    subtitle: '别人评论你的微博时提醒',
                    leading: const GlyphIcon(HoboGlyphs.comment, size: 20),
                    trailing: Switch(
                      value: settings.notifyComments,
                      onChanged: settings.applyNotifyComments,
                    ),
                  ),
                  HoboRow(
                    title: '点赞通知',
                    subtitle: '别人赞你的微博或评论时提醒',
                    leading: const GlyphIcon(HoboGlyphs.like, size: 20),
                    trailing: Switch(
                      value: settings.notifyLikes,
                      onChanged: settings.applyNotifyLikes,
                    ),
                  ),
                  HoboRow(
                    title: '新通知横幅',
                    subtitle: '应用在前台时从顶上弹一条，点开进通知中心',
                    leading: const GlyphIcon(HoboGlyphs.info, size: 20),
                    trailing: Switch(
                      value: settings.notifyBanner,
                      onChanged: settings.applyNotifyBanner,
                    ),
                  ),
                  HoboRow(
                    title: '自动检查',
                    subtitle: settings.notifyInterval == NotifyInterval.off
                        ? '只在打开通知中心时拉取'
                        : settings.notifyInterval.label,
                    leading: const GlyphIcon(HoboGlyphs.clock, size: 20),
                    showChevron: true,
                    onPressed: () => _pickNotifyInterval(settings),
                  ),
                ],
              );
            },
          ),
          // 评论区样式 + 预览：与 TiebaFrosted 同一套模块——一段胶囊切换 + 一句说明，
          // 预览渲染的就是详情页那个 CommentTile，改完立刻看得到。
          Padding(
            padding: const EdgeInsets.fromLTRB(28, 18, 16, 8),
            child: Text(
              '评论区样式',
              style: AppTextStyle.footnote
                  .of(context, emphasized: true)
                  .copyWith(color: context.colorScheme.onSurfaceVariant),
            ),
          ),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16),
            child: HoboCard(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  HoboCapsule<CommentStyle>(
                    value: settings.commentStyle,
                    onChanged: settings.applyCommentStyle,
                    segments: const [
                      (CommentStyle.card, '卡片'),
                      (CommentStyle.merged, '融合'),
                    ],
                  ),
                  const SizedBox(height: 10),
                  Text(
                    settings.commentStyle.summary,
                    style: AppTextStyle.caption1.of(context).copyWith(
                      color: context.colorScheme.onSurfaceVariant,
                    ),
                  ),
                  const SizedBox(height: 6),
                  Row(
                    children: [
                      Text(
                        '行距与留白',
                        style: AppTextStyle.subheadline.of(context),
                      ),
                      const Spacer(),
                      Text(
                        '${(settings.commentSpacing * 100).round()}%',
                        style: AppTextStyle.caption1.of(context).copyWith(
                          color: context.colorScheme.onSurfaceVariant,
                        ),
                      ),
                      if ((settings.commentSpacing - 1).abs() >= 0.001)
                        TextButton(
                          onPressed: () => settings.applyCommentSpacing(1),
                          child: const Text('重置'),
                        ),
                    ],
                  ),
                  // 滑杆直接调楼间距与楼内留白，下面的预览同一条数值，拖到哪看到哪。
                  Slider(
                    value: settings.commentSpacing.clamp(
                      minCommentSpacing,
                      maxCommentSpacing,
                    ),
                    min: minCommentSpacing,
                    max: maxCommentSpacing,
                    divisions:
                        ((maxCommentSpacing - minCommentSpacing) * 20).round(),
                    onChanged: settings.applyCommentSpacing,
                  ),
                ],
              ),
            ),
          ),
          CommentStylePreview(
            style: settings.commentStyle,
            spacing: settings.commentSpacing,
          ),
          HoboSection(
            title: '更新',
            children: [
              HoboRow(
                title: '自动检查更新',
                subtitle: '启动时检测 GitHub 新版本并在首页提醒',
                leading: const GlyphIcon(HoboGlyphs.refresh, size: 20),
                trailing: Switch(
                  value: settings.autoCheckUpdate,
                  onChanged: settings.applyAutoCheckUpdate,
                ),
              ),
              HoboRow(
                title: '检查更新',
                subtitle: _checkingUpdate
                    ? '正在检查新版本…'
                    : '当前版本 $_version',
                leading: const GlyphIcon(HoboGlyphs.download, size: 20),
                trailing: _checkingUpdate
                    ? const ActivityIndicator(size: 18)
                    : null,
                showChevron: !_checkingUpdate,
                onPressed: _checkUpdate,
              ),
              HoboRow(
                title: 'GitHub 发布页',
                subtitle: '查看最新版本说明与安装包',
                leading: const GlyphIcon(HoboGlyphs.openExternal, size: 20),
                showChevron: true,
                onPressed: () => openReleasePage(context),
              ),
            ],
          ),
          HoboSection(
            title: '数据',
            children: [
              HoboRow(
                title: '我的赞',
                leading: const GlyphIcon(HoboGlyphs.like, size: 20),
                showChevron: true,
                onPressed: () => openLikes(context),
              ),
              HoboRow(
                title: '收藏',
                leading: const GlyphIcon(HoboGlyphs.star, size: 20),
                showChevron: true,
                onPressed: () => openFavorites(context),
              ),
              HoboRow(
                title: '浏览历史',
                leading: const GlyphIcon(HoboGlyphs.clock, size: 20),
                showChevron: true,
                onPressed: () => openHistory(context),
              ),
              HoboRow(
                title: '草稿箱',
                leading: const GlyphIcon(HoboGlyphs.edit, size: 20),
                showChevron: true,
                onPressed: () => openDrafts(context),
              ),
              HoboRow(
                title: '清除接口缓存',
                subtitle: '只清网络缓存，不动登录态',
                leading: const GlyphIcon(HoboGlyphs.delete, size: 20),
                onPressed: () {
                  Api.cache?.clear();
                  ImageDiskCache.clear();
                  PaintingBinding.instance.imageCache.clear();
                  showHoboToast(context, '缓存已清除');
                },
              ),
              HoboRow(
                title: '清除浏览历史',
                leading: const GlyphIcon(HoboGlyphs.delete, size: 20),
                danger: true,
                onPressed: () async {
                  final ok = await showHoboConfirm(
                    context,
                    title: '清除浏览历史？',
                    message: '收藏与草稿不受影响',
                    destructive: true,
                  );
                  if (ok == true && context.mounted) {
                    context.read<Store>().clearHistory();
                    showHoboToast(context, '已清除');
                  }
                },
              ),
            ],
          ),
          HoboSection(
            title: '退出',
            footer: '开启后，在首页按返回键会先弹一次确认；关掉就直接退出。',
            children: [
              HoboRow(
                title: '退出前二次确认',
                subtitle: '避免误按返回键把正在看的东西关掉',
                leading: const GlyphIcon(HoboGlyphs.logout, size: 20),
                trailing: Switch(
                  value: settings.confirmExit,
                  onChanged: settings.applyConfirmExit,
                ),
              ),
            ],
          ),
          HoboSection(
            title: '关于',
            children: [
              const HoboRow(
                title: 'Hobo',
                subtitle: 'prism 设计语言的微博客户端',
                showChevron: false,
              ),
              HoboRow(
                title: '关于 Hobo',
                leading: const GlyphIcon(HoboGlyphs.info, size: 20),
                showChevron: true,
                onPressed: () => openAbout(context),
              ),
              HoboRow(
                title: '捐赠',
                subtitle: '感谢支持，请作者喝杯水',
                leading: const GlyphIcon(HoboGlyphs.like, size: 20),
                showChevron: true,
                onPressed: _showDonation,
              ),
            ],
          ),
          if (session != null)
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
              child: HoboCard(
                onPressed: () => _logout(repo),
                child: Row(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    GlyphIcon(
                      HoboGlyphs.logout,
                      size: 18,
                      color: context.colorScheme.error,
                    ),
                    const SizedBox(width: 8),
                    Text(
                      '退出登录',
                      style: AppTextStyle.body.of(context).copyWith(
                        color: context.colorScheme.error,
                      ),
                    ),
                  ],
                ),
              ),
            ),
        ],
      ),
    );
  }

  String get _version => Updater.versionLabel;

  /// 「平板模式」的副标题：说清现在是什么形态、为什么。
  String _tabletSummary(BuildContext context, Settings settings) {
    final tablet = context.usesNavigationRail;
    return switch (settings.tabletLayout) {
      TabletLayout.auto => tablet
          ? '跟随屏幕 · 当前是平板形态（侧栏${context.canShowTwoPane ? ' + 双栏' : ''}）'
          : '跟随屏幕 · 当前是手机形态（底栏 + 单栏）',
      TabletLayout.tablet => '已强制平板：窄屏也用侧栏，宽 ≥ 720dp 才开双栏',
      TabletLayout.phone => '已强制手机：平板也用底栏 + 单栏',
    };
  }

  String _fontSummary(Settings settings) {
    String pct(FontCategory category) =>
        '${(settings.tuningOf(category).scale * 100).round()}%';
    final scalePct = (settings.fontScale * 100).round();
    if (scalePct != 100) {
      return '全局 $scalePct% · 正文 ${pct(FontCategory.body)} · '
          '评论 ${pct(FontCategory.comment)} · 楼中楼 ${pct(FontCategory.subcomment)}';
    }
    return '正文 ${pct(FontCategory.body)} · '
        '转发 ${pct(FontCategory.retweet)} · '
        '评论 ${pct(FontCategory.comment)} · '
        '楼中楼 ${pct(FontCategory.subcomment)}';
  }

  String _accentLabel(int argb) {
    if (argb == 0) return '跟随壁纸（Monet）';
    if (argb == accentHueCycle) return 'Jeb_ · 色相缓慢循环';
    for (final preset in accentPresets) {
      if (preset.argb != 0 &&
          preset.argb != accentHueCycle &&
          (preset.argb | 0xFF000000) == argb) {
        return preset.label;
      }
    }
    final hex = (argb & 0xFFFFFF).toRadixString(16).padLeft(6, '0');
    return '自定义 #${hex.toUpperCase()}';
  }

  String _accountName(Repo repo, String uid) {
    for (final account in repo.store.accounts()) {
      if (account.uid == uid) {
        return account.name.isEmpty ? account.uid : account.name;
      }
    }
    return uid;
  }

  Future<void> _pickDarkMode(Settings settings) async {
    final pick = await showHoboActionSheet(
      context,
      title: '深色模式',
      actions: [
        ('跟随系统', () => settings.applyDarkMode(0)),
        ('浅色', () => settings.applyDarkMode(1)),
        ('深色', () => settings.applyDarkMode(2)),
      ],
    );
    pick;
  }

  Future<void> _pickAccent(Settings settings) async {
    final picked = await showFloatingDialog<int>(
      context: context,
      child: _AccentDialog(current: settings.accentColor),
    );
    if (picked != null) settings.applyAccentColor(picked);
  }

  Future<void> _pickFeedTabs(Settings settings) async {
    final repo = context.read<Repo>();
    var groups = const <FollowGroup>[];
    try {
      groups = await repo.followGroups();
    } on Object {
      groups = const [];
    }
    if (!mounted) return;
    // 顺序和首页栏目条一致；「原创」还没有独立数据源，先不放进来。
    const order = [
      FeedTabItem.follow,
      FeedTabItem.recommend,
      FeedTabItem.circle,
      FeedTabItem.special,
      FeedTabItem.secret,
      FeedTabItem.local,
      FeedTabItem.favorites,
      FeedTabItem.nearby,
    ];
    final options = <FeedTabSelection>[
      for (final item in order) FeedTabSelection(item),
      for (final group in groups) FeedTabSelection(FeedTabItem.group, group),
    ];
    final saved = settings.visibleFeedTabs;
    final initial = saved ?? {for (final option in options) option.key};
    final picked = await showFloatingDialog<Set<String>>(
      context: context,
      child: _FeedTabsDialog(options: options, selected: initial),
    );
    if (picked == null || !mounted) return;
    // 本次没拉到的关注分组（接口失败）不要因为保存而从已选里消失。
    final known = {for (final option in options) option.key};
    final kept = saved?.where((key) => !known.contains(key)) ?? const <String>{};
    final keys = {...picked, ...kept};
    settings.applyVisibleFeedTabs(keys);
    if (!keys.contains(settings.feedTab.key)) {
      final fallback = options.firstWhere(
        (option) => keys.contains(option.key),
        orElse: () => options.first,
      );
      settings.applyFeedTab(fallback);
      settings.applyFeedTabKey(fallback.key);
    }
  }

  Future<void> _pickLocalFollowAccount(Repo repo, Settings settings) async {
    final accounts = repo.store.accounts();
    await showHoboActionSheet(
      context,
      title: '本地关注取数账号',
      actions: [
        ('跟随当前账号', () => settings.applyLocalFollowUid('')),
        for (final account in accounts)
          (
            account.name.isEmpty ? account.uid : account.name,
            () => settings.applyLocalFollowUid(account.uid),
          ),
      ],
    );
  }

  Future<void> _pickHotBoards(Settings settings) async {
    final selected = {...settings.hotBoards};
    await showFloatingDialog<void>(
      context: context,
      child: _HotBoardDialog(selected: selected, settings: settings),
    );
  }

  Future<void> _pickIconShape(Settings settings) async {
    final picked = await showHoboChoices<AppIconShape>(
      context,
      title: '应用图标',
      choices: [
        for (final shape in AppIconShape.values)
          HoboChoice(
            value: shape,
            label: shape.label,
            subtitle: shape.hint,
            leading: HoboAppIcon(size: 30, shape: shape),
            selected: shape == settings.iconShape,
          ),
      ],
    );
    if (picked == null) return;
    settings.applyIconShape(picked);
    final applied = await AppIcon.apply(picked);
    if (!mounted) return;
    if (applied == null) {
      showHoboToast(
        context,
        '已记住选择，但这台设备不支持改桌面图标',
        level: BannerLevel.warning,
      );
    } else {
      showHoboToast(context, '已切换为${applied.label}，回桌面看看');
    }
  }

  Future<void> _pickImageQuality(Settings settings) async {
    await showHoboActionSheet(
      context,
      title: '看图默认画质',
      actions: [
        for (final quality in ImageBrowseQuality.values)
          (quality.label, () => settings.applyImageBrowseQuality(quality)),
      ],
    );
  }

  Future<void> _pickNotifyInterval(Settings settings) async {
    await showHoboActionSheet(
      context,
      title: '自动检查通知',
      actions: [
        for (final interval in NotifyInterval.values)
          (
            interval == NotifyInterval.off ? '关闭（只在下拉时拉取）' : interval.label,
            () => settings.applyNotifyInterval(interval),
          ),
      ],
    );
  }

  Future<void> _pickVideoSpeed(Settings settings) async {
    await showHoboActionSheet(
      context,
      title: '视频倍速',
      actions: [
        for (final speed in VideoSpeed.values)
          (
            speed == VideoSpeed.normal ? '${speed.label}（原速）' : speed.label,
            () => settings.applyVideoSpeed(speed),
          ),
      ],
    );
  }

  /// 选屏幕形态：跟随屏幕 / 总是平板 / 总是手机。
  Future<void> _pickTabletLayout(Settings settings) async {
    final picked = await showHoboChoices<TabletLayout>(
      context,
      title: '平板模式',
      choices: [
        for (final option in TabletLayout.values)
          HoboChoice(
            value: option,
            label: option.label,
            subtitle: switch (option) {
              TabletLayout.auto => '按屏幕尺寸自动切换：短边 ≥ 600dp 用平板形态',
              TabletLayout.tablet => '任何屏幕都用侧栏；宽 ≥ 720dp 时再开双栏',
              TabletLayout.phone => '任何屏幕都用底栏 + 单栏，铺满整屏',
            },
            selected: option == settings.tabletLayout,
          ),
      ],
    );
    if (picked == null) return;
    settings.applyTabletLayout(picked);
  }

  Future<void> _checkUpdate() async {
    if (_checkingUpdate) return;
    setState(() => _checkingUpdate = true);
    try {
      final settings = context.read<Settings>();
      final result = await Updater.checkForUpdate(
        settings: settings,
        force: true,
      );
      if (!mounted) return;
      if (result.hasUpdate) {
        final info = result.update!;
        final action = await showUpdateDialog(
          context,
          info,
          currentVersion: result.currentVersion,
          showDontRemind: false,
        );
        if (mounted && action.update) {
          await openReleasePage(context, info);
        }
      } else if (result.error != null) {
        showHoboToast(context, result.error!, level: BannerLevel.warning);
      } else {
        showHoboToast(context, '当前已是最新版本（v${result.currentVersion}）');
      }
    } finally {
      if (mounted) setState(() => _checkingUpdate = false);
    }
  }

  Future<void> _showDonation() async {
    await showFloatingDialog<void>(
      context: context,
      child: const _DonationDialog(),
    );
  }

  Future<void> _logout(Repo repo) async {
    final ok = await showHoboConfirm(
      context,
      title: '退出登录？',
      message: '收藏、草稿与浏览历史会保留',
      destructive: true,
      confirmText: '退出',
    );
    if (ok != true) return;
    await repo.logout();
    if (!mounted) return;
    context.read<Settings>().applyLocalMode(true);
    await repo.enterLocalMode();
    if (mounted) showHoboToast(context, '已退出登录');
  }
}

class _AccountCard extends StatelessWidget {
  const _AccountCard({
    required this.session,
    required this.onLogin,
    required this.onAccounts,
    this.onProfile,
  });

  final Session? session;
  final VoidCallback onLogin;
  final VoidCallback onAccounts;
  final VoidCallback? onProfile;

  @override
  Widget build(BuildContext context) {
    final account = _findAccount(context, session?.uid);
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
      child: HoboCard(
        onPressed: session == null ? onLogin : onAccounts,
        child: Row(
          children: [
            Avatar(
              url: account?.avatar ?? '',
              size: 48,
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    session == null
                        ? '未登录'
                        : (account?.name.isNotEmpty == true
                              ? account!.name
                              : session!.uid),
                    style: AppTextStyle.headline.of(context).copyWith(
                      fontSize: 17,
                      color: context.colorScheme.onSurface,
                    ),
                  ),
                  const SizedBox(height: 3),
                  Text(
                    session == null
                        ? '登录后可以关注、评论、发布'
                        : (session!.loggedIn ? '网页登录态' : '登录已过期'),
                    style: AppTextStyle.footnote.of(context).copyWith(
                      fontSize: 12,
                      color: context.colorScheme.onSurfaceVariant,
                    ),
                  ),
                ],
              ),
            ),
            if (session == null)
              const GlyphIcon(Glyphs.chevronForward, size: 18)
            else
              GestureDetector(
                onTap: onProfile,
                child: Text(
                  '主页',
                  style: AppTextStyle.footnote.of(context).copyWith(
                    fontSize: 13,
                    color: context.colorScheme.primary,
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }

  static Account? _findAccount(BuildContext context, String? uid) {
    if (uid == null || uid.isEmpty) return null;
    for (final account in context.read<Repo>().store.accounts()) {
      if (account.uid == uid) return account;
    }
    return null;
  }
}

/// 赞赏码：点「捐赠」后展示。
class _DonationDialog extends StatelessWidget {
  const _DonationDialog();

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: '赞赏码',
      showRim: false,
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('关闭'),
        ),
      ],
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Semantics(
            image: true,
            label: '赞赏码',
            child: ClipRSuperellipse(
              borderRadius: BorderRadius.circular(20),
              child: Image.asset(
                'assets/donate/donate_qr.png',
                width: 260,
                fit: BoxFit.contain,
                filterQuality: FilterQuality.medium,
              ),
            ),
          ),
          const SizedBox(height: 10),
          Text(
            '微信 / 支付宝扫一扫，感谢支持',
            style: AppTextStyle.caption1.of(context).copyWith(
              color: context.colorScheme.onSurfaceVariant,
            ),
          ),
        ],
      ),
    );
  }
}

/// 热搜榜多选。
class _HotBoardDialog extends StatefulWidget {
  const _HotBoardDialog({required this.selected, required this.settings});

  final Set<HotBoard> selected;
  final Settings settings;

  @override
  State<_HotBoardDialog> createState() => _HotBoardDialogState();
}

class _HotBoardDialogState extends State<_HotBoardDialog> {
  late final Set<HotBoard> _selected = {...widget.selected};

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: '热搜榜',
      showRim: false,
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('完成'),
        ),
      ],
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          for (final board in HotBoard.values)
            HoboRow(
              title: board.label,
              padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 2),
              trailing: Switch(
                value: _selected.contains(board),
                onChanged: (value) {
                  setState(() {
                    if (value) {
                      _selected.add(board);
                    } else {
                      _selected.remove(board);
                    }
                  });
                  widget.settings.applyHotBoards(_selected);
                },
              ),
            ),
          const SizedBox(height: 4),
          Text(
            '一个都不选时，发现页不显示热搜区块',
            style: AppTextStyle.caption1.of(context).copyWith(
              fontSize: 11,
              color: context.colorScheme.onSurfaceVariant,
            ),
          ),
        ],
      ),
    );
  }
}

/// 微博页栏目多选：勾选并保存后，首页才显示这些栏目。
class _FeedTabsDialog extends StatefulWidget {
  const _FeedTabsDialog({required this.options, required this.selected});

  final List<FeedTabSelection> options;
  final Set<String> selected;

  @override
  State<_FeedTabsDialog> createState() => _FeedTabsDialogState();
}

class _FeedTabsDialogState extends State<_FeedTabsDialog> {
  late final Set<String> _selected = {...widget.selected};
  bool _emptyHint = false;

  void _toggle(String key) {
    setState(() {
      if (!_selected.remove(key)) _selected.add(key);
      _emptyHint = false;
    });
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: '微博页栏目',
      showRim: false,
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('取消'),
        ),
        TextButton(
          onPressed: () {
            if (_selected.isEmpty) {
              setState(() => _emptyHint = true);
              return;
            }
            Navigator.of(context).pop(_selected);
          },
          child: const Text('保存'),
        ),
      ],
      child: ConstrainedBox(
        constraints: BoxConstraints(
          maxHeight: MediaQuery.sizeOf(context).height * 0.55,
          minWidth: 260,
        ),
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              for (final option in widget.options)
                HoboRow(
                  title: option.label,
                  padding: const EdgeInsets.symmetric(
                    horizontal: 4,
                    vertical: 2,
                  ),
                  onPressed: () => _toggle(option.key),
                  trailing: Checkbox(
                    value: _selected.contains(option.key),
                    onChanged: (_) => _toggle(option.key),
                  ),
                ),
              if (_emptyHint)
                Padding(
                  padding: const EdgeInsets.only(top: 6),
                  child: Text(
                    '至少保留一个栏目',
                    style: AppTextStyle.caption1.of(context).copyWith(
                      color: context.colorScheme.error,
                    ),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }
}

/// 强调色选择：预设 + 自定义十六进制。
class _AccentDialog extends StatefulWidget {
  const _AccentDialog({required this.current});

  final int current;

  @override
  State<_AccentDialog> createState() => _AccentDialogState();
}

class _AccentDialogState extends State<_AccentDialog> {
  late final TextEditingController _hex = TextEditingController(
    text: widget.current == 0 || widget.current == accentHueCycle
        ? ''
        : (widget.current & 0xFFFFFF).toRadixString(16).padLeft(6, '0'),
  );

  @override
  void dispose() {
    _hex.dispose();
    super.dispose();
  }

  void _applyCustom() {
    final clean = _hex.text.trim().replaceFirst('#', '');
    if (RegExp(r'^[0-9a-fA-F]{6}$').hasMatch(clean)) {
      Navigator.of(context).pop(int.parse(clean, radix: 16) | 0xFF000000);
    }
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: '强调色',
      showRim: false,
      hasFields: true,
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('取消'),
        ),
        TextButton(onPressed: _applyCustom, child: const Text('应用')),
      ],
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Wrap(
            spacing: 12,
            runSpacing: 12,
            children: [
              for (final preset in accentPresets)
                GestureDetector(
                  onTap: () => Navigator.of(context).pop(preset.argb),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Container(
                        width: 36,
                        height: 36,
                        decoration: ShapeDecoration(
                          color: preset.argb == accentHueCycle
                              ? const Color(0xFFFF8200)
                              : preset.argb == 0
                              ? const Color(0xFF0A84FF)
                              : Color(preset.argb),
                          shape: AppShape.full,
                        ),
                        child: widget.current == preset.argb
                            ? const Center(
                                child: GlyphIcon(
                                  HoboGlyphs.check,
                                  size: 18,
                                  color: Color(0xFFFFFFFF),
                                ),
                              )
                            : null,
                      ),
                      const SizedBox(height: 4),
                      Text(
                        preset.label,
                        style: AppTextStyle.caption1.of(context).copyWith(
                          fontSize: 10,
                          color: context.colorScheme.onSurfaceVariant,
                        ),
                      ),
                    ],
                  ),
                ),
            ],
          ),
          const SizedBox(height: 12),
          TextField(
            controller: _hex,
            decoration: const InputDecoration(
              hintText: '自定义 #RRGGBB',
            ),
            onSubmitted: (_) => _applyCustom(),
          ),
        ],
      ),
    );
  }
}

/// 评论区样式预览：渲染的就是详情页那个 [CommentTile]，样例文字和博主固定。
class CommentStylePreview extends StatelessWidget {
  const CommentStylePreview({
    super.key,
    required this.style,
    this.spacing = 1,
  });

  final CommentStyle style;

  /// 与滑杆同一个数值：拖到哪，下面这一楼就松/紧到哪。
  final double spacing;

  static const _author = User(id: 'preview-author', name: '深思');
  static const _comment = Comment(
    id: 'preview-comment',
    textHtml: '生命宇宙以及一切',
    user: _author,
    createdAt: '刚刚',
    likes: 42,
    replyCount: 3,
    // 带两条样例楼中楼：两种样式都该看得到这块预览，切过去一眼就能比。
    replies: [
      Comment(
        id: 'preview-reply-1',
        user: User(id: 'preview-u2', name: '刹那之夜'),
        textHtml: '这条是楼中楼回复的样例',
      ),
      Comment(
        id: 'preview-reply-2',
        user: User(id: 'preview-u3', name: '瓜哒老付'),
        textHtml: '卡片和融合都显示这一块',
      ),
    ],
  );

  @override
  Widget build(BuildContext context) {
    final scheme = context.colorScheme;
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 16, 16, 0),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 0, 12, 8),
            child: Row(
              children: [
                Text(
                  '预览',
                  style: AppTextStyle.footnote
                      .of(context, emphasized: true)
                      .copyWith(color: scheme.onSurfaceVariant),
                ),
                const SizedBox(width: 8),
                Text(
                  style.label,
                  style: AppTextStyle.caption1
                      .of(context)
                      .copyWith(color: scheme.primary),
                ),
              ],
            ),
          ),
          CommentTile(
            comment: _comment,
            authorId: _author.id,
            style: style,
            spacing: spacing,
            onOpenReplies: () {},
          ),
        ],
      ),
    );
  }
}
