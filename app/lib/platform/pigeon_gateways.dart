import 'dart:async';

import 'package:flutter/services.dart' show BinaryMessenger;

import 'generated/fidelune_api.pigeon.dart' as pigeon;
import 'platform_gateways.dart';
import 'platform_models.dart';

/// Production iOS [PlaybackGateway] communicating with Swift over Pigeon
/// (`PlaybackHostApi` + `PlaybackEventFlutterApi`).
class PigeonPlaybackGateway implements PlaybackGateway {
  PigeonPlaybackGateway({
    pigeon.PlaybackHostApi? hostApi,
    BinaryMessenger? binaryMessenger,
    String messageChannelSuffix = '',
  })  : _binaryMessenger = binaryMessenger,
        _messageChannelSuffix = messageChannelSuffix,
        _hostApi = hostApi ??
            pigeon.PlaybackHostApi(
              binaryMessenger: binaryMessenger,
              messageChannelSuffix: messageChannelSuffix,
            ) {
    _eventReceiver = _PlaybackEventReceiver(
      onControl: (event) {
        if (!_controlController.isClosed) {
          _controlController.add(event);
        }
      },
      onFact: (event) {
        if (!_factController.isClosed) {
          _factController.add(event);
        }
      },
    );
    pigeon.PlaybackEventFlutterApi.setUp(
      _eventReceiver,
      binaryMessenger: _binaryMessenger,
      messageChannelSuffix: _messageChannelSuffix,
    );
  }

  final BinaryMessenger? _binaryMessenger;
  final String _messageChannelSuffix;
  final pigeon.PlaybackHostApi _hostApi;
  late final _PlaybackEventReceiver _eventReceiver;

  final StreamController<PlaybackControlEvent> _controlController =
      StreamController<PlaybackControlEvent>.broadcast();
  final StreamController<PlaybackFactEvent> _factController =
      StreamController<PlaybackFactEvent>.broadcast();
  bool _disposed = false;

  @override
  Stream<PlaybackControlEvent> get controlEvents => _controlController.stream;

  @override
  Stream<PlaybackFactEvent> get factEvents => _factController.stream;

  @override
  Future<PlaybackSnapshot> loadTrack(PlayRequest request) async {
    final snapshot = await _hostApi.loadTrack(_toPigeonPlayRequest(request));
    return _fromPigeonPlaybackSnapshot(snapshot);
  }

  @override
  Future<PlaybackSnapshot> enqueueGaplessNext(PlayRequest request) async {
    final snapshot = await _hostApi.enqueueGaplessNext(
      _toPigeonPlayRequest(request),
    );
    return _fromPigeonPlaybackSnapshot(snapshot);
  }

  @override
  Future<PlaybackSnapshot> clearGaplessNext({
    required String requestId,
    required String expectedToken,
  }) async {
    final snapshot = await _hostApi.clearGaplessNext(requestId, expectedToken);
    return _fromPigeonPlaybackSnapshot(snapshot);
  }

  @override
  Future<PlaybackSnapshot> play({required String requestId}) async {
    final snapshot = await _hostApi.play(requestId);
    return _fromPigeonPlaybackSnapshot(snapshot);
  }

  @override
  Future<PlaybackSnapshot> pause({required String requestId}) async {
    final snapshot = await _hostApi.pause(requestId);
    return _fromPigeonPlaybackSnapshot(snapshot);
  }

  @override
  Future<PlaybackSnapshot> seek({
    required String requestId,
    required int positionMs,
  }) async {
    final snapshot = await _hostApi.seek(requestId, positionMs);
    return _fromPigeonPlaybackSnapshot(snapshot);
  }

  @override
  Future<PlaybackSnapshot> stop({
    required String requestId,
    int? expectedSeq,
    String? expectedToken,
  }) async {
    final snapshot = await _hostApi.stop(requestId, expectedSeq, expectedToken);
    return _fromPigeonPlaybackSnapshot(snapshot);
  }

  @override
  Future<void> setOutputPolicy(String internalPolicyJson) {
    return _hostApi.setOutputPolicy(internalPolicyJson);
  }

  @override
  Future<void> setResumeCheckpointConfig({
    required bool enabled,
    int foregroundIntervalMs = 5000,
    int backgroundIntervalMs = 15000,
  }) {
    return _hostApi.setResumeCheckpointConfig(
      enabled,
      foregroundIntervalMs,
      backgroundIntervalMs,
    );
  }

  @override
  Future<void> updateNowPlayingMeta(NowPlayingMeta meta) {
    return _hostApi.updateNowPlayingMeta(_toPigeonNowPlayingMeta(meta));
  }

  @override
  Future<void> presentSystemOutputPicker() {
    return _hostApi.presentSystemOutputPicker();
  }

  @override
  Future<PlaybackSnapshot> getPlaybackSnapshot() async {
    final snapshot = await _hostApi.getPlaybackSnapshot();
    return _fromPigeonPlaybackSnapshot(snapshot);
  }

  @override
  Future<void> ackFact({
    required String token,
    required PlaybackFactKind kind,
  }) {
    return _hostApi.ackFact(token, _toPigeonPlaybackFactKind(kind));
  }

  @override
  Future<void> dispose() async {
    if (_disposed) {
      return;
    }
    _disposed = true;
    pigeon.PlaybackEventFlutterApi.setUp(
      null,
      binaryMessenger: _binaryMessenger,
      messageChannelSuffix: _messageChannelSuffix,
    );
    await _controlController.close();
    await _factController.close();
  }
}

class _PlaybackEventReceiver implements pigeon.PlaybackEventFlutterApi {
  _PlaybackEventReceiver({
    required this.onControl,
    required this.onFact,
  });

  final void Function(PlaybackControlEvent event) onControl;
  final void Function(PlaybackFactEvent event) onFact;

  @override
  void onControlEvent(pigeon.PlaybackControlEvent event) {
    onControl(_fromPigeonPlaybackControlEvent(event));
  }

  @override
  void onFactEvent(pigeon.PlaybackFactEvent event) {
    onFact(_fromPigeonPlaybackFactEvent(event));
  }
}

/// Production iOS [SandboxFileGateway] communicating with Swift over Pigeon
/// (`SandboxFileHostApi` + `SandboxSnapshotFlutterApi`).
class PigeonSandboxFileGateway implements SandboxFileGateway {
  PigeonSandboxFileGateway({
    pigeon.SandboxFileHostApi? hostApi,
    BinaryMessenger? binaryMessenger,
    String messageChannelSuffix = '',
  })  : _binaryMessenger = binaryMessenger,
        _messageChannelSuffix = messageChannelSuffix,
        _hostApi = hostApi ??
            pigeon.SandboxFileHostApi(
              binaryMessenger: binaryMessenger,
              messageChannelSuffix: messageChannelSuffix,
            ) {
    _snapshotReceiver = _SandboxSnapshotReceiver(
      onChunk: (chunk) {
        if (!_snapshotController.isClosed) {
          _snapshotController.add(chunk);
        }
      },
    );
    pigeon.SandboxSnapshotFlutterApi.setUp(
      _snapshotReceiver,
      binaryMessenger: _binaryMessenger,
      messageChannelSuffix: _messageChannelSuffix,
    );
  }

  final BinaryMessenger? _binaryMessenger;
  final String _messageChannelSuffix;
  final pigeon.SandboxFileHostApi _hostApi;
  late final _SandboxSnapshotReceiver _snapshotReceiver;

  final StreamController<SnapshotChunk> _snapshotController =
      StreamController<SnapshotChunk>.broadcast();
  SandboxLayoutInfo? _cachedLayout;
  bool _disposed = false;

  /// Last layout returned by [initializeSandboxLayout], if initialized.
  SandboxLayoutInfo? get cachedLayout => _cachedLayout;

  @override
  Stream<SnapshotChunk> get snapshotChunks => _snapshotController.stream;

  @override
  Future<SandboxLayoutInfo> initializeSandboxLayout() async {
    final dto = await _hostApi.initializeSandboxLayout();
    final info = _fromPigeonSandboxLayoutInfo(dto);
    _cachedLayout = info;
    return info;
  }

  @override
  Future<FileOpResult> startMusicDirectorySnapshot({
    required String runId,
    int chunkSize = 200,
  }) async {
    final dto = await _hostApi.startMusicDirectorySnapshot(runId, chunkSize);
    return _fromPigeonFileOpResult(dto);
  }

  @override
  Future<void> ackSnapshotChunk({
    required String runId,
    required int chunkSeq,
  }) {
    return _hostApi.ackSnapshotChunk(runId, chunkSeq);
  }

  @override
  Future<void> cancelMusicDirectorySnapshot({required String runId}) {
    return _hostApi.cancelMusicDirectorySnapshot(runId);
  }

  @override
  Future<FileIdentityResult> inspectFileIdentity(String relativePath) async {
    final dto = await _hostApi.inspectFileIdentity(relativePath);
    return _fromPigeonFileIdentityResult(dto);
  }

  @override
  Future<FileIdentityResult> computeHashes(
    String relativePath, {
    ExpectedFileVersion? expected,
    bool computeQuickHash = true,
    bool computeFullHash = false,
  }) async {
    final dto = await _hostApi.computeHashes(
      relativePath,
      expected == null ? null : _toPigeonExpectedFileVersion(expected),
      computeQuickHash,
      computeFullHash,
    );
    return _fromPigeonFileIdentityResult(dto);
  }

  @override
  Future<FileOpResult> movePhysicalFile({
    required String opId,
    required String srcRelPath,
    required String dstRelPath,
    required ExpectedFileVersion expected,
  }) async {
    final dto = await _hostApi.movePhysicalFile(
      opId,
      srcRelPath,
      dstRelPath,
      _toPigeonExpectedFileVersion(expected),
    );
    return _fromPigeonFileOpResult(dto);
  }

  @override
  Future<FileOpResult> moveOrRenameFolder({
    required String opId,
    required String srcRelPath,
    required String dstRelPath,
    required List<FolderMoveManifestItem> manifest,
  }) async {
    final dto = await _hostApi.moveOrRenameFolder(
      opId,
      srcRelPath,
      dstRelPath,
      manifest.map(_toPigeonFolderMoveManifestItem).toList(growable: false),
    );
    return _fromPigeonFileOpResult(dto);
  }

  @override
  Future<FileOpResult> stageDeleteToAppSupport({
    required String srcRelPath,
    required String opId,
    required String entryId,
    required ExpectedFileVersion expected,
  }) async {
    final dto = await _hostApi.stageDeleteToAppSupport(
      srcRelPath,
      opId,
      entryId,
      _toPigeonExpectedFileVersion(expected),
    );
    return _fromPigeonFileOpResult(dto);
  }

  @override
  Future<FileOpResult> restoreStagedDelete({
    required String opId,
    required String entryId,
    required String dstRelPath,
    required ExpectedFileVersion expected,
  }) async {
    final dto = await _hostApi.restoreStagedDelete(
      opId,
      entryId,
      dstRelPath,
      _toPigeonExpectedFileVersion(expected),
    );
    return _fromPigeonFileOpResult(dto);
  }

  @override
  Future<FileOpResult> unlinkVerifiedStage({
    required String opId,
    required String entryId,
    required int expectedSizeBytes,
    required String expectedFullHash,
  }) async {
    final dto = await _hostApi.unlinkVerifiedStage(
      opId,
      entryId,
      expectedSizeBytes,
      expectedFullHash,
    );
    return _fromPigeonFileOpResult(dto);
  }

  @override
  Future<ArtworkThumbResult> generateArtworkThumbnail({
    required String relativePath,
    required String artworkSha256,
    required int maxPx,
  }) async {
    final dto = await _hostApi.generateArtworkThumbnail(
      relativePath,
      artworkSha256,
      maxPx,
    );
    return _fromPigeonArtworkThumbResult(dto);
  }

  @override
  Future<FileOpResult> clearArtworkCacheAndOrphanJobs({
    required List<String> activeJobIds,
  }) async {
    final dto = await _hostApi.clearArtworkCacheAndOrphanJobs(activeJobIds);
    return _fromPigeonFileOpResult(dto);
  }

  @override
  Future<StorageBreakdownInfo> measureStorageBreakdown() async {
    final dto = await _hostApi.measureStorageBreakdown();
    return _fromPigeonStorageBreakdownInfo(dto);
  }

  @override
  Future<FileOpResult> shareFile({
    required String relativePath,
    required ExpectedFileVersion expected,
  }) async {
    final dto = await _hostApi.shareFile(
      relativePath,
      _toPigeonExpectedFileVersion(expected),
    );
    return _fromPigeonFileOpResult(dto);
  }

  @override
  Future<FileOpResult> exportFileViaPicker({
    required String tmpRelPath,
    required String suggestedName,
  }) async {
    final dto = await _hostApi.exportFileViaPicker(tmpRelPath, suggestedName);
    return _fromPigeonFileOpResult(dto);
  }

  @override
  Future<List<String>> importFileViaPicker({
    required List<String> allowedUtis,
    String? targetSubdirRelPath,
  }) async {
    final results = await _hostApi.importFileViaPicker(
      allowedUtis,
      targetSubdirRelPath,
    );
    return List<String>.unmodifiable(results.whereType<String>());
  }

  @override
  Future<FileOpResult> copyImportedLyric({
    required String externalTempUrl,
    required String destFileName,
  }) async {
    final dto = await _hostApi.copyImportedLyric(externalTempUrl, destFileName);
    return _fromPigeonFileOpResult(dto);
  }

  @override
  Future<FileOpResult> deletePrivateLyric(String fileName) async {
    final dto = await _hostApi.deletePrivateLyric(fileName);
    return _fromPigeonFileOpResult(dto);
  }

  @override
  Future<CueTransformResult> startCueTransform(CueTransformTask task) async {
    final dto = await _hostApi.startCueTransform(
      _toPigeonCueTransformTask(task),
    );
    return _fromPigeonCueTransformResult(dto);
  }

  @override
  Future<FileOpResult> verifyCueStagingAndCleanup({
    required String opId,
    required List<CueTransformOutputFile> expectedOutputs,
    required List<String> stagedInputEntryIds,
  }) async {
    final dto = await _hostApi.verifyCueStagingAndCleanup(
      opId,
      expectedOutputs
          .map(_toPigeonCueTransformOutputFile)
          .toList(growable: false),
      stagedInputEntryIds,
    );
    return _fromPigeonFileOpResult(dto);
  }

  @override
  Future<FileOpResult> rollbackCueStaging(String opId) async {
    final dto = await _hostApi.rollbackCueStaging(opId);
    return _fromPigeonFileOpResult(dto);
  }

  @override
  Future<void> dispose() async {
    if (_disposed) {
      return;
    }
    _disposed = true;
    pigeon.SandboxSnapshotFlutterApi.setUp(
      null,
      binaryMessenger: _binaryMessenger,
      messageChannelSuffix: _messageChannelSuffix,
    );
    await _snapshotController.close();
  }
}

class _SandboxSnapshotReceiver implements pigeon.SandboxSnapshotFlutterApi {
  _SandboxSnapshotReceiver({required this.onChunk});

  final void Function(SnapshotChunk chunk) onChunk;

  @override
  void onSnapshotChunk(pigeon.SnapshotChunk chunk) {
    onChunk(_fromPigeonSnapshotChunk(chunk));
  }
}

/// Production iOS [AppLifecycleGateway] communicating with Swift over Pigeon
/// (`AppLifecycleHostApi` + `AppLifecycleFlutterApi`).
class PigeonAppLifecycleGateway implements AppLifecycleGateway {
  PigeonAppLifecycleGateway({
    pigeon.AppLifecycleHostApi? hostApi,
    BinaryMessenger? binaryMessenger,
    String messageChannelSuffix = '',
  })  : _binaryMessenger = binaryMessenger,
        _messageChannelSuffix = messageChannelSuffix,
        _hostApi = hostApi ??
            pigeon.AppLifecycleHostApi(
              binaryMessenger: binaryMessenger,
              messageChannelSuffix: messageChannelSuffix,
            ) {
    _lifecycleReceiver = _AppLifecycleReceiver(
      onForeground: () {
        if (!_foregroundController.isClosed) {
          _foregroundController.add(null);
        }
      },
      onBackground: () {
        if (!_backgroundController.isClosed) {
          _backgroundController.add(null);
        }
      },
      onDrainExpiring: (taskId) {
        if (!_drainExpiringController.isClosed) {
          _drainExpiringController.add(taskId);
        }
      },
      onDirtyHint: () {
        if (!_dirtyHintController.isClosed) {
          _dirtyHintController.add(null);
        }
      },
      onProtectedDataChanged: (isAvailable) {
        if (!_protectedDataController.isClosed) {
          _protectedDataController.add(isAvailable);
        }
      },
    );
    pigeon.AppLifecycleFlutterApi.setUp(
      _lifecycleReceiver,
      binaryMessenger: _binaryMessenger,
      messageChannelSuffix: _messageChannelSuffix,
    );
  }

  final BinaryMessenger? _binaryMessenger;
  final String _messageChannelSuffix;
  final pigeon.AppLifecycleHostApi _hostApi;
  late final _AppLifecycleReceiver _lifecycleReceiver;

  final StreamController<void> _foregroundController =
      StreamController<void>.broadcast();
  final StreamController<void> _backgroundController =
      StreamController<void>.broadcast();
  final StreamController<String> _drainExpiringController =
      StreamController<String>.broadcast();
  final StreamController<void> _dirtyHintController =
      StreamController<void>.broadcast();
  final StreamController<bool> _protectedDataController =
      StreamController<bool>.broadcast();
  bool _disposed = false;

  @override
  Stream<void> get onForegroundResumed => _foregroundController.stream;

  @override
  Stream<void> get onWillEnterBackground => _backgroundController.stream;

  @override
  Stream<String> get onBackgroundDrainExpiring =>
      _drainExpiringController.stream;

  @override
  Stream<void> get onMusicDirDirtyHint => _dirtyHintController.stream;

  @override
  Stream<bool> get onProtectedDataAvailabilityChanged =>
      _protectedDataController.stream;

  @override
  Future<String> beginShortBackgroundDrain(String name) {
    return _hostApi.beginShortBackgroundDrain(name);
  }

  @override
  Future<void> endShortBackgroundDrain(String taskId) {
    return _hostApi.endShortBackgroundDrain(taskId);
  }

  @override
  Future<void> setMusicRootWatcherEnabled(bool enabled) {
    return _hostApi.setMusicRootWatcherEnabled(enabled);
  }

  @override
  Future<void> dispose() async {
    if (_disposed) {
      return;
    }
    _disposed = true;
    pigeon.AppLifecycleFlutterApi.setUp(
      null,
      binaryMessenger: _binaryMessenger,
      messageChannelSuffix: _messageChannelSuffix,
    );
    await _foregroundController.close();
    await _backgroundController.close();
    await _drainExpiringController.close();
    await _dirtyHintController.close();
    await _protectedDataController.close();
  }
}

class _AppLifecycleReceiver implements pigeon.AppLifecycleFlutterApi {
  _AppLifecycleReceiver({
    required this.onForeground,
    required this.onBackground,
    required this.onDrainExpiring,
    required this.onDirtyHint,
    required this.onProtectedDataChanged,
  });

  final void Function() onForeground;
  final void Function() onBackground;
  final void Function(String taskId) onDrainExpiring;
  final void Function() onDirtyHint;
  final void Function(bool isAvailable) onProtectedDataChanged;

  @override
  void onForegroundResumed() => onForeground();

  @override
  void onWillEnterBackground() => onBackground();

  @override
  void onBackgroundDrainExpiring(String taskId) => onDrainExpiring(taskId);

  @override
  void onMusicDirDirtyHint() => onDirtyHint();

  @override
  void onProtectedDataAvailabilityChanged(bool isAvailable) =>
      onProtectedDataChanged(isAvailable);
}

/// Swift Pigeon fallback [MetadataProbeGateway] per D1
/// (`MetadataProbeHostApi`).
class PigeonMetadataProbeGateway implements MetadataProbeGateway {
  PigeonMetadataProbeGateway({
    pigeon.MetadataProbeHostApi? hostApi,
    BinaryMessenger? binaryMessenger,
    String messageChannelSuffix = '',
  }) : _hostApi = hostApi ??
            pigeon.MetadataProbeHostApi(
              binaryMessenger: binaryMessenger,
              messageChannelSuffix: messageChannelSuffix,
            );

  final pigeon.MetadataProbeHostApi _hostApi;

  @override
  Future<ProbedTrackMetadata> probeAudioFile(
    String relativePath, {
    bool computeAudioDigest = false,
  }) async {
    final dto = await _hostApi.probeAudioFile(relativePath, computeAudioDigest);
    return _fromPigeonProbedTrackMetadata(dto);
  }

  @override
  Future<CharsetDetectionResult> detectCharset(String relativePath) async {
    final dto = await _hostApi.detectCharset(relativePath);
    return _fromPigeonCharsetDetectionResult(dto);
  }

  @override
  Future<String?> computeAudioDigest(
    String relativePath, {
    ExpectedFileVersion? expected,
  }) {
    return _hostApi.computeAudioDigest(
      relativePath,
      expected == null ? null : _toPigeonExpectedFileVersion(expected),
    );
  }

  @override
  Future<void> dispose() async {}
}

// ---------------------------------------------------------------------------
// Enum conversions (exhaustive)
// ---------------------------------------------------------------------------

PlaybackStateCode _fromPigeonPlaybackState(pigeon.PlaybackStateCode value) {
  return switch (value) {
    pigeon.PlaybackStateCode.idle => PlaybackStateCode.idle,
    pigeon.PlaybackStateCode.loading => PlaybackStateCode.loading,
    pigeon.PlaybackStateCode.playing => PlaybackStateCode.playing,
    pigeon.PlaybackStateCode.paused => PlaybackStateCode.paused,
    pigeon.PlaybackStateCode.stopped => PlaybackStateCode.stopped,
    pigeon.PlaybackStateCode.completed => PlaybackStateCode.completed,
    pigeon.PlaybackStateCode.mismatchProtected =>
      PlaybackStateCode.mismatchProtected,
    pigeon.PlaybackStateCode.error => PlaybackStateCode.error,
  };
}

OutputRouteKindCode _fromPigeonOutputRouteKind(
  pigeon.OutputRouteKindCode value,
) {
  return switch (value) {
    pigeon.OutputRouteKindCode.unknown => OutputRouteKindCode.unknown,
    pigeon.OutputRouteKindCode.builtInSpeaker =>
      OutputRouteKindCode.builtInSpeaker,
    pigeon.OutputRouteKindCode.builtInReceiver =>
      OutputRouteKindCode.builtInReceiver,
    pigeon.OutputRouteKindCode.wiredHeadphones =>
      OutputRouteKindCode.wiredHeadphones,
    pigeon.OutputRouteKindCode.usbDac => OutputRouteKindCode.usbDac,
    pigeon.OutputRouteKindCode.bluetoothA2dp =>
      OutputRouteKindCode.bluetoothA2dp,
    pigeon.OutputRouteKindCode.bluetoothHfp => OutputRouteKindCode.bluetoothHfp,
    pigeon.OutputRouteKindCode.airPlay => OutputRouteKindCode.airPlay,
    pigeon.OutputRouteKindCode.hdmi => OutputRouteKindCode.hdmi,
    pigeon.OutputRouteKindCode.carAudio => OutputRouteKindCode.carAudio,
    pigeon.OutputRouteKindCode.other => OutputRouteKindCode.other,
  };
}

RemoteCommandKind _fromPigeonRemoteCommandKind(pigeon.RemoteCommandKind value) {
  return switch (value) {
    pigeon.RemoteCommandKind.play => RemoteCommandKind.play,
    pigeon.RemoteCommandKind.pause => RemoteCommandKind.pause,
    pigeon.RemoteCommandKind.togglePlayPause =>
      RemoteCommandKind.togglePlayPause,
    pigeon.RemoteCommandKind.stop => RemoteCommandKind.stop,
    pigeon.RemoteCommandKind.nextTrack => RemoteCommandKind.nextTrack,
    pigeon.RemoteCommandKind.previousTrack => RemoteCommandKind.previousTrack,
    pigeon.RemoteCommandKind.seek => RemoteCommandKind.seek,
    pigeon.RemoteCommandKind.changePlaybackPosition =>
      RemoteCommandKind.changePlaybackPosition,
  };
}

PlaybackFactKind _fromPigeonPlaybackFactKind(pigeon.PlaybackFactKind value) {
  return switch (value) {
    pigeon.PlaybackFactKind.renderConfirmed => PlaybackFactKind.renderConfirmed,
    pigeon.PlaybackFactKind.completion80Reached =>
      PlaybackFactKind.completion80Reached,
    pigeon.PlaybackFactKind.tokenClosed => PlaybackFactKind.tokenClosed,
  };
}

pigeon.PlaybackFactKind _toPigeonPlaybackFactKind(PlaybackFactKind value) {
  return switch (value) {
    PlaybackFactKind.renderConfirmed => pigeon.PlaybackFactKind.renderConfirmed,
    PlaybackFactKind.completion80Reached =>
      pigeon.PlaybackFactKind.completion80Reached,
    PlaybackFactKind.tokenClosed => pigeon.PlaybackFactKind.tokenClosed,
  };
}

pigeon.CueTransformKind _toPigeonCueTransformKind(CueTransformKind value) {
  return switch (value) {
    CueTransformKind.split1ToN => pigeon.CueTransformKind.split1ToN,
    CueTransformKind.mergeNTo1 => pigeon.CueTransformKind.mergeNTo1,
  };
}

PlatformErrorCode _fromPigeonPlatformErrorCode(pigeon.PlatformErrorCode value) {
  return switch (value) {
    pigeon.PlatformErrorCode.none => PlatformErrorCode.none,
    pigeon.PlatformErrorCode.unknown => PlatformErrorCode.unknown,
    pigeon.PlatformErrorCode.invalidArgument =>
      PlatformErrorCode.invalidArgument,
    pigeon.PlatformErrorCode.invalidPath => PlatformErrorCode.invalidPath,
    pigeon.PlatformErrorCode.notFound => PlatformErrorCode.notFound,
    pigeon.PlatformErrorCode.alreadyExists => PlatformErrorCode.alreadyExists,
    pigeon.PlatformErrorCode.permissionDenied =>
      PlatformErrorCode.permissionDenied,
    pigeon.PlatformErrorCode.protectedDataUnavailable =>
      PlatformErrorCode.protectedDataUnavailable,
    pigeon.PlatformErrorCode.insufficientSpace =>
      PlatformErrorCode.insufficientSpace,
    pigeon.PlatformErrorCode.versionMismatch =>
      PlatformErrorCode.versionMismatch,
    pigeon.PlatformErrorCode.conflict => PlatformErrorCode.conflict,
    pigeon.PlatformErrorCode.corruptFormat => PlatformErrorCode.corruptFormat,
    pigeon.PlatformErrorCode.unsupportedFormat =>
      PlatformErrorCode.unsupportedFormat,
    pigeon.PlatformErrorCode.outputMismatch => PlatformErrorCode.outputMismatch,
    pigeon.PlatformErrorCode.ioError => PlatformErrorCode.ioError,
    pigeon.PlatformErrorCode.cancelled => PlatformErrorCode.cancelled,
    pigeon.PlatformErrorCode.timeout => PlatformErrorCode.timeout,
    pigeon.PlatformErrorCode.busy => PlatformErrorCode.busy,
  };
}

SnapshotEntryKind _fromPigeonSnapshotEntryKind(pigeon.SnapshotEntryKind value) {
  return switch (value) {
    pigeon.SnapshotEntryKind.directory => SnapshotEntryKind.directory,
    pigeon.SnapshotEntryKind.audioFile => SnapshotEntryKind.audioFile,
    pigeon.SnapshotEntryKind.cueSheet => SnapshotEntryKind.cueSheet,
    pigeon.SnapshotEntryKind.lyricFile => SnapshotEntryKind.lyricFile,
    pigeon.SnapshotEntryKind.ripLog => SnapshotEntryKind.ripLog,
    pigeon.SnapshotEntryKind.coverImage => SnapshotEntryKind.coverImage,
    pigeon.SnapshotEntryKind.otherFile => SnapshotEntryKind.otherFile,
    pigeon.SnapshotEntryKind.inaccessible => SnapshotEntryKind.inaccessible,
  };
}

// ---------------------------------------------------------------------------
// DTO conversions (domain -> Pigeon)
// ---------------------------------------------------------------------------

pigeon.PlayRequest _toPigeonPlayRequest(PlayRequest model) {
  return pigeon.PlayRequest(
    requestId: model.requestId,
    loadSeq: model.loadSeq,
    playbackToken: model.playbackToken,
    trackId: model.trackId,
    contextPosition: model.contextPosition,
    relativePath: model.relativePath,
    expectedRevision: model.expectedRevision,
    expectedFileSize: model.expectedFileSize,
    expectedMtimeNs: model.expectedMtimeNs,
    sampleRate: model.sampleRate,
    bitDepth: model.bitDepth,
    channels: model.channels,
    isLossless: model.isLossless,
    isCueTrack: model.isCueTrack,
    startFrame: model.startFrame,
    endFrame: model.endFrame,
    initialPositionMs: model.initialPositionMs,
  );
}

pigeon.NowPlayingMeta _toPigeonNowPlayingMeta(NowPlayingMeta model) {
  return pigeon.NowPlayingMeta(
    trackId: model.trackId,
    title: model.title,
    artist: model.artist,
    album: model.album,
    artworkCachePath: model.artworkCachePath,
    durationMs: model.durationMs,
    positionMs: model.positionMs,
    isPlaying: model.isPlaying,
    canSkipNext: model.canSkipNext,
    canSkipPrev: model.canSkipPrev,
  );
}

pigeon.ExpectedFileVersion _toPigeonExpectedFileVersion(
  ExpectedFileVersion model,
) {
  return pigeon.ExpectedFileVersion(
    fileSizeBytes: model.fileSizeBytes,
    mtimeNs: model.mtimeNs,
    quickContentHash: model.quickContentHash,
    fullContentHash: model.fullContentHash,
    volumeKey: model.volumeKey,
    fsResourceKey: model.fsResourceKey,
    generationId: model.generationId,
  );
}

pigeon.FolderMoveManifestItem _toPigeonFolderMoveManifestItem(
  FolderMoveManifestItem model,
) {
  return pigeon.FolderMoveManifestItem(
    srcRelPath: model.srcRelPath,
    dstRelPath: model.dstRelPath,
    expected: _toPigeonExpectedFileVersion(model.expected),
  );
}

pigeon.CueTransformTrackSpec _toPigeonCueTransformTrackSpec(
  CueTransformTrackSpec model,
) {
  return pigeon.CueTransformTrackSpec(
    trackId: model.trackId,
    cueTrackNo: model.cueTrackNo,
    title: model.title,
    artist: model.artist,
    album: model.album,
    startFrame: model.startFrame,
    endFrame: model.endFrame,
    pregapStartFrame: model.pregapStartFrame,
    outputFileName: model.outputFileName,
  );
}

pigeon.CueTransformTask _toPigeonCueTransformTask(CueTransformTask model) {
  return pigeon.CueTransformTask(
    opId: model.opId,
    kind: _toPigeonCueTransformKind(model.kind),
    codec: model.codec,
    sourceRelPaths: model.sourceRelPaths,
    sourceCueRelPath: model.sourceCueRelPath,
    targetDirRelPath: model.targetDirRelPath,
    targetBaseName: model.targetBaseName,
    tracks: model.tracks
        .map(_toPigeonCueTransformTrackSpec)
        .toList(growable: false),
    expectedInputs: model.expectedInputs
        .map(_toPigeonExpectedFileVersion)
        .toList(growable: false),
  );
}

pigeon.CueTransformOutputFile _toPigeonCueTransformOutputFile(
  CueTransformOutputFile model,
) {
  return pigeon.CueTransformOutputFile(
    relativePath: model.relativePath,
    fileSizeBytes: model.fileSizeBytes,
    fullContentHash: model.fullContentHash,
    totalPcmFrames: model.totalPcmFrames,
  );
}

// ---------------------------------------------------------------------------
// DTO conversions (Pigeon -> domain)
// ---------------------------------------------------------------------------

OutputRouteInfo _fromPigeonOutputRouteInfo(pigeon.OutputRouteInfo dto) {
  return OutputRouteInfo(
    routeKind: _fromPigeonOutputRouteKind(dto.routeKind),
    deviceName: dto.deviceName,
    sessionRouteKey: dto.sessionRouteKey,
    hardwareSampleRate: dto.hardwareSampleRate,
    sessionSampleRate: dto.sessionSampleRate,
    isUsbDac: dto.isUsbDac,
    isBluetooth: dto.isBluetooth,
    isAvailable: dto.isAvailable,
  );
}

PlaybackSnapshot _fromPigeonPlaybackSnapshot(pigeon.PlaybackSnapshot dto) {
  return PlaybackSnapshot(
    eventSeq: dto.eventSeq,
    activeLoadSeq: dto.activeLoadSeq,
    activeToken: dto.activeToken,
    activeTrackId: dto.activeTrackId,
    queuedLoadSeq: dto.queuedLoadSeq,
    queuedToken: dto.queuedToken,
    queuedTrackId: dto.queuedTrackId,
    state: _fromPigeonPlaybackState(dto.state),
    positionMs: dto.positionMs,
    durationMs: dto.durationMs,
    isMuted: dto.isMuted,
    renderConfirmedForActive: dto.renderConfirmedForActive,
    completed80ForActive: dto.completed80ForActive,
    route: _fromPigeonOutputRouteInfo(dto.route),
  );
}

PlaybackControlEvent _fromPigeonPlaybackControlEvent(
  pigeon.PlaybackControlEvent dto,
) {
  return PlaybackControlEvent(
    eventSeq: dto.eventSeq,
    eventType: PlaybackControlEventType.fromWireName(dto.eventType),
    loadSeq: dto.loadSeq,
    token: dto.token,
    trackId: dto.trackId,
    fromSeq: dto.fromSeq,
    toSeq: dto.toSeq,
    toToken: dto.toToken,
    positionMs: dto.positionMs,
    durationMs: dto.durationMs,
    state: dto.state == null ? null : _fromPigeonPlaybackState(dto.state!),
    reason: dto.reason,
    errorCode: dto.errorCode == null
        ? null
        : _fromPigeonPlatformErrorCode(dto.errorCode!),
    errorDetail: dto.errorDetail,
    route: dto.route == null ? null : _fromPigeonOutputRouteInfo(dto.route!),
    remoteCommand: dto.remoteCommand == null
        ? null
        : _fromPigeonRemoteCommandKind(dto.remoteCommand!),
  );
}

PlaybackFactEvent _fromPigeonPlaybackFactEvent(pigeon.PlaybackFactEvent dto) {
  return PlaybackFactEvent(
    eventSeq: dto.eventSeq,
    kind: _fromPigeonPlaybackFactKind(dto.kind),
    loadSeq: dto.loadSeq,
    token: dto.token,
    trackId: dto.trackId,
    occurredAtMs: dto.occurredAtMs,
    finalRendered: dto.finalRendered,
    finalCompleted80: dto.finalCompleted80,
  );
}

SandboxLayoutInfo _fromPigeonSandboxLayoutInfo(pigeon.SandboxLayoutInfo dto) {
  return SandboxLayoutInfo(
    musicRootPath: dto.musicRootPath,
    appSupportPath: dto.appSupportPath,
    databasePath: dto.databasePath,
    importedLyricsPath: dto.importedLyricsPath,
    deleteStagingPath: dto.deleteStagingPath,
    cueStagingPath: dto.cueStagingPath,
    migrationStagingPath: dto.migrationStagingPath,
    artworkCachePath: dto.artworkCachePath,
    tmpWorkPath: dto.tmpWorkPath,
    identitySession: dto.identitySession,
    isProtectedDataAvailable: dto.isProtectedDataAvailable,
  );
}

SnapshotEntry _fromPigeonSnapshotEntry(pigeon.SnapshotEntry dto) {
  return SnapshotEntry(
    kind: _fromPigeonSnapshotEntryKind(dto.kind),
    relativePath: dto.relativePath,
    pathSpelling: dto.pathSpelling,
    fileSizeBytes: dto.fileSizeBytes,
    mtimeNs: dto.mtimeNs,
    volumeKey: dto.volumeKey,
    fsResourceKey: dto.fsResourceKey,
    documentId: dto.documentId,
    generationId: dto.generationId,
    fileProtection: dto.fileProtection,
    errorCode: dto.errorCode == null
        ? null
        : _fromPigeonPlatformErrorCode(dto.errorCode!),
    errorDetail: dto.errorDetail,
  );
}

SnapshotChunk _fromPigeonSnapshotChunk(pigeon.SnapshotChunk dto) {
  return SnapshotChunk(
    runId: dto.runId,
    chunkSeq: dto.chunkSeq,
    isLast: dto.isLast,
    completedFullEnum: dto.completedFullEnum,
    entries: List<SnapshotEntry>.unmodifiable(
      dto.entries
          .whereType<pigeon.SnapshotEntry>()
          .map(_fromPigeonSnapshotEntry),
    ),
    errorMessage: dto.errorMessage,
  );
}

FileIdentityResult _fromPigeonFileIdentityResult(
  pigeon.FileIdentityResult dto,
) {
  return FileIdentityResult(
    exists: dto.exists,
    relativePath: dto.relativePath,
    pathSpelling: dto.pathSpelling,
    fileSizeBytes: dto.fileSizeBytes,
    mtimeNs: dto.mtimeNs,
    volumeKey: dto.volumeKey,
    fsResourceKey: dto.fsResourceKey,
    documentId: dto.documentId,
    generationId: dto.generationId,
    fileProtection: dto.fileProtection,
    quickContentHash: dto.quickContentHash,
    fullContentHash: dto.fullContentHash,
    errorCode: _fromPigeonPlatformErrorCode(dto.errorCode),
    errorDetail: dto.errorDetail,
  );
}

FileOpResult _fromPigeonFileOpResult(pigeon.FileOpResult dto) {
  return FileOpResult(
    success: dto.success,
    errorCode: _fromPigeonPlatformErrorCode(dto.errorCode),
    retryable: dto.retryable,
    relativePath: dto.relativePath,
    detail: dto.detail,
  );
}

ArtworkThumbResult _fromPigeonArtworkThumbResult(
  pigeon.ArtworkThumbResult dto,
) {
  return ArtworkThumbResult(
    success: dto.success,
    cacheRelPath: dto.cacheRelPath,
    sizeBytes: dto.sizeBytes,
    width: dto.width,
    height: dto.height,
    errorCode: _fromPigeonPlatformErrorCode(dto.errorCode),
    detail: dto.detail,
  );
}

StorageBreakdownInfo _fromPigeonStorageBreakdownInfo(
  pigeon.StorageBreakdownInfo dto,
) {
  return StorageBreakdownInfo(
    musicBytes: dto.musicBytes,
    databaseAndOrgBytes: dto.databaseAndOrgBytes,
    artworkCacheBytes: dto.artworkCacheBytes,
    tmpWorkBytes: dto.tmpWorkBytes,
    availableDiskBytes: dto.availableDiskBytes,
  );
}

CueTransformOutputFile _fromPigeonCueTransformOutputFile(
  pigeon.CueTransformOutputFile dto,
) {
  return CueTransformOutputFile(
    relativePath: dto.relativePath,
    fileSizeBytes: dto.fileSizeBytes,
    fullContentHash: dto.fullContentHash,
    totalPcmFrames: dto.totalPcmFrames,
  );
}

CueTransformResult _fromPigeonCueTransformResult(
  pigeon.CueTransformResult dto,
) {
  return CueTransformResult(
    success: dto.success,
    opId: dto.opId,
    errorCode: _fromPigeonPlatformErrorCode(dto.errorCode),
    detail: dto.detail,
    outputFiles: List<CueTransformOutputFile>.unmodifiable(
      dto.outputFiles
          .whereType<pigeon.CueTransformOutputFile>()
          .map(_fromPigeonCueTransformOutputFile),
    ),
    outputCueRelPath: dto.outputCueRelPath,
    pcmVerified: dto.pcmVerified,
    pcmDigestSha256: dto.pcmDigestSha256,
  );
}

ProbedTrackMetadata _fromPigeonProbedTrackMetadata(
  pigeon.ProbedTrackMetadata dto,
) {
  return ProbedTrackMetadata(
    success: dto.success,
    errorCode: _fromPigeonPlatformErrorCode(dto.errorCode),
    codec: dto.codec,
    isLossless: dto.isLossless,
    isDsd: dto.isDsd,
    sampleRate: dto.sampleRate,
    bitDepth: dto.bitDepth,
    channels: dto.channels,
    bitrateKbps: dto.bitrateKbps,
    totalPcmFrames: dto.totalPcmFrames,
    durationMs: dto.durationMs,
    title: dto.title,
    artist: dto.artist,
    album: dto.album,
    albumArtist: dto.albumArtist,
    composer: dto.composer,
    genre: dto.genre,
    year: dto.year,
    discNumber: dto.discNumber,
    discTotal: dto.discTotal,
    trackNumber: dto.trackNumber,
    trackTotal: dto.trackTotal,
    releaseDate: dto.releaseDate,
    recordLabel: dto.recordLabel,
    copyright: dto.copyright,
    description: dto.description,
    embeddedLyrics: dto.embeddedLyrics,
    artworkSha256: dto.artworkSha256,
    rawTagsJson: dto.rawTagsJson,
    audioDigestV1: dto.audioDigestV1,
  );
}

CharsetDetectionResult _fromPigeonCharsetDetectionResult(
  pigeon.CharsetDetectionResult dto,
) {
  return CharsetDetectionResult(
    encoding: dto.encoding,
    confidence: dto.confidence,
  );
}
