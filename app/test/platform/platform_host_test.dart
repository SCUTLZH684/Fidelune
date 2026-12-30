import 'package:fidelune/platform/bridge_failure.dart';
import 'package:fidelune/platform/generated/platform_bridge.g.dart';
import 'package:fidelune/platform/platform_host.dart';
import 'package:fidelune/platform/request_id.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

class _FakeSandboxApi extends SandboxFileHostApi {
  String? lastRequestId;
  String? lastRelativePath;
  PlatformException? failureToThrow;
  SandboxLayoutInfo? layoutToReturn;

  @override
  Future<SandboxLayoutInfo> initializeSandboxLayout(String requestId) async {
    lastRequestId = requestId;
    final failure = failureToThrow;
    if (failure != null) throw failure;
    return layoutToReturn!;
  }

  @override
  Future<FileIdentity> inspectFileIdentity(
    String requestId,
    String relativePath,
  ) async {
    lastRequestId = requestId;
    lastRelativePath = relativePath;
    final failure = failureToThrow;
    if (failure != null) throw failure;
    return FileIdentity(
      relativePath: relativePath,
      normalizedPath: relativePath,
      exists: true,
      isDirectory: false,
      isRegularFile: true,
      sizeBytes: 3,
      mtimeNs: 42,
    );
  }
}

class _FakeLifecycleApi extends AppLifecycleHostApi {
  String? lastRequestId;
  String? lastTaskId;
  String? lastName;
  bool? lastEnabled;
  PlatformException? failureToThrow;

  @override
  Future<BackgroundDrainTask> beginShortBackgroundDrain(
    String requestId,
    String name,
  ) async {
    lastRequestId = requestId;
    lastName = name;
    final failure = failureToThrow;
    if (failure != null) throw failure;
    return BackgroundDrainTask(
      taskId: '550e8400-e29b-41d4-a716-446655440000',
      name: name,
      startedAtMs: 1000,
    );
  }

  @override
  Future<void> endShortBackgroundDrain(String requestId, String taskId) async {
    lastRequestId = requestId;
    lastTaskId = taskId;
    final failure = failureToThrow;
    if (failure != null) throw failure;
  }

  @override
  Future<void> setMusicRootWatcherEnabled(
    String requestId,
    bool enabled,
  ) async {
    lastRequestId = requestId;
    lastEnabled = enabled;
    final failure = failureToThrow;
    if (failure != null) throw failure;
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late _FakeSandboxApi sandbox;
  late _FakeLifecycleApi lifecycle;
  late PlatformHost host;

  setUp(() {
    sandbox = _FakeSandboxApi();
    lifecycle = _FakeLifecycleApi();
    host = PlatformHost(sandboxApi: sandbox, lifecycleApi: lifecycle);
  });

  tearDown(() async {
    await host.dispose();
  });

  test('host methods carry fresh valid request ids', () async {
    sandbox.layoutToReturn = SandboxLayoutInfo(
      containerPath: '/container',
      documentsPath: '/container/Documents',
      musicRootPath: '/container/Documents/Music',
      appSupportPath: '/container/Library/Application Support/Fidelune',
      databasePath:
          '/container/Library/Application Support/Fidelune/library.sqlite',
      diagnosticsPath:
          '/container/Library/Application Support/Fidelune/diagnostics',
      importedLyricsPath:
          '/container/Library/Application Support/Fidelune/imported_lyrics',
      deleteStagingPath:
          '/container/Library/Application Support/Fidelune/delete_staging',
      cueStagingPath:
          '/container/Library/Application Support/Fidelune/cue_staging',
      migrationStagingPath:
          '/container/Library/Application Support/Fidelune/migration_staging',
      cachesPath: '/container/Library/Caches/Fidelune',
      artworkCachePath: '/container/Library/Caches/Fidelune/artwork',
      tmpWorkPath: '/container/tmp/fidelune-work',
      tmpJobsPath: '/container/tmp/fidelune-work/jobs',
      musicExcludedFromBackup: true,
      appSupportProtection:
          'NSFileProtectionCompleteUntilFirstUserAuthentication',
      artworkCacheProtection:
          'NSFileProtectionCompleteUntilFirstUserAuthentication',
      protectedDataAvailable: true,
    );

    final layout = await host.initializeSandboxLayout();
    final firstId = sandbox.lastRequestId!;
    expect(isRequestId(firstId), isTrue);
    expect(layout.musicRootPath, '/container/Documents/Music');

    final task = await host.beginShortBackgroundDrain('scan');
    final secondId = lifecycle.lastRequestId!;
    expect(isRequestId(secondId), isTrue);
    expect(secondId, isNot(firstId));
    expect(task.name, 'scan');
    expect(lifecycle.lastName, 'scan');

    await host.endShortBackgroundDrain(task.taskId);
    expect(lifecycle.lastTaskId, task.taskId);
    expect(isRequestId(lifecycle.lastRequestId!), isTrue);

    await host.setMusicRootWatcherEnabled(true);
    expect(lifecycle.lastEnabled, isTrue);

    final identity = await host.inspectFileIdentity('专辑/01.flac');
    expect(sandbox.lastRelativePath, '专辑/01.flac');
    expect(identity.sizeBytes, 3);
    expect(identity.mtimeNs, 42);
  });

  test('platform exceptions surface as structured BridgeFailure', () async {
    sandbox.failureToThrow = PlatformException(
      code: 'invalidPath',
      message: '拒绝点段',
      details: <Object?, Object?>{
        'retryable': false,
        'relativePath': '../x',
        'diagnostic': '拒绝点段',
        'requestId': '550e8400-e29b-41d4-a716-446655440000',
      },
    );

    await expectLater(
      host.inspectFileIdentity('../x'),
      throwsA(
        isA<BridgeFailure>()
            .having(
              (failure) => failure.kind,
              'kind',
              BridgeErrorKind.invalidPath,
            )
            .having((failure) => failure.retryable, 'retryable', isFalse)
            .having((failure) => failure.relativePath, 'relativePath', '../x')
            .having(
              (failure) => failure.requestId,
              'requestId',
              '550e8400-e29b-41d4-a716-446655440000',
            ),
      ),
    );
  });

  test('lifecycle events decode from pigeon channel messages', () async {
    final received = <LifecycleEvent>[];
    final subscription = host.events.listen(received.add);
    addTearDown(subscription.cancel);

    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    Future<void> deliver(String method, Object? message) async {
      final channel =
          'dev.flutter.pigeon.fidelune.AppLifecycleFlutterApi.$method';
      await messenger.handlePlatformMessage(
        channel,
        AppLifecycleFlutterApi.pigeonChannelCodec.encodeMessage(message),
        (_) {},
      );
      await Future<void>.delayed(Duration.zero);
    }

    await deliver('onForegroundResumed', <Object?>[]);
    await deliver('onWillEnterBackground', <Object?>[]);
    await deliver('onBackgroundDrainExpiring', <Object?>['task-1']);
    await deliver('onMusicDirDirtyHint', <Object?>[]);
    await deliver('onProtectedDataAvailabilityChanged', <Object?>[false]);

    expect(received, hasLength(5));
    expect(received[0], isA<ForegroundResumed>());
    expect(received[1], isA<WillEnterBackground>());
    expect(
      received[2],
      isA<BackgroundDrainExpiring>().having(
        (e) => e.taskId,
        'taskId',
        'task-1',
      ),
    );
    expect(received[3], isA<MusicDirDirtyHint>());
    expect(
      received[4],
      isA<ProtectedDataAvailabilityChanged>().having(
        (e) => e.available,
        'available',
        isFalse,
      ),
    );
  });
}
