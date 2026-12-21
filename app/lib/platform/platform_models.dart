import 'package:collection/collection.dart';
import 'package:meta/meta.dart';

/// Pure Dart immutable mirror types for Fidelune platform contracts.
///
/// Domain and test layers depend exclusively on these types (never on Pigeon's
/// mutable generated DTOs or Flutter bindings).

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

/// Canonical control event types emitted on the `loadSeq`-gated control stream.
enum PlaybackControlEventType {
  uiPositionTick('uiPositionTick'),
  progressCheckpoint('progressCheckpoint'),
  gaplessTransitioned('gaplessTransitioned'),
  trackEnded('trackEnded'),
  playbackStateChanged('playbackStateChanged'),
  outputMismatchProtected('outputMismatchProtected'),
  playbackError('playbackError'),
  routeChanged('routeChanged'),
  remoteCommand('remoteCommand'),
  unknown('unknown');

  const PlaybackControlEventType(this.wireName);

  final String wireName;

  static PlaybackControlEventType fromWireName(String value) {
    for (final kind in PlaybackControlEventType.values) {
      if (kind.wireName == value) {
        return kind;
      }
    }
    return PlaybackControlEventType.unknown;
  }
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

const Object _sentinel = Object();

@immutable
class PlayRequest {
  const PlayRequest({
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
    this.initialPositionMs = 0,
  });

  final String requestId;
  final int loadSeq;
  final String playbackToken;
  final String trackId;
  final int contextPosition;
  final String relativePath;
  final int expectedRevision;
  final int expectedFileSize;
  final int expectedMtimeNs;
  final int sampleRate;
  final int? bitDepth;
  final int channels;
  final bool isLossless;
  final bool isCueTrack;
  final int startFrame;
  final int? endFrame;
  final int initialPositionMs;

  PlayRequest copyWith({
    String? requestId,
    int? loadSeq,
    String? playbackToken,
    String? trackId,
    int? contextPosition,
    String? relativePath,
    int? expectedRevision,
    int? expectedFileSize,
    int? expectedMtimeNs,
    int? sampleRate,
    Object? bitDepth = _sentinel,
    int? channels,
    bool? isLossless,
    bool? isCueTrack,
    int? startFrame,
    Object? endFrame = _sentinel,
    int? initialPositionMs,
  }) {
    return PlayRequest(
      requestId: requestId ?? this.requestId,
      loadSeq: loadSeq ?? this.loadSeq,
      playbackToken: playbackToken ?? this.playbackToken,
      trackId: trackId ?? this.trackId,
      contextPosition: contextPosition ?? this.contextPosition,
      relativePath: relativePath ?? this.relativePath,
      expectedRevision: expectedRevision ?? this.expectedRevision,
      expectedFileSize: expectedFileSize ?? this.expectedFileSize,
      expectedMtimeNs: expectedMtimeNs ?? this.expectedMtimeNs,
      sampleRate: sampleRate ?? this.sampleRate,
      bitDepth: identical(bitDepth, _sentinel) ? this.bitDepth : bitDepth as int?,
      channels: channels ?? this.channels,
      isLossless: isLossless ?? this.isLossless,
      isCueTrack: isCueTrack ?? this.isCueTrack,
      startFrame: startFrame ?? this.startFrame,
      endFrame: identical(endFrame, _sentinel) ? this.endFrame : endFrame as int?,
      initialPositionMs: initialPositionMs ?? this.initialPositionMs,
    );
  }

  @override
  bool operator ==(Object other) {
    return identical(this, other) ||
        other is PlayRequest &&
            requestId == other.requestId &&
            loadSeq == other.loadSeq &&
            playbackToken == other.playbackToken &&
            trackId == other.trackId &&
            contextPosition == other.contextPosition &&
            relativePath == other.relativePath &&
            expectedRevision == other.expectedRevision &&
            expectedFileSize == other.expectedFileSize &&
            expectedMtimeNs == other.expectedMtimeNs &&
            sampleRate == other.sampleRate &&
            bitDepth == other.bitDepth &&
            channels == other.channels &&
            isLossless == other.isLossless &&
            isCueTrack == other.isCueTrack &&
            startFrame == other.startFrame &&
            endFrame == other.endFrame &&
            initialPositionMs == other.initialPositionMs;
  }

  @override
  int get hashCode => Object.hash(
        requestId,
        loadSeq,
        playbackToken,
        trackId,
        contextPosition,
        relativePath,
        expectedRevision,
        expectedFileSize,
        expectedMtimeNs,
        sampleRate,
        bitDepth,
        channels,
        isLossless,
        isCueTrack,
        startFrame,
        endFrame,
        initialPositionMs,
      );

  @override
  String toString() =>
      'PlayRequest(req=$requestId, seq=$loadSeq, token=$playbackToken, track=$trackId, pos=$contextPosition, path=$relativePath)';
}

@immutable
class NowPlayingMeta {
  const NowPlayingMeta({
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

  final String trackId;
  final String title;
  final String artist;
  final String album;
  final String? artworkCachePath;
  final int durationMs;
  final int positionMs;
  final bool isPlaying;
  final bool canSkipNext;
  final bool canSkipPrev;

  NowPlayingMeta copyWith({
    String? trackId,
    String? title,
    String? artist,
    String? album,
    Object? artworkCachePath = _sentinel,
    int? durationMs,
    int? positionMs,
    bool? isPlaying,
    bool? canSkipNext,
    bool? canSkipPrev,
  }) {
    return NowPlayingMeta(
      trackId: trackId ?? this.trackId,
      title: title ?? this.title,
      artist: artist ?? this.artist,
      album: album ?? this.album,
      artworkCachePath: identical(artworkCachePath, _sentinel)
          ? this.artworkCachePath
          : artworkCachePath as String?,
      durationMs: durationMs ?? this.durationMs,
      positionMs: positionMs ?? this.positionMs,
      isPlaying: isPlaying ?? this.isPlaying,
      canSkipNext: canSkipNext ?? this.canSkipNext,
      canSkipPrev: canSkipPrev ?? this.canSkipPrev,
    );
  }

  @override
  bool operator ==(Object other) {
    return identical(this, other) ||
        other is NowPlayingMeta &&
            trackId == other.trackId &&
            title == other.title &&
            artist == other.artist &&
            album == other.album &&
            artworkCachePath == other.artworkCachePath &&
            durationMs == other.durationMs &&
            positionMs == other.positionMs &&
            isPlaying == other.isPlaying &&
            canSkipNext == other.canSkipNext &&
            canSkipPrev == other.canSkipPrev;
  }

  @override
  int get hashCode => Object.hash(
        trackId,
        title,
        artist,
        album,
        artworkCachePath,
        durationMs,
        positionMs,
        isPlaying,
        canSkipNext,
        canSkipPrev,
      );

  @override
  String toString() =>
      'NowPlayingMeta(track=$trackId, title=$title, playing=$isPlaying, pos=$positionMs/$durationMs)';
}

@immutable
class OutputRouteInfo {
  const OutputRouteInfo({
    required this.routeKind,
    required this.deviceName,
    required this.sessionRouteKey,
    required this.hardwareSampleRate,
    required this.sessionSampleRate,
    required this.isUsbDac,
    required this.isBluetooth,
    required this.isAvailable,
  });

  static const OutputRouteInfo defaultBuiltIn = OutputRouteInfo(
    routeKind: OutputRouteKindCode.builtInSpeaker,
    deviceName: 'Built-in Speaker',
    sessionRouteKey: 'route:builtin:speaker:0',
    hardwareSampleRate: 48000,
    sessionSampleRate: 48000,
    isUsbDac: false,
    isBluetooth: false,
    isAvailable: true,
  );

  final OutputRouteKindCode routeKind;
  final String deviceName;
  final String sessionRouteKey;
  final int hardwareSampleRate;
  final int sessionSampleRate;
  final bool isUsbDac;
  final bool isBluetooth;
  final bool isAvailable;

  OutputRouteInfo copyWith({
    OutputRouteKindCode? routeKind,
    String? deviceName,
    String? sessionRouteKey,
    int? hardwareSampleRate,
    int? sessionSampleRate,
    bool? isUsbDac,
    bool? isBluetooth,
    bool? isAvailable,
  }) {
    return OutputRouteInfo(
      routeKind: routeKind ?? this.routeKind,
      deviceName: deviceName ?? this.deviceName,
      sessionRouteKey: sessionRouteKey ?? this.sessionRouteKey,
      hardwareSampleRate: hardwareSampleRate ?? this.hardwareSampleRate,
      sessionSampleRate: sessionSampleRate ?? this.sessionSampleRate,
      isUsbDac: isUsbDac ?? this.isUsbDac,
      isBluetooth: isBluetooth ?? this.isBluetooth,
      isAvailable: isAvailable ?? this.isAvailable,
    );
  }

  @override
  bool operator ==(Object other) {
    return identical(this, other) ||
        other is OutputRouteInfo &&
            routeKind == other.routeKind &&
            deviceName == other.deviceName &&
            sessionRouteKey == other.sessionRouteKey &&
            hardwareSampleRate == other.hardwareSampleRate &&
            sessionSampleRate == other.sessionSampleRate &&
            isUsbDac == other.isUsbDac &&
            isBluetooth == other.isBluetooth &&
            isAvailable == other.isAvailable;
  }

  @override
  int get hashCode => Object.hash(
        routeKind,
        deviceName,
        sessionRouteKey,
        hardwareSampleRate,
        sessionSampleRate,
        isUsbDac,
        isBluetooth,
        isAvailable,
      );

  @override
  String toString() =>
      'OutputRouteInfo(kind=$routeKind, key=$sessionRouteKey, hw=${hardwareSampleRate}Hz, session=${sessionSampleRate}Hz)';
}

@immutable
class PlaybackSnapshot {
  const PlaybackSnapshot({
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

  final int eventSeq;
  final int? activeLoadSeq;
  final String? activeToken;
  final String? activeTrackId;
  final int? queuedLoadSeq;
  final String? queuedToken;
  final String? queuedTrackId;
  final PlaybackStateCode state;
  final int positionMs;
  final int durationMs;
  final bool isMuted;
  final bool renderConfirmedForActive;
  final bool completed80ForActive;
  final OutputRouteInfo route;

  PlaybackSnapshot copyWith({
    int? eventSeq,
    Object? activeLoadSeq = _sentinel,
    Object? activeToken = _sentinel,
    Object? activeTrackId = _sentinel,
    Object? queuedLoadSeq = _sentinel,
    Object? queuedToken = _sentinel,
    Object? queuedTrackId = _sentinel,
    PlaybackStateCode? state,
    int? positionMs,
    int? durationMs,
    bool? isMuted,
    bool? renderConfirmedForActive,
    bool? completed80ForActive,
    OutputRouteInfo? route,
  }) {
    return PlaybackSnapshot(
      eventSeq: eventSeq ?? this.eventSeq,
      activeLoadSeq: identical(activeLoadSeq, _sentinel)
          ? this.activeLoadSeq
          : activeLoadSeq as int?,
      activeToken: identical(activeToken, _sentinel)
          ? this.activeToken
          : activeToken as String?,
      activeTrackId: identical(activeTrackId, _sentinel)
          ? this.activeTrackId
          : activeTrackId as String?,
      queuedLoadSeq: identical(queuedLoadSeq, _sentinel)
          ? this.queuedLoadSeq
          : queuedLoadSeq as int?,
      queuedToken: identical(queuedToken, _sentinel)
          ? this.queuedToken
          : queuedToken as String?,
      queuedTrackId: identical(queuedTrackId, _sentinel)
          ? this.queuedTrackId
          : queuedTrackId as String?,
      state: state ?? this.state,
      positionMs: positionMs ?? this.positionMs,
      durationMs: durationMs ?? this.durationMs,
      isMuted: isMuted ?? this.isMuted,
      renderConfirmedForActive:
          renderConfirmedForActive ?? this.renderConfirmedForActive,
      completed80ForActive: completed80ForActive ?? this.completed80ForActive,
      route: route ?? this.route,
    );
  }

  @override
  bool operator ==(Object other) {
    return identical(this, other) ||
        other is PlaybackSnapshot &&
            eventSeq == other.eventSeq &&
            activeLoadSeq == other.activeLoadSeq &&
            activeToken == other.activeToken &&
            activeTrackId == other.activeTrackId &&
            queuedLoadSeq == other.queuedLoadSeq &&
            queuedToken == other.queuedToken &&
            queuedTrackId == other.queuedTrackId &&
            state == other.state &&
            positionMs == other.positionMs &&
            durationMs == other.durationMs &&
            isMuted == other.isMuted &&
            renderConfirmedForActive == other.renderConfirmedForActive &&
            completed80ForActive == other.completed80ForActive &&
            route == other.route;
  }

  @override
  int get hashCode => Object.hash(
        eventSeq,
        activeLoadSeq,
        activeToken,
        activeTrackId,
        queuedLoadSeq,
        queuedToken,
        queuedTrackId,
        state,
        positionMs,
        durationMs,
        isMuted,
        renderConfirmedForActive,
        completed80ForActive,
        route,
      );

  @override
  String toString() =>
      'PlaybackSnapshot(eventSeq=$eventSeq, state=$state, active=($activeLoadSeq,$activeToken), queued=($queuedLoadSeq,$queuedToken), pos=$positionMs/$durationMs, muted=$isMuted)';
}

@immutable
class PlaybackControlEvent {
  const PlaybackControlEvent({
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

  final int eventSeq;
  final PlaybackControlEventType eventType;
  final int? loadSeq;
  final String? token;
  final String? trackId;
  final int? fromSeq;
  final int? toSeq;
  final String? toToken;
  final int? positionMs;
  final int? durationMs;
  final PlaybackStateCode? state;
  final String? reason;
  final PlatformErrorCode? errorCode;
  final String? errorDetail;
  final OutputRouteInfo? route;
  final RemoteCommandKind? remoteCommand;

  @override
  bool operator ==(Object other) {
    return identical(this, other) ||
        other is PlaybackControlEvent &&
            eventSeq == other.eventSeq &&
            eventType == other.eventType &&
            loadSeq == other.loadSeq &&
            token == other.token &&
            trackId == other.trackId &&
            fromSeq == other.fromSeq &&
            toSeq == other.toSeq &&
            toToken == other.toToken &&
            positionMs == other.positionMs &&
            durationMs == other.durationMs &&
            state == other.state &&
            reason == other.reason &&
            errorCode == other.errorCode &&
            errorDetail == other.errorDetail &&
            route == other.route &&
            remoteCommand == other.remoteCommand;
  }

  @override
  int get hashCode => Object.hash(
        eventSeq,
        eventType,
        loadSeq,
        token,
        trackId,
        fromSeq,
        toSeq,
        toToken,
        positionMs,
        durationMs,
        state,
        reason,
        errorCode,
        errorDetail,
        route,
        remoteCommand,
      );

  @override
  String toString() =>
      'PlaybackControlEvent(seq=$eventSeq, type=$eventType, loadSeq=$loadSeq, state=$state, pos=$positionMs)';
}

@immutable
class PlaybackFactEvent {
  const PlaybackFactEvent({
    required this.eventSeq,
    required this.kind,
    required this.loadSeq,
    required this.token,
    required this.trackId,
    required this.occurredAtMs,
    this.finalRendered,
    this.finalCompleted80,
  });

  final int eventSeq;
  final PlaybackFactKind kind;
  final int loadSeq;
  final String token;
  final String trackId;
  final int occurredAtMs;
  final bool? finalRendered;
  final bool? finalCompleted80;

  @override
  bool operator ==(Object other) {
    return identical(this, other) ||
        other is PlaybackFactEvent &&
            eventSeq == other.eventSeq &&
            kind == other.kind &&
            loadSeq == other.loadSeq &&
            token == other.token &&
            trackId == other.trackId &&
            occurredAtMs == other.occurredAtMs &&
            finalRendered == other.finalRendered &&
            finalCompleted80 == other.finalCompleted80;
  }

  @override
  int get hashCode => Object.hash(
        eventSeq,
        kind,
        loadSeq,
        token,
        trackId,
        occurredAtMs,
        finalRendered,
        finalCompleted80,
      );

  @override
  String toString() =>
      'PlaybackFactEvent(seq=$eventSeq, kind=$kind, loadSeq=$loadSeq, token=$token, track=$trackId, at=$occurredAtMs)';
}

@immutable
class SandboxLayoutInfo {
  const SandboxLayoutInfo({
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

  final String musicRootPath;
  final String appSupportPath;
  final String databasePath;
  final String importedLyricsPath;
  final String deleteStagingPath;
  final String cueStagingPath;
  final String migrationStagingPath;
  final String artworkCachePath;
  final String tmpWorkPath;
  final String identitySession;
  final bool isProtectedDataAvailable;

  @override
  bool operator ==(Object other) {
    return identical(this, other) ||
        other is SandboxLayoutInfo &&
            musicRootPath == other.musicRootPath &&
            appSupportPath == other.appSupportPath &&
            databasePath == other.databasePath &&
            importedLyricsPath == other.importedLyricsPath &&
            deleteStagingPath == other.deleteStagingPath &&
            cueStagingPath == other.cueStagingPath &&
            migrationStagingPath == other.migrationStagingPath &&
            artworkCachePath == other.artworkCachePath &&
            tmpWorkPath == other.tmpWorkPath &&
            identitySession == other.identitySession &&
            isProtectedDataAvailable == other.isProtectedDataAvailable;
  }

  @override
  int get hashCode => Object.hash(
        musicRootPath,
        appSupportPath,
        databasePath,
        importedLyricsPath,
        deleteStagingPath,
        cueStagingPath,
        migrationStagingPath,
        artworkCachePath,
        tmpWorkPath,
        identitySession,
        isProtectedDataAvailable,
      );

  @override
  String toString() =>
      'SandboxLayoutInfo(music=$musicRootPath, session=$identitySession, protected=$isProtectedDataAvailable)';
}

@immutable
class SnapshotEntry {
  const SnapshotEntry({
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

  final SnapshotEntryKind kind;
  final String relativePath;
  final String? pathSpelling;
  final int fileSizeBytes;
  final int mtimeNs;
  final String? volumeKey;
  final String? fsResourceKey;
  final int? documentId;
  final String? generationId;
  final String? fileProtection;
  final PlatformErrorCode? errorCode;
  final String? errorDetail;

  @override
  bool operator ==(Object other) {
    return identical(this, other) ||
        other is SnapshotEntry &&
            kind == other.kind &&
            relativePath == other.relativePath &&
            pathSpelling == other.pathSpelling &&
            fileSizeBytes == other.fileSizeBytes &&
            mtimeNs == other.mtimeNs &&
            volumeKey == other.volumeKey &&
            fsResourceKey == other.fsResourceKey &&
            documentId == other.documentId &&
            generationId == other.generationId &&
            fileProtection == other.fileProtection &&
            errorCode == other.errorCode &&
            errorDetail == other.errorDetail;
  }

  @override
  int get hashCode => Object.hash(
        kind,
        relativePath,
        pathSpelling,
        fileSizeBytes,
        mtimeNs,
        volumeKey,
        fsResourceKey,
        documentId,
        generationId,
        fileProtection,
        errorCode,
        errorDetail,
      );

  @override
  String toString() =>
      'SnapshotEntry(kind=$kind, path=$relativePath, size=$fileSizeBytes)';
}

@immutable
class SnapshotChunk {
  const SnapshotChunk({
    required this.runId,
    required this.chunkSeq,
    required this.isLast,
    required this.completedFullEnum,
    required this.entries,
    this.errorMessage,
  });

  final String runId;
  final int chunkSeq;
  final bool isLast;
  final bool completedFullEnum;
  final List<SnapshotEntry> entries;
  final String? errorMessage;

  static const _listEq = ListEquality<SnapshotEntry>();

  @override
  bool operator ==(Object other) {
    return identical(this, other) ||
        other is SnapshotChunk &&
            runId == other.runId &&
            chunkSeq == other.chunkSeq &&
            isLast == other.isLast &&
            completedFullEnum == other.completedFullEnum &&
            _listEq.equals(entries, other.entries) &&
            errorMessage == other.errorMessage;
  }

  @override
  int get hashCode => Object.hash(
        runId,
        chunkSeq,
        isLast,
        completedFullEnum,
        _listEq.hash(entries),
        errorMessage,
      );

  @override
  String toString() =>
      'SnapshotChunk(run=$runId, seq=$chunkSeq, last=$isLast, full=$completedFullEnum, count=${entries.length})';
}

@immutable
class ExpectedFileVersion {
  const ExpectedFileVersion({
    this.fileSizeBytes,
    this.mtimeNs,
    this.quickContentHash,
    this.fullContentHash,
    this.volumeKey,
    this.fsResourceKey,
    this.generationId,
  });

  final int? fileSizeBytes;
  final int? mtimeNs;
  final String? quickContentHash;
  final String? fullContentHash;
  final String? volumeKey;
  final String? fsResourceKey;
  final String? generationId;

  @override
  bool operator ==(Object other) {
    return identical(this, other) ||
        other is ExpectedFileVersion &&
            fileSizeBytes == other.fileSizeBytes &&
            mtimeNs == other.mtimeNs &&
            quickContentHash == other.quickContentHash &&
            fullContentHash == other.fullContentHash &&
            volumeKey == other.volumeKey &&
            fsResourceKey == other.fsResourceKey &&
            generationId == other.generationId;
  }

  @override
  int get hashCode => Object.hash(
        fileSizeBytes,
        mtimeNs,
        quickContentHash,
        fullContentHash,
        volumeKey,
        fsResourceKey,
        generationId,
      );

  @override
  String toString() =>
      'ExpectedFileVersion(size=$fileSizeBytes, mtimeNs=$mtimeNs, quick=$quickContentHash, full=$fullContentHash)';
}

@immutable
class FileIdentityResult {
  const FileIdentityResult({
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

  final bool exists;
  final String relativePath;
  final String? pathSpelling;
  final int? fileSizeBytes;
  final int? mtimeNs;
  final String? volumeKey;
  final String? fsResourceKey;
  final int? documentId;
  final String? generationId;
  final String? fileProtection;
  final String? quickContentHash;
  final String? fullContentHash;
  final PlatformErrorCode errorCode;
  final String? errorDetail;

  @override
  bool operator ==(Object other) {
    return identical(this, other) ||
        other is FileIdentityResult &&
            exists == other.exists &&
            relativePath == other.relativePath &&
            pathSpelling == other.pathSpelling &&
            fileSizeBytes == other.fileSizeBytes &&
            mtimeNs == other.mtimeNs &&
            volumeKey == other.volumeKey &&
            fsResourceKey == other.fsResourceKey &&
            documentId == other.documentId &&
            generationId == other.generationId &&
            fileProtection == other.fileProtection &&
            quickContentHash == other.quickContentHash &&
            fullContentHash == other.fullContentHash &&
            errorCode == other.errorCode &&
            errorDetail == other.errorDetail;
  }

  @override
  int get hashCode => Object.hash(
        exists,
        relativePath,
        pathSpelling,
        fileSizeBytes,
        mtimeNs,
        volumeKey,
        fsResourceKey,
        documentId,
        generationId,
        fileProtection,
        quickContentHash,
        fullContentHash,
        errorCode,
        errorDetail,
      );

  @override
  String toString() =>
      'FileIdentityResult(exists=$exists, path=$relativePath, size=$fileSizeBytes, error=$errorCode)';
}

@immutable
class FileOpResult {
  const FileOpResult({
    required this.success,
    required this.errorCode,
    required this.retryable,
    this.relativePath,
    this.detail,
  });

  const FileOpResult.ok({String? relativePath, String? detail})
      : this(
          success: true,
          errorCode: PlatformErrorCode.none,
          retryable: false,
          relativePath: relativePath,
          detail: detail,
        );

  const FileOpResult.failure({
    required PlatformErrorCode errorCode,
    bool retryable = false,
    String? relativePath,
    String? detail,
  }) : this(
          success: false,
          errorCode: errorCode,
          retryable: retryable,
          relativePath: relativePath,
          detail: detail,
        );

  final bool success;
  final PlatformErrorCode errorCode;
  final bool retryable;
  final String? relativePath;
  final String? detail;

  @override
  bool operator ==(Object other) {
    return identical(this, other) ||
        other is FileOpResult &&
            success == other.success &&
            errorCode == other.errorCode &&
            retryable == other.retryable &&
            relativePath == other.relativePath &&
            detail == other.detail;
  }

  @override
  int get hashCode =>
      Object.hash(success, errorCode, retryable, relativePath, detail);

  @override
  String toString() =>
      'FileOpResult(ok=$success, error=$errorCode, retryable=$retryable, path=$relativePath, detail=$detail)';
}

@immutable
class FolderMoveManifestItem {
  const FolderMoveManifestItem({
    required this.srcRelPath,
    required this.dstRelPath,
    required this.expected,
  });

  final String srcRelPath;
  final String dstRelPath;
  final ExpectedFileVersion expected;

  @override
  bool operator ==(Object other) {
    return identical(this, other) ||
        other is FolderMoveManifestItem &&
            srcRelPath == other.srcRelPath &&
            dstRelPath == other.dstRelPath &&
            expected == other.expected;
  }

  @override
  int get hashCode => Object.hash(srcRelPath, dstRelPath, expected);

  @override
  String toString() =>
      'FolderMoveManifestItem($srcRelPath -> $dstRelPath)';
}

@immutable
class ArtworkThumbResult {
  const ArtworkThumbResult({
    required this.success,
    this.cacheRelPath,
    required this.sizeBytes,
    required this.width,
    required this.height,
    required this.errorCode,
    this.detail,
  });

  final bool success;
  final String? cacheRelPath;
  final int sizeBytes;
  final int width;
  final int height;
  final PlatformErrorCode errorCode;
  final String? detail;

  @override
  bool operator ==(Object other) {
    return identical(this, other) ||
        other is ArtworkThumbResult &&
            success == other.success &&
            cacheRelPath == other.cacheRelPath &&
            sizeBytes == other.sizeBytes &&
            width == other.width &&
            height == other.height &&
            errorCode == other.errorCode &&
            detail == other.detail;
  }

  @override
  int get hashCode => Object.hash(
        success,
        cacheRelPath,
        sizeBytes,
        width,
        height,
        errorCode,
        detail,
      );

  @override
  String toString() =>
      'ArtworkThumbResult(ok=$success, rel=$cacheRelPath, ${width}x$height, $sizeBytes B)';
}

@immutable
class StorageBreakdownInfo {
  const StorageBreakdownInfo({
    required this.musicBytes,
    required this.databaseAndOrgBytes,
    required this.artworkCacheBytes,
    required this.tmpWorkBytes,
    required this.availableDiskBytes,
  });

  final int musicBytes;
  final int databaseAndOrgBytes;
  final int artworkCacheBytes;
  final int tmpWorkBytes;
  final int availableDiskBytes;

  int get totalAppBytes =>
      musicBytes + databaseAndOrgBytes + artworkCacheBytes + tmpWorkBytes;

  @override
  bool operator ==(Object other) {
    return identical(this, other) ||
        other is StorageBreakdownInfo &&
            musicBytes == other.musicBytes &&
            databaseAndOrgBytes == other.databaseAndOrgBytes &&
            artworkCacheBytes == other.artworkCacheBytes &&
            tmpWorkBytes == other.tmpWorkBytes &&
            availableDiskBytes == other.availableDiskBytes;
  }

  @override
  int get hashCode => Object.hash(
        musicBytes,
        databaseAndOrgBytes,
        artworkCacheBytes,
        tmpWorkBytes,
        availableDiskBytes,
      );

  @override
  String toString() =>
      'StorageBreakdownInfo(music=$musicBytes, dbOrg=$databaseAndOrgBytes, art=$artworkCacheBytes, tmp=$tmpWorkBytes, avail=$availableDiskBytes)';
}

@immutable
class CueTransformTrackSpec {
  const CueTransformTrackSpec({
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

  final String trackId;
  final int cueTrackNo;
  final String title;
  final String artist;
  final String album;
  final int startFrame;
  final int endFrame;
  final int? pregapStartFrame;
  final String? outputFileName;

  @override
  bool operator ==(Object other) {
    return identical(this, other) ||
        other is CueTransformTrackSpec &&
            trackId == other.trackId &&
            cueTrackNo == other.cueTrackNo &&
            title == other.title &&
            artist == other.artist &&
            album == other.album &&
            startFrame == other.startFrame &&
            endFrame == other.endFrame &&
            pregapStartFrame == other.pregapStartFrame &&
            outputFileName == other.outputFileName;
  }

  @override
  int get hashCode => Object.hash(
        trackId,
        cueTrackNo,
        title,
        artist,
        album,
        startFrame,
        endFrame,
        pregapStartFrame,
        outputFileName,
      );

  @override
  String toString() =>
      'CueTransformTrackSpec(no=$cueTrackNo, id=$trackId, [$startFrame,$endFrame))';
}

@immutable
class CueTransformTask {
  const CueTransformTask({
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

  final String opId;
  final CueTransformKind kind;
  final String codec;
  final List<String> sourceRelPaths;
  final String? sourceCueRelPath;
  final String targetDirRelPath;
  final String targetBaseName;
  final List<CueTransformTrackSpec> tracks;
  final List<ExpectedFileVersion> expectedInputs;

  static const _strListEq = ListEquality<String>();
  static const _trackListEq = ListEquality<CueTransformTrackSpec>();
  static const _expectedListEq = ListEquality<ExpectedFileVersion>();

  @override
  bool operator ==(Object other) {
    return identical(this, other) ||
        other is CueTransformTask &&
            opId == other.opId &&
            kind == other.kind &&
            codec == other.codec &&
            _strListEq.equals(sourceRelPaths, other.sourceRelPaths) &&
            sourceCueRelPath == other.sourceCueRelPath &&
            targetDirRelPath == other.targetDirRelPath &&
            targetBaseName == other.targetBaseName &&
            _trackListEq.equals(tracks, other.tracks) &&
            _expectedListEq.equals(expectedInputs, other.expectedInputs);
  }

  @override
  int get hashCode => Object.hash(
        opId,
        kind,
        codec,
        _strListEq.hash(sourceRelPaths),
        sourceCueRelPath,
        targetDirRelPath,
        targetBaseName,
        _trackListEq.hash(tracks),
        _expectedListEq.hash(expectedInputs),
      );

  @override
  String toString() =>
      'CueTransformTask(opId=$opId, kind=$kind, codec=$codec, tracks=${tracks.length})';
}

@immutable
class CueTransformOutputFile {
  const CueTransformOutputFile({
    required this.relativePath,
    required this.fileSizeBytes,
    required this.fullContentHash,
    required this.totalPcmFrames,
  });

  final String relativePath;
  final int fileSizeBytes;
  final String fullContentHash;
  final int totalPcmFrames;

  @override
  bool operator ==(Object other) {
    return identical(this, other) ||
        other is CueTransformOutputFile &&
            relativePath == other.relativePath &&
            fileSizeBytes == other.fileSizeBytes &&
            fullContentHash == other.fullContentHash &&
            totalPcmFrames == other.totalPcmFrames;
  }

  @override
  int get hashCode =>
      Object.hash(relativePath, fileSizeBytes, fullContentHash, totalPcmFrames);

  @override
  String toString() =>
      'CueTransformOutputFile(path=$relativePath, size=$fileSizeBytes, frames=$totalPcmFrames)';
}

@immutable
class CueTransformResult {
  const CueTransformResult({
    required this.success,
    required this.opId,
    required this.errorCode,
    this.detail,
    required this.outputFiles,
    this.outputCueRelPath,
    required this.pcmVerified,
    this.pcmDigestSha256,
  });

  final bool success;
  final String opId;
  final PlatformErrorCode errorCode;
  final String? detail;
  final List<CueTransformOutputFile> outputFiles;
  final String? outputCueRelPath;
  final bool pcmVerified;
  final String? pcmDigestSha256;

  static const _outListEq = ListEquality<CueTransformOutputFile>();

  @override
  bool operator ==(Object other) {
    return identical(this, other) ||
        other is CueTransformResult &&
            success == other.success &&
            opId == other.opId &&
            errorCode == other.errorCode &&
            detail == other.detail &&
            _outListEq.equals(outputFiles, other.outputFiles) &&
            outputCueRelPath == other.outputCueRelPath &&
            pcmVerified == other.pcmVerified &&
            pcmDigestSha256 == other.pcmDigestSha256;
  }

  @override
  int get hashCode => Object.hash(
        success,
        opId,
        errorCode,
        detail,
        _outListEq.hash(outputFiles),
        outputCueRelPath,
        pcmVerified,
        pcmDigestSha256,
      );

  @override
  String toString() =>
      'CueTransformResult(ok=$success, opId=$opId, verified=$pcmVerified, outputs=${outputFiles.length})';
}

@immutable
class ProbedTrackMetadata {
  const ProbedTrackMetadata({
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

  const ProbedTrackMetadata.unreadable({
    required PlatformErrorCode errorCode,
    String? description,
  }) : this(
          success: false,
          errorCode: errorCode,
          codec: 'unreadable',
          isLossless: false,
          isDsd: false,
          sampleRate: 0,
          bitDepth: null,
          channels: 0,
          bitrateKbps: null,
          totalPcmFrames: 0,
          durationMs: 0,
          description: description,
        );

  final bool success;
  final PlatformErrorCode errorCode;
  final String codec;
  final bool isLossless;
  final bool isDsd;
  final int sampleRate;
  final int? bitDepth;
  final int channels;
  final int? bitrateKbps;
  final int totalPcmFrames;
  final int durationMs;
  final String? title;
  final String? artist;
  final String? album;
  final String? albumArtist;
  final String? composer;
  final String? genre;
  final int? year;
  final int? discNumber;
  final int? discTotal;
  final int? trackNumber;
  final int? trackTotal;
  final String? releaseDate;
  final String? recordLabel;
  final String? copyright;
  final String? description;
  final String? embeddedLyrics;
  final String? artworkSha256;
  final String? rawTagsJson;
  final String? audioDigestV1;

  @override
  bool operator ==(Object other) {
    return identical(this, other) ||
        other is ProbedTrackMetadata &&
            success == other.success &&
            errorCode == other.errorCode &&
            codec == other.codec &&
            isLossless == other.isLossless &&
            isDsd == other.isDsd &&
            sampleRate == other.sampleRate &&
            bitDepth == other.bitDepth &&
            channels == other.channels &&
            bitrateKbps == other.bitrateKbps &&
            totalPcmFrames == other.totalPcmFrames &&
            durationMs == other.durationMs &&
            title == other.title &&
            artist == other.artist &&
            album == other.album &&
            albumArtist == other.albumArtist &&
            composer == other.composer &&
            genre == other.genre &&
            year == other.year &&
            discNumber == other.discNumber &&
            discTotal == other.discTotal &&
            trackNumber == other.trackNumber &&
            trackTotal == other.trackTotal &&
            releaseDate == other.releaseDate &&
            recordLabel == other.recordLabel &&
            copyright == other.copyright &&
            description == other.description &&
            embeddedLyrics == other.embeddedLyrics &&
            artworkSha256 == other.artworkSha256 &&
            rawTagsJson == other.rawTagsJson &&
            audioDigestV1 == other.audioDigestV1;
  }

  @override
  int get hashCode => Object.hashAll([
        success,
        errorCode,
        codec,
        isLossless,
        isDsd,
        sampleRate,
        bitDepth,
        channels,
        bitrateKbps,
        totalPcmFrames,
        durationMs,
        title,
        artist,
        album,
        albumArtist,
        composer,
        genre,
        year,
        discNumber,
        discTotal,
        trackNumber,
        trackTotal,
        releaseDate,
        recordLabel,
        copyright,
        description,
        embeddedLyrics,
        artworkSha256,
        rawTagsJson,
        audioDigestV1,
      ]);

  @override
  String toString() =>
      'ProbedTrackMetadata(ok=$success, codec=$codec, ${sampleRate}Hz/${bitDepth ?? "-"}b/${channels}ch, dur=${durationMs}ms, title=$title)';
}

@immutable
class CharsetDetectionResult {
  const CharsetDetectionResult({
    required this.encoding,
    required this.confidence,
  });

  final String encoding;
  final double confidence;

  @override
  bool operator ==(Object other) {
    return identical(this, other) ||
        other is CharsetDetectionResult &&
            encoding == other.encoding &&
            confidence == other.confidence;
  }

  @override
  int get hashCode => Object.hash(encoding, confidence);

  @override
  String toString() =>
      'CharsetDetectionResult(encoding=$encoding, confidence=$confidence)';
}
