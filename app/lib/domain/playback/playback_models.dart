import 'package:collection/collection.dart';
import 'package:meta/meta.dart';

import '../../data/db/db_models.dart';
import '../../platform/platform_models.dart';

/// Supported non-DSD PCM and lossy audio codecs playable in Fidelune V1.0 (§6, §7).
const Set<String> kSupportedPlaybackCodecs = <String>{
  'flac',
  'alac',
  'wav',
  'wv',
  'mp3',
  'aac',
  'opus',
  'aiff',
  'ape',
  'ogg',
  'm4a',
};

/// Default display duration for the 06A (A) post-ban "Continue Playing" toast.
const Duration kDefaultBanContinueBannerDuration = Duration(seconds: 5);

const Object _sentinel = Object();

/// Persisted playback ordering/loop mode (`playback_state.play_mode`).
enum PlayMode {
  sequential('sequential'),
  shuffle('shuffle'),
  repeatAll('repeat_all'),
  repeatOne('repeat_one');

  const PlayMode(this.dbValue);

  /// Exact SQLite `playback_state.play_mode` wire string.
  final String dbValue;

  /// Parses a SQLite `play_mode` string, defaulting to [PlayMode.sequential].
  static PlayMode fromDbValue(String? value) {
    if (value == null) return PlayMode.sequential;
    for (final mode in PlayMode.values) {
      if (mode.dbValue == value) {
        return mode;
      }
    }
    return PlayMode.sequential;
  }
}

/// Origin kind of the frozen playback context (`playback_state.context_source_kind`).
enum ContextSourceKind {
  albumFavorites('album_favorites'),
  albumFull('album_full'),
  categoryAll('category_all'),
  categoryAlbum('category_album'),
  playlist('playlist'),
  favorites('favorites'),
  history('history'),
  searchTracks('search_tracks'),
  singleTrack('single_track'),
  localTracks('local_tracks');

  const ContextSourceKind(this.dbValue);

  /// Exact SQLite `context_source_kind` / `source_kind` wire string.
  final String dbValue;

  /// Parses a SQLite `context_source_kind` string, returning `null` if absent
  /// or unrecognized.
  static ContextSourceKind? fromDbValue(String? value) {
    if (value == null) return null;
    for (final kind in ContextSourceKind.values) {
      if (kind.dbValue == value) {
        return kind;
      }
    }
    return null;
  }
}

/// Reason a native album was banned from playback (§6 06A).
enum NativeAlbumBanReason {
  removeAlbum('remove_album'),
  dedupSuppressAlbum('dedup_suppress_album');

  const NativeAlbumBanReason(this.dbValue);

  final String dbValue;
}

/// Validates whether [item] is strictly playable per §6 & §7:
/// - active track (`track.status == 'active'`)
/// - active physical file (`file.status == 'active'`)
/// - active native album (`nativeAlbumStatus == 'active'`, or `null` when not joined)
/// - non-DSD (`!file.isDsd`, codec not `dsf`/`dff`)
/// - supported PCM/lossy codec (never `'unreadable'`)
/// - valid CUE frame range when `track.isCueTrack` is true
bool isTrackWithFilePlayable(TrackWithFile? item) {
  if (item == null) return false;
  final track = item.track;
  final file = item.file;

  if (track.status != 'active') return false;
  if (file.status != 'active') return false;
  if (item.nativeAlbumStatus != null && item.nativeAlbumStatus != 'active') {
    return false;
  }
  if (file.isDsd) return false;

  final codec = file.codec.trim().toLowerCase();
  if (codec.isEmpty ||
      codec == 'unreadable' ||
      codec == 'dsf' ||
      codec == 'dff' ||
      !kSupportedPlaybackCodecs.contains(codec)) {
    return false;
  }

  if (track.isCueTrack) {
    if (track.cueTrackNo <= 0 || track.startFrame < 0) {
      return false;
    }
    final endFrame = track.endFrame;
    if (endFrame == null || endFrame <= track.startFrame) {
      return false;
    }
  }

  return true;
}

/// Checks whether [current] and [next] may transition gaplessly without audio
/// pipeline reconfiguration (§6: non-DSD, identical `sampleRate`, `bitDepth`,
/// `channels`, and `isLossless`).
bool areTracksGaplessCompatible(TrackWithFile current, TrackWithFile next) {
  if (!isTrackWithFilePlayable(current) || !isTrackWithFilePlayable(next)) {
    return false;
  }
  final a = current.file;
  final b = next.file;
  if (a.isDsd || b.isDsd) return false;

  return a.sampleRate == b.sampleRate &&
      a.bitDepth == b.bitDepth &&
      a.channels == b.channels &&
      a.isLossless == b.isLossless;
}

/// Single positional entry in the frozen playback context
/// (`playback_context_items`).
///
/// Entries are keyed by [position] rather than [trackId], allowing duplicate
/// tracks in snapshots such as Play History (§6).
@immutable
class PlaybackContextEntry {
  const PlaybackContextEntry({
    required this.position,
    required this.trackId,
    required this.shuffleOrder,
    required this.track,
    required this.isPlayable,
  });

  final int position;
  final String trackId;
  final int shuffleOrder;
  final TrackWithFile? track;
  final bool isPlayable;

  PlaybackContextEntry copyWith({
    int? position,
    String? trackId,
    int? shuffleOrder,
    Object? track = _sentinel,
    bool? isPlayable,
  }) {
    return PlaybackContextEntry(
      position: position ?? this.position,
      trackId: trackId ?? this.trackId,
      shuffleOrder: shuffleOrder ?? this.shuffleOrder,
      track: identical(track, _sentinel) ? this.track : track as TrackWithFile?,
      isPlayable: isPlayable ?? this.isPlayable,
    );
  }

  @override
  bool operator ==(Object other) {
    return identical(this, other) ||
        other is PlaybackContextEntry &&
            position == other.position &&
            trackId == other.trackId &&
            shuffleOrder == other.shuffleOrder &&
            track == other.track &&
            isPlayable == other.isPlayable;
  }

  @override
  int get hashCode =>
      Object.hash(position, trackId, shuffleOrder, track, isPlayable);

  @override
  String toString() =>
      'PlaybackContextEntry(pos=$position, trackId=$trackId, shuffle=$shuffleOrder, playable=$isPlayable)';
}

/// Warning surfaced when USB DAC sample-rate mismatch protection pauses
/// playback (§6, M2.3).
@immutable
class OutputMismatchWarning {
  const OutputMismatchWarning({
    this.loadSeq,
    required this.route,
    required this.detail,
    required this.occurredAtMs,
  });

  final int? loadSeq;
  final OutputRouteInfo route;
  final String detail;
  final int occurredAtMs;

  @override
  bool operator ==(Object other) {
    return identical(this, other) ||
        other is OutputMismatchWarning &&
            loadSeq == other.loadSeq &&
            route == other.route &&
            detail == other.detail &&
            occurredAtMs == other.occurredAtMs;
  }

  @override
  int get hashCode => Object.hash(loadSeq, route, detail, occurredAtMs);

  @override
  String toString() =>
      'OutputMismatchWarning(seq=$loadSeq, route=${route.deviceName}, detail=$detail)';
}

/// Ephemeral 5-second "Continue Playing" toast state emitted after a native
/// album ban invalidates the active track (06A A, §6).
///
/// Runtime-only: expiring automatically dismisses the banner without altering
/// playback state, while 06A C (`hasBanSkipAnchor`) persists across cold start.
@immutable
class ContinuePlayingBannerState {
  const ContinuePlayingBannerState({
    required this.anchorPosition,
    required this.reason,
    this.affectedAlbumId,
    required this.expiresAtMs,
    this.durationMs = 5000,
    this.contextTitle,
  });

  final int anchorPosition;
  final NativeAlbumBanReason reason;
  final String? affectedAlbumId;
  final int expiresAtMs;
  final int durationMs;
  final String? contextTitle;

  @override
  bool operator ==(Object other) {
    return identical(this, other) ||
        other is ContinuePlayingBannerState &&
            anchorPosition == other.anchorPosition &&
            reason == other.reason &&
            affectedAlbumId == other.affectedAlbumId &&
            expiresAtMs == other.expiresAtMs &&
            durationMs == other.durationMs &&
            contextTitle == other.contextTitle;
  }

  @override
  int get hashCode => Object.hash(
    anchorPosition,
    reason,
    affectedAlbumId,
    expiresAtMs,
    durationMs,
    contextTitle,
  );

  @override
  String toString() =>
      'ContinuePlayingBannerState(anchor=$anchorPosition, reason=${reason.dbValue}, expiresAtMs=$expiresAtMs)';
}

/// Structured playback error or circuit-breaker notice surfaced to the UI.
@immutable
class PlaybackErrorNotice {
  const PlaybackErrorNotice({
    required this.code,
    required this.message,
    this.trackId,
    required this.occurredAtMs,
  });

  final PlatformErrorCode code;
  final String message;
  final String? trackId;
  final int occurredAtMs;

  @override
  bool operator ==(Object other) {
    return identical(this, other) ||
        other is PlaybackErrorNotice &&
            code == other.code &&
            message == other.message &&
            trackId == other.trackId &&
            occurredAtMs == other.occurredAtMs;
  }

  @override
  int get hashCode => Object.hash(code, message, trackId, occurredAtMs);

  @override
  String toString() =>
      'PlaybackErrorNotice(code=$code, trackId=$trackId, message=$message)';
}

/// Outcome returned by the 06A Native Album Ban Coordinator.
@immutable
class NativeAlbumBanResult {
  const NativeAlbumBanResult({
    required this.committed,
    required this.activeTrackAffected,
    required this.prefetchCleared,
    this.skipAnchorPosition,
    this.bannerShown = false,
    this.errorMessage,
  });

  final bool committed;
  final bool activeTrackAffected;
  final bool prefetchCleared;
  final int? skipAnchorPosition;
  final bool bannerShown;
  final String? errorMessage;

  @override
  bool operator ==(Object other) {
    return identical(this, other) ||
        other is NativeAlbumBanResult &&
            committed == other.committed &&
            activeTrackAffected == other.activeTrackAffected &&
            prefetchCleared == other.prefetchCleared &&
            skipAnchorPosition == other.skipAnchorPosition &&
            bannerShown == other.bannerShown &&
            errorMessage == other.errorMessage;
  }

  @override
  int get hashCode => Object.hash(
    committed,
    activeTrackAffected,
    prefetchCleared,
    skipAnchorPosition,
    bannerShown,
    errorMessage,
  );

  @override
  String toString() =>
      'NativeAlbumBanResult(committed=$committed, activeAffected=$activeTrackAffected, '
      'prefetchCleared=$prefetchCleared, anchor=$skipAnchorPosition, banner=$bannerShown)';
}

/// Immutable playback snapshot exposed to Riverpod providers and UI widgets.
@immutable
class PlaybackUiState {
  const PlaybackUiState({
    this.currentTrack,
    this.currentPosition,
    this.playMode = PlayMode.sequential,
    this.playbackState = PlaybackStateCode.idle,
    this.positionMs = 0,
    this.durationMs = 0,
    this.contextSourceKind,
    this.contextSourceId,
    this.contextTitle,
    this.contextSubtitle,
    this.contextItems = const <PlaybackContextEntry>[],
    this.route = OutputRouteInfo.defaultBuiltIn,
    this.mismatchWarning,
    this.banContinueBanner,
    this.hasBanSkipAnchor = false,
    this.lastError,
    this.isLoading = false,
  });

  static const PlaybackUiState initial = PlaybackUiState();

  final TrackWithFile? currentTrack;
  final int? currentPosition;
  final PlayMode playMode;
  final PlaybackStateCode playbackState;
  final int positionMs;
  final int durationMs;
  final ContextSourceKind? contextSourceKind;
  final String? contextSourceId;
  final String? contextTitle;
  final String? contextSubtitle;
  final List<PlaybackContextEntry> contextItems;
  final OutputRouteInfo route;
  final OutputMismatchWarning? mismatchWarning;

  /// 06A (A) runtime-only 5-second "Continue Playing" toast state.
  final ContinuePlayingBannerState? banContinueBanner;

  /// 06A (C) persistent Library -> More "Continue last playback scope" flag.
  final bool hasBanSkipAnchor;

  final PlaybackErrorNotice? lastError;
  final bool isLoading;

  bool get isPlaying => playbackState == PlaybackStateCode.playing;
  bool get isPaused => playbackState == PlaybackStateCode.paused;
  bool get hasActiveTrack => currentTrack != null;
  bool get showMiniPlayer => currentTrack != null;
  bool get hasContext => contextItems.isNotEmpty;
  int? get banSkipAnchorPosition => hasBanSkipAnchor ? currentPosition : null;

  PlaybackUiState copyWith({
    Object? currentTrack = _sentinel,
    Object? currentPosition = _sentinel,
    PlayMode? playMode,
    PlaybackStateCode? playbackState,
    int? positionMs,
    int? durationMs,
    Object? contextSourceKind = _sentinel,
    Object? contextSourceId = _sentinel,
    Object? contextTitle = _sentinel,
    Object? contextSubtitle = _sentinel,
    List<PlaybackContextEntry>? contextItems,
    OutputRouteInfo? route,
    Object? mismatchWarning = _sentinel,
    Object? banContinueBanner = _sentinel,
    bool? hasBanSkipAnchor,
    Object? lastError = _sentinel,
    bool? isLoading,
  }) {
    return PlaybackUiState(
      currentTrack: identical(currentTrack, _sentinel)
          ? this.currentTrack
          : currentTrack as TrackWithFile?,
      currentPosition: identical(currentPosition, _sentinel)
          ? this.currentPosition
          : currentPosition as int?,
      playMode: playMode ?? this.playMode,
      playbackState: playbackState ?? this.playbackState,
      positionMs: positionMs ?? this.positionMs,
      durationMs: durationMs ?? this.durationMs,
      contextSourceKind: identical(contextSourceKind, _sentinel)
          ? this.contextSourceKind
          : contextSourceKind as ContextSourceKind?,
      contextSourceId: identical(contextSourceId, _sentinel)
          ? this.contextSourceId
          : contextSourceId as String?,
      contextTitle: identical(contextTitle, _sentinel)
          ? this.contextTitle
          : contextTitle as String?,
      contextSubtitle: identical(contextSubtitle, _sentinel)
          ? this.contextSubtitle
          : contextSubtitle as String?,
      contextItems: contextItems != null
          ? List<PlaybackContextEntry>.unmodifiable(contextItems)
          : this.contextItems,
      route: route ?? this.route,
      mismatchWarning: identical(mismatchWarning, _sentinel)
          ? this.mismatchWarning
          : mismatchWarning as OutputMismatchWarning?,
      banContinueBanner: identical(banContinueBanner, _sentinel)
          ? this.banContinueBanner
          : banContinueBanner as ContinuePlayingBannerState?,
      hasBanSkipAnchor: hasBanSkipAnchor ?? this.hasBanSkipAnchor,
      lastError: identical(lastError, _sentinel)
          ? this.lastError
          : lastError as PlaybackErrorNotice?,
      isLoading: isLoading ?? this.isLoading,
    );
  }

  @override
  bool operator ==(Object other) {
    return identical(this, other) ||
        other is PlaybackUiState &&
            currentTrack == other.currentTrack &&
            currentPosition == other.currentPosition &&
            playMode == other.playMode &&
            playbackState == other.playbackState &&
            positionMs == other.positionMs &&
            durationMs == other.durationMs &&
            contextSourceKind == other.contextSourceKind &&
            contextSourceId == other.contextSourceId &&
            contextTitle == other.contextTitle &&
            contextSubtitle == other.contextSubtitle &&
            const ListEquality<PlaybackContextEntry>().equals(
              contextItems,
              other.contextItems,
            ) &&
            route == other.route &&
            mismatchWarning == other.mismatchWarning &&
            banContinueBanner == other.banContinueBanner &&
            hasBanSkipAnchor == other.hasBanSkipAnchor &&
            lastError == other.lastError &&
            isLoading == other.isLoading;
  }

  @override
  int get hashCode => Object.hash(
    currentTrack,
    currentPosition,
    playMode,
    playbackState,
    positionMs,
    durationMs,
    contextSourceKind,
    contextSourceId,
    contextTitle,
    contextSubtitle,
    const ListEquality<PlaybackContextEntry>().hash(contextItems),
    route,
    mismatchWarning,
    banContinueBanner,
    hasBanSkipAnchor,
    lastError,
    isLoading,
  );

  @override
  String toString() =>
      'PlaybackUiState(state=$playbackState, track=${currentTrack?.track.trackId}, '
      'pos=$currentPosition, ms=$positionMs/$durationMs, mode=${playMode.dbValue}, '
      'items=${contextItems.length}, banAnchor=$hasBanSkipAnchor, loading=$isLoading)';
}
