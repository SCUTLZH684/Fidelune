import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:fidelune/app/fidelune_app.dart';
import 'package:fidelune/app/fidelune_shell.dart';
import 'package:fidelune/app/providers.dart';
import 'package:fidelune/app/theme/sugina_icons.dart';
import 'package:fidelune/app/theme/sugina_surfaces.dart';
import 'package:fidelune/data/db/fidelune_database.dart';
import 'package:fidelune/data/db/fidelune_queries.dart';
import 'package:fidelune/domain/playback/playback_models.dart';
import 'package:fidelune/domain/scanner/scan_models.dart';
import 'package:fidelune/features/album/album_detail_page.dart';
import 'package:fidelune/features/library/library_page.dart';
import 'package:fidelune/features/settings/settings_page.dart';
import 'package:fidelune/features/sources/local_music_page.dart';
import 'package:fidelune/features/sources/sources_page.dart';
import 'package:fidelune/features/welcome/welcome_page.dart';
import 'package:fidelune/platform/local_desktop_gateways.dart';
import 'package:fidelune/platform/platform_factory.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

/// Exact Sugina V3.2 iPhone 16 Pro logical viewport (`402 × 874`, DPR `1.0`).
const Size kSuginaViewport = Size(402, 874);

/// Builds a valid 16-bit stereo 44.1 kHz PCM WAV file with an appended RIFF
/// `LIST`/`INFO` chunk (`INAM`, `IART`, `IPRD`, `ITRK`) so
/// `LocalMetadataProbeGateway` and `IncrementalScanner` index real album/track
/// metadata directly from disk.
Uint8List _buildTaggedPcmWav({
  required String title,
  required String artist,
  required String album,
  required int trackNumber,
  int frameCount = 44100,
  int sampleRate = 44100,
  int seed = 1,
}) {
  const int channels = 2;
  const int bitDepth = 16;
  const int bytesPerSample = bitDepth ~/ 8;
  const int blockAlign = channels * bytesPerSample;
  final int dataSize = frameCount * blockAlign;
  final int byteRate = sampleRate * blockAlign;

  // Encode RIFF INFO subchunks.
  final BytesBuilder infoSubchunks = BytesBuilder(copy: false);
  void addInfoTag(String fourCc, String value) {
    final List<int> valBytes = <int>[...utf8.encode(value), 0]; // NUL-terminated
    infoSubchunks.add(ascii.encode(fourCc));
    final ByteData lenBd = ByteData(4)
      ..setUint32(0, valBytes.length, Endian.little);
    infoSubchunks.add(lenBd.buffer.asUint8List());
    infoSubchunks.add(valBytes);
    if (valBytes.length.isOdd) {
      infoSubchunks.addByte(0); // RIFF word-alignment pad
    }
  }

  addInfoTag('INAM', title);
  addInfoTag('IART', artist);
  addInfoTag('IPRD', album);
  addInfoTag('ITRK', '$trackNumber');

  final Uint8List infoPayload = infoSubchunks.toBytes();
  final int listChunkBodySize = 4 + infoPayload.length; // 'INFO' + subchunks
  final int riffBodySize =
      4 + (8 + 16) + (8 + dataSize) + (8 + listChunkBodySize);

  final Uint8List out = Uint8List(8 + riffBodySize);
  final ByteData bd = ByteData.sublistView(out);
  var pos = 0;

  // RIFF header
  out.setRange(pos, pos + 4, ascii.encode('RIFF'));
  pos += 4;
  bd.setUint32(pos, riffBodySize, Endian.little);
  pos += 4;
  out.setRange(pos, pos + 4, ascii.encode('WAVE'));
  pos += 4;

  // fmt chunk
  out.setRange(pos, pos + 4, ascii.encode('fmt '));
  pos += 4;
  bd.setUint32(pos, 16, Endian.little);
  pos += 4;
  bd.setUint16(pos, 1, Endian.little); // PCM
  pos += 2;
  bd.setUint16(pos, channels, Endian.little);
  pos += 2;
  bd.setUint32(pos, sampleRate, Endian.little);
  pos += 4;
  bd.setUint32(pos, byteRate, Endian.little);
  pos += 4;
  bd.setUint16(pos, blockAlign, Endian.little);
  pos += 2;
  bd.setUint16(pos, bitDepth, Endian.little);
  pos += 2;

  // data chunk
  out.setRange(pos, pos + 4, ascii.encode('data'));
  pos += 4;
  bd.setUint32(pos, dataSize, Endian.little);
  pos += 4;
  for (var i = 0; i < dataSize; i++) {
    out[pos + i] = ((i * 23 + seed * 17) & 0xFF);
  }
  pos += dataSize;

  // LIST / INFO chunk
  out.setRange(pos, pos + 4, ascii.encode('LIST'));
  pos += 4;
  bd.setUint32(pos, listChunkBodySize, Endian.little);
  pos += 4;
  out.setRange(pos, pos + 4, ascii.encode('INFO'));
  pos += 4;
  out.setRange(pos, pos + infoPayload.length, infoPayload);

  return out;
}

class _TestHarness {
  _TestHarness({
    required this.tempRoot,
    required this.sandbox,
    required this.services,
  });

  final Directory tempRoot;
  final LocalSandboxFileGateway sandbox;
  final AppServices services;

  static Future<_TestHarness> create({bool welcomeCompleted = false}) async {
    final Directory tempRoot =
        await Directory.systemTemp.createTemp('fidelune_ui_e2e_');
    final PlatformServices platform =
        PlatformServices.desktop(sandboxRoot: tempRoot);
    final LocalSandboxFileGateway sandbox =
        platform.sandbox as LocalSandboxFileGateway;
    final layout = await sandbox.initializeSandboxLayout();

    final FideluneDatabase db = FideluneDatabase.inMemory();
    await db.ensureInitialized();
    if (welcomeCompleted) {
      await db.setWelcomeCompleted(true);
    }

    final AppServices services = AppServices.create(
      database: db,
      platform: platform,
      layout: layout,
    );
    return _TestHarness(
      tempRoot: tempRoot,
      sandbox: sandbox,
      services: services,
    );
  }

  Future<void> writeMusicRelFile(String relPath, Uint8List bytes) async {
    final File target = File(
      p.joinAll(<String>[sandbox.musicRootDir.path, ...relPath.split('/')]),
    );
    await target.parent.create(recursive: true);
    await target.writeAsBytes(bytes, flush: true);
  }

  Future<void> dispose() async {
    await services.dispose();
    if (await tempRoot.exists()) {
      await tempRoot.delete(recursive: true);
    }
  }
}

void _configureSuginaViewport(WidgetTester tester) {
  tester.view.physicalSize = kSuginaViewport;
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
}

/// Pumps several bounded frames (safe even while repeating animations like
/// `SuginaEqualizerBars` are running).
Future<void> _pumpFrames(
  WidgetTester tester, {
  int count = 8,
  Duration step = const Duration(milliseconds: 100),
}) async {
  for (var i = 0; i < count; i++) {
    await tester.pump(step);
  }
}

/// Yields briefly to the real OS I/O event loop while pumping FakeAsync
/// microtasks so Drift + `dart:io` + Riverpod widgets complete cleanly without
/// deadlocking Drift's executor queue across zones.
Future<void> _flushIoAndFrames(
  WidgetTester tester, {
  int ioRounds = 4,
  int frameCount = 8,
  Duration frameStep = const Duration(milliseconds: 100),
}) async {
  for (var i = 0; i < ioRounds; i++) {
    await tester.pump();
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 15)),
    );
    await tester.pump();
  }
  await _pumpFrames(tester, count: frameCount, step: frameStep);
}

/// Pumps FakeAsync microtasks + brief real-I/O yields until [finder] matches
/// at least one widget (or [timeout] expires).
Future<void> _pumpUntilFound(
  WidgetTester tester,
  Finder finder, {
  Duration timeout = const Duration(seconds: 5),
}) async {
  final DateTime deadline = DateTime.now().add(timeout);
  while (finder.evaluate().isEmpty) {
    await tester.pump(const Duration(milliseconds: 50));
    if (finder.evaluate().isNotEmpty) {
      break;
    }
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 10)),
    );
    await tester.pump();
    if (DateTime.now().isAfter(deadline)) {
      break;
    }
  }
  await _pumpFrames(tester, count: 4, step: const Duration(milliseconds: 50));
}

/// Runs an async [action] that interleaves Drift DB / Riverpod notifications
/// with real `dart:io` operations without freezing the test zone.
Future<T> _runWithIo<T>(
  WidgetTester tester,
  Future<T> Function() action, {
  Duration timeout = const Duration(seconds: 10),
}) async {
  Object? caughtError;
  StackTrace? caughtStack;
  bool completed = false;
  late T result;

  final Future<void> work = action().then(
    (T value) {
      result = value;
      completed = true;
    },
    onError: (Object e, StackTrace st) {
      caughtError = e;
      caughtStack = st;
      completed = true;
    },
  );

  final DateTime deadline = DateTime.now().add(timeout);
  while (!completed) {
    await tester.pump();
    if (completed) break;
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 10)),
    );
    await tester.pump();
    if (DateTime.now().isAfter(deadline)) {
      throw TimeoutException('_runWithIo timed out after $timeout');
    }
  }
  await work;
  if (caughtError != null) {
    Error.throwWithStackTrace(caughtError!, caughtStack ?? StackTrace.current);
  }
  return result;
}

/// Unmounts the widget tree cleanly before tearing down [AppServices] so no
/// widget listeners observe a closed database.
Future<void> _unmountAndDispose(
  WidgetTester tester,
  _TestHarness harness,
) async {
  await tester.pumpWidget(const SizedBox.shrink());
  await tester.pump();
  await tester.runAsync(harness.dispose);
}

void main() {
  testWidgets(
    '1. Welcome 15s Gate (overridden to 1s) & Default Home Tab -> Sources',
    (WidgetTester tester) async {
      _configureSuginaViewport(tester);
      final _TestHarness harness =
          await _runWithIo(tester, _TestHarness.create);

      try {
        await tester.pumpWidget(
          ProviderScope(
            overrides: [
              appServicesProvider.overrideWithValue(harness.services),
              welcomeCountdownSecondsProvider.overrideWithValue(1),
            ],
            child: const FideluneApp(),
          ),
        );
        await _pumpFrames(tester);

        // WelcomePage is displayed first.
        expect(find.byType(WelcomePage), findsOneWidget);
        expect(find.byType(FideluneShell), findsNothing);

        // Displays container data-loss warning distinguishing 「删除 App」 vs 「卸载 App」.
        expect(find.textContaining('「删除 App」'), findsOneWidget);
        expect(find.textContaining('「卸载 App」'), findsOneWidget);

        // Button is disabled during countdown.
        final Finder proceedBtn = find.byKey(const Key('welcome_proceed_button'));
        expect(proceedBtn, findsOneWidget);
        expect(find.text('继续（1 秒）'), findsOneWidget);
        final GestureDetector disabledGesture =
            tester.widget<GestureDetector>(proceedBtn);
        expect(disabledGesture.onTap, isNull);

        // Tapping while disabled keeps user on WelcomePage.
        await tester.tap(proceedBtn);
        await _pumpFrames(tester, count: 3);
        expect(find.byType(WelcomePage), findsOneWidget);

        // Advance 1 second -> countdown completes and button enables.
        await tester.pump(const Duration(seconds: 1));
        await _pumpFrames(tester, count: 3);
        expect(find.text('进入 Fidelune'), findsOneWidget);
        final GestureDetector enabledGesture =
            tester.widget<GestureDetector>(proceedBtn);
        expect(enabledGesture.onTap, isNotNull);

        // Tap continue -> persists welcome_completed and lands on 音源 (Sources) tab!
        await tester.tap(proceedBtn);
        await _pumpUntilFound(tester, find.byType(FideluneShell));
        await _flushIoAndFrames(tester);

        expect(find.byType(WelcomePage), findsNothing);
        expect(find.byType(FideluneShell), findsOneWidget);
        expect(find.byType(SourcesPage), findsOneWidget);
        expect(find.text('本地音乐'), findsOneWidget);
        expect(tester.takeException(), isNull);
      } finally {
        await _unmountAndDispose(tester, harness);
      }
    },
  );

  testWidgets(
    '2. Sources -> Local -> Library -> Album Fold -> Dual-State Player (Light & Dark)',
    (WidgetTester tester) async {
      _configureSuginaViewport(tester);
      final _TestHarness harness = await _runWithIo(
        tester,
        () => _TestHarness.create(welcomeCompleted: true),
      );

      try {
        await tester.pumpWidget(
          ProviderScope(
            overrides: [
              appServicesProvider.overrideWithValue(harness.services),
              welcomeCountdownSecondsProvider.overrideWithValue(1),
            ],
            child: const FideluneApp(),
          ),
        );
        await _pumpFrames(tester);

        // Verify SourcesPage shows 本地音乐 + disabled 第三方音源 / 其他连接 (暂未开放).
        expect(find.byType(SourcesPage), findsOneWidget);
        expect(find.text('本地音乐'), findsOneWidget);
        expect(find.text('第三方音源'), findsOneWidget);
        expect(find.text('其他连接'), findsOneWidget);
        expect(find.text('暂未开放'), findsNWidgets(2));

        // Seed and scan a real 2-track WAV album + synced external LRC for Track 1.
        final ({ScanSummary? scan, int trackCount, String track1Id}) seeded =
            await _runWithIo(tester, () async {
          await harness.writeMusicRelFile(
            'Moonlit/01_first_light.wav',
            _buildTaggedPcmWav(
              title: 'First Light',
              artist: 'Sugina Quartet',
              album: 'Moonlit Sonata',
              trackNumber: 1,
              frameCount: 44100,
              seed: 11,
            ),
          );
          await harness.writeMusicRelFile(
            'Moonlit/02_quiet_dusk.wav',
            _buildTaggedPcmWav(
              title: 'Quiet Dusk',
              artist: 'Sugina Quartet',
              album: 'Moonlit Sonata',
              trackNumber: 2,
              frameCount: 44100,
              seed: 22,
            ),
          );
          await harness.writeMusicRelFile(
            'Moonlit/01_first_light.lrc',
            Uint8List.fromList(
              utf8.encode('[00:00.00]月光倾泻在和纸上\n[00:00.50]夜风轻拂檐角\n'),
            ),
          );

          final ScanSummary? scan =
              await harness.services.scanner.triggerScan(ScanTrigger.manual);
          final List<Map<String, Object?>> trackRows = await harness
              .services.database
              .selectMaps(
            "SELECT track_id, title_raw FROM tracks WHERE status = 'active' "
            'ORDER BY track_number ASC;',
          );
          final String firstId = trackRows.first['track_id']! as String;

          // Favorite Track 1 ONLY (so Library opens AlbumDetailPage in folded mode!).
          await harness.services.libraryService.toggleTrackFavorite(firstId);
          return (
            scan: scan,
            trackCount: trackRows.length,
            track1Id: firstId,
          );
        });
        expect(seeded.scan, isNotNull);
        expect(seeded.scan!.filesAdded, 2);
        expect(seeded.trackCount, 2);
        expect(seeded.track1Id, isNotEmpty);
        await _flushIoAndFrames(tester);

        // Sources hero card reflects live 1 album · 2 tracks; open LocalMusicPage.
        expect(find.text('1 张专辑 · 2 首'), findsOneWidget);
        await tester.tap(find.text('本地音乐'));
        await _pumpFrames(tester);
        expect(find.byType(LocalMusicPage), findsOneWidget);
        expect(find.text('Moonlit Sonata'), findsOneWidget);

        // Switch to 资料库 tab -> album appears -> open AlbumDetailPage.
        await tester.tap(find.byKey(const Key('nav_tab_library')));
        await _pumpFrames(tester);

        final Finder libraryAlbumTitle = find.descendant(
          of: find.byType(LibraryPage),
          matching: find.text('Moonlit Sonata'),
        );
        expect(libraryAlbumTitle, findsOneWidget);
        await tester.tap(libraryAlbumTitle);
        await _pumpFrames(tester);

        expect(find.byType(AlbumDetailPage), findsOneWidget);

        // Verify folded 收藏曲目 view: shows 1 track + 显示完整专辑 button!
        expect(find.textContaining('1 首'), findsOneWidget);
        expect(find.textContaining('收藏曲目'), findsOneWidget);
        expect(find.text('First Light'), findsOneWidget);
        expect(find.text('Quiet Dusk'), findsNothing);
        expect(find.text('显示完整专辑'), findsOneWidget);

        // Tap Track 1 to start playback -> MiniPlayerBar appears!
        await tester.tap(find.text('First Light'));
        await _flushIoAndFrames(tester);

        final Finder miniBar = find.byKey(const Key('mini_player_bar'));
        expect(miniBar, findsOneWidget);
        expect(find.byKey(const Key('mini_player_star_button')), findsOneWidget);
        expect(
          find.byKey(const Key('mini_player_play_pause_button')),
          findsOneWidget,
        );

        // STRICTLY NO next button inside MiniPlayerBar!
        final Iterable<FideluneIcon> miniIcons = tester.widgetList<FideluneIcon>(
          find.descendant(
            of: miniBar,
            matching: find.byType(FideluneIcon),
          ),
        );
        expect(
          miniIcons.any((FideluneIcon i) => i.id == FideluneIconId.next),
          isFalse,
        );
        expect(
          find.descendant(
            of: miniBar,
            matching: find.bySemanticsLabel('下一首'),
          ),
          findsNothing,
        );

        // Tap MiniPlayerBar -> FullPlayerDrawer opens!
        await tester.tap(find.byKey(const Key('mini_player_open_area')));
        await _pumpFrames(tester);
        expect(find.byKey(const Key('full_player_drawer')), findsOneWidget);

        // Switch to Lyrics view.
        await tester.tap(find.byKey(const Key('player_aux_lyrics')));
        await _pumpUntilFound(tester, find.byKey(const Key('lyrics_scroll_view')));
        expect(find.byKey(const Key('lyrics_scroll_view')), findsOneWidget);
        expect(
          find.textContaining('月光倾泻在和纸上', findRichText: true),
          findsOneWidget,
        );

        // Switch to Output Device view -> verify NO output-chain diagnostics!
        await tester.tap(find.byKey(const Key('player_aux_device')));
        await _pumpFrames(tester);
        expect(find.text('输出设备'), findsOneWidget);
        expect(find.byKey(const Key('output_device_name')), findsOneWidget);
        expect(find.text('选择输出设备'), findsOneWidget);
        expect(find.textContaining('Bit-perfect'), findsNothing);
        expect(find.textContaining('bit-perfect'), findsNothing);
        expect(find.textContaining('独占'), findsNothing);
        expect(find.textContaining('重采样'), findsNothing);
        expect(find.textContaining('输出链路'), findsNothing);

        // Switch to Current Playback Range view.
        await tester.tap(find.byKey(const Key('player_aux_range')));
        await _pumpFrames(tester);
        expect(find.text('当前播放范围'), findsOneWidget);
        expect(find.byKey(const Key('playback_range_list')), findsOneWidget);

        // Verify Dark mode dual-state rendering while player is open -> no overflow/exception!
        await _runWithIo(
          tester,
          () => harness.services.database.setThemeMode('dark'),
        );
        await _pumpFrames(tester);
        final BuildContext drawerCtx =
            tester.element(find.byKey(const Key('full_player_drawer')));
        expect(Theme.of(drawerCtx).brightness, Brightness.dark);
        expect(tester.takeException(), isNull);

        // Return from aux view to cover view, then close FullPlayerDrawer!
        await tester.tap(
          find.byKey(const Key('full_player_header_leading_button')),
        );
        await _pumpFrames(tester);
        await tester.tap(
          find.byKey(const Key('full_player_header_leading_button')),
        );
        await _pumpFrames(tester);

        expect(find.byKey(const Key('full_player_drawer')), findsNothing);
        expect(find.byKey(const Key('mini_player_bar')), findsOneWidget);
        expect(tester.takeException(), isNull);
      } finally {
        await _unmountAndDispose(tester, harness);
      }
    },
  );

  testWidgets(
    '3. Settings 7 Subpages, Read-Only Audio Policy, Dark Theme Toggle & About Support Dialog',
    (WidgetTester tester) async {
      _configureSuginaViewport(tester);
      final _TestHarness harness = await _runWithIo(
        tester,
        () => _TestHarness.create(welcomeCompleted: true),
      );

      try {
        await tester.pumpWidget(
          ProviderScope(
            overrides: [
              appServicesProvider.overrideWithValue(harness.services),
              welcomeCountdownSecondsProvider.overrideWithValue(1),
            ],
            child: const FideluneApp(),
          ),
        );
        await _pumpFrames(tester);

        // Navigate to 设置 tab.
        await tester.tap(find.byKey(const Key('nav_tab_settings')));
        await _pumpFrames(tester);

        expect(find.byType(SettingsPage), findsOneWidget);
        // Verify 3 SuginaCardGroup sections holding all 7 entries.
        expect(
          find.descendant(
            of: find.byType(SettingsPage),
            matching: find.byType(SuginaCardGroup),
          ),
          findsNWidgets(3),
        );
        expect(find.byKey(const Key('settings_entry_general')), findsOneWidget);
        expect(
          find.byKey(const Key('settings_entry_playback_audio')),
          findsOneWidget,
        );
        expect(find.byKey(const Key('settings_entry_library')), findsOneWidget);
        expect(
          find.byKey(const Key('settings_entry_files_storage')),
          findsOneWidget,
        );
        expect(
          find.byKey(const Key('settings_entry_appearance')),
          findsOneWidget,
        );
        expect(
          find.byKey(const Key('settings_entry_backup_migration')),
          findsOneWidget,
        );
        expect(find.byKey(const Key('settings_entry_about')), findsOneWidget);

        // 1) Open 播放与音频 -> verify read-only 原生规格优先 and NO quality tier / EQ controls!
        await tester.tap(find.byKey(const Key('settings_entry_playback_audio')));
        await _pumpFrames(tester);
        expect(find.byType(PlaybackAudioSettingsPage), findsOneWidget);
        expect(find.textContaining('原生规格优先'), findsOneWidget);
        expect(find.text('原生采样率与位深优先保留'), findsOneWidget);
        expect(find.text('应用内零主动重采样'), findsOneWidget);
        expect(find.text('零 PCM 软件音量衰减'), findsOneWidget);
        expect(find.byType(Slider), findsNothing);
        expect(find.byType(Switch), findsNothing);
        expect(find.text('标准音质'), findsNothing);
        expect(find.text('极高音质'), findsNothing);
        expect(find.text('EQ'), findsNothing);
        await tester.tap(find.bySemanticsLabel('返回').first);
        await _pumpFrames(tester);

        // 2) Open 外观与交互 -> verify ONLY 杉菜水姬艺术版 V3.2, toggle 深色 mode cleanly!
        await tester.tap(find.byKey(const Key('settings_entry_appearance')));
        await _pumpFrames(tester);
        expect(find.byType(AppearanceSettingsPage), findsOneWidget);
        expect(find.textContaining('杉菜水姬艺术版 V3.2'), findsOneWidget);

        await tester.tap(find.byKey(const Key('appearance_theme_mode_dark')));
        await _flushIoAndFrames(tester);
        final BuildContext appearanceCtx =
            tester.element(find.byType(AppearanceSettingsPage));
        expect(Theme.of(appearanceCtx).brightness, Brightness.dark);
        expect(tester.takeException(), isNull);
        await tester.tap(find.bySemanticsLabel('返回').first);
        await _pumpFrames(tester);

        // 3) Open 关于 Fidelune -> tap 支持开发者 local dialog!
        await tester.ensureVisible(
          find.byKey(const Key('settings_entry_about')),
        );
        await tester.tap(find.byKey(const Key('settings_entry_about')));
        await _pumpFrames(tester);
        expect(find.byType(AboutFidelunePage), findsOneWidget);

        final Finder supportBtn =
            find.byKey(const Key('about_support_developer_button'));
        await tester.drag(
          find.descendant(
            of: find.byType(AboutFidelunePage),
            matching: find.byType(ListView),
          ),
          const Offset(0, -400),
        );
        await _pumpFrames(tester, count: 6);
        expect(supportBtn, findsOneWidget);

        await tester.tap(supportBtn);
        await _pumpFrames(tester);
        expect(find.textContaining('不设任何打赏或付费通道'), findsOneWidget);
        expect(
          find.text(FideluneBuildInfo.fullVersionLabel),
          findsOneWidget,
        );
        expect(
          find.byKey(const Key('about_copy_version_button')),
          findsOneWidget,
        );

        await tester.tap(find.text('关闭'));
        await _pumpFrames(tester, count: 6);
        await tester.tap(find.bySemanticsLabel('返回').first);
        await _pumpFrames(tester);

        // 4) Smoke-verify the remaining 4 subpages open cleanly in Dark mode with 0 exceptions.
        for (final Key entryKey in const <Key>[
          Key('settings_entry_general'),
          Key('settings_entry_library'),
          Key('settings_entry_files_storage'),
          Key('settings_entry_backup_migration'),
        ]) {
          await tester.ensureVisible(find.byKey(entryKey));
          await tester.tap(find.byKey(entryKey));
          await _flushIoAndFrames(tester);
          expect(tester.takeException(), isNull);
          await tester.tap(find.bySemanticsLabel('返回').first);
          await _pumpFrames(tester);
        }

        expect(tester.takeException(), isNull);
      } finally {
        await _unmountAndDispose(tester, harness);
      }
    },
  );

  testWidgets(
    '4. 06A (A+C) Native Album Ban UI Flow: hides MiniPlayerBar, shows 继续播放 banner, and exposes 继续上次播放范围 in Library menu',
    (WidgetTester tester) async {
      _configureSuginaViewport(tester);
      final _TestHarness harness = await _runWithIo(
        tester,
        () => _TestHarness.create(welcomeCompleted: true),
      );

      try {
        late String albumAId;
        late String trackA1Id;
        late String trackB1Id;

        // Seed 2 real native albums and scan them.
        final ScanSummary? banScan = await _runWithIo(tester, () async {
          await harness.writeMusicRelFile(
            'AlbumA/01_ban_target.wav',
            _buildTaggedPcmWav(
              title: 'Ban Target Song',
              artist: 'Artist A',
              album: 'Banned Album',
              trackNumber: 1,
              seed: 31,
            ),
          );
          await harness.writeMusicRelFile(
            'AlbumB/01_survivor.wav',
            _buildTaggedPcmWav(
              title: 'Survivor Song',
              artist: 'Artist B',
              album: 'Survivor Album',
              trackNumber: 1,
              seed: 41,
            ),
          );

          final ScanSummary? scan =
              await harness.services.scanner.triggerScan(ScanTrigger.manual);

          final List<Map<String, Object?>> albums = await harness
              .services.database
              .selectMaps(
            "SELECT album_id, title_raw FROM albums WHERE status = 'active';",
          );
          albumAId = albums
              .firstWhere((r) => r['title_raw'] == 'Banned Album')['album_id']!
              as String;

          final List<Map<String, Object?>> tracks = await harness
              .services.database
              .selectMaps(
            "SELECT track_id, title_raw FROM tracks WHERE status = 'active';",
          );
          trackA1Id = tracks
              .firstWhere(
                (r) => r['title_raw'] == 'Ban Target Song',
              )['track_id']! as String;
          trackB1Id = tracks
              .firstWhere(
                (r) => r['title_raw'] == 'Survivor Song',
              )['track_id']! as String;
          return scan;
        });
        expect(banScan, isNotNull);
        expect(banScan!.filesAdded, 2);

        await tester.pumpWidget(
          ProviderScope(
            overrides: [
              appServicesProvider.overrideWithValue(harness.services),
              welcomeCountdownSecondsProvider.overrideWithValue(1),
            ],
            child: const FideluneApp(),
          ),
        );
        await _pumpFrames(tester);

        // Start playback across a 2-track range [trackA1, trackB1], starting on trackA1!
        final bool started = await _runWithIo(
          tester,
          () => harness.services.playbackController.playFromContext(
            sourceKind: ContextSourceKind.favorites,
            sourceId: 'sys_favorites',
            title: '收藏',
            trackIds: <String>[trackA1Id, trackB1Id],
            startIndex: 0,
          ),
        );
        expect(started, isTrue);
        await _pumpFrames(tester, count: 6, step: const Duration(milliseconds: 50));

        // MiniPlayerBar is visible while trackA1 is playing.
        expect(find.byKey(const Key('mini_player_bar')), findsOneWidget);
        expect(find.text('Ban Target Song'), findsOneWidget);

        // Ban Album A while its track is actively playing!
        final banResult = await _runWithIo(
          tester,
          () => harness.services.correctionAndRecoveryService
              .removeNativeAlbumFromLibrary(albumAId),
        );
        expect(banResult.activePlaybackInvalidated, isTrue);

        // Pump briefly (< 5s so the 06A (A) 5-second banner stays visible).
        await _pumpFrames(tester, count: 5, step: const Duration(milliseconds: 50));

        // 1) MiniPlayerBar hides immediately.
        expect(find.byKey(const Key('mini_player_bar')), findsNothing);

        // 2) 06A (A) 继续播放 banner appears!
        final Finder banBanner = find.byKey(const Key('ban_continue_toast'));
        expect(banBanner, findsOneWidget);
        expect(
          find.descendant(
            of: banBanner,
            matching: find.text('继续播放'),
          ),
          findsOneWidget,
        );

        // 3) Switch to 资料库 -> open `…` menu -> verify 06A (C) 继续上次播放范围!
        await tester.tap(find.byKey(const Key('nav_tab_library')));
        await _pumpFrames(tester, count: 6, step: const Duration(milliseconds: 50));

        await tester.tap(find.bySemanticsLabel('资料库更多选项'));
        await _pumpFrames(tester, count: 6, step: const Duration(milliseconds: 50));

        expect(find.text('继续上次播放范围'), findsOneWidget);

        // 4) Tap 继续上次播放范围 -> seamlessly resumes on Survivor Song and restores MiniPlayerBar!
        await tester.tap(find.text('继续上次播放范围'));
        await _flushIoAndFrames(
          tester,
          frameCount: 6,
          frameStep: const Duration(milliseconds: 50),
        );

        expect(find.byKey(const Key('mini_player_bar')), findsOneWidget);
        expect(find.text('Survivor Song'), findsOneWidget);
        expect(tester.takeException(), isNull);
      } finally {
        await _unmountAndDispose(tester, harness);
      }
    },
  );
}
