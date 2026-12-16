import 'dart:io';

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hobo/data/html_text.dart';
import 'package:hobo/data/store.dart';
import 'package:hobo/ui/widgets/common.dart';

void main() {
  testWidgets('HoboSlideHidden 滑出完成后自动 Offstage，露出时立即恢复', (tester) async {
    Widget build(bool hidden) => MediaQuery(
      data: const MediaQueryData(size: Size(400, 800)),
      child: Directionality(
        textDirection: TextDirection.ltr,
        child: HoboSlideHidden(
          hidden: hidden,
          child: const SizedBox(height: 56, width: 400),
        ),
      ),
    );

    await tester.pumpWidget(build(false));
    expect(tester.widget<Offstage>(find.byType(Offstage)).offstage, isFalse);

    await tester.pumpWidget(build(true));
    // 动画进行中仍未 Offstage，保证滑出过程完整可见。
    await tester.pump(const Duration(milliseconds: 100));
    expect(tester.widget<Offstage>(find.byType(Offstage)).offstage, isFalse);

    // 滑出结束后切进 Offstage，撤掉顶栏 BackdropFilter 的每帧合成开销。
    await tester.pumpAndSettle();
    expect(tester.widget<Offstage>(find.byType(Offstage)).offstage, isTrue);

    // 重新露出首帧立即解除 Offstage。
    await tester.pumpWidget(build(false));
    expect(tester.widget<Offstage>(find.byType(Offstage)).offstage, isFalse);
  });

  test('Store 内存缓存与写入、清除会话保持一致', () async {
    final dir = await Directory.systemTemp.createTemp('hobo_store_cache_');
    try {
      final store = await Store.open(dir);
      store.saveSession('SUB=abc123', uid: '42');
      expect(store.session()?.uid, '42');
      store.clearSession();
      expect(store.session(), isNull);
    } finally {
      // 等一拍避免测试退出时异步队列与删目录争抢。
      await Future<void>.delayed(const Duration(milliseconds: 50));
      if (dir.existsSync()) dir.deleteSync(recursive: true);
    }
  });

  test('parseWeiboHtml 命中缓存返回同一只读片段列表且正确解码实体', () {
    const sample =
        '你好&amp;#10;<a href="https://example.com">链接</a> @张三 &amp; 哈哈';
    final first = parseWeiboHtml(sample);
    final second = parseWeiboHtml(sample);
    expect(identical(first, second), isTrue);
    expect(stripHtml(sample), '你好\n链接 @张三 & 哈哈');
  });
}
