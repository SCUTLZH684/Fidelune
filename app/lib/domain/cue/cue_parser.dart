import 'dart:typed_data';

import 'package:collection/collection.dart';
import 'package:meta/meta.dart';

import '../identity/path_and_identity.dart';
import '../lyrics/charset_and_lyrics.dart';

/// Standard CUE CD-DA frame rate (75 sectors / frames per second).
const int kCueFramesPerSecond = 75;

/// Parsed `MM:SS:FF` CUE timestamp (75 CUE frames per second).
@immutable
class CueTimestamp implements Comparable<CueTimestamp> {
  const CueTimestamp({
    required this.minutes,
    required this.seconds,
    required this.frames,
  });

  final int minutes;
  final int seconds;
  final int frames;

  /// Total CUE frames at 75 fps: `(mm * 60 + ss) * 75 + ff`.
  int get totalCueFrames =>
      (minutes * 60 + seconds) * kCueFramesPerSecond + frames;

  /// Parses strict `MM:SS:FF` where `mm >= 0`, `0 <= ss < 60`, `0 <= ff < 75`.
  static CueTimestamp? tryParse(String raw) {
    final match = _kTimestampPattern.firstMatch(raw.trim());
    if (match == null) {
      return null;
    }
    final mm = int.tryParse(match.group(1)!);
    final ss = int.tryParse(match.group(2)!);
    final ff = int.tryParse(match.group(3)!);
    if (mm == null || ss == null || ff == null) {
      return null;
    }
    if (mm < 0 || ss < 0 || ss >= 60 || ff < 0 || ff >= kCueFramesPerSecond) {
      return null;
    }
    return CueTimestamp(minutes: mm, seconds: ss, frames: ff);
  }

  /// Converts a PCM sample frame offset back to `MM:SS:FF` (aligned with
  /// `CueTransformEngine.formatCueTimestamp` in Swift).
  factory CueTimestamp.fromPcmFrames(int pcmFrame, int sampleRate) {
    if (pcmFrame < 0) {
      throw RangeError.value(pcmFrame, 'pcmFrame', 'Must be non-negative.');
    }
    if (sampleRate <= 0) {
      throw RangeError.value(sampleRate, 'sampleRate', 'Must be > 0.');
    }
    final int cueFrames;
    if (sampleRate == 44100) {
      cueFrames = pcmFrame ~/ 588;
    } else {
      final q = pcmFrame ~/ sampleRate;
      final r = pcmFrame % sampleRate;
      cueFrames = q * kCueFramesPerSecond +
          (r * kCueFramesPerSecond + sampleRate ~/ 2) ~/ sampleRate;
    }
    final ff = cueFrames % kCueFramesPerSecond;
    final totalSec = cueFrames ~/ kCueFramesPerSecond;
    final ss = totalSec % 60;
    final mm = totalSec ~/ 60;
    return CueTimestamp(minutes: mm, seconds: ss, frames: ff);
  }

  /// Converts `MM:SS:FF` (75 fps) into exact PCM sample frames using rational
  /// integer math: `((mm * 60 + ss) * 75 + ff) * sampleRate ~/ 75`.
  ///
  /// Implemented via quotient/remainder decomposition to avoid 64-bit
  /// intermediate overflow while remaining algebraically identical for all
  /// non-negative inputs.
  int toPcmFrames(int sampleRate) {
    if (sampleRate <= 0) {
      throw RangeError.value(sampleRate, 'sampleRate', 'Must be > 0.');
    }
    final total = totalCueFrames;
    return (total ~/ kCueFramesPerSecond) * sampleRate +
        ((total % kCueFramesPerSecond) * sampleRate) ~/ kCueFramesPerSecond;
  }

  /// Formats as `MM:SS:FF` (zero-padded to at least 2 digits per field).
  String format() {
    final mm = minutes.toString().padLeft(2, '0');
    final ss = seconds.toString().padLeft(2, '0');
    final ff = frames.toString().padLeft(2, '0');
    return '$mm:$ss:$ff';
  }

  static final RegExp _kTimestampPattern = RegExp(r'^(\d+):(\d{2}):(\d{2})$');

  @override
  int compareTo(CueTimestamp other) =>
      totalCueFrames.compareTo(other.totalCueFrames);

  @override
  bool operator ==(Object other) {
    return identical(this, other) ||
        other is CueTimestamp &&
            minutes == other.minutes &&
            seconds == other.seconds &&
            frames == other.frames;
  }

  @override
  int get hashCode => Object.hash(minutes, seconds, frames);

  @override
  String toString() => format();
}

/// Supported `FILE` container declarations in CUE sheets.
enum CueFileType {
  wave('WAVE'),
  flac('FLAC'),
  binary('BINARY'),
  mp3('MP3'),
  aiff('AIFF'),
  motorola('MOTOROLA'),
  other('OTHER');

  const CueFileType(this.cueKeyword);

  final String cueKeyword;

  static CueFileType parse(String raw) {
    switch (raw.trim().toUpperCase()) {
      case 'WAVE':
        return CueFileType.wave;
      case 'FLAC':
        return CueFileType.flac;
      case 'BINARY':
        return CueFileType.binary;
      case 'MP3':
        return CueFileType.mp3;
      case 'AIFF':
        return CueFileType.aiff;
      case 'MOTOROLA':
        return CueFileType.motorola;
      default:
        return CueFileType.other;
    }
  }
}

/// A `FILE "<path>" <TYPE>` directive resolved safely under `Documents/Music/`.
@immutable
class CueFileEntry {
  const CueFileEntry({
    required this.fileIndex,
    required this.rawFileName,
    required this.resolvedRelPath,
    required this.fileType,
    required this.rawFileType,
  });

  final int fileIndex;
  final String rawFileName;
  final String resolvedRelPath;
  final CueFileType fileType;
  final String rawFileType;

  @override
  bool operator ==(Object other) {
    return identical(this, other) ||
        other is CueFileEntry &&
            fileIndex == other.fileIndex &&
            rawFileName == other.rawFileName &&
            resolvedRelPath == other.resolvedRelPath &&
            fileType == other.fileType &&
            rawFileType == other.rawFileType;
  }

  @override
  int get hashCode =>
      Object.hash(fileIndex, rawFileName, resolvedRelPath, fileType, rawFileType);
}

/// An `INDEX <nn> MM:SS:FF` point associated with the `FILE` active when it
/// appeared in the CUE sheet.
@immutable
class CueIndexPoint {
  const CueIndexPoint({
    required this.indexNumber,
    required this.timestamp,
    required this.fileIndex,
  });

  final int indexNumber;
  final CueTimestamp timestamp;
  final int fileIndex;

  @override
  bool operator ==(Object other) {
    return identical(this, other) ||
        other is CueIndexPoint &&
            indexNumber == other.indexNumber &&
            timestamp == other.timestamp &&
            fileIndex == other.fileIndex;
  }

  @override
  int get hashCode => Object.hash(indexNumber, timestamp, fileIndex);
}

/// Raw parsed `TRACK nn <MODE>` entry prior to PCM interval resolution.
@immutable
class CueTrackEntry {
  const CueTrackEntry({
    required this.trackNumber,
    required this.mode,
    required this.primaryFileIndex,
    this.title,
    this.performer,
    this.songwriter,
    this.isrc,
    this.flags = const <String>[],
    this.pregapDuration,
    this.postgapDuration,
    this.indices = const <int, CueIndexPoint>{},
    this.remFields = const <String, String>{},
  });

  final int trackNumber;
  final String mode;

  /// Index into [CueSheet.files] for the `FILE` containing `INDEX 01` (or the
  /// declaring `FILE` if `INDEX 01` was omitted).
  final int primaryFileIndex;
  final String? title;
  final String? performer;
  final String? songwriter;
  final String? isrc;
  final List<String> flags;

  /// Synthesized silence duration declared by `PREGAP MM:SS:FF` (not stored in audio).
  final CueTimestamp? pregapDuration;

  /// Synthesized silence duration declared by `POSTGAP MM:SS:FF` (not stored in audio).
  final CueTimestamp? postgapDuration;

  final Map<int, CueIndexPoint> indices;
  final Map<String, String> remFields;

  bool get isAudio => mode.toUpperCase() == 'AUDIO';
  CueIndexPoint? get index00 => indices[0];
  CueIndexPoint? get index01 => indices[1];
}

/// Parsed CUE sheet AST prior to audio-file frame-count binding.
@immutable
class CueSheet {
  const CueSheet({
    required this.cueRelPath,
    this.detectedEncoding,
    this.title,
    this.performer,
    this.songwriter,
    this.catalog,
    this.genre,
    this.dateRaw,
    this.year,
    this.discNumber,
    this.totalDiscs,
    this.comment,
    this.discId,
    this.remFields = const <String, String>{},
    required this.files,
    required this.tracks,
  });

  final String cueRelPath;
  final String? detectedEncoding;
  final String? title;
  final String? performer;
  final String? songwriter;
  final String? catalog;
  final String? genre;
  final String? dateRaw;
  final int? year;
  final int? discNumber;
  final int? totalDiscs;
  final String? comment;
  final String? discId;
  final Map<String, String> remFields;
  final List<CueFileEntry> files;
  final List<CueTrackEntry> tracks;

  List<CueTrackEntry> get audioTracks =>
      tracks.where((t) => t.isAudio).toList(growable: false);
}

/// Result of syntax-parsing a CUE sheet (bytes or text).
@immutable
class CueParseResult {
  const CueParseResult({
    this.sheet,
    this.detectedEncoding,
    this.errors = const <String>[],
    this.warnings = const <String>[],
  });

  final CueSheet? sheet;
  final String? detectedEncoding;
  final List<String> errors;
  final List<String> warnings;

  bool get isSuccess => sheet != null && errors.isEmpty;
}

/// Exact container-probed PCM metrics required for CUE interval resolution.
///
/// Per Architecture §4, CUE tail boundaries MUST use exact container/decoded
/// `totalPcmFrames`; estimating from duration is explicitly forbidden.
@immutable
class CueAudioFileMetrics {
  const CueAudioFileMetrics({
    required this.sampleRate,
    required this.totalPcmFrames,
    this.isExactFrameCount = true,
  });

  final int sampleRate;
  final int totalPcmFrames;

  /// Must be `true` (exact container sample count or full-decode count).
  /// Passing `false` (e.g. estimated from `duration * sampleRate`) is rejected.
  final bool isExactFrameCount;
}

/// Resolved CUE track with exact half-open PCM frame interval `[startFrame, endFrame)`.
@immutable
class ResolvedCueTrack {
  const ResolvedCueTrack({
    required this.cueTrackNo,
    required this.audioRelPath,
    required this.sampleRate,
    required this.startFrame,
    required this.endFrame,
    this.pregapStartFrame,
    this.crossFilePregapRelPath,
    this.crossFilePregapTimestamp,
    required this.durationMs,
    required this.title,
    required this.performer,
    this.songwriter,
    this.isrc,
    this.pregapDuration,
    this.postgapDuration,
    this.remFields = const <String, String>{},
  });

  final int cueTrackNo;
  final String audioRelPath;
  final int sampleRate;

  /// Inclusive PCM start frame (`INDEX 01`).
  final int startFrame;

  /// Exclusive PCM end frame (next track's `startFrame` in same FILE, or the
  /// FILE's exact `totalPcmFrames`). Always satisfies `endFrame > startFrame`.
  final int endFrame;

  /// Optional inclusive PCM pregap start frame (`INDEX 00` within the same
  /// FILE). When non-null, always satisfies `0 <= pregapStartFrame <= startFrame`.
  final int? pregapStartFrame;

  /// Set only for EAC non-compliant multi-FILE sheets where `INDEX 00` resides
  /// in the preceding FILE rather than [audioRelPath].
  final String? crossFilePregapRelPath;
  final CueTimestamp? crossFilePregapTimestamp;

  /// Exact integer millisecond duration derived from `(endFrame - startFrame)`
  /// and [sampleRate].
  final int durationMs;

  final String title;
  final String performer;
  final String? songwriter;
  final String? isrc;
  final CueTimestamp? pregapDuration;
  final CueTimestamp? postgapDuration;
  final Map<String, String> remFields;

  int get frameCount => endFrame - startFrame;

  bool get hasSameFilePregap =>
      pregapStartFrame != null && pregapStartFrame! < startFrame;

  @override
  bool operator ==(Object other) {
    return identical(this, other) ||
        other is ResolvedCueTrack &&
            cueTrackNo == other.cueTrackNo &&
            audioRelPath == other.audioRelPath &&
            sampleRate == other.sampleRate &&
            startFrame == other.startFrame &&
            endFrame == other.endFrame &&
            pregapStartFrame == other.pregapStartFrame &&
            crossFilePregapRelPath == other.crossFilePregapRelPath &&
            crossFilePregapTimestamp == other.crossFilePregapTimestamp &&
            durationMs == other.durationMs &&
            title == other.title &&
            performer == other.performer &&
            songwriter == other.songwriter &&
            isrc == other.isrc &&
            pregapDuration == other.pregapDuration &&
            postgapDuration == other.postgapDuration &&
            const MapEquality<String, String>().equals(
              remFields,
              other.remFields,
            );
  }

  @override
  int get hashCode => Object.hash(
        cueTrackNo,
        audioRelPath,
        sampleRate,
        startFrame,
        endFrame,
        pregapStartFrame,
        crossFilePregapRelPath,
        crossFilePregapTimestamp,
        durationMs,
        title,
        performer,
        songwriter,
        isrc,
        pregapDuration,
        postgapDuration,
        const MapEquality<String, String>().hash(remFields),
      );
}

/// Result of resolving a [CueSheet] against actual audio-file PCM frame counts.
@immutable
class CueResolutionResult {
  const CueResolutionResult({
    this.sheet,
    this.tracks = const <ResolvedCueTrack>[],
    this.errors = const <String>[],
    this.warnings = const <String>[],
  });

  final CueSheet? sheet;
  final List<ResolvedCueTrack> tracks;
  final List<String> errors;
  final List<String> warnings;

  bool get isSuccess => sheet != null && tracks.isNotEmpty && errors.isEmpty;
}

/// Input track descriptor for [CueParser.generateCueSheet].
@immutable
class CueSheetOutputTrack {
  const CueSheetOutputTrack({
    required this.trackNumber,
    required this.title,
    this.performer = '',
    this.songwriter,
    this.isrc,
    required this.startFrame,
    this.pregapStartFrame,
    this.remFields = const <String, String>{},
  });

  final int trackNumber;
  final String title;
  final String performer;
  final String? songwriter;
  final String? isrc;
  final int startFrame;
  final int? pregapStartFrame;
  final Map<String, String> remFields;
}

/// Pure-Dart spec-compliant CUE sheet parser, PCM interval resolver, and CUE
/// sheet generator (Architecture §4 & §7).
abstract final class CueParser {
  static final RegExp _kYearRegex = RegExp(r'\b(1\d{3}|2\d{3})\b');

  /// Decodes raw CUE [bytes] via [CharsetDecoderService] and parses the sheet.
  static CueParseResult parseBytes(
    Uint8List bytes, {
    required String cueRelPath,
    String? uchardetHint,
    double? uchardetConfidence,
  }) {
    final decoded = CharsetDecoderService.decode(
      bytes,
      uchardetHint: uchardetHint,
      uchardetConfidence: uchardetConfidence,
    );
    if (!decoded.isSuccess) {
      return CueParseResult(
        detectedEncoding: decoded.detectedEncoding,
        errors: <String>[
          decoded.error ?? 'Failed to decode CUE sheet bytes.',
        ],
      );
    }
    if (decoded.isEmpty || decoded.text!.trim().isEmpty) {
      return CueParseResult(
        detectedEncoding: decoded.detectedEncoding,
        errors: const <String>['CUE sheet is empty.'],
      );
    }
    return parseText(
      decoded.text!,
      cueRelPath: cueRelPath,
      detectedEncoding: decoded.detectedEncoding,
    );
  }

  /// Parses decoded CUE sheet [text] located at [cueRelPath] under `Music/`.
  static CueParseResult parseText(
    String text, {
    required String cueRelPath,
    String? detectedEncoding,
  }) {
    final String normCuePath;
    try {
      normCuePath = SafePathNormalizer.normalize(cueRelPath, allowRoot: false);
    } on SafePathException catch (e) {
      return CueParseResult(
        detectedEncoding: detectedEncoding,
        errors: <String>['Invalid CUE relative path: ${e.message}'],
      );
    }
    final cueDir = SafePathNormalizer.parentFolder(normCuePath);

    final cleaned = text.startsWith('\uFEFF') ? text.substring(1) : text;
    if (cleaned.trim().isEmpty) {
      return CueParseResult(
        detectedEncoding: detectedEncoding,
        errors: const <String>['CUE sheet is empty.'],
      );
    }

    final errors = <String>[];
    final warnings = <String>[];

    String? sheetTitle;
    String? sheetPerformer;
    String? sheetSongwriter;
    String? sheetCatalog;
    String? genre;
    String? dateRaw;
    int? year;
    int? discNumber;
    int? totalDiscs;
    String? comment;
    String? discId;
    final sheetRems = <String, String>{};

    final files = <CueFileEntry>[];
    final trackBuilders = <_TrackBuilder>[];
    final seenTrackNos = <int>{};

    var currentFileIndex = -1;
    _TrackBuilder? currentTrack;

    final rawLines = cleaned.split(RegExp(r'\r\n|\n|\r'));
    for (var lineIdx = 0; lineIdx < rawLines.length; lineIdx++) {
      final lineNo = lineIdx + 1;
      final line = rawLines[lineIdx].trim();
      if (line.isEmpty) {
        continue;
      }

      final (keyword, rest) = _splitFirstToken(line);
      final cmd = keyword.toUpperCase();

      switch (cmd) {
        case 'REM':
          final (remKey, remValRaw) = _splitFirstToken(rest);
          if (remKey.isEmpty) {
            continue;
          }
          final upperKey = remKey.toUpperCase();
          final remVal = _unquote(remValRaw);
          if (currentTrack == null) {
            sheetRems[upperKey] = remVal;
            switch (upperKey) {
              case 'GENRE':
                genre = remVal;
              case 'DATE':
                dateRaw = remVal;
                final ym = _kYearRegex.firstMatch(remVal);
                if (ym != null) {
                  year = int.tryParse(ym.group(1)!);
                }
              case 'DISCNUMBER':
                final (parsedDisc, parsedTotal) = _parseDiscSpec(remVal);
                if (parsedDisc != null) {
                  discNumber = parsedDisc;
                } else {
                  warnings.add(
                    'Line $lineNo: invalid REM DISCNUMBER "$remVal".',
                  );
                }
                if (parsedTotal != null) {
                  totalDiscs ??= parsedTotal;
                }
              case 'TOTALDISCS':
                final parsed = int.tryParse(remVal.trim());
                if (parsed != null && parsed > 0) {
                  totalDiscs = parsed;
                } else {
                  warnings.add(
                    'Line $lineNo: invalid REM TOTALDISCS "$remVal".',
                  );
                }
              case 'COMMENT':
                comment = remVal;
              case 'DISCID':
                discId = remVal;
            }
          } else {
            currentTrack.remFields[upperKey] = remVal;
          }

        case 'TITLE':
          final val = _unquote(rest);
          if (currentTrack == null) {
            sheetTitle = val;
          } else {
            currentTrack.title = val;
          }

        case 'PERFORMER':
          final val = _unquote(rest);
          if (currentTrack == null) {
            sheetPerformer = val;
          } else {
            currentTrack.performer = val;
          }

        case 'SONGWRITER':
          final val = _unquote(rest);
          if (currentTrack == null) {
            sheetSongwriter = val;
          } else {
            currentTrack.songwriter = val;
          }

        case 'CATALOG':
          sheetCatalog = _unquote(rest);

        case 'FILE':
          final parsedFile = _parseFileDirective(rest);
          if (parsedFile == null) {
            errors.add('Line $lineNo: malformed FILE directive "$line".');
            continue;
          }
          final (rawFilePath, rawType) = parsedFile;
          final String resolved;
          try {
            resolved = SafePathNormalizer.resolveRelative(cueDir, rawFilePath);
          } on SafePathException catch (e) {
            errors.add(
              'Line $lineNo: unsafe FILE path "$rawFilePath": ${e.message}',
            );
            continue;
          }
          final fileIndex = files.length;
          files.add(
            CueFileEntry(
              fileIndex: fileIndex,
              rawFileName: rawFilePath,
              resolvedRelPath: resolved,
              fileType: CueFileType.parse(rawType),
              rawFileType: rawType,
            ),
          );
          currentFileIndex = fileIndex;

        case 'TRACK':
          if (currentFileIndex < 0) {
            errors.add(
              'Line $lineNo: TRACK declared before any valid FILE directive.',
            );
            continue;
          }
          final (noToken, modeToken) = _splitFirstToken(rest);
          final trackNo = int.tryParse(noToken);
          if (trackNo == null || trackNo <= 0 || trackNo > 99) {
            errors.add(
              'Line $lineNo: invalid TRACK number "$noToken" (must be 1..99).',
            );
            continue;
          }
          if (!seenTrackNos.add(trackNo)) {
            errors.add('Line $lineNo: duplicate TRACK number $trackNo.');
            continue;
          }
          final mode = modeToken.trim().toUpperCase();
          if (mode.isEmpty) {
            errors.add('Line $lineNo: missing TRACK mode for track $trackNo.');
            continue;
          }
          final builder = _TrackBuilder(
            trackNumber: trackNo,
            mode: mode,
            declaringFileIndex: currentFileIndex,
          );
          trackBuilders.add(builder);
          currentTrack = builder;

        case 'INDEX':
          if (currentTrack == null) {
            errors.add('Line $lineNo: INDEX declared outside of a TRACK.');
            continue;
          }
          if (currentFileIndex < 0) {
            errors.add('Line $lineNo: INDEX declared with no active FILE.');
            continue;
          }
          final (idxToken, tsToken) = _splitFirstToken(rest);
          final idxNo = int.tryParse(idxToken);
          if (idxNo == null || idxNo < 0 || idxNo > 99) {
            errors.add('Line $lineNo: invalid INDEX number "$idxToken".');
            continue;
          }
          final ts = CueTimestamp.tryParse(tsToken);
          if (ts == null) {
            errors.add(
              'Line $lineNo: invalid INDEX timestamp "$tsToken" (expected MM:SS:FF with SS<60, FF<75).',
            );
            continue;
          }
          if (currentTrack.indices.containsKey(idxNo)) {
            errors.add(
              'Line $lineNo: duplicate INDEX ${idxNo.toString().padLeft(2, '0')} in track ${currentTrack.trackNumber}.',
            );
            continue;
          }
          currentTrack.indices[idxNo] = CueIndexPoint(
            indexNumber: idxNo,
            timestamp: ts,
            fileIndex: currentFileIndex,
          );

        case 'PREGAP':
          if (currentTrack == null) {
            errors.add('Line $lineNo: PREGAP declared outside of a TRACK.');
            continue;
          }
          final ts = CueTimestamp.tryParse(rest);
          if (ts == null) {
            errors.add('Line $lineNo: invalid PREGAP timestamp "$rest".');
            continue;
          }
          currentTrack.pregapDuration = ts;

        case 'POSTGAP':
          if (currentTrack == null) {
            errors.add('Line $lineNo: POSTGAP declared outside of a TRACK.');
            continue;
          }
          final ts = CueTimestamp.tryParse(rest);
          if (ts == null) {
            errors.add('Line $lineNo: invalid POSTGAP timestamp "$rest".');
            continue;
          }
          currentTrack.postgapDuration = ts;

        case 'ISRC':
          if (currentTrack == null) {
            errors.add('Line $lineNo: ISRC declared outside of a TRACK.');
            continue;
          }
          currentTrack.isrc = _unquote(rest);

        case 'FLAGS':
          if (currentTrack != null && rest.isNotEmpty) {
            currentTrack.flags.addAll(
              rest.split(RegExp(r'\s+')).where((s) => s.isNotEmpty),
            );
          }

        case 'CDTEXTFILE':
          // Recognized optional CUE command; ignored for V1 metadata.
          break;

        default:
          warnings.add('Line $lineNo: unrecognized CUE command "$keyword".');
      }
    }

    if (files.isEmpty) {
      errors.add('CUE sheet contains no valid FILE directives.');
    }
    if (trackBuilders.isEmpty) {
      errors.add('CUE sheet contains no TRACK entries.');
    }

    final builtTracks = <CueTrackEntry>[];
    for (final tb in trackBuilders) {
      final idx01 = tb.indices[1];
      if (tb.mode == 'AUDIO' && idx01 == null) {
        errors.add(
          'Audio TRACK ${tb.trackNumber} is missing required INDEX 01.',
        );
      }
      final primaryFileIndex = idx01?.fileIndex ?? tb.declaringFileIndex;
      builtTracks.add(tb.build(primaryFileIndex));
    }

    if (errors.isNotEmpty) {
      return CueParseResult(
        detectedEncoding: detectedEncoding,
        errors: List<String>.unmodifiable(errors),
        warnings: List<String>.unmodifiable(warnings),
      );
    }

    return CueParseResult(
      sheet: CueSheet(
        cueRelPath: normCuePath,
        detectedEncoding: detectedEncoding,
        title: sheetTitle,
        performer: sheetPerformer,
        songwriter: sheetSongwriter,
        catalog: sheetCatalog,
        genre: genre,
        dateRaw: dateRaw,
        year: year,
        discNumber: discNumber,
        totalDiscs: totalDiscs,
        comment: comment,
        discId: discId,
        remFields: Map<String, String>.unmodifiable(sheetRems),
        files: List<CueFileEntry>.unmodifiable(files),
        tracks: List<CueTrackEntry>.unmodifiable(builtTracks),
      ),
      detectedEncoding: detectedEncoding,
      warnings: List<String>.unmodifiable(warnings),
    );
  }

  /// Resolves half-open PCM frame intervals `[startFrame, endFrame)` for all
  /// `AUDIO` tracks in [sheet] using each referenced FILE's exact
  /// [CueAudioFileMetrics].
  ///
  /// Enforces Architecture §4 & §8 invariants:
  /// - Rejects non-exact (`!isExactFrameCount`) or non-positive `totalPcmFrames`
  ///   (never estimates from duration).
  /// - Computes every shared boundary ONCE using exact rational 75-fps math.
  /// - Enforces positive `cueTrackNo`, strictly non-overlapping half-open
  ///   intervals within each FILE, and valid `pregapStartFrame`
  ///   (`0 <= pregapStartFrame <= startFrame`).
  static CueResolutionResult resolveIntervals(
    CueSheet sheet,
    Map<String, CueAudioFileMetrics> fileMetricsByRelPath,
  ) {
    final errors = <String>[];
    final warnings = <String>[];

    final audioTracks = sheet.audioTracks;
    if (audioTracks.isEmpty) {
      return CueResolutionResult(
        sheet: sheet,
        errors: const <String>['CUE sheet contains no AUDIO tracks.'],
      );
    }

    // Group audio tracks by their primary FILE (the FILE holding INDEX 01).
    final tracksByFileIndex = <int, List<CueTrackEntry>>{};
    for (final track in audioTracks) {
      if (track.trackNumber <= 0) {
        errors.add('Track number must be positive (got ${track.trackNumber}).');
        continue;
      }
      if (track.index01 == null) {
        errors.add('Track ${track.trackNumber} is missing INDEX 01.');
        continue;
      }
      tracksByFileIndex
          .putIfAbsent(track.primaryFileIndex, () => <CueTrackEntry>[])
          .add(track);
    }

    final resolved = <ResolvedCueTrack>[];

    for (final entry in tracksByFileIndex.entries) {
      final fileIndex = entry.key;
      final fileTracks = entry.value;
      if (fileIndex < 0 || fileIndex >= sheet.files.length) {
        errors.add('Invalid FILE index $fileIndex referenced by track.');
        continue;
      }
      final fileEntry = sheet.files[fileIndex];
      final metrics = fileMetricsByRelPath[fileEntry.resolvedRelPath];
      if (metrics == null) {
        errors.add(
          'Missing probed audio metrics for FILE "${fileEntry.resolvedRelPath}".',
        );
        continue;
      }
      if (!metrics.isExactFrameCount) {
        errors.add(
          'Refusing to resolve CUE intervals from estimated duration for '
          '"${fileEntry.resolvedRelPath}"; exact container/decoded PCM frame '
          'count is required.',
        );
        continue;
      }
      if (metrics.sampleRate <= 0 || metrics.totalPcmFrames <= 0) {
        errors.add(
          'Invalid audio metrics (sampleRate=${metrics.sampleRate}, '
          'totalPcmFrames=${metrics.totalPcmFrames}) for '
          '"${fileEntry.resolvedRelPath}".',
        );
        continue;
      }

      final sr = metrics.sampleRate;
      final totalFrames = metrics.totalPcmFrames;

      // Pre-compute each track's startFrame ONCE so adjacent [start, end)
      // boundaries are identical without rounding drift.
      final starts = List<int>.filled(fileTracks.length, 0);
      final pregaps = List<int?>.filled(fileTracks.length, null);

      for (var i = 0; i < fileTracks.length; i++) {
        final tr = fileTracks[i];
        final idx01 = tr.index01!;
        starts[i] = idx01.timestamp.toPcmFrames(sr);

        final idx00 = tr.index00;
        if (idx00 != null && idx00.fileIndex == fileIndex) {
          pregaps[i] = idx00.timestamp.toPcmFrames(sr);
        }
      }

      var prevEndFrame = 0;
      var prevStartFrame = 0;

      for (var i = 0; i < fileTracks.length; i++) {
        final tr = fileTracks[i];
        final startFrame = starts[i];
        final endFrame =
            (i + 1 < fileTracks.length) ? starts[i + 1] : totalFrames;
        final pregapFrame = pregaps[i];

        if (startFrame < 0 || startFrame >= totalFrames) {
          errors.add(
            'Track ${tr.trackNumber}: startFrame $startFrame is out of bounds '
            '[0, $totalFrames) for "${fileEntry.resolvedRelPath}".',
          );
          continue;
        }
        if (endFrame <= startFrame || endFrame > totalFrames) {
          errors.add(
            'Track ${tr.trackNumber}: invalid or overlapping interval '
            '[$startFrame, $endFrame) within "${fileEntry.resolvedRelPath}" '
            '(totalFrames=$totalFrames).',
          );
          continue;
        }
        if (i > 0 && startFrame < prevEndFrame) {
          errors.add(
            'Track ${tr.trackNumber}: interval [$startFrame, $endFrame) '
            'overlaps previous track ending at $prevEndFrame in '
            '"${fileEntry.resolvedRelPath}".',
          );
          continue;
        }
        if (pregapFrame != null) {
          if (pregapFrame < 0 || pregapFrame > startFrame) {
            errors.add(
              'Track ${tr.trackNumber}: invalid pregapStartFrame $pregapFrame '
              '(must satisfy 0 <= pregap <= startFrame=$startFrame).',
            );
            continue;
          }
          if (i > 0 && pregapFrame < prevStartFrame) {
            errors.add(
              'Track ${tr.trackNumber}: pregapStartFrame $pregapFrame precedes '
              'previous track startFrame $prevStartFrame.',
            );
            continue;
          }
        }

        String? crossFilePregapPath;
        CueTimestamp? crossFilePregapTs;
        if (tr.index00 != null && tr.index00!.fileIndex != fileIndex) {
          final pfIdx = tr.index00!.fileIndex;
          if (pfIdx >= 0 && pfIdx < sheet.files.length) {
            crossFilePregapPath = sheet.files[pfIdx].resolvedRelPath;
            crossFilePregapTs = tr.index00!.timestamp;
          }
        }

        final frameLen = endFrame - startFrame;
        final durationMs = ((frameLen * 1000) + (sr ~/ 2)) ~/ sr;

        resolved.add(
          ResolvedCueTrack(
            cueTrackNo: tr.trackNumber,
            audioRelPath: fileEntry.resolvedRelPath,
            sampleRate: sr,
            startFrame: startFrame,
            endFrame: endFrame,
            pregapStartFrame: pregapFrame,
            crossFilePregapRelPath: crossFilePregapPath,
            crossFilePregapTimestamp: crossFilePregapTs,
            durationMs: durationMs,
            title: tr.title ?? '',
            performer: tr.performer ?? sheet.performer ?? '',
            songwriter: tr.songwriter ?? sheet.songwriter,
            isrc: tr.isrc,
            pregapDuration: tr.pregapDuration,
            postgapDuration: tr.postgapDuration,
            remFields: tr.remFields,
          ),
        );

        prevStartFrame = startFrame;
        prevEndFrame = endFrame;
      }
    }

    resolved.sort((a, b) => a.cueTrackNo.compareTo(b.cueTrackNo));

    if (errors.isNotEmpty) {
      return CueResolutionResult(
        sheet: sheet,
        errors: List<String>.unmodifiable(errors),
        warnings: List<String>.unmodifiable(warnings),
      );
    }

    return CueResolutionResult(
      sheet: sheet,
      tracks: List<ResolvedCueTrack>.unmodifiable(resolved),
      warnings: List<String>.unmodifiable(warnings),
    );
  }

  /// Generates a clean UTF-8 CUE sheet for CUE merge output (`N -> 1`),
  /// aligned with `CueTransformEngine.generateCueText` in Swift.
  static String generateCueSheet({
    required String audioFileName,
    required String fileType,
    required String albumTitle,
    String albumPerformer = '',
    String? albumSongwriter,
    String? catalog,
    String? genre,
    String? dateRaw,
    int? discNumber,
    int? totalDiscs,
    String? comment,
    String? discId,
    required int sampleRate,
    required List<CueSheetOutputTrack> tracks,
  }) {
    final safeAudioName = SafePathNormalizer.validateSingleSegment(
      audioFileName,
    );
    if (sampleRate <= 0) {
      throw RangeError.value(sampleRate, 'sampleRate', 'Must be > 0.');
    }
    if (tracks.isEmpty) {
      throw ArgumentError.value(
        tracks,
        'tracks',
        'At least one track is required to generate a CUE sheet.',
      );
    }

    String esc(String value) =>
        value.replaceAll('"', "'").replaceAll(RegExp(r'[\r\n]+'), ' ');

    final lines = <String>[];
    if (genre != null && genre.trim().isNotEmpty) {
      lines.add('REM GENRE "${esc(genre.trim())}"');
    }
    if (dateRaw != null && dateRaw.trim().isNotEmpty) {
      lines.add('REM DATE ${esc(dateRaw.trim())}');
    }
    if (discId != null && discId.trim().isNotEmpty) {
      lines.add('REM DISCID ${esc(discId.trim())}');
    }
    if (discNumber != null && discNumber > 0) {
      lines.add('REM DISCNUMBER $discNumber');
    }
    if (totalDiscs != null && totalDiscs > 0) {
      lines.add('REM TOTALDISCS $totalDiscs');
    }
    if (comment != null && comment.trim().isNotEmpty) {
      lines.add('REM COMMENT "${esc(comment.trim())}"');
    }
    if (catalog != null && catalog.trim().isNotEmpty) {
      lines.add('CATALOG ${esc(catalog.trim())}');
    }
    if (albumPerformer.trim().isNotEmpty) {
      lines.add('PERFORMER "${esc(albumPerformer.trim())}"');
    }
    if (albumSongwriter != null && albumSongwriter.trim().isNotEmpty) {
      lines.add('SONGWRITER "${esc(albumSongwriter.trim())}"');
    }
    lines.add('TITLE "${esc(albumTitle)}"');
    lines.add('FILE "${esc(safeAudioName)}" ${fileType.trim().toUpperCase()}');

    final sorted = List<CueSheetOutputTrack>.from(tracks)
      ..sort((a, b) => a.trackNumber.compareTo(b.trackNumber));

    for (final tr in sorted) {
      if (tr.trackNumber <= 0 || tr.trackNumber > 99) {
        throw RangeError.range(tr.trackNumber, 1, 99, 'trackNumber');
      }
      if (tr.startFrame < 0) {
        throw RangeError.value(tr.startFrame, 'startFrame', 'Must be >= 0.');
      }
      final pregap = tr.pregapStartFrame;
      if (pregap != null && (pregap < 0 || pregap > tr.startFrame)) {
        throw RangeError.value(
          pregap,
          'pregapStartFrame',
          'Must satisfy 0 <= pregapStartFrame <= startFrame.',
        );
      }

      lines.add('  TRACK ${tr.trackNumber.toString().padLeft(2, '0')} AUDIO');
      lines.add('    TITLE "${esc(tr.title)}"');
      if (tr.performer.trim().isNotEmpty) {
        lines.add('    PERFORMER "${esc(tr.performer.trim())}"');
      }
      if (tr.songwriter != null && tr.songwriter!.trim().isNotEmpty) {
        lines.add('    SONGWRITER "${esc(tr.songwriter!.trim())}"');
      }
      if (tr.isrc != null && tr.isrc!.trim().isNotEmpty) {
        lines.add('    ISRC ${esc(tr.isrc!.trim())}');
      }
      for (final rem in tr.remFields.entries) {
        lines.add('    REM ${rem.key.toUpperCase()} "${esc(rem.value)}"');
      }
      if (tr.pregapStartFrame != null && tr.pregapStartFrame! < tr.startFrame) {
        final ts00 =
            CueTimestamp.fromPcmFrames(tr.pregapStartFrame!, sampleRate);
        lines.add('    INDEX 00 ${ts00.format()}');
      }
      final ts01 = CueTimestamp.fromPcmFrames(tr.startFrame, sampleRate);
      lines.add('    INDEX 01 ${ts01.format()}');
    }

    return '${lines.join('\r\n')}\r\n';
  }

  static (String, String) _splitFirstToken(String line) {
    final trimmed = line.trim();
    if (trimmed.isEmpty) {
      return ('', '');
    }
    var idx = 0;
    while (idx < trimmed.length && !_isWhitespace(trimmed.codeUnitAt(idx))) {
      idx++;
    }
    final first = trimmed.substring(0, idx);
    final rest = trimmed.substring(idx).trim();
    return (first, rest);
  }

  static bool _isWhitespace(int codeUnit) =>
      codeUnit == 0x20 || codeUnit == 0x09;

  static String _unquote(String raw) {
    final trimmed = raw.trim();
    if (trimmed.length >= 2 &&
        trimmed.startsWith('"') &&
        trimmed.endsWith('"')) {
      return trimmed.substring(1, trimmed.length - 1);
    }
    return trimmed;
  }

  static (String, String)? _parseFileDirective(String rest) {
    final trimmed = rest.trim();
    if (trimmed.isEmpty) {
      return null;
    }
    if (trimmed.startsWith('"')) {
      final closeQuote = trimmed.indexOf('"', 1);
      if (closeQuote < 0) {
        return null;
      }
      final filePath = trimmed.substring(1, closeQuote);
      final fileType = trimmed.substring(closeQuote + 1).trim();
      if (filePath.isEmpty || fileType.isEmpty) {
        return null;
      }
      return (filePath, fileType);
    }
    // Unquoted FILE path: last whitespace-separated token is the FILE type.
    final lastSpace = trimmed.lastIndexOf(RegExp(r'\s+'));
    if (lastSpace <= 0) {
      return null;
    }
    final filePath = trimmed.substring(0, lastSpace).trim();
    final fileType = trimmed.substring(lastSpace).trim();
    if (filePath.isEmpty || fileType.isEmpty) {
      return null;
    }
    return (filePath, fileType);
  }

  static (int?, int?) _parseDiscSpec(String raw) {
    final trimmed = raw.trim();
    if (trimmed.contains('/')) {
      final parts = trimmed.split('/');
      if (parts.length == 2) {
        final d = int.tryParse(parts[0].trim());
        final t = int.tryParse(parts[1].trim());
        return (
          d != null && d > 0 ? d : null,
          t != null && t > 0 ? t : null,
        );
      }
    }
    final d = int.tryParse(trimmed);
    return (d != null && d > 0 ? d : null, null);
  }
}

class _TrackBuilder {
  _TrackBuilder({
    required this.trackNumber,
    required this.mode,
    required this.declaringFileIndex,
  });

  final int trackNumber;
  final String mode;
  final int declaringFileIndex;
  String? title;
  String? performer;
  String? songwriter;
  String? isrc;
  final List<String> flags = <String>[];
  CueTimestamp? pregapDuration;
  CueTimestamp? postgapDuration;
  final Map<int, CueIndexPoint> indices = <int, CueIndexPoint>{};
  final Map<String, String> remFields = <String, String>{};

  CueTrackEntry build(int primaryFileIndex) {
    return CueTrackEntry(
      trackNumber: trackNumber,
      mode: mode,
      primaryFileIndex: primaryFileIndex,
      title: title,
      performer: performer,
      songwriter: songwriter,
      isrc: isrc,
      flags: List<String>.unmodifiable(flags),
      pregapDuration: pregapDuration,
      postgapDuration: postgapDuration,
      indices: Map<int, CueIndexPoint>.unmodifiable(indices),
      remFields: Map<String, String>.unmodifiable(remFields),
    );
  }
}
