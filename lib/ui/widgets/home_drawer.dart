import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:prism_ui/icons/icons.dart';
import 'package:prism_ui/prism_ui.dart';
import 'package:provider/provider.dart';

import '../../data/models.dart';
import '../../data/repo.dart';
import '../../data/settings.dart';
import '../../data/store.dart';
import '../chrome.dart';
import '../routes.dart';
import 'common.dart';
import 'glyphs.dart';
import 'remote_image.dart';

typedef _DrawerAction = void Function(BuildContext context);

/// 从「微博」页左上角三条杠唤出的左侧导航抽屉。
///
/// 集中收纳个人主页（「我」）、超话、我的赞、收藏、浏览历史、账号管理与设置；
/// 仅由左上角按钮触发，不抢首页栏目的横向滑动手势。
Future<void> showHoboHomeDrawer(BuildContext context) async {
  final action = await Navigator.of(context).push<_DrawerAction>(
    _HomeDrawerRoute(),
  );
  if (action != null && context.mounted) {
    action(context);
  }
}

class _HomeDrawerRoute extends PageRoute<_DrawerAction> {
  @override
  bool get opaque => false;

  @override
  bool get barrierDismissible => true;

  @override
  Color? get barrierColor => null;

  @override
  String? get barrierLabel => '关闭侧边栏';

  @override
  bool get maintainState => true;

  @override
  Duration get transitionDuration => const Duration(milliseconds: 240);

  @override
  Duration get reverseTransitionDuration => const Duration(milliseconds: 200);

  @override
  Widget buildPage(
    BuildContext context,
    Animation<double> animation,
    Animation<double> secondaryAnimation,
  ) {
    return _HomeDrawerOverlay(animation: animation);
  }
}

class _HomeDrawerOverlay extends StatefulWidget {
  const _HomeDrawerOverlay({required this.animation});

  final Animation<double> animation;

  @override
  State<_HomeDrawerOverlay> createState() => _HomeDrawerOverlayState();
}

class _HomeDrawerOverlayState extends State<_HomeDrawerOverlay> {
  double _dragDx = 0;

  void _dismiss([_DrawerAction? action]) {
    Navigator.of(context).pop(action);
  }

  @override
  Widget build(BuildContext context) {
    final screenWidth = MediaQuery.sizeOf(context).width;
    final drawerWidth = (screenWidth * 0.78).clamp(264.0, 320.0);
    final curved = CurvedAnimation(
      parent: widget.animation,
      curve: Curves.easeOutCubic,
      reverseCurve: Curves.easeInCubic,
    );

    return GestureDetector(
      behavior: HitTestBehavior.translucent,
      onHorizontalDragUpdate: (details) {
        final next = (_dragDx + details.delta.dx).clamp(-drawerWidth, 0.0);
        if (next != _dragDx) {
          setState(() => _dragDx = next);
        }
      },
      onHorizontalDragEnd: (details) {
        final vx = details.primaryVelocity ?? 0;
        if (_dragDx < -drawerWidth * 0.28 || vx < -350) {
          _dismiss();
        } else if (_dragDx != 0) {
          setState(() => _dragDx = 0);
        }
      },
      onHorizontalDragCancel: () {
        if (_dragDx != 0) setState(() => _dragDx = 0);
      },
      child: AnimatedBuilder(
        animation: curved,
        builder: (context, child) {
          final dragProgress = 1.0 + (_dragDx / drawerWidth);
          final progress = (curved.value * dragProgress).clamp(0.0, 1.0);
          final slideX = -(1.0 - curved.value) * drawerWidth + _dragDx;
          return Stack(
            children: [
              Positioned.fill(
                child: GestureDetector(
                  behavior: HitTestBehavior.opaque,
                  onTap: () => _dismiss(),
                  child: ColoredBox(
                    color: Color.fromRGBO(0, 0, 0, 0.42 * progress),
                  ),
                ),
              ),
              Positioned(
                left: 0,
                top: 0,
                bottom: 0,
                width: drawerWidth,
                child: Transform.translate(
                  offset: Offset(slideX, 0),
                  child: child,
                ),
              ),
            ],
          );
        },
        child: _HomeDrawerPanel(
          onSelect: (action) => _dismiss(action),
        ),
      ),
    );
  }
}

class _HomeDrawerPanel extends StatelessWidget {
  const _HomeDrawerPanel({
    required this.onSelect,
  });

  final void Function(_DrawerAction action) onSelect;

  Future<void> _quickSwitchAccount(BuildContext context) async {
    final repo = context.read<Repo>();
    final accounts = repo.store.accounts();
    if (accounts.length < 2) {
      openAccounts(context);
      return;
    }
    HapticFeedback.mediumImpact();
    final current = repo.session?.uid ?? '';
    final picked = await showHoboChoices<int>(
      context,
      title: '切换账号',
      choices: [
        for (var i = 0; i < accounts.length; i++)
          HoboChoice(
            value: i,
            label: accounts[i].name.isEmpty ? accounts[i].uid : accounts[i].name,
            subtitle: accounts[i].uid == current ? '当前账号' : accounts[i].uid,
            leading: Avatar(url: accounts[i].avatar, size: 30),
            selected: accounts[i].uid == current,
          ),
      ],
    );
    if (picked == null || !context.mounted) return;
    final account = accounts[picked];
    if (account.uid == current) return;
    await repo.switchAccount(account);
    if (!context.mounted) return;
    context.read<ChromeController>().setHidden(false);
    showHoboToast(
      context,
      '已切换到 ${account.name.isEmpty ? account.uid : account.name}',
    );
  }

  @override
  Widget build(BuildContext context) {
    final scheme = context.colorScheme;
    final padding = MediaQuery.paddingOf(context);
    final (:hasSession, :uid, :ownAvatar) = context
        .select<Repo, ({bool hasSession, String uid, String ownAvatar})>(
          (repo) => (
            hasSession: repo.hasSession(),
            uid: repo.session?.uid ?? '',
            ownAvatar: repo.hasSession() ? repo.ownAvatar() : '',
          ),
        );
    final localMode = context.select<Settings, bool>((s) => s.localMode);
    final accounts = context.read<Store>().accounts();
    Account? currentAccount;
    for (final item in accounts) {
      if (item.uid == uid) {
        currentAccount = item;
        break;
      }
    }
    final displayName = currentAccount != null && currentAccount.name.isNotEmpty
        ? currentAccount.name
        : '我的主页';
    final displayAvatar = ownAvatar.isNotEmpty
        ? ownAvatar
        : (currentAccount?.avatar ?? '');

    return Surface(
      color: SurfaceLevel.page.colorOf(scheme),
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.horizontal(
          right: Radius.circular(AppCorner.xl),
        ),
      ),
      child: Container(
        decoration: BoxDecoration(
          border: Border(
            right: BorderSide(
              color: scheme.outlineVariant.withValues(alpha: 0.35),
              width: 0.75,
            ),
          ),
          borderRadius: const BorderRadius.horizontal(
            right: Radius.circular(AppCorner.xl),
          ),
        ),
        child: Padding(
          padding: EdgeInsets.only(
            top: padding.top + 16,
            bottom: padding.bottom + 16,
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 16),
                child: hasSession
                    ? _LoggedInProfileCard(
                        name: displayName,
                        uid: uid,
                        avatar: displayAvatar,
                        accountCount: accounts.length,
                        onOpenProfile: () => onSelect(openMyProfile),
                        onSwitchAccount: () => onSelect(
                          (ctx) => unawaited(_quickSwitchAccount(ctx)),
                        ),
                      )
                    : _GuestProfileCard(
                        localMode: localMode,
                        onLogin: () => onSelect(openLogin),
                        onEnterLocal: () => onSelect((ctx) {
                          unawaited(() async {
                            await ctx.read<Repo>().enterLocalMode();
                            if (ctx.mounted) {
                              showHoboToast(ctx, '已进入纯本地浏览');
                            }
                          }());
                        }),
                      ),
              ),
              const SizedBox(height: 16),
              Expanded(
                child: SingleChildScrollView(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      HoboSection(
                        title: null,
                        children: [
                          HoboRow(
                            title: '超话',
                            leading: const GlyphIcon(HoboGlyphs.superTopic),
                            showChevron: true,
                            onPressed: () => onSelect(openSuperTopicHub),
                          ),
                          HoboRow(
                            title: '我的赞',
                            leading: const GlyphIcon(HoboGlyphs.like),
                            showChevron: true,
                            onPressed: () => onSelect(openLikes),
                          ),
                          HoboRow(
                            title: '收藏',
                            leading: const GlyphIcon(HoboGlyphs.star),
                            showChevron: true,
                            onPressed: () => onSelect(openFavorites),
                          ),
                          HoboRow(
                            title: '浏览历史',
                            leading: const GlyphIcon(HoboGlyphs.clock),
                            showChevron: true,
                            onPressed: () => onSelect(openHistory),
                          ),
                        ],
                      ),
                      const SizedBox(height: 12),
                      HoboSection(
                        title: null,
                        children: [
                          if (hasSession)
                            HoboRow(
                              title: '账号管理',
                              subtitle: accounts.length > 1
                                  ? '已登录 ${accounts.length} 个账号'
                                  : null,
                              leading: const GlyphIcon(HoboGlyphs.people),
                              showChevron: true,
                              onPressed: () => onSelect(openAccounts),
                            ),
                          HoboRow(
                            title: '设置',
                            leading: const GlyphIcon(HoboGlyphs.wrench),
                            showChevron: true,
                            onPressed: () => onSelect(openSettings),
                          ),
                        ],
                      ),
                    ],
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

class _LoggedInProfileCard extends StatelessWidget {
  const _LoggedInProfileCard({
    required this.name,
    required this.uid,
    required this.avatar,
    required this.accountCount,
    required this.onOpenProfile,
    required this.onSwitchAccount,
  });

  final String name;
  final String uid;
  final String avatar;
  final int accountCount;
  final VoidCallback onOpenProfile;
  final VoidCallback onSwitchAccount;

  @override
  Widget build(BuildContext context) {
    final scheme = context.colorScheme;
    return HoboCard(
      padding: EdgeInsets.zero,
      child: Row(
        children: [
          Expanded(
            child: PressSurface(
              fill: const Color(0x00000000),
              shape: AppShape.all(hoboCardRadius),
              padding: const EdgeInsets.all(14),
              onPressed: onOpenProfile,
              child: Row(
                children: [
                  Avatar(url: avatar, size: 48),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text(
                          name,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: AppTextStyle.headline
                              .of(context, emphasized: true)
                              .copyWith(color: scheme.onSurface),
                        ),
                        const SizedBox(height: 2),
                        Text(
                          uid.isEmpty ? '查看个人主页' : 'UID $uid',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: AppTextStyle.caption1
                              .of(context)
                              .copyWith(color: scheme.onSurfaceVariant),
                        ),
                      ],
                    ),
                  ),
                  if (accountCount <= 1)
                    GlyphIcon(
                      Glyphs.chevronForward,
                      size: 18,
                      color: scheme.onSurfaceVariant,
                    ),
                ],
              ),
            ),
          ),
          if (accountCount > 1)
            Padding(
              padding: const EdgeInsets.only(right: 6),
              child: IconButton(
                onPressed: onSwitchAccount,
                tooltip: '切换账号',
                icon: const GlyphIcon(HoboGlyphs.repost, size: 18),
              ),
            ),
        ],
      ),
    );
  }
}

class _GuestProfileCard extends StatelessWidget {
  const _GuestProfileCard({
    required this.localMode,
    required this.onLogin,
    required this.onEnterLocal,
  });

  final bool localMode;
  final VoidCallback onLogin;
  final VoidCallback onEnterLocal;

  @override
  Widget build(BuildContext context) {
    final scheme = context.colorScheme;
    return HoboCard(
      padding: const EdgeInsets.all(14),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Container(
                width: 44,
                height: 44,
                decoration: BoxDecoration(
                  color: scheme.primary.withValues(alpha: 0.12),
                  shape: BoxShape.circle,
                ),
                child: Center(
                  child: GlyphIcon(
                    HoboGlyphs.person,
                    size: 22,
                    color: scheme.primary,
                  ),
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      localMode ? '纯本地浏览' : '还没有登录',
                      style: AppTextStyle.headline
                          .of(context, emphasized: true)
                          .copyWith(color: scheme.onSurface),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      '登录后查看主页、关注与我的赞',
                      style: AppTextStyle.caption1
                          .of(context)
                          .copyWith(color: scheme.onSurfaceVariant),
                    ),
                  ],
                ),
              ),
            ],
          ),
          const SizedBox(height: 12),
          Row(
            children: [
              Expanded(
                child: FilledButton(
                  onPressed: onLogin,
                  child: const Text('登录微博'),
                ),
              ),
              if (!localMode) ...[
                const SizedBox(width: 8),
                TextButton(
                  onPressed: onEnterLocal,
                  child: const Text('本地浏览'),
                ),
              ],
            ],
          ),
        ],
      ),
    );
  }
}
