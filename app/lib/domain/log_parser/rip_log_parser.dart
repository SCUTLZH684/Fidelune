import 'dart:typed_data';

import 'package:collection/collection.dart';
import 'package:meta/meta.dart';

import '../lyrics/charset_and_lyrics.dart';

/// Detected CD ripper log format.
enum RipLogFormat {
  eac,
  xld,
  unknown,
}

/// High-level AccurateRip verification outcome extracted from a rip log.
enum AccurateRipStatus {
  verified,
  partiallyVerified,
  notPresentInDatabase,
  mismatch,
  unknown,
}

/// Aggregated AccurateRip summary for a ripped disc.
@immutable
class AccurateRipSummary {
  const AccurateRipSummary({
    required this.status,
    this.summaryText,
    this.accuratelyRippedCount,
    this.notFoundCount,
    this.mismatchCount,
    this.totalTrackCount,
    this.rawLines = const <String>[],
  });

  final AccurateRipStatus status;
  final String? summaryText;
  final int? accuratelyRippedCount;
  final int? notFoundCount;
  final int? mismatchCount;
  final int? totalTrackCount;
  final List<String> rawLines;

  static const _listEq = ListEquality<String>();

  @override
  bool operator ==(Object other) {
    return identical(this, other) ||
        other is AccurateRipSummary &&
            status == other.status &&
            summaryText == other.summaryText &&
            accuratelyRippedCount == other.accuratelyRippedCount &&
            notFoundCount == other.notFoundCount &&
            mismatchCount == other.mismatchCount &&
            totalTrackCount == other.totalTrackCount &&
            _listEq.equals(rawLines, other.rawLines);
  }

  @override
  int get hashCode => Object.hash(
        status,
        summaryText,
        accuratelyRippedCount,
        notFoundCount,
        mismatchCount,
        totalTrackCount,
        _listEq.hash(rawLines),
      );
}

/// Per-track TOC / CRC / AccurateRip details extracted from an EAC or XLD log.
@immutable
class RipLogTrackEntry {
  const RipLogTrackEntry({
    required this.trackNumber,
    this.filename,
    this.startTime,
    this.length,
    this.startSector,
    this.endSector,
    this.pregapLength,
    this.peakLevelPercent,
    this.trackQualityPercent,
    this.testCrc,
    this.copyCrc,
    this.accurateRipStatus,
    this.accurateRipConfidence,
    this.copyOk,
    this.readErrors,
  });

  final int trackNumber;
  final String? filename;
  final String? startTime;
  final String? length;
  final int? startSector;
  final int? endSector;
  final String? pregapLength;
  final double? peakLevelPercent;
  final double? trackQualityPercent;
  final String? testCrc;
  final String? copyCrc;
  final String? accurateRipStatus;
  final int? accurateRipConfidence;
  final bool? copyOk;
  final int? readErrors;

  /// True if both [testCrc] and [copyCrc] are present and equal; false if both
  /// are present and differ; `null` if Test & Copy was not used.
  bool? get crcMatched {
    if (testCrc == null || copyCrc == null) {
      return null;
    }
    return testCrc!.toUpperCase() == copyCrc!.toUpperCase();
  }

  @override
  bool operator ==(Object other) {
    return identical(this, other) ||
        other is RipLogTrackEntry &&
            trackNumber == other.trackNumber &&
            filename == other.filename &&
            startTime == other.startTime &&
            length == other.length &&
            startSector == other.startSector &&
            endSector == other.endSector &&
            pregapLength == other.pregapLength &&
            peakLevelPercent == other.peakLevelPercent &&
            trackQualityPercent == other.trackQualityPercent &&
            testCrc == other.testCrc &&
            copyCrc == other.copyCrc &&
            accurateRipStatus == other.accurateRipStatus &&
            accurateRipConfidence == other.accurateRipConfidence &&
            copyOk == other.copyOk &&
            readErrors == other.readErrors;
  }

  @override
  int get hashCode => Object.hash(
        trackNumber,
        filename,
        startTime,
        length,
        startSector,
        endSector,
        pregapLength,
        peakLevelPercent,
        trackQualityPercent,
        testCrc,
        copyCrc,
        accurateRipStatus,
        accurateRipConfidence,
        copyOk,
        readErrors,
      );
}

/// Read-only parsed result for an EAC / XLD / unknown CD rip `.log` file.
///
/// Always preserves [rawText] verbatim (even when format is [RipLogFormat.unknown]
/// or structured extraction fails) so the user can always inspect the log.
@immutable
class RipLogParseResult {
  const RipLogParseResult({
    required this.format,
    required this.rawText,
    this.detectedEncoding,
    this.decodeError,
    this.softwareVersion,
    this.ripDateRaw,
    this.artist,
    this.album,
    this.drive,
    this.extractionMode,
    this.readOffsetCorrection,
    this.accurateRipSummary,
    this.tracks = const <RipLogTrackEntry>[],
    this.hasChecksumSignature = false,
    this.hasErrors = false,
    this.parseWarnings = const <String>[],
  });

  final RipLogFormat format;

  /// Original decoded log text, always preserved verbatim.
  final String rawText;
  final String? detectedEncoding;
  final String? decodeError;
  final String? softwareVersion;
  final String? ripDateRaw;
  final String? artist;
  final String? album;
  final String? drive;
  final String? extractionMode;
  final String? readOffsetCorrection;
  final AccurateRipSummary? accurateRipSummary;
  final List<RipLogTrackEntry> tracks;
  final bool hasChecksumSignature;
  final bool hasErrors;
  final List<String> parseWarnings;

  bool get isKnownFormat => format != RipLogFormat.unknown;

  bool get hasStructuredMetadata =>
      isKnownFormat &&
      (album != null ||
          artist != null ||
          drive != null ||
          extractionMode != null ||
          tracks.isNotEmpty);
}

/// Read-only parser for Exact Audio Copy (EAC) and X Lossless Decoder (XLD)
/// rip log files (Architecture §7, Tech Stack Decision §1).
///
/// Never mutates input files and never throws on malformed logs; always
/// preserves `rawText` so users can read unsupported or corrupted logs.
abstract final class RipLogParser {
  static final RegExp _kTocRowPattern = RegExp(
    r'^\s*(\d+)\s*\|\s*([0-9:.]+)\s*\|\s*([0-9:.]+)\s*\|\s*(\d+)\s*\|\s*(\d+)\s*$',
  );
  static final RegExp _kTrackHeaderPattern = RegExp(
    r'^\s*Track\s+0*(\d+)\s*$',
    caseSensitive: false,
  );
  static final RegExp _kConfidencePattern = RegExp(
    r'confidence\s+(\d+)',
    caseSensitive: false,
  );
  static final RegExp _kCountAccuratelyRipped = RegExp(
    r'(\d+)\s+track\(s\)\s+accurately\s+ripped',
    caseSensitive: false,
  );
  static final RegExp _kCountNotPresent = RegExp(
    r'(\d+)\s+track\(s\)\s+not\s+present',
    caseSensitive: false,
  );
  static final RegExp _kCountMismatch = RegExp(
    r'(\d+)\s+track\(s\)\s+(?:could\s+not\s+be\s+verified|not\s+accurately\s+ripped)',
    caseSensitive: false,
  );
  static final RegExp _kHexCrc = RegExp(r'\b([0-9A-Fa-f]{8})\b');
  static final RegExp _kDoubleNumber = RegExp(r'([0-9]+(?:\.[0-9]+)?)');

  /// Decodes raw `.log` [bytes] (including UTF-16LE EAC logs, UTF-8 XLD logs,
  /// GBK/Shift_JIS logs) via [CharsetDecoderService] and parses the log.
  static RipLogParseResult parseBytes(
    Uint8List bytes, {
    String? uchardetHint,
    double? uchardetConfidence,
  }) {
    final decoded = CharsetDecoderService.decode(
      bytes,
      uchardetHint: uchardetHint,
      uchardetConfidence: uchardetConfidence,
    );
    if (!decoded.isSuccess) {
      return RipLogParseResult(
        format: RipLogFormat.unknown,
        rawText: '',
        detectedEncoding: decoded.detectedEncoding,
        decodeError: decoded.error ?? 'Failed to decode rip log bytes.',
        parseWarnings: <String>[
          decoded.error ?? 'Failed to decode rip log bytes.',
        ],
      );
    }
    return parseText(
      decoded.text!,
      detectedEncoding: decoded.detectedEncoding,
    );
  }

  /// Parses decoded rip log [rawText], preserving [rawText] verbatim regardless
  /// of format recognition or partial parse errors.
  static RipLogParseResult parseText(
    String rawText, {
    String? detectedEncoding,
  }) {
    final cleaned = rawText.startsWith('\uFEFF') ? rawText.substring(1) : rawText;
    if (cleaned.trim().isEmpty) {
      return RipLogParseResult(
        format: RipLogFormat.unknown,
        rawText: rawText,
        detectedEncoding: detectedEncoding,
        parseWarnings: const <String>['Rip log is empty.'],
      );
    }

    final lines = cleaned.split(RegExp(r'\r\n|\n|\r'));
    final format = detectFormat(cleaned);

    try {
      switch (format) {
        case RipLogFormat.eac:
          return _parseEac(
            rawText: rawText,
            lines: lines,
            detectedEncoding: detectedEncoding,
          );
        case RipLogFormat.xld:
          return _parseXld(
            rawText: rawText,
            lines: lines,
            detectedEncoding: detectedEncoding,
          );
        case RipLogFormat.unknown:
          return RipLogParseResult(
            format: RipLogFormat.unknown,
            rawText: rawText,
            detectedEncoding: detectedEncoding,
            parseWarnings: const <String>[
              'Unrecognized rip log format; raw log text preserved.',
            ],
          );
      }
    } on Object catch (e) {
      return RipLogParseResult(
        format: format,
        rawText: rawText,
        detectedEncoding: detectedEncoding,
        parseWarnings: <String>[
          'Structured rip log parsing failed ($e); raw log text preserved.',
        ],
      );
    }
  }

  /// Detects whether [text] is an EAC log, XLD log, or unknown format.
  static RipLogFormat detectFormat(String text) {
    final sample = text.length > 2048 ? text.substring(0, 2048) : text;
    final lower = sample.toLowerCase();
    if (lower.contains('x lossless decoder') ||
        lower.contains('xld extraction logfile')) {
      return RipLogFormat.xld;
    }
    if (lower.contains('exact audio copy') ||
        lower.contains('eac extraction logfile') ||
        sample.contains('EAC 抓取日志文件') ||
        sample.contains('EAC 抓轨日志')) {
      return RipLogFormat.eac;
    }
    return RipLogFormat.unknown;
  }

  static RipLogParseResult _parseEac({
    required String rawText,
    required List<String> lines,
    String? detectedEncoding,
  }) {
    String? softwareVersion;
    String? ripDateRaw;
    String? artist;
    String? album;
    String? drive;
    String? extractionMode;
    String? readOffsetCorrection;
    var hasChecksum = false;
    var hasErrors = false;
    final warnings = <String>[];

    final trackMap = <int, _TrackLogBuilder>{};
    final arSummaryLines = <String>[];
    var inArSummary = false;
    var expectingArtistAlbum = false;
    _TrackLogBuilder? currentTrack;

    for (var i = 0; i < lines.length; i++) {
      final line = lines[i];
      final trimmed = line.trim();
      if (trimmed.isEmpty) {
        if (inArSummary && arSummaryLines.isNotEmpty) {
          inArSummary = false;
        }
        continue;
      }

      if (softwareVersion == null &&
          trimmed.toLowerCase().startsWith('exact audio copy')) {
        softwareVersion = trimmed;
        continue;
      }

      if (trimmed.toLowerCase().startsWith('eac extraction logfile from')) {
        ripDateRaw = trimmed.substring('eac extraction logfile from'.length).trim();
        expectingArtistAlbum = true;
        continue;
      }
      if (trimmed.startsWith('EAC 抓取日志文件') || trimmed.startsWith('EAC 抓轨日志')) {
        ripDateRaw = trimmed;
        expectingArtistAlbum = true;
        continue;
      }

      if (expectingArtistAlbum && artist == null && album == null) {
        expectingArtistAlbum = false;
        final (a, b) = _splitArtistAlbum(trimmed);
        artist = a;
        album = b;
        continue;
      }

      if (trimmed.startsWith('==== Log checksum') ||
          trimmed.startsWith('==== 日志校验和')) {
        hasChecksum = true;
        continue;
      }

      if (trimmed.toLowerCase().contains('there were errors') ||
          trimmed.toLowerCase().contains('copy finished') &&
              trimmed.toLowerCase().contains('error')) {
        hasErrors = true;
      }

      // Header key:value pairs (before track sections)
      if (currentTrack == null) {
        final kv = _splitColonKv(trimmed);
        if (kv != null) {
          final keyLower = kv.$1.toLowerCase();
          final val = kv.$2;
          if (keyLower == 'used drive' || keyLower == '使用光驱') {
            drive = val;
            continue;
          }
          if (keyLower == 'read mode' || keyLower == '读取模式') {
            extractionMode = val;
            continue;
          }
          if (keyLower == 'combined read/write offset correction' ||
              keyLower == 'read offset correction' ||
              keyLower == '读取偏移校正') {
            readOffsetCorrection = val;
            continue;
          }
        }
      }

      // TOC row: Track | Start | Length | Start sector | End sector
      final tocMatch = _kTocRowPattern.firstMatch(trimmed);
      if (tocMatch != null) {
        final trackNo = int.tryParse(tocMatch.group(1)!);
        if (trackNo != null && trackNo > 0) {
          final tb = trackMap.putIfAbsent(
            trackNo,
            () => _TrackLogBuilder(trackNo),
          );
          tb.startTime = tocMatch.group(2);
          tb.length = tocMatch.group(3);
          tb.startSector = int.tryParse(tocMatch.group(4)!);
          tb.endSector = int.tryParse(tocMatch.group(5)!);
        }
        continue;
      }

      // Per-track header: "Track  1"
      final trackHeader = _kTrackHeaderPattern.firstMatch(trimmed);
      if (trackHeader != null) {
        inArSummary = false;
        final trackNo = int.tryParse(trackHeader.group(1)!);
        if (trackNo != null && trackNo > 0) {
          currentTrack = trackMap.putIfAbsent(
            trackNo,
            () => _TrackLogBuilder(trackNo),
          );
        }
        continue;
      }

      // End of status report / AccurateRip summary section
      if (trimmed.toLowerCase().startsWith('all tracks accurately ripped') ||
          trimmed.toLowerCase().startsWith('no tracks could be verified') ||
          trimmed.toLowerCase().startsWith('none of the tracks are present') ||
          _kCountAccuratelyRipped.hasMatch(trimmed) ||
          _kCountNotPresent.hasMatch(trimmed) ||
          _kCountMismatch.hasMatch(trimmed)) {
        currentTrack = null;
        inArSummary = true;
        arSummaryLines.add(trimmed);
        continue;
      }
      if (trimmed.toLowerCase().startsWith('end of status report')) {
        currentTrack = null;
        inArSummary = false;
        continue;
      }
      if (inArSummary) {
        if (trimmed.toLowerCase().startsWith('no errors occurred')) {
          inArSummary = false;
        } else {
          arSummaryLines.add(trimmed);
        }
        continue;
      }

      // Per-track properties
      if (currentTrack != null) {
        final lower = trimmed.toLowerCase();
        if (lower.startsWith('filename ')) {
          currentTrack.filename = trimmed.substring('filename '.length).trim();
        } else if (lower.startsWith('pre-gap length')) {
          currentTrack.pregapLength =
              trimmed.substring('pre-gap length'.length).trim();
        } else if (lower.startsWith('peak level')) {
          currentTrack.peakLevelPercent = _extractDouble(trimmed);
        } else if (lower.startsWith('track quality')) {
          currentTrack.trackQualityPercent = _extractDouble(trimmed);
        } else if (lower.startsWith('test crc')) {
          currentTrack.testCrc = _extractHexCrc(trimmed);
        } else if (lower.startsWith('copy crc')) {
          currentTrack.copyCrc = _extractHexCrc(trimmed);
        } else if (lower.startsWith('accurately ripped')) {
          currentTrack.accurateRipStatus = trimmed;
          currentTrack.accurateRipConfidence = _extractConfidence(trimmed);
        } else if (lower.startsWith('track not present in accuraterip') ||
            lower.startsWith('cannot be verified as accurate') ||
            lower.startsWith('track not accurately ripped')) {
          currentTrack.accurateRipStatus = trimmed;
        } else if (lower == 'copy ok') {
          currentTrack.copyOk = true;
        } else if (lower.startsWith('copy aborted') ||
            lower.startsWith('suspicious position') ||
            lower.startsWith('timing problem') ||
            lower.startsWith('sync error')) {
          currentTrack.copyOk = false;
          hasErrors = true;
        }
      }
    }

    final tracks = _buildSortedTracks(trackMap);
    final arSummary = _buildAccurateRipSummary(
      summaryLines: arSummaryLines,
      tracks: tracks,
    );

    if (tracks.isEmpty && drive == null && extractionMode == null) {
      warnings.add(
        'EAC header detected, but no track table or drive metadata was extracted.',
      );
    }

    return RipLogParseResult(
      format: RipLogFormat.eac,
      rawText: rawText,
      detectedEncoding: detectedEncoding,
      softwareVersion: softwareVersion,
      ripDateRaw: ripDateRaw,
      artist: artist,
      album: album,
      drive: drive,
      extractionMode: extractionMode,
      readOffsetCorrection: readOffsetCorrection,
      accurateRipSummary: arSummary,
      tracks: tracks,
      hasChecksumSignature: hasChecksum,
      hasErrors: hasErrors,
      parseWarnings: List<String>.unmodifiable(warnings),
    );
  }

  static RipLogParseResult _parseXld({
    required String rawText,
    required List<String> lines,
    String? detectedEncoding,
  }) {
    String? softwareVersion;
    String? ripDateRaw;
    String? artist;
    String? album;
    String? drive;
    String? extractionMode;
    String? readOffsetCorrection;
    var hasChecksum = false;
    var hasErrors = false;
    final warnings = <String>[];

    final trackMap = <int, _TrackLogBuilder>{};
    final arSummaryLines = <String>[];
    var inArSummary = false;
    var expectingArtistAlbum = false;
    _TrackLogBuilder? currentTrack;

    for (var i = 0; i < lines.length; i++) {
      final trimmed = lines[i].trim();
      if (trimmed.isEmpty) {
        continue;
      }

      if (softwareVersion == null &&
          trimmed.toLowerCase().startsWith('x lossless decoder')) {
        softwareVersion = trimmed;
        continue;
      }

      if (trimmed.toLowerCase().startsWith('xld extraction logfile from')) {
        ripDateRaw =
            trimmed.substring('xld extraction logfile from'.length).trim();
        expectingArtistAlbum = true;
        continue;
      }

      if (expectingArtistAlbum && artist == null && album == null) {
        expectingArtistAlbum = false;
        final (a, b) = _splitArtistAlbum(trimmed);
        artist = a;
        album = b;
        continue;
      }

      if (trimmed.startsWith('-----BEGIN XLD SIGNATURE-----')) {
        hasChecksum = true;
        inArSummary = false;
        continue;
      }

      if (trimmed.toLowerCase().startsWith('accuraterip summary')) {
        currentTrack = null;
        inArSummary = true;
        continue;
      }
      if (trimmed.toLowerCase().startsWith('end of status report') ||
          trimmed.toLowerCase().startsWith('no errors occurred')) {
        inArSummary = false;
        currentTrack = null;
        continue;
      }
      final trackHeader = _kTrackHeaderPattern.firstMatch(trimmed);
      if (trackHeader != null) {
        inArSummary = false;
        final trackNo = int.tryParse(trackHeader.group(1)!);
        if (trackNo != null && trackNo > 0) {
          currentTrack = trackMap.putIfAbsent(
            trackNo,
            () => _TrackLogBuilder(trackNo),
          );
        }
        continue;
      }

      if (inArSummary) {
        if (trimmed.toLowerCase().startsWith('all tracks') ||
            trimmed.toLowerCase().startsWith('track ') ||
            trimmed.toLowerCase().contains('accurately ripped') ||
            trimmed.toLowerCase().contains('not found') ||
            trimmed.toLowerCase().contains('mismatch')) {
          arSummaryLines.add(trimmed);
          continue;
        }
      }

      final tocMatch = _kTocRowPattern.firstMatch(trimmed);
      if (tocMatch != null) {
        final trackNo = int.tryParse(tocMatch.group(1)!);
        if (trackNo != null && trackNo > 0) {
          final tb = trackMap.putIfAbsent(
            trackNo,
            () => _TrackLogBuilder(trackNo),
          );
          tb.startTime = tocMatch.group(2);
          tb.length = tocMatch.group(3);
          tb.startSector = int.tryParse(tocMatch.group(4)!);
          tb.endSector = int.tryParse(tocMatch.group(5)!);
        }
        continue;
      }

      final kv = _splitColonKv(trimmed);
      if (currentTrack == null && kv != null) {
        final keyLower = kv.$1.toLowerCase();
        final val = kv.$2;
        if (keyLower == 'used drive') {
          drive = val;
        } else if (keyLower == 'ripper mode') {
          extractionMode = val;
        } else if (keyLower == 'read offset correction') {
          readOffsetCorrection = val;
        }
        continue;
      }

      if (currentTrack != null) {
        final lower = trimmed.toLowerCase();
        if (lower.startsWith('->')) {
          final statusLine = trimmed.substring(2).trim();
          currentTrack.accurateRipStatus = statusLine;
          currentTrack.accurateRipConfidence = _extractConfidence(statusLine);
          continue;
        }
        if (kv != null) {
          final keyLower = kv.$1.toLowerCase();
          final val = kv.$2;
          if (keyLower == 'filename') {
            currentTrack.filename = val;
          } else if (keyLower == 'pre-gap length') {
            currentTrack.pregapLength = val;
          } else if (keyLower == 'crc32 hash (test run)') {
            currentTrack.testCrc = _extractHexCrc(val);
          } else if (keyLower == 'crc32 hash') {
            currentTrack.copyCrc = _extractHexCrc(val);
          } else if (keyLower == 'read error') {
            final count = int.tryParse(val.trim());
            currentTrack.readErrors = count;
            if (count != null && count > 0) {
              hasErrors = true;
              currentTrack.copyOk = false;
            } else if (count == 0) {
              currentTrack.copyOk ??= true;
            }
          }
        }
      }
    }

    final tracks = _buildSortedTracks(trackMap);
    final arSummary = _buildAccurateRipSummary(
      summaryLines: arSummaryLines,
      tracks: tracks,
    );

    if (tracks.isEmpty && drive == null && extractionMode == null) {
      warnings.add(
        'XLD header detected, but no track table or drive metadata was extracted.',
      );
    }

    return RipLogParseResult(
      format: RipLogFormat.xld,
      rawText: rawText,
      detectedEncoding: detectedEncoding,
      softwareVersion: softwareVersion,
      ripDateRaw: ripDateRaw,
      artist: artist,
      album: album,
      drive: drive,
      extractionMode: extractionMode,
      readOffsetCorrection: readOffsetCorrection,
      accurateRipSummary: arSummary,
      tracks: tracks,
      hasChecksumSignature: hasChecksum,
      hasErrors: hasErrors,
      parseWarnings: List<String>.unmodifiable(warnings),
    );
  }

  static List<RipLogTrackEntry> _buildSortedTracks(
    Map<int, _TrackLogBuilder> trackMap,
  ) {
    final keys = trackMap.keys.toList()..sort();
    return List<RipLogTrackEntry>.unmodifiable(
      keys.map((k) => trackMap[k]!.build()),
    );
  }

  static AccurateRipSummary? _buildAccurateRipSummary({
    required List<String> summaryLines,
    required List<RipLogTrackEntry> tracks,
  }) {
    if (summaryLines.isEmpty &&
        tracks.every((t) => t.accurateRipStatus == null)) {
      return null;
    }

    var verifiedCount = 0;
    var notFoundCount = 0;
    var mismatchCount = 0;
    var explicitCounts = false;

    for (final line in summaryLines) {
      final mAcc = _kCountAccuratelyRipped.firstMatch(line);
      if (mAcc != null) {
        verifiedCount = int.tryParse(mAcc.group(1)!) ?? verifiedCount;
        explicitCounts = true;
      }
      final mNot = _kCountNotPresent.firstMatch(line);
      if (mNot != null) {
        notFoundCount = int.tryParse(mNot.group(1)!) ?? notFoundCount;
        explicitCounts = true;
      }
      final mMis = _kCountMismatch.firstMatch(line);
      if (mMis != null) {
        mismatchCount = int.tryParse(mMis.group(1)!) ?? mismatchCount;
        explicitCounts = true;
      }
    }

    if (!explicitCounts && tracks.isNotEmpty) {
      for (final tr in tracks) {
        final s = tr.accurateRipStatus?.toLowerCase();
        if (s == null) {
          continue;
        }
        if (s.contains('accurately ripped') && !s.contains('not accurately')) {
          verifiedCount++;
        } else if (s.contains('not present') || s.contains('not found')) {
          notFoundCount++;
        } else if (s.contains('cannot be verified') ||
            s.contains('mismatch') ||
            s.contains('not accurately')) {
          mismatchCount++;
        }
      }
    }

    final joinedLower = summaryLines.join('\n').toLowerCase();
    final AccurateRipStatus status;
    if (joinedLower.contains('all tracks accurately ripped') ||
        (tracks.isNotEmpty &&
            verifiedCount == tracks.length &&
            mismatchCount == 0 &&
            notFoundCount == 0)) {
      status = AccurateRipStatus.verified;
    } else if (mismatchCount > 0 && verifiedCount == 0) {
      status = AccurateRipStatus.mismatch;
    } else if (verifiedCount > 0) {
      status = (mismatchCount > 0 || notFoundCount > 0)
          ? AccurateRipStatus.partiallyVerified
          : AccurateRipStatus.verified;
    } else if (joinedLower.contains('none of the tracks are present') ||
        notFoundCount > 0) {
      status = AccurateRipStatus.notPresentInDatabase;
    } else if (joinedLower.contains('no tracks could be verified')) {
      status = AccurateRipStatus.mismatch;
    } else {
      status = AccurateRipStatus.unknown;
    }

    final totalCount = tracks.isNotEmpty
        ? tracks.length
        : (verifiedCount + notFoundCount + mismatchCount > 0
            ? verifiedCount + notFoundCount + mismatchCount
            : null);

    return AccurateRipSummary(
      status: status,
      summaryText: summaryLines.isNotEmpty ? summaryLines.join('\n') : null,
      accuratelyRippedCount: verifiedCount,
      notFoundCount: notFoundCount,
      mismatchCount: mismatchCount,
      totalTrackCount: totalCount,
      rawLines: List<String>.unmodifiable(summaryLines),
    );
  }

  static (String?, String?) _splitArtistAlbum(String line) {
    final sep = line.indexOf(' / ');
    if (sep > 0) {
      final artist = line.substring(0, sep).trim();
      final album = line.substring(sep + 3).trim();
      return (
        artist.isEmpty ? null : artist,
        album.isEmpty ? null : album,
      );
    }
    return (null, line.trim().isEmpty ? null : line.trim());
  }

  static (String, String)? _splitColonKv(String line) {
    final idx = line.indexOf(':');
    if (idx <= 0) {
      return null;
    }
    final key = line.substring(0, idx).trim();
    final value = line.substring(idx + 1).trim();
    if (key.isEmpty) {
      return null;
    }
    return (key, value);
  }

  static String? _extractHexCrc(String text) {
    final match = _kHexCrc.firstMatch(text);
    return match?.group(1)?.toUpperCase();
  }

  static double? _extractDouble(String text) {
    final match = _kDoubleNumber.firstMatch(text);
    return match == null ? null : double.tryParse(match.group(1)!);
  }

  static int? _extractConfidence(String text) {
    final match = _kConfidencePattern.firstMatch(text);
    return match == null ? null : int.tryParse(match.group(1)!);
  }
}

class _TrackLogBuilder {
  _TrackLogBuilder(this.trackNumber);

  final int trackNumber;
  String? filename;
  String? startTime;
  String? length;
  int? startSector;
  int? endSector;
  String? pregapLength;
  double? peakLevelPercent;
  double? trackQualityPercent;
  String? testCrc;
  String? copyCrc;
  String? accurateRipStatus;
  int? accurateRipConfidence;
  bool? copyOk;
  int? readErrors;

  RipLogTrackEntry build() {
    return RipLogTrackEntry(
      trackNumber: trackNumber,
      filename: filename,
      startTime: startTime,
      length: length,
      startSector: startSector,
      endSector: endSector,
      pregapLength: pregapLength,
      peakLevelPercent: peakLevelPercent,
      trackQualityPercent: trackQualityPercent,
      testCrc: testCrc,
      copyCrc: copyCrc,
      accurateRipStatus: accurateRipStatus,
      accurateRipConfidence: accurateRipConfidence,
      copyOk: copyOk,
      readErrors: readErrors,
    );
  }
}
