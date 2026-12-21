import 'package:meta/meta.dart';

/// Trigger sources for incremental music library scans (§3).
enum ScanTrigger {
  initial('initial'),
  manual('manual'),
  appLaunch('app_launch'),
  foregroundResume('foreground_resume'),
  localPageEnter('local_page_enter'),
  dirDirtyHint('dir_dirty_hint');

  const ScanTrigger(this.wireName);

  final String wireName;

  /// `initial` and `manual` triggers bypass the 1500 ms auto-coalescing window
  /// and 5 s cooldown and enter `FsMutationLock` wait directly (§3).
  bool get isImmediate =>
      this == ScanTrigger.initial || this == ScanTrigger.manual;

  /// Whether this trigger is subject to auto-coalescing and cooldown skipping.
  bool get isAuto => !isImmediate;
}

/// Lifecycle phases of [IncrementalScanner] (§3).
enum ScanPhase {
  idle,
  coalescing,
  waitingForLock,
  enumerating,
  matching,
  parsing,
  finalizing,
}

/// Immutable summary persisted to `scan_runs` and surfaced to local library UI.
@immutable
class ScanSummary {
  const ScanSummary({
    required this.scanRunId,
    required this.trigger,
    required this.completedFullEnum,
    required this.filesAdded,
    required this.filesRebound,
    required this.filesModified,
    required this.filesConflicts,
    required this.filesMissing,
    required this.errorsCount,
    required this.stageAMs,
    required this.stageBMs,
    required this.dbCommitMs,
    required this.finishedAtMs,
    this.startedAtMs = 0,
    this.statInspected = 0,
    this.fileOpens = 0,
    this.metadataParses = 0,
    this.artworkDecodes = 0,
  });

  final String scanRunId;
  final ScanTrigger trigger;
  final bool completedFullEnum;
  final int filesAdded;
  final int filesRebound;
  final int filesModified;
  final int filesConflicts;
  final int filesMissing;
  final int errorsCount;
  final int stageAMs;
  final int stageBMs;
  final int dbCommitMs;
  final int finishedAtMs;
  final int startedAtMs;
  final int statInspected;
  final int fileOpens;
  final int metadataParses;
  final int artworkDecodes;

  ScanSummary copyWith({
    String? scanRunId,
    ScanTrigger? trigger,
    bool? completedFullEnum,
    int? filesAdded,
    int? filesRebound,
    int? filesModified,
    int? filesConflicts,
    int? filesMissing,
    int? errorsCount,
    int? stageAMs,
    int? stageBMs,
    int? dbCommitMs,
    int? finishedAtMs,
    int? startedAtMs,
    int? statInspected,
    int? fileOpens,
    int? metadataParses,
    int? artworkDecodes,
  }) {
    return ScanSummary(
      scanRunId: scanRunId ?? this.scanRunId,
      trigger: trigger ?? this.trigger,
      completedFullEnum: completedFullEnum ?? this.completedFullEnum,
      filesAdded: filesAdded ?? this.filesAdded,
      filesRebound: filesRebound ?? this.filesRebound,
      filesModified: filesModified ?? this.filesModified,
      filesConflicts: filesConflicts ?? this.filesConflicts,
      filesMissing: filesMissing ?? this.filesMissing,
      errorsCount: errorsCount ?? this.errorsCount,
      stageAMs: stageAMs ?? this.stageAMs,
      stageBMs: stageBMs ?? this.stageBMs,
      dbCommitMs: dbCommitMs ?? this.dbCommitMs,
      finishedAtMs: finishedAtMs ?? this.finishedAtMs,
      startedAtMs: startedAtMs ?? this.startedAtMs,
      statInspected: statInspected ?? this.statInspected,
      fileOpens: fileOpens ?? this.fileOpens,
      metadataParses: metadataParses ?? this.metadataParses,
      artworkDecodes: artworkDecodes ?? this.artworkDecodes,
    );
  }

  @override
  bool operator ==(Object other) {
    return identical(this, other) ||
        other is ScanSummary &&
            scanRunId == other.scanRunId &&
            trigger == other.trigger &&
            completedFullEnum == other.completedFullEnum &&
            filesAdded == other.filesAdded &&
            filesRebound == other.filesRebound &&
            filesModified == other.filesModified &&
            filesConflicts == other.filesConflicts &&
            filesMissing == other.filesMissing &&
            errorsCount == other.errorsCount &&
            stageAMs == other.stageAMs &&
            stageBMs == other.stageBMs &&
            dbCommitMs == other.dbCommitMs &&
            finishedAtMs == other.finishedAtMs &&
            startedAtMs == other.startedAtMs &&
            statInspected == other.statInspected &&
            fileOpens == other.fileOpens &&
            metadataParses == other.metadataParses &&
            artworkDecodes == other.artworkDecodes;
  }

  @override
  int get hashCode => Object.hash(
        scanRunId,
        trigger,
        completedFullEnum,
        filesAdded,
        filesRebound,
        filesModified,
        filesConflicts,
        filesMissing,
        errorsCount,
        stageAMs,
        stageBMs,
        dbCommitMs,
        finishedAtMs,
        startedAtMs,
        statInspected,
        fileOpens,
        metadataParses,
        artworkDecodes,
      );

  @override
  String toString() =>
      'ScanSummary(run=$scanRunId, trigger=${trigger.wireName}, '
      'full=$completedFullEnum, +$filesAdded, rebound=$filesRebound, '
      'mod=$filesModified, conflicts=$filesConflicts, missing=$filesMissing, '
      'errors=$errorsCount)';
}

const Object _sentinel = Object();

/// Live non-blocking scan progress state streamed to local library pages (§3).
@immutable
class ScanProgressState {
  const ScanProgressState({
    this.phase = ScanPhase.idle,
    this.activeRunId,
    this.inspectedCount = 0,
    this.parsedCount = 0,
    this.totalToParse = 0,
    this.lastSummary,
  });

  static const ScanProgressState initial = ScanProgressState();

  final ScanPhase phase;
  final String? activeRunId;
  final int inspectedCount;
  final int parsedCount;
  final int totalToParse;
  final ScanSummary? lastSummary;

  /// True while actively executing or waiting to execute a scan run.
  bool get isScanning =>
      phase != ScanPhase.idle && phase != ScanPhase.coalescing;

  ScanProgressState copyWith({
    ScanPhase? phase,
    Object? activeRunId = _sentinel,
    int? inspectedCount,
    int? parsedCount,
    int? totalToParse,
    Object? lastSummary = _sentinel,
  }) {
    return ScanProgressState(
      phase: phase ?? this.phase,
      activeRunId: identical(activeRunId, _sentinel)
          ? this.activeRunId
          : activeRunId as String?,
      inspectedCount: inspectedCount ?? this.inspectedCount,
      parsedCount: parsedCount ?? this.parsedCount,
      totalToParse: totalToParse ?? this.totalToParse,
      lastSummary: identical(lastSummary, _sentinel)
          ? this.lastSummary
          : lastSummary as ScanSummary?,
    );
  }

  @override
  bool operator ==(Object other) {
    return identical(this, other) ||
        other is ScanProgressState &&
            phase == other.phase &&
            activeRunId == other.activeRunId &&
            inspectedCount == other.inspectedCount &&
            parsedCount == other.parsedCount &&
            totalToParse == other.totalToParse &&
            lastSummary == other.lastSummary;
  }

  @override
  int get hashCode => Object.hash(
        phase,
        activeRunId,
        inspectedCount,
        parsedCount,
        totalToParse,
        lastSummary,
      );

  @override
  String toString() =>
      'ScanProgressState(phase=$phase, run=$activeRunId, '
      'inspected=$inspectedCount, parsed=$parsedCount/$totalToParse, '
      'isScanning=$isScanning)';
}
