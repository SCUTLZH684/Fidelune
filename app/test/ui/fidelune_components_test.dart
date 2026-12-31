import 'dart:async';

import 'package:fidelune/ui/fidelune_buttons.dart';
import 'package:fidelune/ui/fidelune_dialog.dart';
import 'package:fidelune/ui/fidelune_dock.dart';
import 'package:fidelune/ui/fidelune_header.dart';
import 'package:fidelune/ui/fidelune_icons.dart';
import 'package:fidelune/ui/fidelune_menu.dart';
import 'package:fidelune/ui/fidelune_panel.dart';
import 'package:fidelune/ui/fidelune_rows.dart';
import 'package:fidelune/ui/fidelune_toast.dart';
import 'package:fidelune/ui/fidelune_tokens.dart';
import 'package:fidelune/ui/fidelune_backdrop.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/fidelune_scenes.dart';

Finder pressable(String label) => find.byWidgetPredicate(
  (widget) => widget is FidelunePressable && widget.semanticLabel == label,
);

Future<void> pumpShell(
  WidgetTester tester,
  Widget home, {
  bool dark = false,
  bool disableAnimations = false,
  Size size = const Size(402, 874),
}) async {
  tester.view.devicePixelRatio = 2;
  tester.view.physicalSize = size * 2;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    FideluneTestShell(
      home: home,
      dark: dark,
      disableAnimations: disableAnimations,
    ),
  );
  await tester.pump();
}

void main() {
  group('页眉', () {
    testWidgets('根页眉：标题 30/620/1.27、字距 .11em、66 高、左留白 20、44 触控', (
      tester,
    ) async {
      var searched = 0;
      await pumpShell(
        tester,
        Scaffold(
          body: Column(
            children: [
              FideluneHeader.root(
                title: '音源',
                actions: [
                  FideluneIconButton(
                    icon: FideluneGlyph.search,
                    semanticLabel: '搜索',
                    onPressed: () => searched++,
                    size: 21,
                    color: FideluneColors.light.ink,
                  ),
                ],
              ),
            ],
          ),
        ),
      );
      expect(tester.getRect(find.byType(FideluneHeader)).height, 66);
      final title = tester.widget<Text>(find.text('音源'));
      expect(title.style!.fontSize, 30);
      expect(title.style!.letterSpacing, closeTo(3.3, 1e-9));
      expect(title.style!.fontWeight, FontWeight.w600);
      expect(title.style!.height, 1.27);
      expect(title.style!.fontFamily, 'Georgia');
      expect(tester.getRect(find.text('音源')).left, 20);
      final button = tester.getRect(pressable('搜索'));
      expect(button.width, 44);
      expect(button.height, 44);
      await tester.tap(pressable('搜索'));
      expect(searched, 1);
    });

    testWidgets('子页眉：返回 24、标题居中 18/1.36、分隔线 12% 缩进', (tester) async {
      var backs = 0;
      await pumpShell(
        tester,
        Scaffold(
          body: Column(
            children: [
              FideluneHeader.sub(
                title: '歌单',
                onBack: () => backs++,
                actions: [
                  FideluneIconButton(
                    icon: FideluneGlyph.plus,
                    semanticLabel: '新建歌单',
                    onPressed: () {},
                    size: 24,
                    color: FideluneColors.light.ink,
                  ),
                ],
              ),
            ],
          ),
        ),
      );
      expect(tester.getRect(find.byType(FideluneHeader)).height, 52);
      final title = tester.widget<Text>(find.text('歌单'));
      expect(title.style!.fontSize, 18);
      expect(title.style!.height, 1.36);
      expect(title.style!.letterSpacing, closeTo(0.45, 1e-9));
      expect(title.style!.fontWeight, FontWeight.w600);
      expect(tester.getRect(find.text('歌单')).center.dx, closeTo(201, 1));
      final back = tester.getRect(pressable('返回'));
      expect(back.width, 44);
      expect(back.height, 44);
      await tester.tap(pressable('返回'));
      expect(backs, 1);
    });

    testWidgets('短屏（≤700）根页眉 55 高、标题 25、字距 2.75、左留白 16', (tester) async {
      await pumpShell(
        tester,
        const Scaffold(body: FideluneHeader.root(title: '音源')),
        size: const Size(402, 650),
      );
      expect(tester.getRect(find.byType(FideluneHeader)).height, 55);
      final title = tester.widget<Text>(find.text('音源'));
      expect(title.style!.fontSize, 25);
      expect(title.style!.letterSpacing, closeTo(2.75, 1e-9));
      expect(tester.getRect(find.text('音源')).left, 16);
    });
  });

  group('按钮与星标', () {
    testWidgets('主按钮最小高 49、圆角 8；禁用透明度 0.4 且不触发', (tester) async {
      var taps = 0;
      await pumpShell(
        tester,
        Scaffold(
          body: Column(
            children: [
              FidelunePrimaryButton(
                label: '继续',
                onPressed: () => taps++,
                icon: FideluneGlyph.play,
              ),
              const FidelunePrimaryButton(label: '继续'),
            ],
          ),
        ),
      );
      final rect = tester.getRect(pressable('继续').first);
      expect(rect.height, 49);
      final container = tester.widget<Container>(
        find.descendant(
          of: pressable('继续').first,
          matching: find.byType(Container),
        ),
      );
      final decoration = container.decoration! as BoxDecoration;
      expect(decoration.borderRadius, BorderRadius.circular(8));
      await tester.tap(pressable('继续').first);
      expect(taps, 1);
      final disabled = tester.widget<AnimatedOpacity>(
        find
            .descendant(
              of: pressable('继续').last,
              matching: find.byType(AnimatedOpacity),
            )
            .first,
      );
      expect(disabled.opacity, 0.4);
      await tester.tap(pressable('继续').last);
      expect(taps, 1);
    });

    testWidgets('次要按钮、链接按钮与标签保持 44 触控与圆角', (tester) async {
      var minor = 0;
      var link = 0;
      var pill = 0;
      await pumpShell(
        tester,
        Scaffold(
          body: Column(
            children: [
              FideluneMinorButton(label: '导入说明', onPressed: () => minor++),
              FideluneLinkButton(label: '取消', onPressed: () => link++),
              FidelunePill(
                label: '华语流行',
                selected: true,
                onPressed: () => pill++,
              ),
            ],
          ),
        ),
      );
      expect(
        tester.getRect(pressable('导入说明')).height,
        greaterThanOrEqualTo(44),
      );
      expect(tester.getRect(pressable('取消')).height, 44);
      expect(tester.getRect(pressable('华语流行')).height, 44);
      final pillBox = tester.getRect(
        find
            .descendant(of: pressable('华语流行'), matching: find.byType(Container))
            .first,
      );
      expect(pillBox.height, 36);
      final pillText = tester.widget<Text>(find.text('华语流行'));
      expect(pillText.style!.color, FideluneColors.light.ivory);
      await tester.tap(pressable('导入说明'));
      await tester.tap(pressable('取消'));
      await tester.tap(pressable('华语流行'));
      expect([minor, link, pill], [1, 1, 1]);
    });

    testWidgets('星标颜色区分收藏态，点按 290ms 缩放；减少动态效果时直接到位', (tester) async {
      var toggles = 0;
      await pumpShell(
        tester,
        Scaffold(
          body: Column(
            children: [
              FideluneStarButton(
                starred: true,
                onPressed: () => toggles++,
                semanticLabel: '星标一',
              ),
              FideluneStarButton(
                starred: false,
                onPressed: () {},
                semanticLabel: '星标二',
              ),
            ],
          ),
        ),
      );
      final starredIcon = tester.widget<FideluneIcon>(
        find.descendant(
          of: pressable('星标一'),
          matching: find.byType(FideluneIcon),
        ),
      );
      expect(starredIcon.filled, isTrue);
      expect(starredIcon.color, FideluneColors.light.star);
      final unstarredIcon = tester.widget<FideluneIcon>(
        find.descendant(
          of: pressable('星标二'),
          matching: find.byType(FideluneIcon),
        ),
      );
      expect(unstarredIcon.filled, isFalse);
      await tester.tap(pressable('星标一'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 80));
      final scale = tester.widget<ScaleTransition>(
        find
            .descendant(
              of: pressable('星标一'),
              matching: find.byType(ScaleTransition),
            )
            .first,
      );
      expect(scale.scale.value, greaterThan(1.0));
      expect(toggles, 1);
      await tester.pumpAndSettle();

      await tester.pumpWidget(
        FideluneTestShell(
          disableAnimations: true,
          home: Scaffold(
            body: FideluneStarButton(
              starred: true,
              onPressed: () => toggles++,
              semanticLabel: '星标一',
            ),
          ),
        ),
      );
      await tester.pump();
      await tester.tap(pressable('星标一'));
      await tester.pump();
      final reduced = tester.widget<ScaleTransition>(
        find.byType(ScaleTransition).first,
      );
      expect(reduced.scale.value, 1.0);
      expect(toggles, 2);
    });
  });

  group('行与分组', () {
    testWidgets('行：最小高 54、标题与副标题、金色箭头与分隔线、点击回调', (tester) async {
      var taps = 0;
      await pumpShell(
        tester,
        Scaffold(
          body: Column(
            children: [
              FideluneRow(
                leading: const FideluneIcon(FideluneGlyph.category, size: 22),
                title: '分类',
                showChevron: true,
                onTap: () => taps++,
              ),
              const FideluneRow(
                title: '危险操作',
                danger: true,
                showTopDivider: true,
                trailing: Icon(Icons.arrow_forward),
              ),
              const FideluneRow(title: '人物', subtitle: '人物与团体、风格'),
            ],
          ),
        ),
      );
      final first = tester.getRect(pressable('分类'));
      expect(first.height, 54);
      final title = tester.widget<Text>(find.text('分类'));
      expect(title.style!.fontSize, 16);
      expect(title.style!.height, 1.36);
      final subtitle = tester.widget<Text>(find.text('人物与团体、风格'));
      expect(subtitle.style!.fontSize, 14);
      expect(subtitle.style!.height, 1.45);
      expect(subtitle.style!.color, FideluneColors.light.mut);
      final chevron = tester.widget<FideluneIcon>(
        find.byWidgetPredicate(
          (widget) =>
              widget is FideluneIcon && widget.glyph == FideluneGlyph.right,
        ),
      );
      expect(chevron.size, 16);
      expect(chevron.color, FideluneColors.light.gold);
      final danger = tester.widget<Text>(find.text('危险操作'));
      expect(danger.style!.color, FideluneColors.light.danger);
      await tester.tap(pressable('分类'));
      expect(taps, 1);
    });

    testWidgets('分组：圆角 10、横向内边距 15、行间渐变分隔、圆形图标底', (tester) async {
      await pumpShell(
        tester,
        const Scaffold(
          body: Column(
            children: [
              FideluneGroup(
                children: [
                  FideluneRow(
                    leading: FideluneTileIcon(
                      icon: FideluneGlyph.music,
                      size: 31,
                      iconSize: 18,
                      circle: true,
                      background: Color(0xFFDCE7E8),
                      color: Color(0xFF245A73),
                    ),
                    title: '第一行',
                  ),
                  FideluneRow(title: '第二行'),
                ],
              ),
            ],
          ),
        ),
      );
      final panelRect = tester.getRect(find.byType(FidelunePanel));
      expect(panelRect.top, 8);
      final firstRow = tester.getRect(find.text('第一行'));
      expect(firstRow.left, 59);
      final secondRow = tester.getRect(find.text('第二行'));
      expect(secondRow.left, 15);
      expect(
        secondRow.top - tester.getRect(find.text('第一行')).bottom,
        greaterThan(0),
      );
      final tile = tester.getRect(find.byType(FideluneTileIcon));
      expect(tile.width, 31);
      expect(tile.height, 31);
    });
  });

  group('锚定菜单', () {
    Future<void> showSampleMenu(
      WidgetTester tester, {
      required Rect anchor,
    }) async {
      final context = tester.element(find.byType(Scaffold));
      unawaited(
        showFideluneMenu(
          context: context,
          anchor: anchor,
          quick: const [
            FideluneQuickAction(label: '分享', icon: FideluneGlyph.share),
            FideluneQuickAction(
              label: '加入歌单',
              displayLabel: '加入歌单',
              icon: FideluneGlyph.playlist,
              iconSize: 19,
              flex: 1.4,
            ),
            FideluneQuickAction(
              label: '取消收藏',
              icon: FideluneGlyph.star,
              fav: true,
            ),
          ],
          entries: const [
            FideluneMenuEntry(label: '调整分类', icon: FideluneGlyph.category),
            FideluneMenuEntry(label: '查看专辑', icon: FideluneGlyph.album),
            FideluneMenuEntry(label: '曲目信息', icon: FideluneGlyph.info),
            FideluneMenuEntry(
              label: '删除',
              icon: FideluneGlyph.trash,
              danger: true,
            ),
          ],
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
    }

    testWidgets('菜单几何与原型一致：宽 280、快捷行 51、条目 46', (tester) async {
      await pumpShell(tester, const Scaffold(body: SizedBox.expand()));
      await showSampleMenu(
        tester,
        anchor: const Rect.fromLTWH(310, 400, 40, 40),
      );
      // 原型定位：left=76, top=443；菜单内边距 1/7 → 快捷行 77,450。
      final share = tester.getRect(pressable('分享'));
      expect(share.left, 77);
      expect(share.top, 450);
      expect(share.width, closeTo(81.76, 0.05));
      expect(share.height, 50);
      expect(tester.getRect(pressable('加入歌单')).left, closeTo(158.76, 0.05));
      expect(tester.getRect(pressable('加入歌单')).width, closeTo(114.47, 0.05));
      expect(tester.getRect(pressable('取消收藏')).width, closeTo(81.76, 0.05));
      final firstEntry = tester.getRect(pressable('调整分类'));
      expect(firstEntry.left, 77);
      expect(firstEntry.top, 501);
      expect(firstEntry.width, 278);
      expect(firstEntry.height, 46);
      expect(tester.getRect(pressable('查看专辑')).top, 547);
      expect(tester.getRect(pressable('曲目信息')).top, 593);
      expect(tester.getRect(pressable('删除')).top, 639);
      final deleteText = tester.widget<Text>(find.text('删除'));
      expect(deleteText.style!.color, FideluneColors.light.danger);
      final deleteIcon = tester.widget<FideluneIcon>(
        find.descendant(
          of: pressable('删除'),
          matching: find.byType(FideluneIcon),
        ),
      );
      expect(deleteIcon.color, FideluneColors.light.danger);
      final shareIcon = tester.widget<FideluneIcon>(
        find.descendant(
          of: pressable('分享'),
          matching: find.byType(FideluneIcon),
        ),
      );
      expect(shareIcon.color, FideluneColors.light.tone);
      final starIcon = tester.widget<FideluneIcon>(
        find.descendant(
          of: pressable('取消收藏'),
          matching: find.byType(FideluneIcon),
        ),
      );
      expect(starIcon.color, FideluneColors.light.star);
      expect(starIcon.filled, isTrue);
      dismissFideluneMenu();
      await tester.pump();
    });

    testWidgets('菜单在屏幕边缘钳制、点击条目回调并关闭、点遮罩关闭', (tester) async {
      await pumpShell(tester, const Scaffold(body: SizedBox.expand()));
      var selected = 0;
      final context = tester.element(find.byType(Scaffold));
      unawaited(
        showFideluneMenu(
          context: context,
          anchor: const Rect.fromLTWH(390, 850, 10, 10),
          entries: [
            FideluneMenuEntry(
              label: '调整分类',
              icon: FideluneGlyph.category,
              onSelected: () => selected++,
            ),
          ],
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      final entry = tester.getRect(pressable('调整分类'));
      expect(entry.left, 111);
      expect(entry.top, 794);
      await tester.tap(pressable('调整分类'));
      await tester.pump();
      expect(selected, 1);
      expect(find.text('调整分类'), findsNothing);

      unawaited(
        showFideluneMenu(
          context: context,
          anchor: const Rect.fromLTWH(0, 60, 10, 10),
          entries: const [
            FideluneMenuEntry(label: '调整分类', icon: FideluneGlyph.category),
          ],
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      final topLeftEntry = tester.getRect(pressable('调整分类'));
      expect(topLeftEntry.left, 13);
      expect(topLeftEntry.top, 80);
      await tester.tapAt(const Offset(5, 500));
      await tester.pump();
      expect(find.text('调整分类'), findsNothing);
    });

    testWidgets('超长菜单限制 76% 高度并可滚动；减少动态效果直接显示', (tester) async {
      await pumpShell(
        tester,
        const Scaffold(body: SizedBox.expand()),
        disableAnimations: true,
      );
      final context = tester.element(find.byType(Scaffold));
      unawaited(
        showFideluneMenu(
          context: context,
          anchor: const Rect.fromLTWH(200, 300, 40, 40),
          entries: [
            for (var i = 0; i < 30; i++)
              FideluneMenuEntry(label: '条目$i', icon: FideluneGlyph.info),
          ],
        ),
      );
      await tester.pump();
      await tester.pump();
      expect(find.text('条目0'), findsOneWidget);
      final entryRect = tester.getRect(pressable('条目0'));
      expect(entryRect.height, 46);
      final scrollRect = tester.getRect(find.byType(SingleChildScrollView));
      expect(scrollRect.height, lessThanOrEqualTo(874 * 0.76));
      expect(scrollRect.height, greaterThan(600));
      dismissFideluneMenu();
      await tester.pump();
    });
  });

  group('居中确认与输入', () {
    testWidgets('输入弹窗：空值校验、校验器提示、确认返回值与取消', (tester) async {
      await pumpShell(tester, const Scaffold(body: SizedBox.expand()));
      final context = tester.element(find.byType(Scaffold));
      Future<String?> open() => showFideluneAskDialog(
        context,
        title: '新建歌单',
        message: '歌单名称',
        confirmLabel: '创建',
        initialValue: '',
      );
      unawaited(open());
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      final title = tester.widget<Text>(find.text('新建歌单'));
      expect(title.style!.fontSize, 17);
      expect(title.style!.fontWeight, FontWeight.w600);
      expect(title.style!.height, 1.36);
      expect(title.style!.color, FideluneColors.light.ink);
      final message = tester.widget<Text>(find.text('歌单名称'));
      expect(message.style!.fontSize, 14);
      expect(message.style!.height, 1.6);
      expect(tester.getRect(find.byType(TextField)).height, 44);
      expect(tester.getRect(pressable('取消')).height, 44);
      expect(tester.getRect(pressable('创建')).height, 44);
      final dialogLeft = tester.getRect(pressable('取消')).left - 17;
      expect(dialogLeft, closeTo(36.18, 0.05));

      await tester.tap(pressable('创建'));
      await tester.pump();
      expect(find.text('请输入名称'), findsOneWidget);

      await tester.enterText(find.byType(TextField), '   ');
      await tester.tap(pressable('创建'));
      await tester.pump();
      expect(find.text('请输入名称'), findsOneWidget);

      await tester.enterText(find.byType(TextField), '  夜跑  ');
      await tester.testTextInput.receiveAction(TextInputAction.done);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.text('新建歌单'), findsNothing);

      // 校验器返回冲突提示，取消返回 null。
      unawaited(
        showFideluneAskDialog(
          context,
          title: '重命名歌单',
          message: '歌单名称',
          confirmLabel: '保存',
          initialValue: '长途旅行',
          validator: (value) => value == '长途旅行' ? '已有同名歌单，请换个名称。' : null,
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      await tester.tap(pressable('保存'));
      await tester.pump();
      expect(find.text('已有同名歌单，请换个名称。'), findsOneWidget);
      await tester.tap(pressable('取消'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.text('重命名歌单'), findsNothing);
    });

    testWidgets('危险确认弹窗：确认/取消返回布尔，确认文字使用危险色', (tester) async {
      await pumpShell(tester, const Scaffold(body: SizedBox.expand()));
      final context = tester.element(find.byType(Scaffold));
      bool? result;
      unawaited(
        showFideluneConfirmDialog(
          context,
          title: '删除「长途旅行」？',
          message: '只删除歌单及其组织关系，原始音乐与收藏将保留。',
          confirmLabel: '删除',
          danger: true,
        ).then((value) => result = value),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      final confirm = tester.widget<Text>(find.text('删除'));
      expect(confirm.style!.color, FideluneColors.light.danger);
      final cancel = tester.widget<Text>(find.text('取消'));
      expect(cancel.style!.color, FideluneColors.light.text);
      await tester.tap(pressable('删除'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      expect(result, isTrue);

      unawaited(
        showFideluneConfirmDialog(
          context,
          title: '清空播放历史？',
          message: '将移除所有播放记录。',
          confirmLabel: '清空',
          danger: true,
        ).then((value) => result = value),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      await tester.tap(pressable('取消'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      expect(result, isFalse);
    });

    testWidgets('减少动态效果时弹窗立即可见', (tester) async {
      await pumpShell(
        tester,
        const Scaffold(body: SizedBox.expand()),
        disableAnimations: true,
      );
      final context = tester.element(find.byType(Scaffold));
      unawaited(
        showFideluneConfirmDialog(
          context,
          title: '清空播放历史？',
          message: '将移除所有播放记录。',
          confirmLabel: '清空',
          danger: true,
        ),
      );
      await tester.pump();
      await tester.pump();
      expect(find.text('清空播放历史？'), findsOneWidget);
      final fade = tester.widget<FadeTransition>(
        find
            .ancestor(
              of: find.text('清空播放历史？'),
              matching: find.byType(FadeTransition),
            )
            .first,
      );
      expect(fade.opacity.value, 1.0);
      Navigator.of(context).pop();
      await tester.pump();
    });
  });

  group('轻提示', () {
    testWidgets('普通提示 2300ms 自动消失，位置避让迷你栏', (tester) async {
      await pumpShell(tester, const Scaffold(body: SizedBox.expand()));
      final context = tester.element(find.byType(Scaffold));
      FideluneToast.show(context, '已加入「长途旅行」', aboveMini: true);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 200));
      final text = tester.getRect(find.text('已加入「长途旅行」'));
      expect(text.left, 138);
      expect(text.top, 700);
      expect(text.height, 19);
      await tester.pump(const Duration(milliseconds: 2000));
      expect(find.text('已加入「长途旅行」'), findsOneWidget);
      await tester.pump(const Duration(milliseconds: 100));
      expect(find.text('已加入「长途旅行」'), findsNothing);
    });

    testWidgets('撤销提示 5200ms、操作按钮 44 触控并可回调', (tester) async {
      await pumpShell(tester, const Scaffold(body: SizedBox.expand()));
      final context = tester.element(find.byType(Scaffold));
      var undone = 0;
      FideluneToast.show(
        context,
        '已调整顺序',
        actionLabel: '撤销',
        onAction: () => undone++,
        aboveMini: true,
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 200));
      expect(tester.getRect(find.text('已调整顺序')).left, 136.5);
      final action = tester.getRect(pressable('撤销'));
      expect(action.width, 44);
      expect(action.height, 44);
      final actionText = tester.widget<Text>(find.text('撤销'));
      expect(actionText.style!.fontWeight, FontWeight.w700);
      expect(actionText.style!.color, FideluneFixedColors.toastAction);
      await tester.pump(const Duration(milliseconds: 4900));
      expect(find.text('已调整顺序'), findsOneWidget);
      await tester.tap(pressable('撤销'));
      await tester.pump();
      expect(undone, 1);
      expect(find.text('已调整顺序'), findsNothing);

      FideluneToast.show(
        context,
        '已调整顺序',
        actionLabel: '撤销',
        onAction: () {},
        aboveMini: true,
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 5100));
      expect(find.text('已调整顺序'), findsOneWidget);
      await tester.pump(const Duration(milliseconds: 100));
      expect(find.text('已调整顺序'), findsNothing);
    });

    testWidgets('新提示替换旧提示；减少动态效果立即可见', (tester) async {
      await pumpShell(
        tester,
        const Scaffold(body: SizedBox.expand()),
        disableAnimations: true,
      );
      final context = tester.element(find.byType(Scaffold));
      FideluneToast.show(context, '第一条', aboveMini: false);
      await tester.pump();
      await tester.pump();
      expect(find.text('第一条'), findsOneWidget);
      final fade = tester.widget<Opacity>(
        find
            .ancestor(of: find.text('第一条'), matching: find.byType(Opacity))
            .first,
      );
      expect(fade.opacity, 1.0);
      FideluneToast.show(context, '第二条', aboveMini: false);
      await tester.pump();
      await tester.pump();
      expect(find.text('第一条'), findsNothing);
      expect(find.text('第二条'), findsOneWidget);
      FideluneToast.dismiss();
      await tester.pump();
      expect(find.text('第二条'), findsNothing);
    });
  });

  group('底栏、迷你播放器与装饰层', () {
    testWidgets('导航圆角 14、高 52、选中态与切换回调', (tester) async {
      var selected = -1;
      await pumpShell(
        tester,
        Scaffold(
          body: Align(
            alignment: Alignment.bottomCenter,
            child: FideluneNavBar(
              items: fideluneNavItems,
              currentIndex: 1,
              onSelect: (index) => selected = index,
            ),
          ),
        ),
      );
      final navRect = tester.getRect(find.byType(FideluneNavBar));
      expect(navRect.height, 52);
      expect(navRect.width, 402);
      final panel = tester.widget<FidelunePanel>(find.byType(FidelunePanel));
      expect(panel.radius, 14);
      for (final item in fideluneNavItems) {
        expect(pressable(item.label), findsOneWidget);
      }
      final selectedLabel = tester.widget<Text>(find.text('音源'));
      expect(selectedLabel.style!.fontSize, 11);
      expect(selectedLabel.style!.letterSpacing, closeTo(0.385, 1e-9));
      expect(selectedLabel.style!.color, FideluneColors.light.ink);
      final unselectedLabel = tester.widget<Text>(find.text('发现'));
      expect(unselectedLabel.style!.color, FideluneColors.light.mut);
      // 选中态包含金色菱形与金线。
      final goldBoxes = find.byWidgetPredicate(
        (widget) =>
            widget is ColoredBox && widget.color == FideluneColors.light.gold,
      );
      expect(goldBoxes, findsOneWidget);
      await tester.tap(pressable('资料库'));
      expect(selected, 2);
    });

    testWidgets('迷你播放器圆角 13、封面 37、星标/播放独立、无下一首', (tester) async {
      var opens = 0;
      var stars = 0;
      var plays = 0;
      await pumpShell(
        tester,
        Scaffold(
          body: Align(
            alignment: Alignment.bottomCenter,
            child: FideluneMiniPlayer(
              title: '落日以后',
              artist: '林遥',
              cover: const ColoredBox(color: Color(0xFF445566)),
              starred: true,
              onOpen: () => opens++,
              onToggleStar: () => stars++,
              onTogglePlay: () => plays++,
            ),
          ),
        ),
      );
      expect(tester.getRect(find.byType(FideluneMiniPlayer)).height, 52);
      final miniPanel = tester.widget<Container>(
        find
            .descendant(
              of: find.byType(FideluneMiniPlayer),
              matching: find.byType(Container),
            )
            .first,
      );
      expect(
        (miniPanel.decoration! as BoxDecoration).borderRadius,
        BorderRadius.circular(13),
      );
      final title = tester.widget<Text>(find.text('落日以后'));
      expect(title.style!.fontSize, 14);
      expect(title.style!.fontWeight, FontWeight.w600);
      expect(title.style!.letterSpacing, closeTo(0.42, 1e-9));
      expect(title.style!.color, FideluneFixedColors.miniText);
      final artist = tester.widget<Text>(find.text('林遥'));
      expect(artist.style!.fontSize, 12);
      expect(artist.style!.color, FideluneFixedColors.miniMuted);
      final coverBox = tester.getRect(
        find.descendant(
          of: find.byType(FideluneMiniPlayer),
          matching: find.byWidgetPredicate(
            (widget) =>
                widget is ClipRRect &&
                widget.borderRadius == BorderRadius.circular(4),
          ),
        ),
      );
      expect(coverBox.width, 37);
      expect(coverBox.height, 37);
      expect(find.byIcon(Icons.skip_next), findsNothing);
      expect(pressable('打开播放页'), findsOneWidget);
      expect(pressable('取消收藏'), findsOneWidget);
      expect(pressable('播放'), findsOneWidget);
      await tester.tap(pressable('打开播放页'));
      await tester.tap(pressable('取消收藏'));
      await tester.tap(pressable('播放'));
      expect([opens, stars, plays], [1, 1, 1]);
    });

    testWidgets('装饰层不拦截触控：底栏渐变与纸纹场景点击穿透', (tester) async {
      var behindDock = 0;
      await pumpShell(
        tester,
        Stack(
          children: [
            Positioned.fill(
              child: GestureDetector(
                behavior: HitTestBehavior.opaque,
                onTap: () => behindDock++,
                child: const SizedBox.expand(),
              ),
            ),
            Positioned(
              left: 0,
              right: 0,
              bottom: 0,
              child: FideluneDock(
                items: fideluneNavItems,
                currentIndex: 0,
                onSelect: (_) {},
              ),
            ),
          ],
        ),
      );
      // 底栏底部安全区只有渐变装饰，点击应落到下层。
      await tester.tapAt(const Offset(201, 860));
      expect(behindDock, 1);

      var behindBackdrop = 0;
      await tester.pumpWidget(
        FideluneTestShell(
          home: Stack(
            children: [
              Positioned.fill(
                child: GestureDetector(
                  behavior: HitTestBehavior.opaque,
                  onTap: () => behindBackdrop++,
                  child: const SizedBox.expand(),
                ),
              ),
              const Positioned.fill(
                child: FideluneBackdrop(
                  kind: FidelunePageKind.source,
                  child: SizedBox.expand(),
                ),
              ),
            ],
          ),
        ),
      );
      await tester.pump(const Duration(milliseconds: 100));
      await tester.tapAt(const Offset(200, 400));
      expect(behindBackdrop, 1);
    });
  });
}
