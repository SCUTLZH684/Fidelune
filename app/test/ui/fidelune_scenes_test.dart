import 'package:fidelune/ui/fidelune_album_card.dart';
import 'package:fidelune/ui/fidelune_art.dart';
import 'package:fidelune/ui/fidelune_buttons.dart';
import 'package:fidelune/ui/fidelune_dock.dart';
import 'package:fidelune/ui/fidelune_header.dart';
import 'package:fidelune/ui/fidelune_icons.dart';
import 'package:fidelune/ui/fidelune_panel.dart';
import 'package:fidelune/ui/fidelune_rows.dart';
import 'package:fidelune/ui/fidelune_source_card.dart';
import 'package:fidelune/ui/fidelune_theme.dart';
import 'package:fidelune/ui/fidelune_tokens.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/fidelune_scenes.dart';

Finder pressable(String label) => find.byWidgetPredicate(
  (widget) => widget is FidelunePressable && widget.semanticLabel == label,
);

Future<void> pumpScene(
  WidgetTester tester,
  Widget scene, {
  bool dark = false,
  bool disableAnimations = false,
  Size size = const Size(402, 874),
}) async {
  tester.view.devicePixelRatio = 2;
  tester.view.physicalSize = size * 2;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    FideluneTestShell(
      home: scene,
      dark: dark,
      disableAnimations: disableAnimations,
    ),
  );
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 100));
}

void main() {
  group('音源测试场景', () {
    testWidgets('浅色几何与原型一致：页眉/三卡/迷你栏/导航', (tester) async {
      await pumpScene(tester, const SourceScene());
      expect(
        tester.getRect(find.byType(FideluneHeader)),
        const Rect.fromLTWH(0, 48, 402, 66),
      );
      final cards = find.byType(FideluneSourceCard);
      expect(
        tester.getRect(cards.at(0)),
        const Rect.fromLTWH(20, 123, 362, 148),
      );
      expect(
        tester.getRect(cards.at(1)),
        const Rect.fromLTWH(20, 287, 362, 110),
      );
      expect(
        tester.getRect(cards.at(2)),
        const Rect.fromLTWH(20, 413, 362, 110),
      );
      expect(
        tester.getRect(find.byType(FideluneMiniPlayer)),
        const Rect.fromLTWH(12, 741, 378, 52),
      );
      expect(
        tester.getRect(find.byType(FideluneNavBar)),
        const Rect.fromLTWH(12, 798, 378, 52),
      );
      expect(
        tester.getRect(find.byType(FideluneDock)),
        const Rect.fromLTWH(0, 741, 402, 133),
      );
      final scroll = tester.widget<SingleChildScrollView>(
        find.byType(SingleChildScrollView),
      );
      expect(scroll.padding, const EdgeInsets.fromLTRB(20, 0, 20, 147));

      final navPanel = tester.widget<FidelunePanel>(
        find.descendant(
          of: find.byType(FideluneNavBar),
          matching: find.byType(FidelunePanel),
        ),
      );
      expect(navPanel.radius, 14);
      expect(navPanel.borderColor, FideluneColors.light.line);
      final miniBox = tester.widget<Container>(
        find
            .descendant(
              of: find.byType(FideluneMiniPlayer),
              matching: find.byType(Container),
            )
            .first,
      );
      expect(
        (miniBox.decoration! as BoxDecoration).borderRadius,
        BorderRadius.circular(13),
      );
    });

    testWidgets('主卡与未开放卡样式、语义与点击行为', (tester) async {
      var local = 0;
      await pumpScene(tester, SourceScene(onOpenLocal: () => local++));
      final title = tester.widget<Text>(find.text('本地音乐'));
      expect(title.style!.fontSize, 20);
      expect(title.style!.fontFamily, 'Georgia');
      expect(title.style!.fontWeight, FontWeight.w600);
      expect(title.style!.letterSpacing, closeTo(0.5, 1e-9));
      expect(title.style!.color, FideluneFixedColors.sourceText);
      final sub = tester.widget<Text>(find.text('50 张专辑 · 464 首'));
      expect(sub.style!.fontSize, 13);
      expect(sub.style!.color, FideluneFixedColors.sourceSub);

      final primaryTile = tester.getRect(
        find
            .descendant(
              of: find.byType(FideluneSourceCard).at(0),
              matching: find.byType(FideluneTileIcon),
            )
            .first,
      );
      expect(primaryTile.width, 56);
      expect(primaryTile.height, 56);

      await tester.tap(pressable('本地音乐，50 张专辑 · 464 首'));
      expect(local, 1);

      final disabledTitle = tester.widget<Text>(find.text('第三方音源'));
      expect(disabledTitle.style!.color, FideluneColors.light.mut);
      expect(pressable('第三方音源，未开放'), findsNothing);
      expect(
        find.descendant(
          of: find.byType(FideluneSourceCard).at(1),
          matching: find.byWidgetPredicate(
            (widget) =>
                widget is FideluneIcon && widget.glyph == FideluneGlyph.right,
          ),
        ),
        findsNothing,
      );
      await tester.tap(find.text('第三方音源'));
      expect(local, 1);
      final disabledSemantics = tester
          .widgetList<Semantics>(
            find.ancestor(
              of: find.text('第三方音源'),
              matching: find.byType(Semantics),
            ),
          )
          .where((widget) => widget.properties.enabled == false);
      expect(disabledSemantics, isNotEmpty);
    });

    testWidgets('迷你栏与导航交互回调：打开、星标、播放、切页独立', (tester) async {
      var opens = 0;
      var stars = 0;
      var plays = 0;
      var tab = -1;
      await pumpScene(
        tester,
        SourceScene(
          onOpenPlayer: () => opens++,
          onToggleStar: () => stars++,
          onTogglePlay: () => plays++,
          onTab: (index) => tab = index,
        ),
      );
      final starIcon = tester.widget<FideluneIcon>(
        find.descendant(
          of: pressable('取消收藏'),
          matching: find.byType(FideluneIcon),
        ),
      );
      expect(starIcon.filled, isTrue);
      expect(starIcon.color, FideluneFixedColors.miniFav);
      expect(starIcon.size, 20);
      final playIcon = tester.widget<FideluneIcon>(
        find.descendant(
          of: pressable('播放'),
          matching: find.byType(FideluneIcon),
        ),
      );
      expect(playIcon.glyph, FideluneGlyph.play);
      expect(playIcon.color, FideluneFixedColors.miniPlay);
      await tester.tap(pressable('打开播放页'));
      await tester.tap(pressable('取消收藏'));
      await tester.tap(pressable('播放'));
      expect([opens, stars, plays], [1, 1, 1]);
      await tester.tap(pressable('设置'));
      expect(tab, 3);
      final selected = tester.widget<Text>(
        find.descendant(
          of: find.byType(FideluneNavBar),
          matching: find.text('音源'),
        ),
      );
      expect(selected.style!.color, FideluneColors.light.ink);
      final unselected = tester.widget<Text>(
        find.descendant(
          of: find.byType(FideluneNavBar),
          matching: find.text('设置'),
        ),
      );
      expect(unselected.style!.color, FideluneColors.light.mut);
      expect(
        find.byWidgetPredicate(
          (widget) =>
              widget is ColoredBox && widget.color == FideluneColors.light.gold,
        ),
        findsOneWidget,
      );
      await tester.tap(pressable('搜索'));
    });

    testWidgets('短屏 402×650：标题 25、留白 16、卡片与底栏位置同原型', (tester) async {
      await pumpScene(tester, const SourceScene(), size: const Size(402, 650));
      expect(tester.getRect(find.byType(FideluneHeader)).height, 55);
      final title = tester.widget<Text>(
        find.descendant(
          of: find.byType(FideluneHeader),
          matching: find.text('音源'),
        ),
      );
      expect(title.style!.fontSize, 25);
      expect(title.style!.letterSpacing, closeTo(2.75, 1e-9));
      final cards = find.byType(FideluneSourceCard);
      expect(
        tester.getRect(cards.at(0)),
        const Rect.fromLTWH(16, 112, 370, 148),
      );
      expect(
        tester.getRect(cards.at(1)),
        const Rect.fromLTWH(16, 276, 370, 110),
      );
      expect(
        tester.getRect(cards.at(2)),
        const Rect.fromLTWH(16, 402, 370, 110),
      );
      expect(
        tester.getRect(find.byType(FideluneMiniPlayer)),
        const Rect.fromLTWH(12, 517, 378, 52),
      );
      expect(
        tester.getRect(find.byType(FideluneNavBar)),
        const Rect.fromLTWH(12, 574, 378, 52),
      );
    });
  });

  group('资料库测试场景', () {
    testWidgets('浅色几何与原型一致：两行入口、专辑标题、2 列网格与迷你栏', (tester) async {
      await pumpScene(tester, const LibraryScene());
      expect(
        tester.getRect(pressable('分类')),
        const Rect.fromLTWH(20, 114, 362, 54),
      );
      expect(
        tester.getRect(pressable('歌单')),
        const Rect.fromLTWH(20, 168, 362, 54),
      );
      final rowTitle = tester.widget<Text>(find.text('分类'));
      expect(rowTitle.style!.fontSize, 17);
      expect(rowTitle.style!.fontFamily, 'Georgia');
      expect(rowTitle.style!.fontWeight, FontWeight.w600);
      expect(rowTitle.style!.letterSpacing, closeTo(0.51, 1e-9));
      final sectionTitle = tester.widget<Text>(find.text('专辑'));
      expect(sectionTitle.style!.fontSize, 21);
      expect(sectionTitle.style!.letterSpacing, closeTo(1.155, 1e-9));
      expect(find.byType(FideluneSprig), findsOneWidget);
      expect(tester.getRect(pressable('筛选')).width, 44);
      expect(tester.getRect(pressable('筛选')).height, 44);

      final cards = find.byType(FideluneAlbumCard);
      expect(
        tester.getRect(cards.at(0)),
        const Rect.fromLTWH(20, 290, 174, 221),
      );
      expect(
        tester.getRect(cards.at(1)),
        const Rect.fromLTWH(208, 290, 174, 221),
      );
      expect(
        tester.getRect(cards.at(2)),
        const Rect.fromLTWH(20, 531, 174, 221),
      );
      expect(
        tester.getRect(cards.at(3)),
        const Rect.fromLTWH(208, 531, 174, 221),
      );
      final cardTitle = tester.widget<Text>(
        find.descendant(
          of: find.byType(FideluneAlbumCard).at(1),
          matching: find.text('落日以后'),
        ),
      );
      expect(cardTitle.style!.fontSize, 15);
      expect(cardTitle.style!.fontWeight, FontWeight.w600);
      expect(cardTitle.style!.letterSpacing, closeTo(0.15, 1e-9));
      expect(cardTitle.style!.height, 1.32);
      final cardArtist = tester.widget<Text>(
        find.descendant(
          of: find.byType(FideluneAlbumCard).at(1),
          matching: find.text('林遥'),
        ),
      );
      expect(cardArtist.style!.fontSize, 13);
      expect(cardArtist.style!.height, 1.32);
      expect(cardArtist.style!.color, FideluneColors.light.mut);
      expect(find.byType(FideluneMiniPlayer), findsOneWidget);
      expect(
        tester.getRect(find.byType(FideluneMiniPlayer)),
        const Rect.fromLTWH(12, 741, 378, 52),
      );
      final navLabel = tester.widget<Text>(
        find.descendant(
          of: find.byType(FideluneNavBar),
          matching: find.text('资料库'),
        ),
      );
      expect(navLabel.style!.color, FideluneColors.light.ink);
    });

    testWidgets('入口与卡片回调：分类/歌单/搜索/更多/筛选/专辑', (tester) async {
      final events = <String>[];
      await pumpScene(
        tester,
        LibraryScene(
          onCategory: () => events.add('category'),
          onPlaylists: () => events.add('playlists'),
          onSearch: () => events.add('search'),
          onMore: () => events.add('more'),
          onFilter: () => events.add('filter'),
          onAlbum: (index) => events.add('album$index'),
        ),
      );
      await tester.tap(pressable('分类'));
      await tester.tap(pressable('歌单'));
      await tester.tap(pressable('搜索'));
      await tester.tap(pressable('更多'));
      await tester.tap(pressable('筛选'));
      await tester.tap(
        find.descendant(
          of: find.byType(FideluneAlbumCard).at(1),
          matching: find.text('落日以后'),
        ),
      );
      expect(events, [
        'category',
        'playlists',
        'search',
        'more',
        'filter',
        'album1',
      ]);
    });
  });

  group('深色、跟随系统与减少动态效果', () {
    testWidgets('深色令牌生效：标题、行、卡片与选中态使用深色表', (tester) async {
      await pumpScene(tester, const LibraryScene(), dark: true);
      final theme = FideluneThemeData.of(
        tester.element(find.byType(LibraryScene)),
      );
      expect(theme.isDark, isTrue);
      expect(theme.colors.bg, FideluneColors.dark.bg);
      final title = tester.widget<Text>(
        find.descendant(
          of: find.byType(FideluneHeader),
          matching: find.text('资料库'),
        ),
      );
      expect(title.style!.color, FideluneColors.dark.text);
      final sectionTitle = tester.widget<Text>(find.text('专辑'));
      expect(sectionTitle.style!.color, FideluneColors.dark.text);
      final navLabel = tester.widget<Text>(
        find.descendant(
          of: find.byType(FideluneNavBar),
          matching: find.text('资料库'),
        ),
      );
      expect(navLabel.style!.color, FideluneColors.dark.ink);
      final artist = tester.widget<Text>(
        find.descendant(
          of: find.byType(FideluneAlbumCard).at(1),
          matching: find.text('林遥'),
        ),
      );
      expect(artist.style!.color, FideluneColors.dark.mut);
      expect(
        find.byWidgetPredicate(
          (widget) =>
              widget is ColoredBox && widget.color == FideluneColors.dark.gold,
        ),
        findsOneWidget,
      );
    });

    testWidgets('ThemeMode.system 跟随系统明暗', (tester) async {
      tester.platformDispatcher.platformBrightnessTestValue = Brightness.dark;
      addTearDown(tester.platformDispatcher.clearPlatformBrightnessTestValue);
      await tester.pumpWidget(
        MaterialApp(
          theme: FideluneTheme.light(),
          darkTheme: FideluneTheme.dark(),
          themeMode: ThemeMode.system,
          home: Builder(
            builder: (context) {
              return Text('dark=${FideluneThemeData.of(context).isDark}');
            },
          ),
        ),
      );
      expect(find.text('dark=true'), findsOneWidget);
      tester.platformDispatcher.platformBrightnessTestValue = Brightness.light;
      await tester.pumpAndSettle();
      expect(find.text('dark=false'), findsOneWidget);
    });

    testWidgets('减少动态效果仍可辨状态：星标变色、导航选中态即时更新', (tester) async {
      var starred = true;
      var tabIndex = 1;
      await pumpScene(
        tester,
        StatefulBuilder(
          builder: (context, setState) {
            return SourceScene(
              starred: starred,
              selectedTab: tabIndex,
              onToggleStar: () => setState(() => starred = !starred),
              onTab: (index) => setState(() => tabIndex = index),
            );
          },
        ),
        disableAnimations: true,
      );
      // 星标取消后立刻变为未收藏色（无缩放动画）。
      await tester.tap(pressable('取消收藏'));
      await tester.pump();
      final starIcon = tester.widget<FideluneIcon>(
        find.descendant(
          of: pressable('收藏'),
          matching: find.byType(FideluneIcon),
        ),
      );
      expect(starIcon.filled, isFalse);
      expect(starIcon.color, FideluneFixedColors.miniText);
      final scale = tester.widget<ScaleTransition>(
        find.byType(ScaleTransition).first,
      );
      expect(scale.scale.value, 1.0);

      // 导航选中态即时切换（金线与墨色可辨）。
      await tester.tap(pressable('资料库'));
      await tester.pump();
      expect(tabIndex, 2);
      final selected = tester.widget<Text>(
        find.descendant(
          of: find.byType(FideluneNavBar),
          matching: find.text('资料库'),
        ),
      );
      expect(selected.style!.color, FideluneColors.light.ink);
      expect(
        find.byWidgetPredicate(
          (widget) =>
              widget is ColoredBox && widget.color == FideluneColors.light.gold,
        ),
        findsOneWidget,
      );
    });
  });
}
