import 'dart:io';

import 'package:fidelune/platform/bridge_failure.dart';
import 'package:fidelune/platform/generated/platform_bridge.g.dart';
import 'package:fidelune/platform/platform_host.dart';
import 'package:fidelune/platform/request_id.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('sandbox layout, identity and error round trip', (tester) async {
    final host = PlatformHost();
    addTearDown(host.dispose);

    final layout = await host.initializeSandboxLayout();
    expect(layout.containerPath, isNotEmpty);
    expect(layout.musicRootPath, endsWith('/Documents/Music'));
    expect(layout.documentsPath, endsWith('/Documents'));
    expect(
      layout.appSupportPath,
      endsWith('/Library/Application Support/Fidelune'),
    );
    expect(layout.databasePath, endsWith('/library.sqlite'));
    expect(layout.diagnosticsPath, endsWith('/diagnostics'));
    expect(layout.importedLyricsPath, endsWith('/imported_lyrics'));
    expect(layout.deleteStagingPath, endsWith('/delete_staging'));
    expect(layout.cueStagingPath, endsWith('/cue_staging'));
    expect(layout.migrationStagingPath, endsWith('/migration_staging'));
    expect(layout.cachesPath, endsWith('/Library/Caches/Fidelune'));
    expect(layout.artworkCachePath, endsWith('/artwork'));
    expect(layout.tmpWorkPath, endsWith('/tmp/fidelune-work'));
    expect(layout.tmpJobsPath, endsWith('/tmp/fidelune-work/jobs'));
    expect(layout.musicExcludedFromBackup, isTrue);
    expect(layout.appSupportProtection, isNot('missing'));
    expect(layout.artworkCacheProtection, isNot('missing'));
    expect(layout.protectedDataAvailable, isTrue);
    for (final path in [
      layout.musicRootPath,
      layout.appSupportPath,
      layout.deleteStagingPath,
      layout.cueStagingPath,
      layout.migrationStagingPath,
      layout.artworkCachePath,
      layout.tmpWorkPath,
      layout.tmpJobsPath,
    ]) {
      expect(Directory(path).existsSync(), isTrue, reason: path);
    }
    expect(
      File('${layout.musicRootPath}/README-Fidelune-Music.txt').existsSync(),
      isTrue,
    );
    // ignore: avoid_print
    print(
      'D02 evidence layout: music=${layout.musicRootPath} '
      'backupExcluded=${layout.musicExcludedFromBackup} '
      'appSupportProtection=${layout.appSupportProtection} '
      'artworkProtection=${layout.artworkCacheProtection} '
      'protectedDataAvailable=${layout.protectedDataAvailable}',
    );

    final probeDir = Directory('${layout.musicRootPath}/__d02_probe__');
    await probeDir.create(recursive: true);
    addTearDown(() async {
      if (await probeDir.exists()) {
        await probeDir.delete(recursive: true);
      }
    });
    const nfdName = 'cafe\u0301.flac';
    const nfcName = 'caf\u00e9.flac';
    await File(
      '${probeDir.path}/$nfdName',
    ).writeAsBytes(List<int>.filled(7, 1));

    final identity = await host.inspectFileIdentity('__d02_probe__/$nfcName');
    expect(identity.exists, isTrue);
    expect(identity.isRegularFile, isTrue);
    expect(identity.isDirectory, isFalse);
    expect(identity.sizeBytes, 7);
    expect(identity.mtimeNs, greaterThan(0));
    expect(identity.relativePath, '__d02_probe__/$nfdName');
    expect(identity.normalizedPath, '__d02_probe__/$nfcName');
    // ignore: avoid_print
    print(
      'D02 evidence identity: relative=${identity.relativePath} '
      'normalized=${identity.normalizedPath} size=${identity.sizeBytes} '
      'mtimeNs=${identity.mtimeNs} documentId=${identity.documentId} '
      'generationId=${identity.generationId} '
      'resourceId=${identity.fileResourceId} '
      'protection=${identity.fileProtection}',
    );

    final missing = await host.inspectFileIdentity(
      '__d02_probe__/missing.flac',
    );
    expect(missing.exists, isFalse);
    expect(missing.normalizedPath, '__d02_probe__/missing.flac');

    Future<void> expectInvalidPath(
      String relPath,
      String needle, {
      String? expectedEcho,
    }) async {
      try {
        await host.inspectFileIdentity(relPath);
        fail('expected BridgeFailure for $relPath');
      } on BridgeFailure catch (failure) {
        expect(failure.kind, BridgeErrorKind.invalidPath, reason: relPath);
        expect(failure.retryable, isFalse);
        expect(failure.relativePath, expectedEcho ?? relPath);
        expect(failure.diagnostic, contains(needle));
        expect(isRequestId(failure.requestId ?? ''), isTrue);
      }
    }

    await expectInvalidPath('../outside.flac', '点段');
    await expectInvalidPath('a//b.flac', '空段');
    // 宿主拒绝 NUL；回传编码不能携带 NUL，错误回显为可见转义。
    await expectInvalidPath('a\u0000b.flac', 'NUL', expectedEcho: r'a\0b.flac');
    await expectInvalidPath('C:/Music/a.flac', '卷前缀');

    final link = Link('${probeDir.path}/escape')
      ..createSync(layout.documentsPath);
    addTearDown(() async {
      if (await link.exists()) {
        await link.delete();
      }
    });
    await expectInvalidPath('__d02_probe__/escape/outside.flac', '符号链接');

    final raw = SandboxFileHostApi();
    try {
      await raw.initializeSandboxLayout('not-a-uuid');
      fail('expected malformedInput');
    } on PlatformException catch (error) {
      final failure = BridgeFailure.fromPlatformException(error);
      expect(failure.kind, BridgeErrorKind.malformedInput);
      expect(failure.retryable, isFalse);
    }
  });

  testWidgets(
    'lifecycle drain task, invalid args and watcher hint round trip',
    (tester) async {
      final host = PlatformHost();
      addTearDown(host.dispose);
      final layout = await host.initializeSandboxLayout();

      final task = await host.beginShortBackgroundDrain('d02-integration');
      expect(isRequestId(task.taskId), isTrue);
      expect(task.name, 'd02-integration');
      expect(task.startedAtMs, greaterThan(0));
      await host.endShortBackgroundDrain(task.taskId);
      await host.endShortBackgroundDrain(task.taskId);

      try {
        await host.beginShortBackgroundDrain('');
        fail('expected malformedInput');
      } on BridgeFailure catch (failure) {
        expect(failure.kind, BridgeErrorKind.malformedInput);
        expect(failure.retryable, isFalse);
        expect(isRequestId(failure.requestId ?? ''), isTrue);
      }

      final hintFuture = host.events
          .where((event) => event is MusicDirDirtyHint)
          .first
          .timeout(const Duration(seconds: 6));
      await host.setMusicRootWatcherEnabled(true);
      final probe = File('${layout.musicRootPath}/__d02_watch_probe__.txt');
      addTearDown(() async {
        if (await probe.exists()) {
          await probe.delete();
        }
      });
      await probe.writeAsString('probe');
      final hint = await hintFuture;
      expect(hint, isA<MusicDirDirtyHint>());
      await host.setMusicRootWatcherEnabled(false);
    },
  );
}
