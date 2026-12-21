import 'package:pigeon/pigeon.dart';

@ConfigurePigeon(
  PigeonOptions(
    dartOut: 'lib/platform/generated/fidelune_api.pigeon.dart',
    swiftOut: 'ios/Runner/Generated/FideluneApi.pigeon.swift',
    swiftOptions: SwiftOptions(),
  ),
)
enum PlaybackStateCode {
  idle,
  loading,
  playing,
  paused,
  stopped,
  completed,
  mismatchProtected,
  error,
}

enum OutputRouteKindCode {
  unknown,
  builtInSpeaker,
  builtInReceiver,
  wiredHeadphones,
  usbDac,
  bluetoothA2dp,
  bluetoothHfp,
  airPlay,
  hdmi,
  carAudio,
  other,
}

enum RemoteCommandKind {
  play,
  pause,
  togglePlayPause,
  stop,
  nextTrack,
  previousTrack,
  seek,
  changePlaybackPosition,
}

enum PlaybackFactKind {
  renderConfirmed,
  completion80Reached,
  tokenClosed,
}

enum CueTransformKind {
  split1ToN,
  mergeNTo1,
}

enum PlatformErrorCode {
  none,
  unknown,
  invalidArgument,
  invalidPath,
  notFound,
  alreadyExists,
  permissionDenied,
  protectedDataUnavailable,
  insufficientSpace,
  versionMismatch,
  conflict,
  corruptFormat,
  unsupportedFormat,
  outputMismatch,
  ioError,
  cancelled,
  timeout,
  busy,
}

enum SnapshotEntryKind {
  directory,
  audioFile,
  cueSheet,
  lyricFile,
  ripLog,
  coverImage,
  otherFile,
  inaccessible,
}

class PlayRequest {
  PlayRequest({
    required this.requestId,
    required this.loadSeq,
    required this.playbackToken,
    required this.trackId,
    required this.contextPosition,
    required this.relativePath,
    required this.expectedRevision,
    required this.expectedFileSize,
    required this.expectedMtimeNs,
    required this.sampleRate,
    this.bitDepth,
    required this.channels,
    required this.isLossless,
    required this.isCueTrack,
    required this.startFrame,
    this.endFrame,
    required this.initialPositionMs,
  });

  String requestId;
  int loadSeq;
  String playbackToken;
  String trackId;
  int contextPosition;
  String relativePath;
  int expectedRevision;
  int expectedFileSize;
  int expectedMtimeNs;
  int sampleRate;
  int? bitDepth;
  int channels;
  bool isLossless;
  bool isCueTrack;
  int startFrame;
  int? endFrame;
  int initialPositionMs;
}

class NowPlayingMeta {
  NowPlayingMeta({
    required this.trackId,
    required this.title,
    required this.artist,
    required this.album,
    this.artworkCachePath,
    required this.durationMs,
    required this.positionMs,
    required this.isPlaying,
    required this.canSkipNext,
    required this.canSkipPrev,
  });

  String trackId;
  String title;
  String artist;
  String album;
  String? artworkCachePath;
  int durationMs;
  int positionMs;
  bool isPlaying;
  bool canSkipNext;
  bool canSkipPrev;
}

class OutputRouteInfo {
  OutputRouteInfo({
    required this.routeKind,
    required this.deviceName,
    required this.sessionRouteKey,
    required this.hardwareSampleRate,
    required this.sessionSampleRate,
    required this.isUsbDac,
    required this.isBluetooth,
    required this.isAvailable,
  });

  OutputRouteKindCode routeKind;
  String deviceName;
  String sessionRouteKey;
  int hardwareSampleRate;
  int sessionSampleRate;
  bool isUsbDac;
  bool isBluetooth;
  bool isAvailable;
}

class PlaybackSnapshot {
  PlaybackSnapshot({
    required this.eventSeq,
    this.activeLoadSeq,
    this.activeToken,
    this.activeTrackId,
    this.queuedLoadSeq,
    this.queuedToken,
    this.queuedTrackId,
    required this.state,
    required this.positionMs,
    required this.durationMs,
    required this.isMuted,
    required this.renderConfirmedForActive,
    required this.completed80ForActive,
    required this.route,
  });

  int eventSeq;
  int? activeLoadSeq;
  String? activeToken;
  String? activeTrackId;
  int? queuedLoadSeq;
  String? queuedToken;
  String? queuedTrackId;
  PlaybackStateCode state;
  int positionMs;
  int durationMs;
  bool isMuted;
  bool renderConfirmedForActive;
  bool completed80ForActive;
  OutputRouteInfo route;
}

class PlaybackControlEvent {
  PlaybackControlEvent({
    required this.eventSeq,
    required this.eventType,
    this.loadSeq,
    this.token,
    this.trackId,
    this.fromSeq,
    this.toSeq,
    this.toToken,
    this.positionMs,
    this.durationMs,
    this.state,
    this.reason,
    this.errorCode,
    this.errorDetail,
    this.route,
    this.remoteCommand,
  });

  int eventSeq;
  String eventType;
  int? loadSeq;
  String? token;
  String? trackId;
  int? fromSeq;
  int? toSeq;
  String? toToken;
  int? positionMs;
  int? durationMs;
  PlaybackStateCode? state;
  String? reason;
  PlatformErrorCode? errorCode;
  String? errorDetail;
  OutputRouteInfo? route;
  RemoteCommandKind? remoteCommand;
}

class PlaybackFactEvent {
  PlaybackFactEvent({
    required this.eventSeq,
    required this.kind,
    required this.loadSeq,
    required this.token,
    required this.trackId,
    required this.occurredAtMs,
    this.finalRendered,
    this.finalCompleted80,
  });

  int eventSeq;
  PlaybackFactKind kind;
  int loadSeq;
  String token;
  String trackId;
  int occurredAtMs;
  bool? finalRendered;
  bool? finalCompleted80;
}

class SandboxLayoutInfo {
  SandboxLayoutInfo({
    required this.musicRootPath,
    required this.appSupportPath,
    required this.databasePath,
    required this.importedLyricsPath,
    required this.deleteStagingPath,
    required this.cueStagingPath,
    required this.migrationStagingPath,
    required this.artworkCachePath,
    required this.tmpWorkPath,
    required this.identitySession,
    required this.isProtectedDataAvailable,
  });

  String musicRootPath;
  String appSupportPath;
  String databasePath;
  String importedLyricsPath;
  String deleteStagingPath;
  String cueStagingPath;
  String migrationStagingPath;
  String artworkCachePath;
  String tmpWorkPath;
  String identitySession;
  bool isProtectedDataAvailable;
}

class SnapshotEntry {
  SnapshotEntry({
    required this.kind,
    required this.relativePath,
    this.pathSpelling,
    required this.fileSizeBytes,
    required this.mtimeNs,
    this.volumeKey,
    this.fsResourceKey,
    this.documentId,
    this.generationId,
    this.fileProtection,
    this.errorCode,
    this.errorDetail,
  });

  SnapshotEntryKind kind;
  String relativePath;
  String? pathSpelling;
  int fileSizeBytes;
  int mtimeNs;
  String? volumeKey;
  String? fsResourceKey;
  int? documentId;
  String? generationId;
  String? fileProtection;
  PlatformErrorCode? errorCode;
  String? errorDetail;
}

class SnapshotChunk {
  SnapshotChunk({
    required this.runId,
    required this.chunkSeq,
    required this.isLast,
    required this.completedFullEnum,
    required this.entries,
    this.errorMessage,
  });

  String runId;
  int chunkSeq;
  bool isLast;
  bool completedFullEnum;
  List<SnapshotEntry?> entries;
  String? errorMessage;
}

class ExpectedFileVersion {
  ExpectedFileVersion({
    this.fileSizeBytes,
    this.mtimeNs,
    this.quickContentHash,
    this.fullContentHash,
    this.volumeKey,
    this.fsResourceKey,
    this.generationId,
  });

  int? fileSizeBytes;
  int? mtimeNs;
  String? quickContentHash;
  String? fullContentHash;
  String? volumeKey;
  String? fsResourceKey;
  String? generationId;
}

class FileIdentityResult {
  FileIdentityResult({
    required this.exists,
    required this.relativePath,
    this.pathSpelling,
    this.fileSizeBytes,
    this.mtimeNs,
    this.volumeKey,
    this.fsResourceKey,
    this.documentId,
    this.generationId,
    this.fileProtection,
    this.quickContentHash,
    this.fullContentHash,
    required this.errorCode,
    this.errorDetail,
  });

  bool exists;
  String relativePath;
  String? pathSpelling;
  int? fileSizeBytes;
  int? mtimeNs;
  String? volumeKey;
  String? fsResourceKey;
  int? documentId;
  String? generationId;
  String? fileProtection;
  String? quickContentHash;
  String? fullContentHash;
  PlatformErrorCode errorCode;
  String? errorDetail;
}

class FileOpResult {
  FileOpResult({
    required this.success,
    required this.errorCode,
    required this.retryable,
    this.relativePath,
    this.detail,
  });

  bool success;
  PlatformErrorCode errorCode;
  bool retryable;
  String? relativePath;
  String? detail;
}

class FolderMoveManifestItem {
  FolderMoveManifestItem({
    required this.srcRelPath,
    required this.dstRelPath,
    required this.expected,
  });

  String srcRelPath;
  String dstRelPath;
  ExpectedFileVersion expected;
}

class ArtworkThumbResult {
  ArtworkThumbResult({
    required this.success,
    this.cacheRelPath,
    required this.sizeBytes,
    required this.width,
    required this.height,
    required this.errorCode,
    this.detail,
  });

  bool success;
  String? cacheRelPath;
  int sizeBytes;
  int width;
  int height;
  PlatformErrorCode errorCode;
  String? detail;
}

class StorageBreakdownInfo {
  StorageBreakdownInfo({
    required this.musicBytes,
    required this.databaseAndOrgBytes,
    required this.artworkCacheBytes,
    required this.tmpWorkBytes,
    required this.availableDiskBytes,
  });

  int musicBytes;
  int databaseAndOrgBytes;
  int artworkCacheBytes;
  int tmpWorkBytes;
  int availableDiskBytes;
}

class CueTransformTrackSpec {
  CueTransformTrackSpec({
    required this.trackId,
    required this.cueTrackNo,
    required this.title,
    required this.artist,
    required this.album,
    required this.startFrame,
    required this.endFrame,
    this.pregapStartFrame,
    this.outputFileName,
  });

  String trackId;
  int cueTrackNo;
  String title;
  String artist;
  String album;
  int startFrame;
  int endFrame;
  int? pregapStartFrame;
  String? outputFileName;
}

class CueTransformTask {
  CueTransformTask({
    required this.opId,
    required this.kind,
    required this.codec,
    required this.sourceRelPaths,
    this.sourceCueRelPath,
    required this.targetDirRelPath,
    required this.targetBaseName,
    required this.tracks,
    required this.expectedInputs,
  });

  String opId;
  CueTransformKind kind;
  String codec;
  List<String?> sourceRelPaths;
  String? sourceCueRelPath;
  String targetDirRelPath;
  String targetBaseName;
  List<CueTransformTrackSpec?> tracks;
  List<ExpectedFileVersion?> expectedInputs;
}

class CueTransformOutputFile {
  CueTransformOutputFile({
    required this.relativePath,
    required this.fileSizeBytes,
    required this.fullContentHash,
    required this.totalPcmFrames,
  });

  String relativePath;
  int fileSizeBytes;
  String fullContentHash;
  int totalPcmFrames;
}

class CueTransformResult {
  CueTransformResult({
    required this.success,
    required this.opId,
    required this.errorCode,
    this.detail,
    required this.outputFiles,
    this.outputCueRelPath,
    required this.pcmVerified,
    this.pcmDigestSha256,
  });

  bool success;
  String opId;
  PlatformErrorCode errorCode;
  String? detail;
  List<CueTransformOutputFile?> outputFiles;
  String? outputCueRelPath;
  bool pcmVerified;
  String? pcmDigestSha256;
}

class ProbedTrackMetadata {
  ProbedTrackMetadata({
    required this.success,
    required this.errorCode,
    required this.codec,
    required this.isLossless,
    required this.isDsd,
    required this.sampleRate,
    this.bitDepth,
    required this.channels,
    this.bitrateKbps,
    required this.totalPcmFrames,
    required this.durationMs,
    this.title,
    this.artist,
    this.album,
    this.albumArtist,
    this.composer,
    this.genre,
    this.year,
    this.discNumber,
    this.discTotal,
    this.trackNumber,
    this.trackTotal,
    this.releaseDate,
    this.recordLabel,
    this.copyright,
    this.description,
    this.embeddedLyrics,
    this.artworkSha256,
    this.rawTagsJson,
    this.audioDigestV1,
  });

  bool success;
  PlatformErrorCode errorCode;
  String codec;
  bool isLossless;
  bool isDsd;
  int sampleRate;
  int? bitDepth;
  int channels;
  int? bitrateKbps;
  int totalPcmFrames;
  int durationMs;
  String? title;
  String? artist;
  String? album;
  String? albumArtist;
  String? composer;
  String? genre;
  int? year;
  int? discNumber;
  int? discTotal;
  int? trackNumber;
  int? trackTotal;
  String? releaseDate;
  String? recordLabel;
  String? copyright;
  String? description;
  String? embeddedLyrics;
  String? artworkSha256;
  String? rawTagsJson;
  String? audioDigestV1;
}

class CharsetDetectionResult {
  CharsetDetectionResult({
    required this.encoding,
    required this.confidence,
  });

  String encoding;
  double confidence;
}

@HostApi()
abstract class PlaybackHostApi {
  @async
  PlaybackSnapshot loadTrack(PlayRequest request);

  @async
  PlaybackSnapshot enqueueGaplessNext(PlayRequest request);

  @async
  PlaybackSnapshot clearGaplessNext(String requestId, String expectedToken);

  @async
  PlaybackSnapshot play(String requestId);

  @async
  PlaybackSnapshot pause(String requestId);

  @async
  PlaybackSnapshot seek(String requestId, int positionMs);

  @async
  PlaybackSnapshot stop(
    String requestId,
    int? expectedSeq,
    String? expectedToken,
  );

  @async
  void setOutputPolicy(String internalPolicyJson);

  @async
  void setResumeCheckpointConfig(
    bool enabled,
    int foregroundIntervalMs,
    int backgroundIntervalMs,
  );

  @async
  void updateNowPlayingMeta(NowPlayingMeta meta);

  @async
  void presentSystemOutputPicker();

  @async
  PlaybackSnapshot getPlaybackSnapshot();

  @async
  void ackFact(String token, PlaybackFactKind kind);
}

@FlutterApi()
abstract class PlaybackEventFlutterApi {
  void onControlEvent(PlaybackControlEvent event);

  void onFactEvent(PlaybackFactEvent event);
}

@HostApi()
abstract class SandboxFileHostApi {
  @async
  SandboxLayoutInfo initializeSandboxLayout();

  @async
  FileOpResult startMusicDirectorySnapshot(String runId, int chunkSize);

  @async
  void ackSnapshotChunk(String runId, int chunkSeq);

  @async
  void cancelMusicDirectorySnapshot(String runId);

  @async
  FileIdentityResult inspectFileIdentity(String relativePath);

  @async
  FileIdentityResult computeHashes(
    String relativePath,
    ExpectedFileVersion? expected,
    bool computeQuickHash,
    bool computeFullHash,
  );

  @async
  FileOpResult movePhysicalFile(
    String opId,
    String srcRelPath,
    String dstRelPath,
    ExpectedFileVersion expected,
  );

  @async
  FileOpResult moveOrRenameFolder(
    String opId,
    String srcRelPath,
    String dstRelPath,
    List<FolderMoveManifestItem?> manifest,
  );

  @async
  FileOpResult stageDeleteToAppSupport(
    String srcRelPath,
    String opId,
    String entryId,
    ExpectedFileVersion expected,
  );

  @async
  FileOpResult restoreStagedDelete(
    String opId,
    String entryId,
    String dstRelPath,
    ExpectedFileVersion expected,
  );

  @async
  FileOpResult unlinkVerifiedStage(
    String opId,
    String entryId,
    int expectedSizeBytes,
    String expectedFullHash,
  );

  @async
  ArtworkThumbResult generateArtworkThumbnail(
    String relativePath,
    String artworkSha256,
    int maxPx,
  );

  @async
  FileOpResult clearArtworkCacheAndOrphanJobs(List<String?> activeJobIds);

  @async
  StorageBreakdownInfo measureStorageBreakdown();

  @async
  FileOpResult shareFile(String relativePath, ExpectedFileVersion expected);

  @async
  FileOpResult exportFileViaPicker(String tmpRelPath, String suggestedName);

  @async
  List<String?> importFileViaPicker(
    List<String?> allowedUtis,
    String? targetSubdirRelPath,
  );

  @async
  FileOpResult copyImportedLyric(String externalTempUrl, String destFileName);

  @async
  FileOpResult deletePrivateLyric(String fileName);

  @async
  CueTransformResult startCueTransform(CueTransformTask task);

  @async
  FileOpResult verifyCueStagingAndCleanup(
    String opId,
    List<CueTransformOutputFile?> expectedOutputs,
    List<String?> stagedInputEntryIds,
  );

  @async
  FileOpResult rollbackCueStaging(String opId);
}

@FlutterApi()
abstract class SandboxSnapshotFlutterApi {
  void onSnapshotChunk(SnapshotChunk chunk);
}

@HostApi()
abstract class AppLifecycleHostApi {
  @async
  String beginShortBackgroundDrain(String name);

  @async
  void endShortBackgroundDrain(String taskId);

  @async
  void setMusicRootWatcherEnabled(bool enabled);
}

@FlutterApi()
abstract class AppLifecycleFlutterApi {
  void onForegroundResumed();

  void onWillEnterBackground();

  void onBackgroundDrainExpiring(String taskId);

  void onMusicDirDirtyHint();

  void onProtectedDataAvailabilityChanged(bool isAvailable);
}

@HostApi()
abstract class MetadataProbeHostApi {
  @async
  ProbedTrackMetadata probeAudioFile(
    String relativePath,
    bool computeAudioDigest,
  );

  @async
  CharsetDetectionResult detectCharset(String relativePath);

  @async
  String? computeAudioDigest(
    String relativePath,
    ExpectedFileVersion? expected,
  );
}
