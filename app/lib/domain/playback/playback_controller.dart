import 'dart:async';
import 'dart:collection';
import 'dart:math' as math;

import 'package:uuid/uuid.dart';

import '../../data/db/db_models.dart';
import '../../data/db/fidelune_database.dart';
import '../../data/db/fidelune_queries.dart';
import '../../data/db/schema_v1_ddl.dart';
import '../../platform/platform_gateways.dart';
import '../../platform/platform_models.dart';
import '../library/correction_and_recovery_service.dart'
    show NativeBanCoordinator;
import 'playback_models.dart';

const Uuid _uuid = Uuid();

/// Fair FIFO serialized async operation queue ensuring strict execution order
/// across user commands, remote commands, control events, and 06A ban barriers.
class _SerialAsyncQueue {
  final Queue<_QueuedTask<Object?>> _pending = Queue<_QueuedTask<Object?>>();
  bool _running = false;
  Completer<void>? _idleCompleter;

  bool get isBusy => _running || _pending.isNotEmpty;

  Future<T> enqueue<T>(Future<T> Function() action) {
    final completer = Completer<T>();
    _pending.addLast(
      _QueuedTask<Object?>(
        run: () async {
          try {
            final result = await action();
            if (!completer.isCompleted) {
              completer.complete(result);
            }
          } catch (error, stackTrace) {
            if (!completer.isCompleted) {
              completer.completeError(error, stackTrace);
            }
          }
        },
      ),
    );
    if (!_running) {
      _running = true;
      _idleCompleter ??= Completer<void>();
      unawaited(_drainLoop());
    }
    return completer.future;
  }

  Future<void> waitUntilIdle() async {
    if (!_running && _pending.isEmpty) {
      return;
    }
    final completer = _idleCompleter ??= Completer<void>();
    await completer.future;
  }

  Future<void> _drainLoop() async {
    try {
      while (_pending.isNotEmpty) {
        final task = _pending.removeFirst();
        await task.run();
      }
    } finally {
      _running = false;
      final idle = _idleCompleter;
      _idleCompleter = null;
      if (idle != null && !idle.isCompleted) {
        idle.complete();
      }
    }
  }
}

class _QueuedTask<T> {
  const _QueuedTask({required this.run});

  final Future<void> Function() run;
}

class _PlaybackSlot {
  const _PlaybackSlot({
    required this.loadSeq,
    required this.token,
    required this.trackId,
    required this.position,
    required this.track,
    required this.sourceKind,
  });

  final int loadSeq;
  final String token;
  final String trackId;
  final int position;
  final TrackWithFile track;
  final String sourceKind;
}

/// Core playback state machine, frozen-context manager, durable fact receipt
/// settler, and 06A (A+C) Native Album Ban Coordinator (`DATA_AND_MODULE_DESIGN.md`
/// §6 & `V1_PRODUCT_RULES.md` M2.3).
class PlaybackController implements NativeBanCoordinator {
  PlaybackController({
    required FideluneDatabase db,
    required PlaybackGateway playbackGateway,
    math.Random? random,
    this.banContinueBannerDuration = kDefaultBanContinueBannerDuration,
    int Function()? nowMsProvider,
    void Function(bool isPlaying)? onPlayingStateChanged,
    Future<String?> Function(TrackWithFile track)? artworkPathResolver,
  })  : _db = db,
        _gateway = playbackGateway,
        _random = random ?? math.Random(),
        _nowMs = nowMsProvider ?? _defaultNowMs,
        _onPlayingStateChanged = onPlayingStateChanged,
        _artworkPathResolver = artworkPathResolver {
    _controlSubscription = _gateway.controlEvents.listen(
      (event) {
        if (_disposed) return;
        unawaited(_commandQueue.enqueue<void>(() => _handleControlEvent(event)));
      },
    );
    _factSubscription = _gateway.factEvents.listen(
      (event) {
        if (_disposed) return;
        unawaited(_factQueue.enqueue<void>(() => _handleFactEvent(event)));
      },
    );
  }

  static int _defaultNowMs() => DateTime.now().toUtc().millisecondsSinceEpoch;

  static const String _kTrackJoinSql = '''
SELECT t.track_id            AS t_track_id,
       t.file_id             AS t_file_id,
       t.native_album_id     AS t_native_album_id,
       t.is_cue_track        AS t_is_cue_track,
       t.cue_track_no        AS t_cue_track_no,
       t.start_frame         AS t_start_frame,
       t.end_frame           AS t_end_frame,
       t.pregap_start_frame  AS t_pregap_start_frame,
       t.title_raw           AS t_title_raw,
       t.artist_raw          AS t_artist_raw,
       t.album_raw           AS t_album_raw,
       t.album_artist_raw    AS t_album_artist_raw,
       t.composer_raw        AS t_composer_raw,
       t.genre_raw           AS t_genre_raw,
       t.year                AS t_year,
       t.disc_number         AS t_disc_number,
       t.disc_total          AS t_disc_total,
       t.track_number        AS t_track_number,
       t.track_total         AS t_track_total,
       t.duration_ms         AS t_duration_ms,
       t.audio_badge         AS t_audio_badge,
       t.artwork_sha256      AS t_artwork_sha256,
       t.has_embedded_lyrics AS t_has_embedded_lyrics,
       t.raw_tags_json       AS t_raw_tags_json,
       t.favorite_rev        AS t_favorite_rev,
       t.has_ever_played     AS t_has_ever_played,
       t.has_completed_80pct AS t_has_completed_80pct,
       t.play_count          AS t_play_count,
       t.first_played_at_ms  AS t_first_played_at_ms,
       t.last_played_at_ms   AS t_last_played_at_ms,
       t.status              AS t_status,
       t.added_at_ms         AS t_added_at_ms,
       t.updated_at_ms       AS t_updated_at_ms,
       pf.file_id            AS pf_file_id,
       pf.source_type        AS pf_source_type,
       pf.source_uri         AS pf_source_uri,
       pf.path_spelling      AS pf_path_spelling,
       pf.file_size_bytes    AS pf_file_size_bytes,
       pf.mtime_ns           AS pf_mtime_ns,
       pf.revision           AS pf_revision,
       pf.volume_key         AS pf_volume_key,
       pf.identity_session   AS pf_identity_session,
       pf.fs_resource_id     AS pf_fs_resource_id,
       pf.document_id        AS pf_document_id,
       pf.generation_id      AS pf_generation_id,
       pf.file_protection    AS pf_file_protection,
       pf.codec              AS pf_codec,
       pf.is_lossless        AS pf_is_lossless,
       pf.is_dsd             AS pf_is_dsd,
       pf.sample_rate        AS pf_sample_rate,
       pf.bit_depth          AS pf_bit_depth,
       pf.channels           AS pf_channels,
       pf.bitrate_kbps       AS pf_bitrate_kbps,
       pf.total_pcm_frames   AS pf_total_pcm_frames,
       pf.duration_ms        AS pf_duration_ms,
       pf.quick_hash_algo    AS pf_quick_hash_algo,
       pf.quick_content_hash AS pf_quick_content_hash,
       pf.full_content_hash  AS pf_full_content_hash,
       pf.audio_digest_v1    AS pf_audio_digest_v1,
       pf.artwork_sha256     AS pf_artwork_sha256,
       pf.is_cue_image       AS pf_is_cue_image,
       pf.cue_relative_path  AS pf_cue_relative_path,
       pf.cue_sha256         AS pf_cue_sha256,
       pf.cue_size_bytes     AS pf_cue_size_bytes,
       pf.cue_mtime_ns       AS pf_cue_mtime_ns,
       pf.status             AS pf_status,
       pf.created_at_ms      AS pf_created_at_ms,
       pf.updated_at_ms      AS pf_updated_at_ms,
       a.title_display       AS native_album_title,
       a.status              AS native_album_status,
       EXISTS(
         SELECT 1 FROM playlist_items pi
         WHERE pi.playlist_id = '$kSystemFavoritesPlaylistId'
           AND pi.track_id = t.track_id
       ) AS is_favorited
FROM tracks t
JOIN physical_files pf ON pf.file_id = t.file_id
JOIN albums a ON a.album_id = t.native_album_id
''';

  final FideluneDatabase _db;
  final PlaybackGateway _gateway;
  final math.Random _random;
  final Duration banContinueBannerDuration;
  final int Function() _nowMs;
  final void Function(bool isPlaying)? _onPlayingStateChanged;
  final Future<String?> Function(TrackWithFile track)? _artworkPathResolver;

  final _SerialAsyncQueue _commandQueue = _SerialAsyncQueue();
  final _SerialAsyncQueue _factQueue = _SerialAsyncQueue();

  final StreamController<PlaybackUiState> _stateController =
      StreamController<PlaybackUiState>.broadcast();

  StreamSubscription<PlaybackControlEvent>? _controlSubscription;
  StreamSubscription<PlaybackFactEvent>? _factSubscription;

  PlaybackUiState _state = PlaybackUiState.initial;
  int _loadSeq = 0;
  _PlaybackSlot? _activeSlot;
  _PlaybackSlot? _queuedSlot;

  /// Position deferred for cold-start restore (always starts paused without
  /// loading audio on host until the user explicitly initiates playback).
  int? _restoredPendingPosition;
  int _restoredPendingPositionMs = 0;

  /// Tracks temporarily blocked while a 06A native ban is coordinating.
  final Set<String> _blockedTrackIds = <String>{};

  /// Tokens cancelled/revoked during ban or stop; stale control events for
  /// these tokens are dropped while durable facts remain accepted.
  final Set<String> _revokedTokens = <String>{};

  /// Control event sequence barrier updated on ban stops to drop stale pre-ban
  /// control events.
  int _controlEventBarrierSeq = 0;

  /// Load sequences that have already advanced via gapless handoff or track end
  /// to guarantee single atomic advance (never double-advance).
  final Set<int> _advancedFromSeqs = <int>{};

  /// Per-position circuit breaker set for consecutive auto-skip failures.
  final Set<int> _failedPositionsInSweep = <int>{};

  /// Buffered `tokenClosed` facts waiting on out-of-order `renderConfirmed` or
  /// `completion80Reached` settlement before receipt reclamation.
  final Map<String, PlaybackFactEvent> _pendingTokenClosed =
      <String, PlaybackFactEvent>{};

  bool _resumeToPosition = false;
  Timer? _banBannerTimer;
  bool _lastNotifiedPlaying = false;
  bool _disposed = false;

  /// Broadcast stream of immutable [PlaybackUiState] snapshots.
  Stream<PlaybackUiState> get stateStream => _stateController.stream;

  /// Latest immutable [PlaybackUiState] snapshot.
  PlaybackUiState get currentState => _state;

  /// Alias for [currentState].
  PlaybackUiState get state => _state;

  /// Whether audio is currently playing (used to throttle scanner / hash queue).
  bool get isPlaying => _state.isPlaying;

  /// Currently allocated active `loadSeq`, if any.
  int? get activeLoadSeq => _activeSlot?.loadSeq;

  /// Currently allocated active `playbackToken`, if any.
  String? get activePlaybackToken => _activeSlot?.token;

  /// Currently allocated queued gapless `playbackToken`, if any.
  String? get queuedPlaybackToken => _queuedSlot?.token;

  // ---------------------------------------------------------------------------
  // Lifecycle & Session Restoration (§6, M2.3)
  // ---------------------------------------------------------------------------

  /// Restores persisted `playback_state` + `playback_context_items` on cold
  /// start:
  /// - Respects `resume_to_position` (default 0 ms).
  /// - ALWAYS starts paused (or stopped if no valid active track).
  /// - Restores `hasBanSkipAnchor` (06A C) without restoring the ephemeral
  ///   5-second banner (06A A).
  /// - Cleans up stale receipts from terminated previous sessions.
  Future<PlaybackUiState> restoreLastSession() {
    return _commandQueue.enqueue<PlaybackUiState>(_restoreLastSessionInternal);
  }

  Future<PlaybackUiState> _restoreLastSessionInternal() async {
    if (_disposed) return _state;

    final maxSeqRow = await _db.selectSingleOrNullMap(
      'SELECT MAX(load_seq) AS max_seq FROM playback_receipts;',
    );
    final persistedMaxSeq = (maxSeqRow?['max_seq'] as int?) ?? 0;
    if (persistedMaxSeq > _loadSeq) {
      _loadSeq = persistedMaxSeq;
    }

    final hostSnapshot = await _gateway.getPlaybackSnapshot();

    // Clean up orphaned receipts from previous terminated process sessions (§6 step 4).
    if (hostSnapshot.activeToken == null && hostSnapshot.queuedToken == null) {
      await _db.runWriteTransaction<void>(
        (tx) async {
          final deleted = await tx.update('DELETE FROM playback_receipts;');
          if (deleted > 0) {
            tx.markTableChanged('playback_receipts');
          }
        },
        fullSync: false,
      );
    }

    _resumeToPosition = await _db.getResumeToPosition();
    await _gateway.setResumeCheckpointConfig(enabled: _resumeToPosition);

    final stateMap = await _db.selectSingleOrNullMap(
      'SELECT * FROM playback_state WHERE singleton_id = 1;',
    );
    final ctxRows = await _db.selectMaps(
      'SELECT position, track_id, shuffle_order '
      'FROM playback_context_items '
      'ORDER BY position ASC;',
    );

    final contextItems = await _hydrateContextRows(ctxRows);

    _activeSlot = null;
    _queuedSlot = null;
    _restoredPendingPosition = null;
    _restoredPendingPositionMs = 0;
    _failedPositionsInSweep.clear();
    _cancelBanBannerTimer();

    if (stateMap == null) {
      _emitState(
        PlaybackUiState(
          contextItems: contextItems,
          route: hostSnapshot.route,
        ),
      );
      return _state;
    }

    final row = PlaybackStateRow.fromMap(stateMap);
    final playMode = PlayMode.fromDbValue(row.playMode);
    final sourceKind = ContextSourceKind.fromDbValue(row.contextSourceKind);

    // 06A (C) cold-start restoration: current_track_id IS NULL && current_position != null.
    if (row.hasBanSkipAnchor) {
      final hasAnchorInContext = contextItems.any(
        (e) => e.position == row.currentPosition,
      );
      if (hasAnchorInContext && contextItems.isNotEmpty) {
        _emitState(
          PlaybackUiState(
            currentTrack: null,
            currentPosition: row.currentPosition,
            playMode: playMode,
            playbackState: PlaybackStateCode.stopped,
            positionMs: 0,
            durationMs: 0,
            contextSourceKind: sourceKind,
            contextSourceId: row.contextSourceId,
            contextTitle: row.contextTitle,
            contextSubtitle: row.contextSubtitle,
            contextItems: contextItems,
            route: hostSnapshot.route,
            banContinueBanner: null,
            hasBanSkipAnchor: true,
          ),
        );
        return _state;
      }

      // Context no longer contains the anchor -> clear stale anchor cleanly.
      await _persistPlaybackCursor(
        currentTrackId: null,
        currentPosition: null,
        positionMs: 0,
      );
      _emitState(
        PlaybackUiState(
          playMode: playMode,
          playbackState: PlaybackStateCode.idle,
          contextSourceKind: sourceKind,
          contextSourceId: row.contextSourceId,
          contextTitle: row.contextTitle,
          contextSubtitle: row.contextSubtitle,
          contextItems: contextItems,
          route: hostSnapshot.route,
          hasBanSkipAnchor: false,
        ),
      );
      return _state;
    }

    // Standard cold-start track restore: ALWAYS paused, 0 ms unless resume_to_position=true.
    if (row.currentTrackId != null && row.currentPosition != null) {
      final entry = _findContextEntryByPosition(
        contextItems,
        row.currentPosition!,
      );
      if (entry != null &&
          entry.trackId == row.currentTrackId &&
          entry.isPlayable &&
          entry.track != null) {
        final durationMs = entry.track!.track.durationMs;
        final initialMs = _resumeToPosition
            ? (durationMs > 0
                ? row.positionMs.clamp(0, durationMs)
                : math.max(0, row.positionMs))
            : 0;

        _restoredPendingPosition = entry.position;
        _restoredPendingPositionMs = initialMs;

        _emitState(
          PlaybackUiState(
            currentTrack: entry.track,
            currentPosition: entry.position,
            playMode: playMode,
            playbackState: PlaybackStateCode.paused,
            positionMs: initialMs,
            durationMs: durationMs,
            contextSourceKind: sourceKind,
            contextSourceId: row.contextSourceId,
            contextTitle: row.contextTitle,
            contextSubtitle: row.contextSubtitle,
            contextItems: contextItems,
            route: hostSnapshot.route,
            hasBanSkipAnchor: false,
          ),
        );
        await _syncNowPlayingMeta();
        return _state;
      }

      // Saved track is gone or unplayable: stay stopped without auto-starting.
      await _persistPlaybackCursor(
        currentTrackId: null,
        currentPosition: null,
        positionMs: 0,
      );
    }

    _emitState(
      PlaybackUiState(
        playMode: playMode,
        playbackState: PlaybackStateCode.idle,
        contextSourceKind: sourceKind,
        contextSourceId: row.contextSourceId,
        contextTitle: row.contextTitle,
        contextSubtitle: row.contextSubtitle,
        contextItems: contextItems,
        route: hostSnapshot.route,
        hasBanSkipAnchor: false,
      ),
    );
    return _state;
  }

  // ---------------------------------------------------------------------------
  // Context Start & Playback Controls (§6)
  // ---------------------------------------------------------------------------

  /// Atomically replaces `playback_state` + `playback_context_items` with the
  /// frozen track list (supporting duplicate `track_id`s at distinct positions),
  /// generates Fisher-Yates `shuffle_order` with `startIndex` at slot 0, and
  /// starts loading/playing from `startIndex` (auto-skipping unplayable items
  /// with circuit breaker).
  Future<bool> playFromContext({
    required ContextSourceKind sourceKind,
    String? sourceId,
    required String title,
    String? subtitle,
    required List<String> trackIds,
    int startIndex = 0,
    PlayMode? playModeOverride,
    bool autoPlay = true,
  }) {
    return _commandQueue.enqueue<bool>(() async {
      if (_disposed || trackIds.isEmpty) {
        return false;
      }
      final clampedStart = startIndex.clamp(0, trackIds.length - 1);
      final effectiveMode = playModeOverride ?? _state.playMode;
      final shuffleOrders = _generateShuffleOrders(
        count: trackIds.length,
        anchorPosition: clampedStart,
      );

      final nowMs = _nowMs();

      // Stop any active host track & clear prefetch before replacing context.
      await _stopHostIfActive();

      // Atomic replacement of frozen context + state header in a single tx (§6).
      await _db.runWriteTransaction<void>(
        (tx) async {
          await tx.update('DELETE FROM playback_context_items;');
          for (var pos = 0; pos < trackIds.length; pos++) {
            await tx.insert(
              'INSERT INTO playback_context_items(position, track_id, shuffle_order) '
              'VALUES (?, ?, ?);',
              <Object?>[pos, trackIds[pos], shuffleOrders[pos]],
            );
          }
          await tx.execute(
            '''
INSERT INTO playback_state(
  singleton_id,
  current_track_id,
  current_position,
  play_mode,
  position_ms,
  context_source_kind,
  context_source_id,
  context_title,
  context_subtitle,
  updated_at_ms
) VALUES (1, NULL, NULL, ?, 0, ?, ?, ?, ?, ?)
ON CONFLICT(singleton_id) DO UPDATE SET
  current_track_id = NULL,
  current_position = NULL,
  play_mode = excluded.play_mode,
  position_ms = 0,
  context_source_kind = excluded.context_source_kind,
  context_source_id = excluded.context_source_id,
  context_title = excluded.context_title,
  context_subtitle = excluded.context_subtitle,
  updated_at_ms = excluded.updated_at_ms;''',
            <Object?>[
              effectiveMode.dbValue,
              sourceKind.dbValue,
              sourceId,
              title,
              subtitle,
              nowMs,
            ],
          );
          tx.markTablesChanged(
            const <String>['playback_context_items', 'playback_state'],
          );
        },
        fullSync: true,
      );

      final ctxRows = <Map<String, Object?>>[
        for (var pos = 0; pos < trackIds.length; pos++)
          <String, Object?>{
            'position': pos,
            'track_id': trackIds[pos],
            'shuffle_order': shuffleOrders[pos],
          },
      ];
      final hydratedItems = await _hydrateContextRows(ctxRows);

      _cancelBanBannerTimer();
      _restoredPendingPosition = null;
      _restoredPendingPositionMs = 0;
      _failedPositionsInSweep.clear();

      _emitState(
        _state.copyWith(
          currentTrack: null,
          currentPosition: null,
          playMode: effectiveMode,
          playbackState: PlaybackStateCode.loading,
          positionMs: 0,
          durationMs: 0,
          contextSourceKind: sourceKind,
          contextSourceId: sourceId,
          contextTitle: title,
          contextSubtitle: subtitle,
          contextItems: hydratedItems,
          mismatchWarning: null,
          banContinueBanner: null,
          hasBanSkipAnchor: false,
          lastError: null,
          isLoading: true,
        ),
      );

      return _startPlaybackAtPositionWithFallback(
        startPosition: clampedStart,
        autoPlay: autoPlay,
        initialPositionMs: 0,
      );
    });
  }

  /// Resumes playback of the active/restored track, or continues from the 06A
  /// ban skip anchor if present.
  Future<void> play() {
    return _commandQueue.enqueue<void>(_playInternal);
  }

  Future<void> _playInternal() async {
    if (_disposed) return;

    // 06A (A+C): Play command while stopped on a ban skip anchor continues from anchor.
    if (_state.hasBanSkipAnchor && _state.currentTrack == null) {
      await _continueFromBanAnchorInternal();
      return;
    }

    // Cold-start restored paused track: verify playability & load fresh token now.
    if (_activeSlot == null && _restoredPendingPosition != null) {
      final pos = _restoredPendingPosition!;
      final resumeMs = _restoredPendingPositionMs;
      _restoredPendingPosition = null;
      _restoredPendingPositionMs = 0;
      await _startPlaybackAtPositionWithFallback(
        startPosition: pos,
        autoPlay: true,
        initialPositionMs: resumeMs,
      );
      return;
    }

    final active = _activeSlot;
    if (active == null) {
      return;
    }

    if (_blockedTrackIds.contains(active.trackId)) {
      return;
    }

    // Re-verify playability before resuming (§6).
    final fresh = await _loadFreshTrackWithFile(active.trackId);
    if (!isTrackWithFilePlayable(fresh)) {
      await _handleUnplayableActiveAndAdvance(
        failedPosition: active.position,
        trackId: active.trackId,
        code: PlatformErrorCode.notFound,
        message: 'Track is no longer playable.',
      );
      return;
    }

    final snap = await _gateway.play(requestId: _newRequestId());
    _applyHostSnapshotState(snap);
    await _syncNowPlayingMeta();
  }

  /// Pauses playback and saves position checkpoint if enabled.
  Future<void> pause() {
    return _commandQueue.enqueue<void>(_pauseInternal);
  }

  Future<void> _pauseInternal() async {
    if (_disposed) return;
    if (_activeSlot == null) {
      if (_state.playbackState == PlaybackStateCode.playing) {
        _emitState(_state.copyWith(playbackState: PlaybackStateCode.paused));
      }
      return;
    }
    final snap = await _gateway.pause(requestId: _newRequestId());
    _applyHostSnapshotState(snap);
    if (_resumeToPosition && _activeSlot != null) {
      await _persistPlaybackCursor(
        currentTrackId: _activeSlot!.trackId,
        currentPosition: _activeSlot!.position,
        positionMs: snap.positionMs,
      );
    }
    await _syncNowPlayingMeta();
  }

  /// Toggles between playing and paused (or continues from 06A ban anchor).
  Future<void> togglePlayPause() {
    return _commandQueue.enqueue<void>(() async {
      if (_state.isPlaying) {
        await _pauseInternal();
      } else {
        await _playInternal();
      }
    });
  }

  /// Seeks the active or cold-start-restored track to [positionMs].
  Future<void> seek(int positionMs) {
    return _commandQueue.enqueue<void>(() => _seekInternal(positionMs));
  }

  Future<void> _seekInternal(int positionMs) async {
    if (_disposed) return;
    final clampedMs = _state.durationMs > 0
        ? positionMs.clamp(0, _state.durationMs)
        : math.max(0, positionMs);

    // If paused from cold-start before host load, update pending seek offset.
    if (_activeSlot == null && _restoredPendingPosition != null) {
      _restoredPendingPositionMs = clampedMs;
      _emitState(_state.copyWith(positionMs: clampedMs));
      if (_resumeToPosition && _state.currentTrack != null) {
        await _persistPlaybackCursor(
          currentTrackId: _state.currentTrack!.track.trackId,
          currentPosition: _restoredPendingPosition,
          positionMs: clampedMs,
        );
      }
      await _syncNowPlayingMeta();
      return;
    }

    final active = _activeSlot;
    if (active == null) return;

    final snap = await _gateway.seek(
      requestId: _newRequestId(),
      positionMs: clampedMs,
    );
    if (snap.activeLoadSeq == active.loadSeq) {
      _emitState(
        _state.copyWith(
          positionMs: snap.positionMs,
          durationMs: snap.durationMs > 0 ? snap.durationMs : _state.durationMs,
        ),
      );
      if (_resumeToPosition) {
        await _persistPlaybackCursor(
          currentTrackId: active.trackId,
          currentPosition: active.position,
          positionMs: snap.positionMs,
        );
      }
      await _syncNowPlayingMeta();
    }
  }

  /// Stops active playback and clears the current track cursor (preserving
  /// context items).
  Future<void> stop() {
    return _commandQueue.enqueue<void>(_stopInternal);
  }

  Future<void> _stopInternal() async {
    if (_disposed) return;
    await _stopHostIfActive();
    _restoredPendingPosition = null;
    _restoredPendingPositionMs = 0;
    _cancelBanBannerTimer();
    await _persistPlaybackCursor(
      currentTrackId: null,
      currentPosition: null,
      positionMs: 0,
    );
    _emitState(
      _state.copyWith(
        currentTrack: null,
        currentPosition: null,
        playbackState: PlaybackStateCode.stopped,
        positionMs: 0,
        durationMs: 0,
        mismatchWarning: null,
        banContinueBanner: null,
        hasBanSkipAnchor: false,
        isLoading: false,
      ),
    );
  }

  /// Advances to the next playable track in the frozen context per [PlayMode]
  /// (or continues from 06A ban anchor if stopped on one).
  Future<bool> skipNext() {
    return _commandQueue.enqueue<bool>(_skipNextInternal);
  }

  Future<bool> _skipNextInternal() async {
    if (_disposed || _state.contextItems.isEmpty) {
      return false;
    }
    if (_state.hasBanSkipAnchor && _state.currentTrack == null) {
      return _continueFromBanAnchorInternal();
    }

    final curPos = _activeSlot?.position ??
        _restoredPendingPosition ??
        _state.currentPosition;
    if (curPos == null) {
      return false;
    }

    _failedPositionsInSweep.clear();
    final autoPlay = _state.isPlaying || _activeSlot != null;
    final candidates = _buildForwardCandidatePositions(
      fromPosition: curPos,
      mode: _state.playMode,
      isManualSkip: true,
    );
    return _tryPlayFirstPlayableCandidate(
      candidates,
      autoPlay: autoPlay,
    );
  }

  /// Navigates to the previous playable track in the frozen context per
  /// [PlayMode] (if > 3 s into current track, restarts current track first).
  Future<bool> skipPrevious({bool forcePreviousTrack = false}) {
    return _commandQueue.enqueue<bool>(
      () => _skipPreviousInternal(forcePreviousTrack: forcePreviousTrack),
    );
  }

  Future<bool> _skipPreviousInternal({
    bool forcePreviousTrack = false,
  }) async {
    if (_disposed || _state.contextItems.isEmpty) {
      return false;
    }

    final curPos = _activeSlot?.position ??
        _restoredPendingPosition ??
        _state.currentPosition;
    if (curPos == null) {
      return false;
    }

    if (!forcePreviousTrack && _state.positionMs > 3000 && _activeSlot != null) {
      await _seekInternal(0);
      return true;
    }

    _failedPositionsInSweep.clear();
    final autoPlay = _state.isPlaying || _activeSlot != null;
    final candidates = _buildBackwardCandidatePositions(
      fromPosition: curPos,
      mode: _state.playMode,
    );
    if (candidates.isEmpty) {
      if (_activeSlot != null) {
        await _seekInternal(0);
        return true;
      }
      return false;
    }
    return _tryPlayFirstPlayableCandidate(
      candidates,
      autoPlay: autoPlay,
    );
  }

  /// Jumps directly to [position] inside the existing frozen context without
  /// rebuilding the context.
  Future<bool> jumpToPosition(int position, {bool autoPlay = true}) {
    return _commandQueue.enqueue<bool>(() async {
      if (_disposed || _state.contextItems.isEmpty) {
        return false;
      }
      final entry = _findContextEntryByPosition(_state.contextItems, position);
      if (entry == null) {
        return false;
      }
      _cancelBanBannerTimer();
      _restoredPendingPosition = null;
      _restoredPendingPositionMs = 0;
      _failedPositionsInSweep.clear();

      // When switching position in shuffle mode, keep existing persisted
      // shuffle_order intact (only new context start re-shuffles).
      return _startPlaybackAtPositionWithFallback(
        startPosition: position,
        autoPlay: autoPlay,
        initialPositionMs: 0,
      );
    });
  }

  /// Updates [PlayMode], persists to `playback_state`, regenerates Fisher-Yates
  /// `shuffle_order` with current position at slot 0 when entering shuffle, and
  /// re-evaluates gapless prefetch.
  Future<void> setPlayMode(PlayMode mode) {
    return _commandQueue.enqueue<void>(() => _setPlayModeInternal(mode));
  }

  Future<void> _setPlayModeInternal(PlayMode mode) async {
    if (_disposed) return;
    final nowMs = _nowMs();
    List<PlaybackContextEntry> updatedItems = _state.contextItems;

    if (mode == PlayMode.shuffle && updatedItems.isNotEmpty) {
      final anchorPos = _activeSlot?.position ??
          _restoredPendingPosition ??
          _state.currentPosition ??
          updatedItems.first.position;
      final anchorIdx = updatedItems.indexWhere((e) => e.position == anchorPos);
      final safeIdx = anchorIdx >= 0 ? anchorIdx : 0;
      final orders = _generateShuffleOrders(
        count: updatedItems.length,
        anchorPosition: safeIdx,
      );

      await _db.runWriteTransaction<void>(
        (tx) async {
          for (var i = 0; i < updatedItems.length; i++) {
            await tx.update(
              'UPDATE playback_context_items SET shuffle_order = ? '
              'WHERE position = ?;',
              <Object?>[orders[i], updatedItems[i].position],
            );
          }
          await tx.execute(
            '''
INSERT INTO playback_state(singleton_id, play_mode, position_ms, updated_at_ms)
VALUES (1, ?, ?, ?)
ON CONFLICT(singleton_id) DO UPDATE SET
  play_mode = excluded.play_mode,
  updated_at_ms = excluded.updated_at_ms;''',
            <Object?>[mode.dbValue, _state.positionMs, nowMs],
          );
          tx.markTablesChanged(
            const <String>['playback_context_items', 'playback_state'],
          );
        },
        fullSync: true,
      );

      updatedItems = <PlaybackContextEntry>[
        for (var i = 0; i < updatedItems.length; i++)
          updatedItems[i].copyWith(shuffleOrder: orders[i]),
      ];
    } else {
      await _db.runWriteTransaction<void>(
        (tx) async {
          await tx.execute(
            '''
INSERT INTO playback_state(singleton_id, play_mode, position_ms, updated_at_ms)
VALUES (1, ?, ?, ?)
ON CONFLICT(singleton_id) DO UPDATE SET
  play_mode = excluded.play_mode,
  updated_at_ms = excluded.updated_at_ms;''',
            <Object?>[mode.dbValue, _state.positionMs, nowMs],
          );
          tx.markTableChanged('playback_state');
        },
        fullSync: true,
      );
    }

    _emitState(
      _state.copyWith(
        playMode: mode,
        contextItems: updatedItems,
      ),
    );

    if (_activeSlot != null) {
      await _replanGaplessNext();
      await _syncNowPlayingMeta();
    }
  }

  /// Cycles through `sequential -> repeatAll -> repeatOne -> shuffle -> sequential`.
  Future<PlayMode> cyclePlayMode() {
    return _commandQueue.enqueue<PlayMode>(() async {
      final PlayMode next;
      switch (_state.playMode) {
        case PlayMode.sequential:
          next = PlayMode.repeatAll;
        case PlayMode.repeatAll:
          next = PlayMode.repeatOne;
        case PlayMode.repeatOne:
          next = PlayMode.shuffle;
        case PlayMode.shuffle:
          next = PlayMode.sequential;
      }
      await _setPlayModeInternal(next);
      return next;
    });
  }

  /// Updates the `resume_to_position` preference and pushes checkpoint config to
  /// the playback host.
  Future<void> setResumeToPositionEnabled(bool enabled) {
    return _commandQueue.enqueue<void>(() async {
      _resumeToPosition = enabled;
      await _db.setResumeToPosition(enabled);
      await _gateway.setResumeCheckpointConfig(enabled: enabled);
    });
  }

  /// Opens the native system output route picker (AirPlay / Bluetooth / DAC).
  Future<void> presentSystemOutputPicker() {
    return _gateway.presentSystemOutputPicker();
  }

  /// Reconciles UI state with the host snapshot (e.g. on foreground resume).
  Future<void> syncFromHostSnapshot() {
    return _commandQueue.enqueue<void>(() async {
      if (_disposed) return;
      final snap = await _gateway.getPlaybackSnapshot();
      _applyHostSnapshotState(snap);
    });
  }

  // ---------------------------------------------------------------------------
  // 06A (A+C) Native Album Ban Coordinator (§6)
  // ---------------------------------------------------------------------------

  @override
  Future<T> coordinateNativeBan<T>(
    Set<String> affectedTrackIds,
    Future<T> Function(
      FideluneWriteTx tx,
      int? confirmedAnchorPos,
      bool activeAffected,
    ) dbCommit,
  ) {
    return _commandQueue.enqueue<T>(() async {
      if (affectedTrackIds.isEmpty) {
        return _db.runWriteTransaction<T>(
          (tx) => dbCommit(tx, null, false),
          fullSync: true,
        );
      }

      // Step 1: Temporarily block affected trackIds from any new load/prefetch.
      _blockedTrackIds.addAll(affectedTrackIds);

      var prefetchCleared = false;
      var activeAffected = false;
      int? confirmedAnchorPos;
      var committed = false;

      try {
        // Step 2 (OUTSIDE DB tx): Cancel affected gapless prefetch first with
        // expectedToken so we never disturb an unrelated active track or newer
        // prefetch.
        final queued = _queuedSlot;
        if (queued != null && affectedTrackIds.contains(queued.trackId)) {
          final clearSnap = await _gateway.clearGaplessNext(
            requestId: _newRequestId(),
            expectedToken: queued.token,
          );

          if (clearSnap.activeToken == queued.token) {
            // Host already transitioned gaplessly onto the affected track!
            _activeSlot = queued;
            _queuedSlot = null;
            _advancedFromSeqs.add(queued.loadSeq);
            activeAffected = true;
            confirmedAnchorPos = queued.position;
          } else {
            // Prefetch cancelled cleanly before audio render!
            _revokedTokens.add(queued.token);
            _queuedSlot = null;
            prefetchCleared = true;
          }
        }

        // Inspect authoritative host snapshot (outside DB tx).
        var hostSnap = await _gateway.getPlaybackSnapshot();

        // Also cancel any host-side queued track belonging to affectedTrackIds
        // that wasn't tracked locally.
        if (hostSnap.queuedToken != null &&
            hostSnap.queuedTrackId != null &&
            affectedTrackIds.contains(hostSnap.queuedTrackId)) {
          final qToken = hostSnap.queuedToken!;
          hostSnap = await _gateway.clearGaplessNext(
            requestId: _newRequestId(),
            expectedToken: qToken,
          );
          if (hostSnap.activeToken != qToken) {
            _revokedTokens.add(qToken);
            prefetchCleared = true;
          }
        }

        // Determine if active playback (on host OR restored-paused in memory)
        // is affected.
        final hostActiveAffected = hostSnap.activeTrackId != null &&
            affectedTrackIds.contains(hostSnap.activeTrackId);
        final localActiveAffected = _activeSlot != null &&
            affectedTrackIds.contains(_activeSlot!.trackId);
        final restoredAffected = _activeSlot == null &&
            _restoredPendingPosition != null &&
            _state.currentTrack != null &&
            affectedTrackIds.contains(_state.currentTrack!.track.trackId);

        if (hostActiveAffected || localActiveAffected || restoredAffected) {
          activeAffected = true;
          confirmedAnchorPos ??= _resolveConfirmedAnchorPosition(hostSnap);
        }

        // If host currently holds an affected active track, stop it with strict
        // expectedSeq + expectedToken verification before committing DB (§6 step 2).
        if (hostActiveAffected) {
          var stopAttempts = 0;
          while (stopAttempts < 2) {
            stopAttempts++;
            final expectedSeq = hostSnap.activeLoadSeq;
            final expectedToken = hostSnap.activeToken;
            final stopSnap = await _gateway.stop(
              requestId: _newRequestId(),
              expectedSeq: expectedSeq,
              expectedToken: expectedToken,
            );
            _controlEventBarrierSeq = math.max(
              _controlEventBarrierSeq,
              stopSnap.eventSeq,
            );
            if (expectedToken != null) {
              _revokedTokens.add(expectedToken);
            }

            // Verify host actually stopped the affected target.
            final stillAffected = stopSnap.activeTrackId != null &&
                affectedTrackIds.contains(stopSnap.activeTrackId);
            if (!stillAffected) {
              hostSnap = stopSnap;
              break;
            }
            hostSnap = await _gateway.getPlaybackSnapshot();
            confirmedAnchorPos = _resolveConfirmedAnchorPosition(hostSnap);
          }

          if (hostSnap.activeTrackId != null &&
              affectedTrackIds.contains(hostSnap.activeTrackId)) {
            throw StateError(
              'Unable to confirm stop of affected active track '
              '"${hostSnap.activeTrackId}" on playback host; aborting native ban.',
            );
          }

          if (_queuedSlot != null) {
            _revokedTokens.add(_queuedSlot!.token);
            _queuedSlot = null;
          }
        }

        // Step 3 (INSIDE single FULL-sync DB write tx): Verify DB cursor &
        // execute caller's atomic ban commit.
        var effectiveActiveAffected = activeAffected;
        int? effectiveAnchorPos = confirmedAnchorPos;

        final result = await _db.runWriteTransaction<T>(
          (tx) async {
            if (!effectiveActiveAffected) {
              final stateRows = await tx.select(
                'SELECT current_track_id, current_position '
                'FROM playback_state WHERE singleton_id = 1;',
              );
              if (stateRows.isNotEmpty) {
                final dbTrackId = stateRows.first['current_track_id'] as String?;
                final dbPos = stateRows.first['current_position'] as int?;
                if (dbTrackId != null && affectedTrackIds.contains(dbTrackId)) {
                  effectiveActiveAffected = true;
                  effectiveAnchorPos = dbPos;
                }
              }
            }
            return dbCommit(tx, effectiveAnchorPos, effectiveActiveAffected);
          },
          fullSync: true,
        );

        committed = true;

        // Step 4 (AFTER DB commit): Reconcile UI state, 06A (A+C), and prefetch.
        final refreshedItems = _markAffectedContextItemsUnplayable(
          _state.contextItems,
          affectedTrackIds,
        );

        if (effectiveActiveAffected) {
          _activeSlot = null;
          _queuedSlot = null;
          _restoredPendingPosition = null;
          _restoredPendingPositionMs = 0;

          final anchorPos = effectiveAnchorPos;
          final hasValidAnchor = anchorPos != null &&
              refreshedItems.any((e) => e.position == anchorPos);

          ContinuePlayingBannerState? banner;
          if (hasValidAnchor) {
            banner = _startBanContinueBanner(
              anchorPosition: anchorPos,
              reason: NativeAlbumBanReason.removeAlbum,
            );
          } else {
            _cancelBanBannerTimer();
          }

          _emitState(
            _state.copyWith(
              currentTrack: null,
              currentPosition: hasValidAnchor ? anchorPos : null,
              playbackState: PlaybackStateCode.stopped,
              positionMs: 0,
              durationMs: 0,
              contextItems: refreshedItems,
              mismatchWarning: null,
              banContinueBanner: banner,
              hasBanSkipAnchor: hasValidAnchor,
              isLoading: false,
            ),
          );
        } else {
          // Prefetch-only or unaffected: NEVER interrupt active track and NEVER
          // trigger 06A banner or ban skip anchor (§6).
          _emitState(_state.copyWith(contextItems: refreshedItems));
          if (prefetchCleared && _activeSlot != null) {
            await _replanGaplessNext();
          }
        }

        return result;
      } finally {
        _blockedTrackIds.removeAll(affectedTrackIds);
        // Step 5: If commit rolled back after clearing prefetch on an unaffected
        // active track, re-plan prefetch cleanly without auto-resuming stopped
        // targets.
        if (!committed && prefetchCleared && _activeSlot != null) {
          unawaited(_replanGaplessNext());
        }
      }
    });
  }

  /// 06A (A+C) explicit user action: continues playback from the saved ban skip
  /// anchor per persisted [PlayMode], checking each position at most once.
  ///
  /// Ignores stale clicks if context was replaced, an active track already
  /// exists, or the anchor was cleared.
  Future<bool> continueFromBanAnchor() {
    return _commandQueue.enqueue<bool>(_continueFromBanAnchorInternal);
  }

  Future<bool> _continueFromBanAnchorInternal() async {
    if (_disposed) return false;
    if (!_state.hasBanSkipAnchor ||
        _state.currentTrack != null ||
        _state.currentPosition == null ||
        _state.contextItems.isEmpty) {
      return false;
    }

    // Re-verify persisted DB state to guard against stale UI clicks (§6 06A).
    final stateRowMap = await _db.selectSingleOrNullMap(
      'SELECT current_track_id, current_position, play_mode '
      'FROM playback_state WHERE singleton_id = 1;',
    );
    if (stateRowMap == null) {
      return false;
    }
    final dbState = PlaybackStateRow.fromMap(stateRowMap);
    if (!dbState.hasBanSkipAnchor ||
        dbState.currentPosition != _state.currentPosition) {
      return false;
    }

    final anchorPos = dbState.currentPosition!;
    final savedMode = PlayMode.fromDbValue(dbState.playMode);

    _cancelBanBannerTimer();
    _emitState(_state.copyWith(banContinueBanner: null));
    _failedPositionsInSweep.clear();

    // Build candidate positions strictly after anchor per saved PlayMode
    // (each position checked at most once per §6 step 4).
    final candidates = _buildContinueFromBanAnchorCandidates(
      anchorPosition: anchorPos,
      mode: savedMode,
    );

    final started = await _tryPlayFirstPlayableCandidate(
      candidates,
      autoPlay: true,
    );

    if (!started) {
      // No playable item remains in the saved scope: stay stopped.
      _emitState(
        _state.copyWith(
          playbackState: PlaybackStateCode.stopped,
          banContinueBanner: null,
          isLoading: false,
        ),
      );
      return false;
    }

    return true;
  }

  /// Dismisses the ephemeral 5-second 06A (A) toast without clearing 06A (C)
  /// `hasBanSkipAnchor` or changing playback state.
  Future<void> dismissBanContinueBanner() {
    return _commandQueue.enqueue<void>(() async {
      _cancelBanBannerTimer();
      if (_state.banContinueBanner != null) {
        _emitState(_state.copyWith(banContinueBanner: null));
      }
    });
  }

  // ---------------------------------------------------------------------------
  // Play History Boundary Clear & Selective Delete (§6 step 3, M2.3)
  // ---------------------------------------------------------------------------

  /// Clears `play_history` across a host serial barrier:
  /// - Establishes boundary via `getPlaybackSnapshot()` and drains already
  ///   emitted facts.
  /// - Marks any rendered-but-not-yet-recorded receipts `suppress_history = 1`
  ///   so their stats (`play_count`, `has_ever_played`) still settle without
  ///   re-inserting into cleared history.
  /// - Leaves unrendered gapless prefetch receipts unaffected.
  /// - NEVER resets `tracks.has_ever_played` or modifies the active playback
  ///   context.
  Future<int> clearHistoryWithBoundary() {
    return _commandQueue.enqueue<int>(() async {
      if (_disposed) return 0;

      // 1. Establish serial boundary with host.
      final snap = await _gateway.getPlaybackSnapshot();

      // 2. Drain any facts already received prior to the boundary.
      await _factQueue.waitUntilIdle();

      // Determine tokens that are NOT yet rendered (prefetch or unrendered
      // active) so we do NOT suppress their future history entries.
      final unrenderedExemptTokens = <String>{};
      if (snap.queuedToken != null && snap.queuedToken!.isNotEmpty) {
        unrenderedExemptTokens.add(snap.queuedToken!);
      }
      if (snap.activeToken != null &&
          snap.activeToken!.isNotEmpty &&
          !snap.renderConfirmedForActive) {
        unrenderedExemptTokens.add(snap.activeToken!);
      }

      return _db.runWriteTransaction<int>(
        (tx) async {
          // Mark all unrecorded receipts from before the boundary (including an
          // already-rendered active track whose fact is still in flight) with
          // suppress_history = 1.
          if (unrenderedExemptTokens.isEmpty) {
            final marked = await tx.update(
              'UPDATE playback_receipts SET suppress_history = 1 '
              'WHERE rendered = 0 AND suppress_history = 0;',
            );
            if (marked > 0) {
              tx.markTableChanged('playback_receipts');
            }
          } else {
            final exemptList = unrenderedExemptTokens.toList(growable: false);
            final placeholders =
                List<String>.filled(exemptList.length, '?').join(', ');
            final marked = await tx.update(
              'UPDATE playback_receipts SET suppress_history = 1 '
              'WHERE rendered = 0 AND suppress_history = 0 '
              'AND token NOT IN ($placeholders);',
              exemptList,
            );
            if (marked > 0) {
              tx.markTableChanged('playback_receipts');
            }
          }

          final deleted = await tx.update('DELETE FROM play_history;');
          if (deleted > 0) {
            tx.markTableChanged('play_history');
          }
          return deleted;
        },
        fullSync: true,
      );
    });
  }

  /// Deletes specific `play_history` rows without touching `has_ever_played`,
  /// active playback context, or in-flight receipts (§6 step 3).
  Future<int> deleteHistoryEntries(Iterable<int> historyIds) {
    final ids = historyIds.toSet().toList(growable: false);
    if (ids.isEmpty) return Future<int>.value(0);
    return _commandQueue.enqueue<int>(() async {
      final placeholders = List<String>.filled(ids.length, '?').join(', ');
      return _db.runWriteTransaction<int>(
        (tx) async {
          final deleted = await tx.update(
            'DELETE FROM play_history WHERE history_id IN ($placeholders);',
            ids,
          );
          if (deleted > 0) {
            tx.markTableChanged('play_history');
          }
          return deleted;
        },
        fullSync: true,
      );
    });
  }

  /// Waits for all queued commands and durable fact settlements to complete.
  Future<void> drainQueues() async {
    await _commandQueue.waitUntilIdle();
    await _factQueue.waitUntilIdle();
  }

  /// Releases subscriptions, timers, and streams cleanly.
  Future<void> dispose() async {
    if (_disposed) return;
    _disposed = true;
    _cancelBanBannerTimer();
    await _controlSubscription?.cancel();
    await _factSubscription?.cancel();
    _controlSubscription = null;
    _factSubscription = null;
    await _commandQueue.waitUntilIdle();
    await _factQueue.waitUntilIdle();
    await _stateController.close();
  }

  // ---------------------------------------------------------------------------
  // Control Event Handling (STRICT loadSeq gating per §1 & §6)
  // ---------------------------------------------------------------------------

  Future<void> _handleControlEvent(PlaybackControlEvent event) async {
    if (_disposed) return;

    // Device route changes and remote commands are controller-level events.
    if (event.eventType == PlaybackControlEventType.routeChanged) {
      if (event.route != null) {
        _emitState(_state.copyWith(route: event.route!));
      }
      return;
    }

    if (event.eventType == PlaybackControlEventType.remoteCommand) {
      await _handleRemoteCommand(event);
      return;
    }

    // Drop revoked-token or pre-barrier stale control events (§6 step 5).
    if (event.token != null && _revokedTokens.contains(event.token)) {
      return;
    }
    if (event.eventSeq <= _controlEventBarrierSeq &&
        event.eventType != PlaybackControlEventType.outputMismatchProtected) {
      return;
    }

    switch (event.eventType) {
      case PlaybackControlEventType.uiPositionTick:
        final active = _activeSlot;
        if (active == null ||
            event.loadSeq != active.loadSeq ||
            (event.token != null && event.token != active.token)) {
          return;
        }
        _emitState(
          _state.copyWith(
            positionMs: event.positionMs ?? _state.positionMs,
            durationMs:
                (event.durationMs != null && event.durationMs! > 0)
                    ? event.durationMs!
                    : _state.durationMs,
          ),
        );

      case PlaybackControlEventType.progressCheckpoint:
        final active = _activeSlot;
        if (active == null ||
            event.loadSeq != active.loadSeq ||
            (event.token != null && event.token != active.token)) {
          return;
        }
        final posMs = event.positionMs ?? _state.positionMs;
        _emitState(
          _state.copyWith(
            positionMs: posMs,
            durationMs:
                (event.durationMs != null && event.durationMs! > 0)
                    ? event.durationMs!
                    : _state.durationMs,
          ),
        );
        if (_resumeToPosition) {
          await _persistPlaybackCursor(
            currentTrackId: active.trackId,
            currentPosition: active.position,
            positionMs: posMs,
          );
        }

      case PlaybackControlEventType.gaplessTransitioned:
        final active = _activeSlot;
        final queued = _queuedSlot;
        if (active == null || queued == null) {
          return;
        }
        if (event.fromSeq != active.loadSeq ||
            event.toSeq != queued.loadSeq ||
            (event.toToken != null && event.toToken != queued.token)) {
          return;
        }
        // Single atomic advance guard (§6).
        if (!_advancedFromSeqs.add(active.loadSeq)) {
          return;
        }

        // Safety check against concurrent ban block.
        if (_blockedTrackIds.contains(queued.trackId)) {
          await _gateway.stop(
            requestId: _newRequestId(),
            expectedSeq: queued.loadSeq,
            expectedToken: queued.token,
          );
          _activeSlot = null;
          _queuedSlot = null;
          return;
        }

        _activeSlot = queued;
        _queuedSlot = null;
        _failedPositionsInSweep.clear();

        final posMs = event.positionMs ?? 0;
        final durMs = (event.durationMs != null && event.durationMs! > 0)
            ? event.durationMs!
            : queued.track.track.durationMs;

        await _persistPlaybackCursor(
          currentTrackId: queued.trackId,
          currentPosition: queued.position,
          positionMs: posMs,
        );

        _emitState(
          _state.copyWith(
            currentTrack: queued.track,
            currentPosition: queued.position,
            playbackState: event.state ?? PlaybackStateCode.playing,
            positionMs: posMs,
            durationMs: durMs,
            mismatchWarning: null,
            lastError: null,
            isLoading: false,
          ),
        );

        await _syncNowPlayingMeta();
        await _replanGaplessNext();

      case PlaybackControlEventType.trackEnded:
        final active = _activeSlot;
        if (active == null ||
            event.loadSeq != active.loadSeq ||
            (event.token != null && event.token != active.token)) {
          return;
        }
        // Single atomic advance guard: ignore if gapless handoff already advanced.
        if (!_advancedFromSeqs.add(active.loadSeq)) {
          return;
        }

        // If repeatOne, start a fresh loadSeq + playbackToken round for the same
        // position; otherwise advance per playMode with circuit breaker.
        final candidates = _buildForwardCandidatePositions(
          fromPosition: active.position,
          mode: _state.playMode,
          isManualSkip: false,
        );

        if (candidates.isEmpty) {
          // Sequential / shuffle reached natural end of scope.
          _activeSlot = null;
          _queuedSlot = null;
          await _persistPlaybackCursor(
            currentTrackId: active.trackId,
            currentPosition: active.position,
            positionMs: 0,
          );
          _emitState(
            _state.copyWith(
              playbackState: PlaybackStateCode.completed,
              positionMs: 0,
              isLoading: false,
            ),
          );
          await _syncNowPlayingMeta();
          return;
        }

        final started = await _tryPlayFirstPlayableCandidate(
          candidates,
          autoPlay: true,
        );
        if (!started) {
          _activeSlot = null;
          _queuedSlot = null;
          _emitState(
            _state.copyWith(
              playbackState: PlaybackStateCode.stopped,
              positionMs: 0,
              isLoading: false,
            ),
          );
        }

      case PlaybackControlEventType.playbackStateChanged:
        final active = _activeSlot;
        if (active == null ||
            event.loadSeq != active.loadSeq ||
            (event.token != null && event.token != active.token)) {
          return;
        }
        final nextState = event.state ?? _state.playbackState;
        _emitState(
          _state.copyWith(
            playbackState: nextState,
            positionMs: event.positionMs ?? _state.positionMs,
            durationMs:
                (event.durationMs != null && event.durationMs! > 0)
                    ? event.durationMs!
                    : _state.durationMs,
            isLoading: nextState == PlaybackStateCode.loading,
          ),
        );
        await _syncNowPlayingMeta();

      case PlaybackControlEventType.outputMismatchProtected:
        final active = _activeSlot;
        if (event.loadSeq != null &&
            (active == null || event.loadSeq != active.loadSeq)) {
          return;
        }
        final route = event.route ?? _state.route;
        final warning = OutputMismatchWarning(
          loadSeq: event.loadSeq,
          route: route,
          detail: event.errorDetail ??
              event.reason ??
              'USB DAC output sample-rate mismatch detected; playback paused for protection.',
          occurredAtMs: _nowMs(),
        );
        _emitState(
          _state.copyWith(
            playbackState: PlaybackStateCode.mismatchProtected,
            route: route,
            mismatchWarning: warning,
            isLoading: false,
          ),
        );
        await _syncNowPlayingMeta();

      case PlaybackControlEventType.playbackError:
        final active = _activeSlot;
        if (active == null ||
            event.loadSeq != active.loadSeq ||
            (event.token != null && event.token != active.token)) {
          return;
        }
        final code = event.errorCode ?? PlatformErrorCode.unknown;
        final msg = event.errorDetail ?? 'Playback failed (${code.name}).';
        await _handleUnplayableActiveAndAdvance(
          failedPosition: active.position,
          trackId: active.trackId,
          code: code,
          message: msg,
        );

      case PlaybackControlEventType.routeChanged:
      case PlaybackControlEventType.remoteCommand:
      case PlaybackControlEventType.unknown:
        break;
    }
  }

  Future<void> _handleRemoteCommand(PlaybackControlEvent event) async {
    final cmd = event.remoteCommand;
    if (cmd == null) return;
    switch (cmd) {
      case RemoteCommandKind.play:
        await _playInternal();
      case RemoteCommandKind.pause:
        await _pauseInternal();
      case RemoteCommandKind.togglePlayPause:
        if (_state.isPlaying) {
          await _pauseInternal();
        } else {
          await _playInternal();
        }
      case RemoteCommandKind.stop:
        await _stopInternal();
      case RemoteCommandKind.nextTrack:
        await _skipNextInternal();
      case RemoteCommandKind.previousTrack:
        await _skipPreviousInternal();
      case RemoteCommandKind.seek:
      case RemoteCommandKind.changePlaybackPosition:
        if (event.positionMs != null) {
          await _seekInternal(event.positionMs!);
        }
    }
  }

  // ---------------------------------------------------------------------------
  // Durable Fact Settlement (NEVER dropped by loadSeq; ackFact ONLY AFTER commit)
  // ---------------------------------------------------------------------------

  Future<void> _handleFactEvent(PlaybackFactEvent event) async {
    if (_disposed || _db.isClosed) return;

    switch (event.kind) {
      case PlaybackFactKind.renderConfirmed:
        await _db.confirmPlaybackRendered(
          token: event.token,
          trackId: event.trackId,
          loadSeq: event.loadSeq,
          startedAtMs: event.occurredAtMs,
        );
        // ACK strictly AFTER DB commit succeeded (§6 step 1).
        await _gateway.ackFact(
          token: event.token,
          kind: PlaybackFactKind.renderConfirmed,
        );
        await _tryFinalizePendingTokenClosed(event.token);

      case PlaybackFactKind.completion80Reached:
        await _db.confirmPlaybackCompleted80Pct(
          token: event.token,
          trackId: event.trackId,
          loadSeq: event.loadSeq,
          reachedAtMs: event.occurredAtMs,
        );
        // ACK strictly AFTER DB commit succeeded (§6 step 1).
        await _gateway.ackFact(
          token: event.token,
          kind: PlaybackFactKind.completion80Reached,
        );
        await _tryFinalizePendingTokenClosed(event.token);

      case PlaybackFactKind.tokenClosed:
        _pendingTokenClosed[event.token] = event;
        await _tryFinalizePendingTokenClosed(event.token);
    }
  }

  Future<void> _tryFinalizePendingTokenClosed(String token) async {
    final closedEvent = _pendingTokenClosed[token];
    if (closedEvent == null || _disposed || _db.isClosed) {
      return;
    }

    final receiptMap = await _db.selectSingleOrNullMap(
      'SELECT rendered, completed FROM playback_receipts WHERE token = ?;',
      <Object?>[token],
    );

    if (receiptMap == null) {
      // Unknown or already reclaimed token: never recreate receipt (§6 step 4).
      _pendingTokenClosed.remove(token);
      _revokedTokens.remove(token);
      await _gateway.ackFact(
        token: token,
        kind: PlaybackFactKind.tokenClosed,
      );
      return;
    }

    final dbRendered = ((receiptMap['rendered'] as int?) ?? 0) != 0;
    final dbCompleted = ((receiptMap['completed'] as int?) ?? 0) != 0;
    final needsRender = (closedEvent.finalRendered ?? false) && !dbRendered;
    final needsCompleted =
        (closedEvent.finalCompleted80 ?? false) && !dbCompleted;

    if (needsRender || needsCompleted) {
      // Wait for late renderConfirmed / completion80Reached fact to commit first.
      return;
    }

    // All final flags are aligned and committed -> delete receipt & ACK tokenClosed.
    await _db.deletePlaybackReceipt(token);
    _pendingTokenClosed.remove(token);
    _revokedTokens.remove(token);
    await _gateway.ackFact(
      token: token,
      kind: PlaybackFactKind.tokenClosed,
    );
  }

  // ---------------------------------------------------------------------------
  // Internal Loading, Auto-Skip Circuit Breaker & Gapless Prefetch
  // ---------------------------------------------------------------------------

  Future<bool> _startPlaybackAtPositionWithFallback({
    required int startPosition,
    required bool autoPlay,
    required int initialPositionMs,
  }) async {
    final candidates = <int>[
      startPosition,
      ..._buildForwardCandidatePositions(
        fromPosition: startPosition,
        mode: _state.playMode,
        isManualSkip: true,
      ),
    ];

    // Deduplicate while preserving order so each position is visited at most once.
    final uniqueCandidates = <int>[];
    final seen = <int>{};
    for (final pos in candidates) {
      if (seen.add(pos)) {
        uniqueCandidates.add(pos);
      }
    }

    return _tryPlayFirstPlayableCandidate(
      uniqueCandidates,
      autoPlay: autoPlay,
      firstCandidateInitialPositionMs: initialPositionMs,
    );
  }

  Future<bool> _tryPlayFirstPlayableCandidate(
    List<int> candidatePositions, {
    required bool autoPlay,
    int firstCandidateInitialPositionMs = 0,
  }) async {
    var isFirst = true;
    for (final pos in candidatePositions) {
      if (_failedPositionsInSweep.contains(pos)) {
        continue;
      }
      final entry = _findContextEntryByPosition(_state.contextItems, pos);
      if (entry == null) {
        continue;
      }

      if (_blockedTrackIds.contains(entry.trackId)) {
        _failedPositionsInSweep.add(pos);
        continue;
      }

      final freshTrack = await _loadFreshTrackWithFile(entry.trackId);
      if (!isTrackWithFilePlayable(freshTrack)) {
        _failedPositionsInSweep.add(pos);
        _updateContextEntryPlayability(pos, freshTrack, false);
        isFirst = false;
        continue;
      }

      final initialMs = isFirst ? firstCandidateInitialPositionMs : 0;
      isFirst = false;

      final loaded = await _loadAndStartSlot(
        position: pos,
        track: freshTrack!,
        autoPlay: autoPlay,
        initialPositionMs: initialMs,
      );
      if (loaded) {
        return true;
      }
      _failedPositionsInSweep.add(pos);
    }

    // Circuit breaker tripped: every reachable position in this sweep failed.
    await _stopHostIfActive();
    _emitState(
      _state.copyWith(
        currentTrack: null,
        currentPosition: null,
        playbackState: PlaybackStateCode.stopped,
        positionMs: 0,
        durationMs: 0,
        lastError: PlaybackErrorNotice(
          code: PlatformErrorCode.notFound,
          message: 'No playable tracks remain in the current playback scope.',
          occurredAtMs: _nowMs(),
        ),
        isLoading: false,
      ),
    );
    return false;
  }

  Future<bool> _loadAndStartSlot({
    required int position,
    required TrackWithFile track,
    required bool autoPlay,
    required int initialPositionMs,
  }) async {
    if (_blockedTrackIds.contains(track.track.trackId)) {
      return false;
    }

    final seq = ++_loadSeq;
    final token = _uuid.v4();
    final sourceKind = _state.contextSourceKind?.dbValue ?? 'unknown';

    // §6 step 1: Register playback_receipts BEFORE calling loadTrack.
    await _db.registerPlaybackReceipt(
      token: token,
      trackId: track.track.trackId,
      loadSeq: seq,
      sourceKind: sourceKind,
    );

    final durationMs = track.track.durationMs;
    final clampedInitialMs = durationMs > 0
        ? initialPositionMs.clamp(0, durationMs)
        : math.max(0, initialPositionMs);

    final slot = _PlaybackSlot(
      loadSeq: seq,
      token: token,
      trackId: track.track.trackId,
      position: position,
      track: track,
      sourceKind: sourceKind,
    );
    _activeSlot = slot;
    _queuedSlot = null;

    await _persistPlaybackCursor(
      currentTrackId: track.track.trackId,
      currentPosition: position,
      positionMs: clampedInitialMs,
    );

    _emitState(
      _state.copyWith(
        currentTrack: track,
        currentPosition: position,
        playbackState: PlaybackStateCode.loading,
        positionMs: clampedInitialMs,
        durationMs: durationMs,
        mismatchWarning: null,
        banContinueBanner: null,
        hasBanSkipAnchor: false,
        lastError: null,
        isLoading: true,
      ),
    );

    final request = _buildPlayRequest(
      slot: slot,
      initialPositionMs: clampedInitialMs,
    );
    final loadSnap = await _gateway.loadTrack(request);

    // Check if host rejected load immediately (e.g. file version mismatch).
    if (loadSnap.activeLoadSeq != seq || loadSnap.activeToken != token) {
      _revokedTokens.add(token);
      _activeSlot = null;
      return false;
    }

    if (autoPlay) {
      final playSnap = await _gateway.play(requestId: _newRequestId());
      _applyHostSnapshotState(playSnap);
    } else {
      _emitState(
        _state.copyWith(
          playbackState: PlaybackStateCode.paused,
          positionMs: loadSnap.positionMs,
          durationMs:
              loadSnap.durationMs > 0 ? loadSnap.durationMs : durationMs,
          isLoading: false,
        ),
      );
    }

    await _syncNowPlayingMeta();
    await _replanGaplessNext();
    return true;
  }

  Future<void> _handleUnplayableActiveAndAdvance({
    required int failedPosition,
    required String trackId,
    required PlatformErrorCode code,
    required String message,
  }) async {
    _failedPositionsInSweep.add(failedPosition);
    _updateContextEntryPlayability(failedPosition, null, false);

    final notice = PlaybackErrorNotice(
      code: code,
      message: message,
      trackId: trackId,
      occurredAtMs: _nowMs(),
    );

    // Per §6: even in repeatOne, circuit breaker MUST trip instead of looping
    // forever on an unreadable/missing track!
    if (_state.playMode == PlayMode.repeatOne) {
      await _stopHostIfActive();
      _emitState(
        _state.copyWith(
          playbackState: PlaybackStateCode.error,
          lastError: notice,
          isLoading: false,
        ),
      );
      return;
    }

    final candidates = _buildForwardCandidatePositions(
      fromPosition: failedPosition,
      mode: _state.playMode,
      isManualSkip: false,
    ).where((pos) => !_failedPositionsInSweep.contains(pos)).toList();

    if (candidates.isEmpty) {
      await _stopHostIfActive();
      _emitState(
        _state.copyWith(
          playbackState: PlaybackStateCode.stopped,
          lastError: notice,
          isLoading: false,
        ),
      );
      return;
    }

    _emitState(_state.copyWith(lastError: notice));
    await _tryPlayFirstPlayableCandidate(candidates, autoPlay: true);
  }

  Future<void> _replanGaplessNext() async {
    final active = _activeSlot;
    if (active == null || _disposed) {
      return;
    }

    // Clear existing queued prefetch first if any.
    final prevQueued = _queuedSlot;
    if (prevQueued != null) {
      final clearSnap = await _gateway.clearGaplessNext(
        requestId: _newRequestId(),
        expectedToken: prevQueued.token,
      );
      if (clearSnap.activeToken != prevQueued.token) {
        _revokedTokens.add(prevQueued.token);
      }
      _queuedSlot = null;
    }

    final nextCandidates = _buildForwardCandidatePositions(
      fromPosition: active.position,
      mode: _state.playMode,
      isManualSkip: false,
    );
    if (nextCandidates.isEmpty) {
      return;
    }

    // Find the first playable next track.
    for (final pos in nextCandidates) {
      final entry = _findContextEntryByPosition(_state.contextItems, pos);
      if (entry == null || _blockedTrackIds.contains(entry.trackId)) {
        continue;
      }
      final nextTrack = await _loadFreshTrackWithFile(entry.trackId);
      if (!isTrackWithFilePlayable(nextTrack)) {
        continue;
      }

      // Only enqueue gapless next when audio formats are strictly compatible
      // without resampling (§6).
      if (!areTracksGaplessCompatible(active.track, nextTrack!)) {
        return;
      }

      final nextSeq = ++_loadSeq;
      final nextToken = _uuid.v4();
      final sourceKind = _state.contextSourceKind?.dbValue ?? 'unknown';

      // Register prefetch receipt BEFORE calling enqueueGaplessNext (§6 step 1).
      await _db.registerPlaybackReceipt(
        token: nextToken,
        trackId: nextTrack.track.trackId,
        loadSeq: nextSeq,
        sourceKind: sourceKind,
      );

      final queuedSlot = _PlaybackSlot(
        loadSeq: nextSeq,
        token: nextToken,
        trackId: nextTrack.track.trackId,
        position: pos,
        track: nextTrack,
        sourceKind: sourceKind,
      );
      _queuedSlot = queuedSlot;

      await _gateway.enqueueGaplessNext(
        _buildPlayRequest(slot: queuedSlot, initialPositionMs: 0),
      );
      return;
    }
  }

  // ---------------------------------------------------------------------------
  // Ordering & Candidate Navigation Helpers (§6)
  // ---------------------------------------------------------------------------

  List<int> _generateShuffleOrders({
    required int count,
    required int anchorPosition,
  }) {
    final orders = List<int>.filled(count, 0);
    if (count <= 1) return orders;

    final rest = <int>[
      for (var i = 0; i < count; i++)
        if (i != anchorPosition) i,
    ];
    // Fisher-Yates shuffle.
    for (var i = rest.length - 1; i > 0; i--) {
      final j = _random.nextInt(i + 1);
      final tmp = rest[i];
      rest[i] = rest[j];
      rest[j] = tmp;
    }

    orders[anchorPosition] = 0;
    for (var i = 0; i < rest.length; i++) {
      orders[rest[i]] = i + 1;
    }
    return orders;
  }

  /// Returns ordered candidate positions following [fromPosition] according to
  /// [mode] (using sorted surviving positions rather than `pos + 1` so deletion
  /// holes navigate cleanly per §6).
  List<int> _buildForwardCandidatePositions({
    required int fromPosition,
    required PlayMode mode,
    required bool isManualSkip,
  }) {
    final items = _state.contextItems;
    if (items.isEmpty) return const <int>[];

    if (mode == PlayMode.repeatOne && !isManualSkip) {
      return <int>[fromPosition];
    }

    if (mode == PlayMode.shuffle) {
      final byShuffle = List<PlaybackContextEntry>.from(items)
        ..sort((a, b) {
          final cmp = a.shuffleOrder.compareTo(b.shuffleOrder);
          return cmp != 0 ? cmp : a.position.compareTo(b.position);
        });
      final idx = byShuffle.indexWhere((e) => e.position == fromPosition);
      if (idx < 0) {
        return byShuffle.map((e) => e.position).toList(growable: false);
      }
      return byShuffle
          .sublist(idx + 1)
          .map((e) => e.position)
          .toList(growable: false);
    }

    // Sequential, RepeatAll, or manual skip from RepeatOne: ordered by position.
    final byPos = List<PlaybackContextEntry>.from(items)
      ..sort((a, b) => a.position.compareTo(b.position));
    final idx = byPos.indexWhere((e) => e.position == fromPosition);
    if (idx < 0) {
      return byPos.map((e) => e.position).toList(growable: false);
    }

    final after = byPos.sublist(idx + 1).map((e) => e.position);
    if (mode == PlayMode.repeatAll || (mode == PlayMode.repeatOne && isManualSkip)) {
      final before = byPos.sublist(0, idx).map((e) => e.position);
      return <int>[...after, ...before];
    }
    return after.toList(growable: false);
  }

  List<int> _buildBackwardCandidatePositions({
    required int fromPosition,
    required PlayMode mode,
  }) {
    final items = _state.contextItems;
    if (items.isEmpty) return const <int>[];

    if (mode == PlayMode.shuffle) {
      final byShuffle = List<PlaybackContextEntry>.from(items)
        ..sort((a, b) {
          final cmp = a.shuffleOrder.compareTo(b.shuffleOrder);
          return cmp != 0 ? cmp : a.position.compareTo(b.position);
        });
      final idx = byShuffle.indexWhere((e) => e.position == fromPosition);
      if (idx <= 0) return const <int>[];
      return byShuffle
          .sublist(0, idx)
          .reversed
          .map((e) => e.position)
          .toList(growable: false);
    }

    final byPos = List<PlaybackContextEntry>.from(items)
      ..sort((a, b) => a.position.compareTo(b.position));
    final idx = byPos.indexWhere((e) => e.position == fromPosition);
    if (idx < 0) return const <int>[];

    final beforeReversed = byPos.sublist(0, idx).reversed.map((e) => e.position);
    if (mode == PlayMode.repeatAll) {
      final afterReversed =
          byPos.sublist(idx + 1).reversed.map((e) => e.position);
      return <int>[...beforeReversed, ...afterReversed];
    }
    return beforeReversed.toList(growable: false);
  }

  /// Exact §6 step 4 candidate order for 06A `continueFromBanAnchor`:
  /// - `sequential`: positions after anchor to end of list, then stop.
  /// - `shuffle`: positions after anchor along persisted `shuffle_order`, then stop.
  /// - `repeatAll`: positions after anchor wrapping at most one round.
  /// - `repeatOne`: forward in original list order from anchor (wrapping at most
  ///   one round) to find the next playable track, then loop that track.
  /// Each position appears at most once.
  List<int> _buildContinueFromBanAnchorCandidates({
    required int anchorPosition,
    required PlayMode mode,
  }) {
    final items = _state.contextItems;
    if (items.isEmpty) return const <int>[];

    switch (mode) {
      case PlayMode.sequential:
        final byPos = List<PlaybackContextEntry>.from(items)
          ..sort((a, b) => a.position.compareTo(b.position));
        return byPos
            .where((e) => e.position > anchorPosition)
            .map((e) => e.position)
            .toList(growable: false);

      case PlayMode.shuffle:
        final byShuffle = List<PlaybackContextEntry>.from(items)
          ..sort((a, b) {
            final cmp = a.shuffleOrder.compareTo(b.shuffleOrder);
            return cmp != 0 ? cmp : a.position.compareTo(b.position);
          });
        final anchorIdx =
            byShuffle.indexWhere((e) => e.position == anchorPosition);
        if (anchorIdx < 0) {
          return byShuffle.map((e) => e.position).toList(growable: false);
        }
        return byShuffle
            .sublist(anchorIdx + 1)
            .map((e) => e.position)
            .toList(growable: false);

      case PlayMode.repeatAll:
      case PlayMode.repeatOne:
        final byPos = List<PlaybackContextEntry>.from(items)
          ..sort((a, b) => a.position.compareTo(b.position));
        final after = byPos
            .where((e) => e.position > anchorPosition)
            .map((e) => e.position);
        final before = byPos
            .where((e) => e.position < anchorPosition)
            .map((e) => e.position);
        return <int>[...after, ...before];
    }
  }

  // ---------------------------------------------------------------------------
  // DB, Host & State Synchronization Helpers
  // ---------------------------------------------------------------------------

  Future<void> _stopHostIfActive() async {
    final active = _activeSlot;
    final queued = _queuedSlot;

    if (queued != null) {
      _revokedTokens.add(queued.token);
      await _gateway.clearGaplessNext(
        requestId: _newRequestId(),
        expectedToken: queued.token,
      );
      _queuedSlot = null;
    }

    if (active != null) {
      _revokedTokens.add(active.token);
      final snap = await _gateway.stop(
        requestId: _newRequestId(),
        expectedSeq: active.loadSeq,
        expectedToken: active.token,
      );
      _controlEventBarrierSeq = math.max(_controlEventBarrierSeq, snap.eventSeq);
      _activeSlot = null;
    }
  }

  Future<void> _persistPlaybackCursor({
    required String? currentTrackId,
    required int? currentPosition,
    required int positionMs,
  }) async {
    final nowMs = _nowMs();
    await _db.runWriteTransaction<void>(
      (tx) async {
        await tx.execute(
          '''
INSERT INTO playback_state(
  singleton_id,
  current_track_id,
  current_position,
  play_mode,
  position_ms,
  context_source_kind,
  context_source_id,
  context_title,
  context_subtitle,
  updated_at_ms
) VALUES (1, ?, ?, ?, ?, ?, ?, ?, ?, ?)
ON CONFLICT(singleton_id) DO UPDATE SET
  current_track_id = excluded.current_track_id,
  current_position = excluded.current_position,
  position_ms = excluded.position_ms,
  updated_at_ms = excluded.updated_at_ms;''',
          <Object?>[
            currentTrackId,
            currentPosition,
            _state.playMode.dbValue,
            positionMs,
            _state.contextSourceKind?.dbValue,
            _state.contextSourceId,
            _state.contextTitle,
            _state.contextSubtitle,
            nowMs,
          ],
        );
        tx.markTableChanged('playback_state');
      },
      fullSync: false,
    );
  }

  PlayRequest _buildPlayRequest({
    required _PlaybackSlot slot,
    required int initialPositionMs,
  }) {
    final track = slot.track.track;
    final file = slot.track.file;
    return PlayRequest(
      requestId: _newRequestId(),
      loadSeq: slot.loadSeq,
      playbackToken: slot.token,
      trackId: slot.trackId,
      contextPosition: slot.position,
      relativePath: file.sourceUri,
      expectedRevision: file.revision,
      expectedFileSize: file.fileSizeBytes,
      expectedMtimeNs: file.mtimeNs,
      sampleRate: file.sampleRate,
      bitDepth: file.bitDepth,
      channels: file.channels,
      isLossless: file.isLossless,
      isCueTrack: track.isCueTrack,
      startFrame: track.startFrame,
      endFrame: track.endFrame,
      initialPositionMs: initialPositionMs,
    );
  }

  Future<void> _syncNowPlayingMeta() async {
    final current = _state.currentTrack;
    if (current == null) {
      return;
    }

    String? artworkPath;
    if (_artworkPathResolver != null) {
      try {
        artworkPath = await _artworkPathResolver(current);
      } catch (_) {
        artworkPath = null;
      }
    }

    final curPos = _activeSlot?.position ??
        _restoredPendingPosition ??
        _state.currentPosition;
    final canNext = curPos != null &&
        _buildForwardCandidatePositions(
          fromPosition: curPos,
          mode: _state.playMode,
          isManualSkip: true,
        ).isNotEmpty;
    final canPrev = curPos != null &&
        (_state.positionMs > 3000 ||
            _buildBackwardCandidatePositions(
              fromPosition: curPos,
              mode: _state.playMode,
            ).isNotEmpty);

    await _gateway.updateNowPlayingMeta(
      NowPlayingMeta(
        trackId: current.track.trackId,
        title: current.track.titleRaw,
        artist: current.track.artistRaw,
        album: current.nativeAlbumTitle ?? current.track.albumRaw,
        artworkCachePath: artworkPath,
        durationMs: _state.durationMs,
        positionMs: _state.positionMs,
        isPlaying: _state.isPlaying,
        canSkipNext: canNext,
        canSkipPrev: canPrev,
      ),
    );
  }

  void _applyHostSnapshotState(PlaybackSnapshot snap) {
    final active = _activeSlot;
    if (active == null) {
      _emitState(_state.copyWith(route: snap.route));
      return;
    }
    if (snap.activeLoadSeq != null && snap.activeLoadSeq != active.loadSeq) {
      _emitState(_state.copyWith(route: snap.route));
      return;
    }

    final nextState = snap.state;
    _emitState(
      _state.copyWith(
        playbackState: nextState,
        positionMs: snap.positionMs,
        durationMs:
            snap.durationMs > 0 ? snap.durationMs : _state.durationMs,
        route: snap.route,
        mismatchWarning: nextState == PlaybackStateCode.playing
            ? null
            : _state.mismatchWarning,
        isLoading: nextState == PlaybackStateCode.loading,
      ),
    );
  }

  int? _resolveConfirmedAnchorPosition(PlaybackSnapshot hostSnap) {
    if (_activeSlot != null &&
        (hostSnap.activeToken == null ||
            hostSnap.activeToken == _activeSlot!.token)) {
      return _activeSlot!.position;
    }
    if (_queuedSlot != null && hostSnap.activeToken == _queuedSlot!.token) {
      return _queuedSlot!.position;
    }
    if (_restoredPendingPosition != null) {
      return _restoredPendingPosition;
    }
    return _state.currentPosition;
  }

  ContinuePlayingBannerState _startBanContinueBanner({
    required int anchorPosition,
    required NativeAlbumBanReason reason,
  }) {
    _cancelBanBannerTimer();
    final durationMs = banContinueBannerDuration.inMilliseconds;
    final expiresAtMs = _nowMs() + durationMs;
    final banner = ContinuePlayingBannerState(
      anchorPosition: anchorPosition,
      reason: reason,
      expiresAtMs: expiresAtMs,
      durationMs: durationMs,
      contextTitle: _state.contextTitle,
    );

    _banBannerTimer = Timer(banContinueBannerDuration, () {
      if (_disposed) return;
      unawaited(
        _commandQueue.enqueue<void>(() async {
          if (_state.banContinueBanner == banner) {
            _emitState(_state.copyWith(banContinueBanner: null));
          }
        }),
      );
    });

    return banner;
  }

  void _cancelBanBannerTimer() {
    _banBannerTimer?.cancel();
    _banBannerTimer = null;
  }

  Future<List<PlaybackContextEntry>> _hydrateContextRows(
    List<Map<String, Object?>> rows,
  ) async {
    if (rows.isEmpty) {
      return const <PlaybackContextEntry>[];
    }
    final uniqueTrackIds = <String>{
      for (final r in rows)
        if (r['track_id'] is String) r['track_id']! as String,
    }.toList(growable: false);

    final trackMap = await _loadTrackMapByIds(uniqueTrackIds);

    final result = <PlaybackContextEntry>[];
    for (final r in rows) {
      final pos = (r['position'] as int?) ?? 0;
      final tid = (r['track_id'] as String?) ?? '';
      final shuffleOrder = (r['shuffle_order'] as int?) ?? 0;
      final twf = trackMap[tid];
      result.add(
        PlaybackContextEntry(
          position: pos,
          trackId: tid,
          shuffleOrder: shuffleOrder,
          track: twf,
          isPlayable: isTrackWithFilePlayable(twf),
        ),
      );
    }
    return List<PlaybackContextEntry>.unmodifiable(result);
  }

  Future<Map<String, TrackWithFile>> _loadTrackMapByIds(
    List<String> trackIds,
  ) async {
    if (trackIds.isEmpty) return const <String, TrackWithFile>{};
    final result = <String, TrackWithFile>{};
    const chunkSize = 400;
    for (var i = 0; i < trackIds.length; i += chunkSize) {
      final end = math.min(i + chunkSize, trackIds.length);
      final batch = trackIds.sublist(i, end);
      final placeholders = List<String>.filled(batch.length, '?').join(', ');
      final rows = await _db.selectMaps(
        '$_kTrackJoinSql WHERE t.track_id IN ($placeholders);',
        batch,
      );
      for (final row in rows) {
        final twf = _mapTrackWithFile(row);
        result[twf.track.trackId] = twf;
      }
    }
    return result;
  }

  Future<TrackWithFile?> _loadFreshTrackWithFile(String trackId) async {
    final row = await _db.selectSingleOrNullMap(
      '$_kTrackJoinSql WHERE t.track_id = ?;',
      <Object?>[trackId],
    );
    if (row == null) return null;
    return _mapTrackWithFile(row);
  }

  static TrackWithFile _mapTrackWithFile(Map<String, Object?> row) {
    return TrackWithFile(
      track: TrackRow.fromMap(row, prefix: 't_'),
      file: PhysicalFileRow.fromMap(row, prefix: 'pf_'),
      nativeAlbumTitle: row['native_album_title'] as String?,
      nativeAlbumStatus: row['native_album_status'] as String?,
      isFavorited: ((row['is_favorited'] as int?) ?? 0) != 0,
    );
  }

  static PlaybackContextEntry? _findContextEntryByPosition(
    List<PlaybackContextEntry> items,
    int position,
  ) {
    for (final item in items) {
      if (item.position == position) return item;
    }
    return null;
  }

  List<PlaybackContextEntry> _markAffectedContextItemsUnplayable(
    List<PlaybackContextEntry> items,
    Set<String> affectedTrackIds,
  ) {
    return List<PlaybackContextEntry>.unmodifiable(
      items.map((item) {
        if (!affectedTrackIds.contains(item.trackId)) {
          return item;
        }
        return item.copyWith(isPlayable: false);
      }),
    );
  }

  void _updateContextEntryPlayability(
    int position,
    TrackWithFile? freshTrack,
    bool isPlayable,
  ) {
    final updated = <PlaybackContextEntry>[
      for (final item in _state.contextItems)
        if (item.position == position)
          item.copyWith(
            track: freshTrack ?? item.track,
            isPlayable: isPlayable,
          )
        else
          item,
    ];
    _emitState(_state.copyWith(contextItems: updated));
  }

  void _emitState(PlaybackUiState next) {
    if (_disposed) return;
    _state = next;
    final playingNow = next.isPlaying;
    if (playingNow != _lastNotifiedPlaying) {
      _lastNotifiedPlaying = playingNow;
      _onPlayingStateChanged?.call(playingNow);
    }
    if (!_stateController.isClosed) {
      _stateController.add(next);
    }
  }

  String _newRequestId() => _uuid.v4();
}
