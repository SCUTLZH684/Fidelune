import 'dart:async';

import 'platform_models.dart';

/// Pure Dart gateway abstractions separating domain logic from Pigeon / iOS
/// native bridges and local desktop/test implementations.

abstract interface class PlaybackGateway {
  /// `loadSeq`-gated playback control and route/remote-command stream.
  Stream<PlaybackControlEvent> get controlEvents;

  /// Durable playback fact stream (`renderConfirmed`, `completion80Reached`,
  /// `tokenClosed`) reconciled idempotently by `playbackToken`.
  Stream<PlaybackFactEvent> get factEvents;

  Future<PlaybackSnapshot> loadTrack(PlayRequest request);

  Future<PlaybackSnapshot> enqueueGaplessNext(PlayRequest request);

  Future<PlaybackSnapshot> clearGaplessNext({
    required String requestId,
    required String expectedToken,
  });

  Future<PlaybackSnapshot> play({required String requestId});

  Future<PlaybackSnapshot> pause({required String requestId});

  Future<PlaybackSnapshot> seek({
    required String requestId,
    required int positionMs,
  });

  Future<PlaybackSnapshot> stop({
    required String requestId,
    int? expectedSeq,
    String? expectedToken,
  });

  Future<void> setOutputPolicy(String internalPolicyJson);

  Future<void> setResumeCheckpointConfig({
    required bool enabled,
    int foregroundIntervalMs = 5000,
    int backgroundIntervalMs = 15000,
  });

  Future<void> updateNowPlayingMeta(NowPlayingMeta meta);

  Future<void> presentSystemOutputPicker();

  Future<PlaybackSnapshot> getPlaybackSnapshot();

  Future<void> ackFact({
    required String token,
    required PlaybackFactKind kind,
  });

  Future<void> dispose();
}

abstract interface class SandboxFileGateway {
  /// Backpressure-controlled Stage A directory snapshot stream.
  Stream<SnapshotChunk> get snapshotChunks;

  Future<SandboxLayoutInfo> initializeSandboxLayout();

  Future<FileOpResult> startMusicDirectorySnapshot({
    required String runId,
    int chunkSize = 200,
  });

  Future<void> ackSnapshotChunk({
    required String runId,
    required int chunkSeq,
  });

  Future<void> cancelMusicDirectorySnapshot({required String runId});

  Future<FileIdentityResult> inspectFileIdentity(String relativePath);

  Future<FileIdentityResult> computeHashes(
    String relativePath, {
    ExpectedFileVersion? expected,
    bool computeQuickHash = true,
    bool computeFullHash = false,
  });

  Future<FileOpResult> movePhysicalFile({
    required String opId,
    required String srcRelPath,
    required String dstRelPath,
    required ExpectedFileVersion expected,
  });

  Future<FileOpResult> moveOrRenameFolder({
    required String opId,
    required String srcRelPath,
    required String dstRelPath,
    required List<FolderMoveManifestItem> manifest,
  });

  Future<FileOpResult> stageDeleteToAppSupport({
    required String srcRelPath,
    required String opId,
    required String entryId,
    required ExpectedFileVersion expected,
  });

  Future<FileOpResult> restoreStagedDelete({
    required String opId,
    required String entryId,
    required String dstRelPath,
    required ExpectedFileVersion expected,
  });

  Future<FileOpResult> unlinkVerifiedStage({
    required String opId,
    required String entryId,
    required int expectedSizeBytes,
    required String expectedFullHash,
  });

  Future<ArtworkThumbResult> generateArtworkThumbnail({
    required String relativePath,
    required String artworkSha256,
    required int maxPx,
  });

  Future<FileOpResult> clearArtworkCacheAndOrphanJobs({
    required List<String> activeJobIds,
  });

  Future<StorageBreakdownInfo> measureStorageBreakdown();

  Future<FileOpResult> shareFile({
    required String relativePath,
    required ExpectedFileVersion expected,
  });

  Future<FileOpResult> exportFileViaPicker({
    required String tmpRelPath,
    required String suggestedName,
  });

  Future<List<String>> importFileViaPicker({
    required List<String> allowedUtis,
    String? targetSubdirRelPath,
  });

  Future<FileOpResult> copyImportedLyric({
    required String externalTempUrl,
    required String destFileName,
  });

  Future<FileOpResult> deletePrivateLyric(String fileName);

  Future<CueTransformResult> startCueTransform(CueTransformTask task);

  Future<FileOpResult> verifyCueStagingAndCleanup({
    required String opId,
    required List<CueTransformOutputFile> expectedOutputs,
    required List<String> stagedInputEntryIds,
  });

  Future<FileOpResult> rollbackCueStaging(String opId);

  Future<void> dispose();
}

abstract interface class AppLifecycleGateway {
  Stream<void> get onForegroundResumed;

  Stream<void> get onWillEnterBackground;

  Stream<String> get onBackgroundDrainExpiring;

  Stream<void> get onMusicDirDirtyHint;

  Stream<bool> get onProtectedDataAvailabilityChanged;

  Future<String> beginShortBackgroundDrain(String name);

  Future<void> endShortBackgroundDrain(String taskId);

  Future<void> setMusicRootWatcherEnabled(bool enabled);

  Future<void> dispose();
}

abstract interface class MetadataProbeGateway {
  Future<ProbedTrackMetadata> probeAudioFile(
    String relativePath, {
    bool computeAudioDigest = false,
  });

  Future<CharsetDetectionResult> detectCharset(String relativePath);

  Future<String?> computeAudioDigest(
    String relativePath, {
    ExpectedFileVersion? expected,
  });

  Future<void> dispose();
}
