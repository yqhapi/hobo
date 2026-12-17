/// 「平板模式」与「评论区行距与留白」两个设置的落盘与读回。
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:hobo/data/settings.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  test('平板模式默认跟随屏幕，切换后落盘并在冷启动后读回', () async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    final settings = Settings(prefs);
    expect(settings.tabletLayout, TabletLayout.auto);

    settings.applyTabletLayout(TabletLayout.phone);
    expect(settings.tabletLayout, TabletLayout.phone);
    expect(prefs.getInt('tablet_layout'), TabletLayout.phone.index);

    // 冷启动重新读一遍设置，开关要还是「总是手机」。
    expect(Settings(prefs).tabletLayout, TabletLayout.phone);

    settings.applyTabletLayout(TabletLayout.tablet);
    expect(Settings(prefs).tabletLayout, TabletLayout.tablet);

    // 越界的旧值不会把形态读崩。
    await prefs.setInt('tablet_layout', 99);
    expect(Settings(prefs).tabletLayout, TabletLayout.phone);
  });

  test('评论区松紧夹在 70%–160% 并按 5% 取整', () async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    final settings = Settings(prefs);
    expect(settings.commentSpacing, 1.0);

    settings.applyCommentSpacing(1.24);
    expect(settings.commentSpacing, 1.24);
    expect(prefs.getDouble('comment_spacing'), 1.24);

    // 超界夹回边界，1.0 仍是默认那套。
    settings.applyCommentSpacing(3);
    expect(settings.commentSpacing, maxCommentSpacing);
    settings.applyCommentSpacing(0.1);
    expect(settings.commentSpacing, minCommentSpacing);

    settings.applyCommentSpacing(1);
    expect(settings.commentSpacing, 1);
    expect(Settings(prefs).commentSpacing, 1);
  });

  test('启动时刷新关注开关默认关闭，开启后落盘并可冷启动读回', () async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    final settings = Settings(prefs);
    expect(settings.refreshFollowOnLaunch, isFalse);

    settings.applyRefreshFollowOnLaunch(true);
    expect(settings.refreshFollowOnLaunch, isTrue);
    expect(prefs.getBool('refresh_follow_on_launch'), isTrue);
    expect(Settings(prefs).refreshFollowOnLaunch, isTrue);

    settings.applyRefreshFollowOnLaunch(false);
    expect(Settings(prefs).refreshFollowOnLaunch, isFalse);
  });
}
