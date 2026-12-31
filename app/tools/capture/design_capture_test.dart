import 'dart:async' show unawaited;
import 'dart:io';
import 'dart:ui' as ui;

import 'package:fidelune/ui/fidelune_assets.dart';
import 'package:fidelune/ui/fidelune_buttons.dart';
import 'package:fidelune/ui/fidelune_dialog.dart';
import 'package:fidelune/ui/fidelune_icons.dart';
import 'package:fidelune/ui/fidelune_menu.dart';
import 'package:fidelune/ui/fidelune_toast.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../test/ui/support/fidelune_scenes.dart';

/// D05 视觉证据采集（仅本地手动运行）：
/// `FIDELUNE_CAPTURE_DIR=<dir> flutter test tools/capture/design_capture_test.dart`
/// 依赖 Windows 系统字体（Georgia / Noto Serif SC / Times New Roman / Microsoft YaHei）。
const _captureDirEnv = 'FIDELUNE_CAPTURE_DIR';

Future<void> _loadFonts() async {
  Future<void> load(String family, List<String> files) async {
    final loader = FontLoader(family);
    var any = false;
    for (final file in files) {
      final path = 'C:/Windows/Fonts/$file';
      if (!File(path).existsSync()) continue;
      final bytes = File(path).readAsBytesSync();
      loader.addFont(
        Future.value(ByteData.view(Uint8List.fromList(bytes).buffer)),
      );
      any = true;
    }
    if (any) await loader.load();
  }

  await load('Georgia', ['georgia.ttf', 'georgiab.ttf']);
  await load('Songti SC', ['NotoSerifSC-VF.ttf']);
  await load('Noto Serif SC', ['NotoSerifSC-VF.ttf']);
  await load('SimSun', ['simsun.ttc', 'simsunb.ttf']);
  await load('Garamond', [
    'times.ttf',
    'timesbd.ttf',
    'timesi.ttf',
    'timesbi.ttf',
  ]);
  await load('PingFang SC', ['msyh.ttc', 'msyhbd.ttc']);
}

void main() {
  final captureDir = Platform.environment[_captureDirEnv];
  if (captureDir == null) {
    test('design capture skipped (set $_captureDirEnv)', () {}, skip: true);
    return;
  }

  setUpAll(() async {
    await _loadFonts();
  });

  Future<void> configureView(
    WidgetTester tester, {
    Size size = const Size(402, 874),
    double dpr = 2.0,
  }) async {
    tester.view.devicePixelRatio = dpr;
    tester.view.physicalSize = size * dpr;
    tester.view.padding = FakeViewPadding(top: 48 * dpr, bottom: 24 * dpr);
    tester.view.viewPadding = FakeViewPadding(top: 48 * dpr, bottom: 24 * dpr);
    addTearDown(tester.view.reset);
  }

  Future<void> precacheAll(WidgetTester tester, BuildContext context) async {
    await tester.runAsync(() async {
      for (final item in FideluneAssets.manifest) {
        await precacheImage(AssetImage(item.asset), context);
      }
    });
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
  }

  Future<void> capture(
    WidgetTester tester,
    GlobalKey boundaryKey,
    String name,
  ) async {
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    await tester.pump(const Duration(milliseconds: 50));
    final boundary =
        boundaryKey.currentContext!.findRenderObject()!
            as RenderRepaintBoundary;
    await tester.runAsync(() async {
      final image = await boundary.toImage(pixelRatio: 2.0);
      final data = await image.toByteData(format: ui.ImageByteFormat.png);
      final file = File('$captureDir/$name.png');
      file.parent.createSync(recursive: true);
      file.writeAsBytesSync(data!.buffer.asUint8List());
      image.dispose();
    });
  }

  Future<GlobalKey> pumpScene(
    WidgetTester tester, {
    required Widget scene,
    bool dark = false,
    bool disableAnimations = false,
  }) async {
    final key = GlobalKey();
    await tester.pumpWidget(
      RepaintBoundary(
        key: key,
        child: FideluneTestShell(
          dark: dark,
          disableAnimations: disableAnimations,
          home: scene,
        ),
      ),
    );
    final context = tester.element(
      find.byType(SourceScene).evaluate().isNotEmpty
          ? find.byType(SourceScene)
          : find.byType(LibraryScene),
    );
    await precacheAll(tester, context);
    await tester.pump(const Duration(milliseconds: 400));
    return key;
  }

  Finder iconButton(String semanticLabel) {
    return find.byWidgetPredicate(
      (widget) =>
          widget is FideluneIconButton && widget.semanticLabel == semanticLabel,
    );
  }

  for (final dark in [false, true]) {
    final theme = dark ? 'dark' : 'light';

    testWidgets('capture source-$theme', (tester) async {
      await configureView(tester);
      final key = await pumpScene(
        tester,
        dark: dark,
        scene: const SourceScene(),
      );
      await capture(tester, key, 'source-$theme');
    });

    testWidgets('capture library-$theme', (tester) async {
      await configureView(tester);
      final key = await pumpScene(
        tester,
        dark: dark,
        scene: const LibraryScene(),
      );
      await capture(tester, key, 'library-$theme');
    });

    testWidgets('capture menu-$theme', (tester) async {
      await configureView(tester);
      final key = await pumpScene(
        tester,
        dark: dark,
        scene: const LibraryScene(),
      );
      final context = tester.element(find.byType(LibraryScene));
      unawaited(
        showFideluneMenu(
          context: context,
          anchor: const Rect.fromLTWH(310, 400, 40, 40),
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
            FideluneMenuEntry(label: '文件管理', icon: FideluneGlyph.folder),
          ],
        ),
      );
      await capture(tester, key, 'menu-$theme');
      dismissFideluneMenu();
      await tester.pump();
    });

    testWidgets('capture library-more-menu-$theme', (tester) async {
      await configureView(tester);
      final key = await pumpScene(
        tester,
        dark: dark,
        scene: const LibraryScene(),
      );
      final context = tester.element(find.byType(LibraryScene));
      final anchor = tester.getRect(iconButton('更多'));
      unawaited(
        showFideluneMenu(
          context: context,
          anchor: anchor,
          entries: const [
            FideluneMenuEntry(label: '纠错与恢复', icon: FideluneGlyph.history),
          ],
        ),
      );
      await capture(tester, key, 'library-more-menu-$theme');
      dismissFideluneMenu();
      await tester.pump();
    });

    testWidgets('capture dialog-input-$theme', (tester) async {
      await configureView(tester);
      final key = await pumpScene(
        tester,
        dark: dark,
        scene: const LibraryScene(),
      );
      final context = tester.element(find.byType(LibraryScene));
      unawaited(
        showFideluneAskDialog(
          context,
          title: '新建歌单',
          message: '歌单名称',
          confirmLabel: '创建',
          initialValue: '',
        ),
      );
      await capture(tester, key, 'dialog-input-$theme');
      Navigator.of(context).pop();
      await tester.pump(const Duration(milliseconds: 300));
    });

    testWidgets('capture dialog-danger-$theme', (tester) async {
      await configureView(tester);
      final key = await pumpScene(
        tester,
        dark: dark,
        scene: const LibraryScene(),
      );
      final context = tester.element(find.byType(LibraryScene));
      unawaited(
        showFideluneConfirmDialog(
          context,
          title: '删除「长途旅行」？',
          message: '只删除歌单及其组织关系，原始音乐与收藏将保留。',
          confirmLabel: '删除',
          danger: true,
        ),
      );
      await capture(tester, key, 'dialog-danger-$theme');
      Navigator.of(context).pop();
      await tester.pump(const Duration(milliseconds: 300));
    });

    testWidgets('capture toast-$theme', (tester) async {
      await configureView(tester);
      final key = await pumpScene(
        tester,
        dark: dark,
        scene: const LibraryScene(),
      );
      final context = tester.element(find.byType(LibraryScene));
      FideluneToast.show(context, '已加入「长途旅行」', aboveMini: true);
      await capture(tester, key, 'toast-$theme');
      FideluneToast.dismiss();
      await tester.pump();
    });

    testWidgets('capture toast-undo-$theme', (tester) async {
      await configureView(tester);
      final key = await pumpScene(
        tester,
        dark: dark,
        scene: const LibraryScene(),
      );
      final context = tester.element(find.byType(LibraryScene));
      FideluneToast.show(
        context,
        '已调整顺序',
        actionLabel: '撤销',
        onAction: () {},
        aboveMini: true,
      );
      await capture(tester, key, 'toast-undo-$theme');
      FideluneToast.dismiss();
      await tester.pump();
    });
  }

  testWidgets('capture source-short-light', (tester) async {
    await configureView(tester, size: const Size(402, 650));
    final key = await pumpScene(tester, scene: const SourceScene());
    await capture(tester, key, 'source-short-light');
  });

  testWidgets('capture library-short-light', (tester) async {
    await configureView(tester, size: const Size(402, 650));
    final key = await pumpScene(tester, scene: const LibraryScene());
    await capture(tester, key, 'library-short-light');
  });
}
