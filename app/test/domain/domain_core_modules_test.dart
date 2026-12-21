import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:charset/charset.dart' as cs;
import 'package:fidelune/domain/cue/cue_parser.dart';
import 'package:fidelune/domain/identity/path_and_identity.dart';
import 'package:fidelune/domain/log_parser/rip_log_parser.dart';
import 'package:fidelune/domain/lyrics/charset_and_lyrics.dart';
import 'package:fidelune/platform/local_desktop_gateways.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('SafePathNormalizer & normalizeName', () {
    test('normalizes valid relative paths and NFC-composes NFD segments', () {
      // NFD: e + U+0301, か + U+3099, Hangul Jamo 한글
      const nfd = 'Cafe\u0301/か\u3099/\u1112\u1161\u11AB\u1100\u1173\u11AF.flac';
      final parsed = SafePathNormalizer.parse(nfd);
      expect(parsed.normalizedPath, 'Café/が/한글.flac');
      expect(parsed.rawSpelling, nfd);
      expect(parsed.hasDistinctSpelling, isTrue);
      expect(parsed.segments, const ['Café', 'が', '한글.flac']);
      expect(SafePathNormalizer.parentFolder(parsed.normalizedPath), 'Café/が');
      expect(SafePathNormalizer.fileName(parsed.normalizedPath), '한글.flac');
      expect(SafePathNormalizer.fileStem(parsed.normalizedPath), '한글');
      expect(SafePathNormalizer.fileExtension(parsed.normalizedPath), '.flac');
      expect(
        SafePathNormalizer.fileExtensionWithoutDot(parsed.normalizedPath),
        'flac',
      );
    });

    test('rejects forbidden paths per Architecture §2', () {
      const invalidPaths = [
        '',
        '/abs/path.flac',
        'trailing/slash/',
        'empty//segment.flac',
        '.',
        '..',
        './track.flac',
        '../escape.flac',
        'album/../other.flac',
        r'win\path.flac',
        'C:/Windows/track.flac',
        'file:///etc/passwd',
        'nul\u0000byte.flac',
        'line\nbreak.flac',
      ];
      for (final p in invalidPaths) {
        expect(
          SafePathNormalizer.isValid(p),
          isFalse,
          reason: 'Expected "$p" to be rejected',
        );
      }
      // Root anchor allowed only when allowRoot: true
      expect(SafePathNormalizer.normalize('', allowRoot: true), '');
      expect(SafePathNormalizer.parentFolder('top.flac'), '');
      expect(SafePathNormalizer.fileStem('.hidden'), '.hidden');
      expect(SafePathNormalizer.fileExtension('.hidden'), '');
    });

    test('resolveRelative & reparentPrefix stay strictly within Music/', () {
      expect(
        SafePathNormalizer.resolveRelative('Artist/Album', 'image.flac'),
        'Artist/Album/image.flac',
      );
      expect(
        SafePathNormalizer.resolveRelative('', 'image.flac'),
        'image.flac',
      );
      expect(
        () => SafePathNormalizer.resolveRelative('Artist/Album', '../escape.flac'),
        throwsA(isA<SafePathException>()),
      );
      expect(
        SafePathNormalizer.isDescendantOf('Artist/Album/01.flac', 'Artist'),
        isTrue,
      );
      expect(
        SafePathNormalizer.isDescendantOf('Artist2/01.flac', 'Artist'),
        isFalse,
      );
      expect(
        SafePathNormalizer.reparentPrefix(
          'Old/Sub/01.flac',
          'Old',
          'New/Moved',
        ),
        'New/Moved/Sub/01.flac',
      );
    });

    test('normalizeName trims, collapses whitespace, NFC-normalizes, and folds case', () {
      final nn = NormalizedName.fromRaw('  Cafe\u0301   del   Mar  ');
      expect(nn.display, '  Cafe\u0301   del   Mar  ');
      expect(nn.normalized, 'café del mar');
      expect(normalizeName('  a\u3000\tb  '), 'a b');
    });
  });

  group('OriginKeyBuilder', () {
    test('builds unambiguous injective typed keys and round-trips parse', () {
      final k1 = OriginKeyBuilder.nativeDir(
        'A|B=C/Album',
        'Title|With:Special=Chars',
        'd=1|x',
      );
      final k2 = OriginKeyBuilder.nativeDir(
        'A',
        'B=C/Album|Title',
        'With:Special=Chars|d=1|x',
      );
      expect(k1, isNot(equals(k2)));

      final parsed = OriginKeyBuilder.tryParse(k1);
      expect(parsed, isNotNull);
      expect(parsed!.kind, OriginKeyKind.nativeDir);
      expect(parsed.folderRelPath, 'A|B=C/Album');
      expect(parsed.albumTagNorm, 'title|with:special=chars');
      expect(parsed.discriminator, 'd=1|x');

      final cueKey = OriginKeyBuilder.nativeCue('Classical/Disc1.cue', 'disc1');
      final parsedCue = OriginKeyBuilder.tryParse(cueKey)!;
      expect(parsedCue.kind, OriginKeyKind.nativeCue);
      expect(parsedCue.cueRelPath, 'Classical/Disc1.cue');

      final customKey = OriginKeyBuilder.customFolder('My Mix/Jazz');
      expect(
        OriginKeyBuilder.reparentDirectoryPrefix(
          customKey,
          'My Mix',
          'Archive/Mix',
        ),
        OriginKeyBuilder.customFolder('Archive/Mix/Jazz'),
      );

      final anchorKey = OriginKeyBuilder.restoreAnchor('group-uuid-123');
      expect(OriginKeyBuilder.tryParse(anchorKey)!.groupId, 'group-uuid-123');
    });
  });

  group('AudioBadgeClassifier (P2 A & P7 A)', () {
    test('classifies tracks strictly per P2 A', () {
      // Exact CD: lossless PCM 44.1kHz / 16-bit
      expect(
        AudioBadgeClassifier.classifyTrack(
          isLossless: true,
          isDsd: false,
          sampleRate: 44100,
          bitDepth: 16,
        ),
        'cd',
      );
      // Hi-Res: > 44.1kHz OR > 16-bit
      expect(
        AudioBadgeClassifier.classifyTrack(
          isLossless: true,
          isDsd: false,
          sampleRate: 48000,
          bitDepth: 16,
        ),
        'hi_res',
      );
      expect(
        AudioBadgeClassifier.classifyTrack(
          isLossless: true,
          isDsd: false,
          sampleRate: 44100,
          bitDepth: 24,
        ),
        'hi_res',
      );
      expect(
        AudioBadgeClassifier.classifyTrack(
          isLossless: true,
          isDsd: false,
          sampleRate: 32000,
          bitDepth: 24,
        ),
        'hi_res',
      );
      // None: lossy, DSD, missing bitDepth, sub-CD
      expect(
        AudioBadgeClassifier.classifyTrack(
          isLossless: false,
          isDsd: false,
          sampleRate: 48000,
          bitDepth: 16,
        ),
        'none',
      );
      expect(
        AudioBadgeClassifier.classifyTrack(
          isLossless: true,
          isDsd: true,
          sampleRate: 2822400,
          bitDepth: 1,
        ),
        'none',
      );
      expect(
        AudioBadgeClassifier.classifyTrack(
          isLossless: true,
          isDsd: false,
          sampleRate: 96000,
          bitDepth: null,
        ),
        'none',
      );
      expect(
        AudioBadgeClassifier.classifyTrack(
          isLossless: true,
          isDsd: false,
          sampleRate: 22050,
          bitDepth: 16,
        ),
        'none',
      );
    });

    test('aggregates album badge bitmask per P7 A', () {
      expect(AudioBadgeClassifier.aggregateAlbumBadgeFlags(const []), 0);
      expect(AudioBadgeClassifier.aggregateAlbumBadgeFlags(const ['none']), 0);
      expect(AudioBadgeClassifier.aggregateAlbumBadgeFlags(const ['cd']), 1);
      expect(AudioBadgeClassifier.aggregateAlbumBadgeFlags(const ['hi_res']), 2);
      expect(
        AudioBadgeClassifier.aggregateAlbumBadgeFlags(const ['cd', 'hi_res']),
        3,
      );
    });
  });

  group('ContentHashing (4pt_192k_v1 alignment)', () {
    test('matches LocalSandboxFileGateway 100% identically for small & large files', () async {
      final tempDir = await Directory.systemTemp.createTemp('fidelune_hash_test_');
      try {
        final gateway = LocalSandboxFileGateway(sandboxRoot: tempDir);
        await gateway.initializeSandboxLayout();

        for (final size in [0, 1024, 196608, 196609, 500003]) {
          final bytes = Uint8List(size);
          for (var i = 0; i < size; i++) {
            bytes[i] = (i * 31 + 17) & 0xFF;
          }
          final rel = 'sample_$size.bin';
          final file = File('${gateway.musicRootDir.path}${Platform.pathSeparator}$rel');
          await file.writeAsBytes(bytes, flush: true);

          final gw = await gateway.computeHashes(
            rel,
            computeQuickHash: true,
            computeFullHash: true,
          );
          final domainBoth = await ContentHashing.computeFileHashesSafely(file);
          final domainMemQuick =
              ContentHashing.computeQuickHash4pt192kFromBytes(bytes);
          final domainMemFull = ContentHashing.computeSha256FromBytes(bytes);

          expect(domainBoth.quickHash, gw.quickContentHash, reason: 'size=$size');
          expect(domainBoth.fullHash, gw.fullContentHash, reason: 'size=$size');
          expect(domainMemQuick, gw.quickContentHash, reason: 'size=$size');
          expect(domainMemFull, gw.fullContentHash, reason: 'size=$size');
        }
      } finally {
        await tempDir.delete(recursive: true);
      }
    });
  });

  group('DiscFolderClassifier (P3 B)', () {
    test('detects canonical sibling disc folders and rejects non-canonical or root', () {
      expect(DiscFolderClassifier.extractDiscNumber('CD1'), 1);
      expect(DiscFolderClassifier.extractDiscNumber('CD 02'), 2);
      expect(DiscFolderClassifier.extractDiscNumber('Disc 3'), 3);
      expect(DiscFolderClassifier.extractDiscNumber('Disk-04'), 4);
      expect(DiscFolderClassifier.extractDiscNumber('CD 1 of 2'), 1);
      expect(DiscFolderClassifier.parse('CD 1 of 2')!.discTotal, 2);
      expect(DiscFolderClassifier.extractDiscNumber('CD0'), isNull);
      expect(DiscFolderClassifier.extractDiscNumber('Bonus Tracks'), isNull);

      final split = DiscFolderClassifier.splitDiscFolderPath('Mahler/Sym5/CD 2');
      expect(split, isNotNull);
      expect(split!.albumParentRelPath, 'Mahler/Sym5');
      expect(split.disc.discNumber, 2);
      // Direct root child CD1 is rejected per §2 ("同一非根专辑目录下")
      expect(DiscFolderClassifier.splitDiscFolderPath('CD1'), isNull);
    });
  });

  group('CharsetDecoderService, LyricsParser, and LyricsResolver', () {
    test('distinguishes empty file from unreadable binary encoding failure', () {
      final emptyRes = CharsetDecoderService.decode(Uint8List(0));
      expect(emptyRes.isSuccess, isTrue);
      expect(emptyRes.isEmpty, isTrue);
      expect(emptyRes.text, '');
      expect(emptyRes.error, isNull);

      // Invalid bytes containing NUL / disallowed control bytes fail cleanly
      final badBytes = Uint8List.fromList([0xFF, 0x81, 0x00, 0x01, 0x8D, 0x90]);
      final failRes = CharsetDecoderService.decode(badBytes);
      expect(failRes.isSuccess, isFalse);
      expect(failRes.hasError, isTrue);
      expect(failRes.text, isNull);
    });

    test('decodes BOM UTF-8/UTF-16/UTF-32, GBK, 4-byte GB18030, Shift_JIS, Windows-1252', () {
      // UTF-8 BOM
      final utf8Bom = Uint8List.fromList([0xEF, 0xBB, 0xBF, ...utf8.encode('你好')]);
      final r1 = CharsetDecoderService.decode(utf8Bom);
      expect(r1.text, '你好');
      expect(r1.detectedEncoding, 'utf-8-bom');

      // UTF-16LE BOM ("Hi")
      final utf16Le = Uint8List.fromList([0xFF, 0xFE, 0x48, 0x00, 0x69, 0x00]);
      final r2 = CharsetDecoderService.decode(utf16Le);
      expect(r2.text, 'Hi');
      expect(r2.detectedEncoding, 'utf-16le');

      // UTF-32BE BOM ("A")
      final utf32Be = Uint8List.fromList([0x00, 0x00, 0xFE, 0xFF, 0x00, 0x00, 0x00, 0x41]);
      final r3 = CharsetDecoderService.decode(utf32Be);
      expect(r3.text, 'A');
      expect(r3.detectedEncoding, 'utf-32be');

      // GB18030 with 2-byte GBK + 4-byte BMP (U+00A5 ¥? wait U+00E9 é = 0x81 0x30 0x89 0x38? Let's test U+20000 𠀀 = 0x95 0x32 0x82 0x36 + U+1D11E 𝄞)
      // Pointer for U+1D11E: (0x1D11E - 0x10000) + 189000 = 53534 + 189000 = 242534
      // 242534: b4 = 0x30 + 4 = 0x34, q=24253; b3 = 0x81 + (24253 % 126 = 61) = 0xBE, q=192;
      //         b2 = 0x30 + 2 = 0x32, q=19; b1 = 0x81 + 19 = 0x94
      final gbkChinese = cs.gbk.encode('中文测试');
      final gb18030Bytes = Uint8List.fromList([
        ...gbkChinese,
        0x95, 0x32, 0x82, 0x36, // U+20000 𠀀
        0x94, 0x32, 0xBE, 0x34, // U+1D11E 𝄞
      ]);
      final r4 = CharsetDecoderService.decode(gb18030Bytes);
      expect(r4.isSuccess, isTrue);
      expect(r4.detectedEncoding, 'gb18030');
      expect(r4.text, '中文测试\u{20000}\u{1D11E}');

      // Shift_JIS (Japanese Kana + Kanji)
      final sjisBytes = Uint8List.fromList(cs.shiftJis.encode('君の名は ありがとう'));
      final r5 = CharsetDecoderService.decode(sjisBytes);
      expect(r5.isSuccess, isTrue);
      expect(r5.detectedEncoding, 'shift_jis');
      expect(r5.text, '君の名は ありがとう');

      // Windows-1252 (Café — 0xE9)
      final winBytes = Uint8List.fromList(cs.windows1252.encode('Café — “Test”'));
      final r6 = CharsetDecoderService.decode(
        winBytes,
        uchardetHint: 'windows-1252',
      );
      expect(r6.isSuccess, isTrue);
      expect(r6.detectedEncoding, 'windows-1252');
      expect(r6.text, 'Café — “Test”');
    });

    test('LyricsParser handles multi-timestamps, offset, metadata, translations, and plain text', () {
      const lrc = '''
[ar:Hikaru Utada]
[ti:First Love]
[al:First Love]
[offset:+500]
[00:12.00][01:05.500]Chorus line
[00:05.50]Opening JP
[00:05.50]开场中文翻译
''';
      final parsed = LyricsParser.parse(lrc);
      expect(parsed.isSynced, isTrue);
      expect(parsed.artist, 'Hikaru Utada');
      expect(parsed.title, 'First Love');
      expect(parsed.album, 'First Love');
      expect(parsed.offsetMs, 500);
      expect(parsed.lines.length, 3);
      // Chronologically sorted and offset-shifted (-500ms)
      expect(parsed.lines[0].timestampMs, 5000);
      expect(parsed.lines[0].text, 'Opening JP');
      expect(parsed.lines[0].translations, const ['开场中文翻译']);
      expect(parsed.lines[1].timestampMs, 11500);
      expect(parsed.lines[1].text, 'Chorus line');
      expect(parsed.lines[2].timestampMs, 65000);
      expect(parsed.lines[2].text, 'Chorus line');
      expect(parsed.activeLineIndexAt(4999), -1);
      expect(parsed.activeLineIndexAt(5000), 0);
      expect(parsed.activeLineIndexAt(12000), 1);

      final plain = LyricsParser.parse('Line one\nLine two');
      expect(plain.isSynced, isFalse);
      expect(plain.lines.length, 2);
      expect(plain.lines[0].timestampMs, isNull);
    });

    test('LyricsResolver enforces strict priority and ambiguity detection', () {
      // 1. Manual imported wins over embedded and external
      final sel1 = LyricsResolver.selectSource(
        trackAudioRelPath: 'Artist/Album/01 Song.flac',
        manualImportedFilename: 'manual_uuid.lrc',
        embeddedLyrics: 'Embedded text',
        externalCandidateRelPaths: const ['Artist/Album/01 Song.lrc'],
      );
      expect(sel1.sourceKind, LyricsSourceKind.manualImported);

      // 2. Embedded wins over external
      final sel2 = LyricsResolver.selectSource(
        trackAudioRelPath: 'Artist/Album/01 Song.flac',
        embeddedLyrics: 'Embedded text',
        externalCandidateRelPaths: const ['Artist/Album/01 Song.lrc'],
      );
      expect(sel2.sourceKind, LyricsSourceKind.embedded);

      // 3. External .lrc wins over .txt
      final sel3 = LyricsResolver.selectSource(
        trackAudioRelPath: 'Artist/Album/01 Song.flac',
        externalCandidateRelPaths: const [
          'Artist/Album/01 Song.txt',
          'Artist/Album/01 Song.lrc',
          'OtherDir/01 Song.lrc',
        ],
      );
      expect(sel3.sourceKind, LyricsSourceKind.externalAuto);
      expect(sel3.resolvedExternalRelPath, 'Artist/Album/01 Song.lrc');

      // 4. Multiple conflicting .lrc files flag ambiguity
      final sel4 = LyricsResolver.selectSource(
        trackAudioRelPath: 'Artist/Album/01 Song.flac',
        externalCandidateRelPaths: const [
          'Artist/Album/01 Song.lrc',
          'Artist/Album/01 song.LRC',
        ],
      );
      expect(sel4.sourceKind, LyricsSourceKind.ambiguousExternal);
      expect(sel4.ambiguousExternalRelPaths.length, 2);
    });
  });

  group('CueParser', () {
    test('parses CUE, computes exact rational 75-fps intervals, and round-trips generateCueSheet', () {
      const cueText = '''
REM GENRE Classical
REM DATE 1995
REM DISCID 8B0A120A
REM DISCNUMBER 1
REM TOTALDISCS 2
REM COMMENT "ExactAudioCopy v1.6"
CATALOG 0028944743326
PERFORMER "Herbert von Karajan"
SONGWRITER "Gustav Mahler"
TITLE "Symphony No. 5"
FILE "Symphony5.flac" WAVE
  TRACK 01 AUDIO
    TITLE "Trauermarsch"
    PERFORMER "Berliner Philharmoniker"
    ISRC DEF057301010
    INDEX 01 00:00:00
  TRACK 02 AUDIO
    TITLE "Stürmisch bewegt"
    INDEX 00 12:30:10
    INDEX 01 12:32:25
''';
      final parsed = CueParser.parseText(
        cueText,
        cueRelPath: 'Mahler/Sym5/Symphony5.cue',
      );
      expect(parsed.isSuccess, isTrue);
      final sheet = parsed.sheet!;
      expect(sheet.genre, 'Classical');
      expect(sheet.year, 1995);
      expect(sheet.discNumber, 1);
      expect(sheet.totalDiscs, 2);
      expect(sheet.discId, '8B0A120A');
      expect(sheet.catalog, '0028944743326');
      expect(sheet.files.single.resolvedRelPath, 'Mahler/Sym5/Symphony5.flac');

      // Exact rational integer check at 44100 Hz (588 frames per CUE frame)
      const totalFrames = 44100 * 1500;
      final resolved = CueParser.resolveIntervals(sheet, {
        'Mahler/Sym5/Symphony5.flac': const CueAudioFileMetrics(
          sampleRate: 44100,
          totalPcmFrames: totalFrames,
        ),
      });
      expect(resolved.isSuccess, isTrue);
      expect(resolved.tracks.length, 2);

      final t1 = resolved.tracks[0];
      final t2 = resolved.tracks[1];
      const expectedT2Start = ((12 * 60 + 32) * 75 + 25) * 44100 ~/ 75;
      const expectedT2Pregap = ((12 * 60 + 30) * 75 + 10) * 44100 ~/ 75;
      expect(t1.startFrame, 0);
      expect(t1.endFrame, expectedT2Start); // Shared boundary identical!
      expect(t2.startFrame, expectedT2Start);
      expect(t2.pregapStartFrame, expectedT2Pregap);
      expect(t2.endFrame, totalFrames);

      // Rejects estimated frame counts (isExactFrameCount: false)
      final rejected = CueParser.resolveIntervals(sheet, {
        'Mahler/Sym5/Symphony5.flac': const CueAudioFileMetrics(
          sampleRate: 44100,
          totalPcmFrames: totalFrames,
          isExactFrameCount: false,
        ),
      });
      expect(rejected.isSuccess, isFalse);

      // Round-trip generateCueSheet
      final generated = CueParser.generateCueSheet(
        audioFileName: 'Symphony5.flac',
        fileType: 'FLAC',
        albumTitle: sheet.title!,
        albumPerformer: sheet.performer!,
        genre: sheet.genre,
        dateRaw: sheet.dateRaw,
        discNumber: sheet.discNumber,
        totalDiscs: sheet.totalDiscs,
        sampleRate: 44100,
        tracks: [
          CueSheetOutputTrack(
            trackNumber: t1.cueTrackNo,
            title: t1.title,
            performer: t1.performer,
            startFrame: t1.startFrame,
          ),
          CueSheetOutputTrack(
            trackNumber: t2.cueTrackNo,
            title: t2.title,
            performer: t2.performer,
            startFrame: t2.startFrame,
            pregapStartFrame: t2.pregapStartFrame,
          ),
        ],
      );
      final reparsed = CueParser.parseText(
        generated,
        cueRelPath: 'Mahler/Sym5/out.cue',
      );
      expect(reparsed.isSuccess, isTrue);
      expect(reparsed.sheet!.tracks[1].index00!.timestamp.format(), '12:30:10');
      expect(reparsed.sheet!.tracks[1].index01!.timestamp.format(), '12:32:25');
    });

    test('rejects unsafe FILE path traversal outside Music/', () {
      const badCue = '''
FILE "../../secret.flac" WAVE
  TRACK 01 AUDIO
    INDEX 01 00:00:00
''';
      final res = CueParser.parseText(badCue, cueRelPath: 'Album/test.cue');
      expect(res.isSuccess, isFalse);
      expect(res.errors.any((e) => e.contains('unsafe FILE path')), isTrue);
    });
  });

  group('RipLogParser (EAC & XLD)', () {
    test('parses EAC log metadata, AccurateRip summary, and track CRC table', () {
      const eacLog = '''
Exact Audio Copy V1.6 from 23. October 2020

EAC extraction logfile from 20. December 2025, 14:32

Herbert von Karajan / Mahler: Symphony No. 5

Used drive  : PIONEER BD-RW   BDR-S13U   Adapter: 1  ID: 0

Read mode               : Secure
Utilize accurate stream : Yes
Defeat audio cache      : Yes
Make use of C2 pointers : No
Combined read/write offset correction : 667

TOC of the extracted CD

     Track |   Start  |  Length  | Start sector | End sector
    ---------------------------------------------------------
        1  |  0:00.00 | 12:32.25 |         0    |    56424
        2  | 12:32.25 | 14:10.00 |     56425    |   120174

Track  1

     Filename D:\\Rips\\01 - Trauermarsch.wav

     Peak level 98.4 %
     Track quality 100.0 %
     Test CRC 1A2B3C4D
     Copy CRC 1A2B3C4D
     Accurately ripped (confidence 42)  [AABBCCDD]  (AR v2)
     Copy OK

Track  2

     Filename D:\\Rips\\02 - Stuermisch bewegt.wav

     Pre-gap length  0:00:02.15
     Peak level 100.0 %
     Track quality 100.0 %
     Test CRC DEADBEEF
     Copy CRC DEADBEEF
     Accurately ripped (confidence 41)  [11223344]  (AR v2)
     Copy OK

All tracks accurately ripped

No errors occurred

End of status report

==== Log checksum 0123456789ABCDEF ====
''';
      final result = RipLogParser.parseText(eacLog);
      expect(result.format, RipLogFormat.eac);
      expect(result.rawText, eacLog);
      expect(result.artist, 'Herbert von Karajan');
      expect(result.album, 'Mahler: Symphony No. 5');
      expect(result.drive, contains('PIONEER BD-RW'));
      expect(result.extractionMode, 'Secure');
      expect(result.readOffsetCorrection, '667');
      expect(result.hasChecksumSignature, isTrue);
      expect(result.hasErrors, isFalse);
      expect(result.accurateRipSummary?.status, AccurateRipStatus.verified);
      expect(result.tracks.length, 2);
      expect(result.tracks[0].testCrc, '1A2B3C4D');
      expect(result.tracks[0].copyCrc, '1A2B3C4D');
      expect(result.tracks[0].crcMatched, isTrue);
      expect(result.tracks[0].accurateRipConfidence, 42);
      expect(result.tracks[1].startSector, 56425);
    });

    test('parses XLD log and preserves rawText on unknown logs', () {
      const xldLog = '''
X Lossless Decoder version 20230416 (156.0)

XLD extraction logfile from 2025-12-20 15:00:00 +0800

Ryuichi Sakamoto / 1996

Used drive : HL-DT-ST DVDRAM GP65NB60 (revision PF00)
Ripper mode             : XLD Secure Ripper
Read offset correction  : 6

TOC of the extracted CD
     Track |   Start  |  Length  | Start sector | End sector
    ---------------------------------------------------------
        1  | 00:00:00 | 04:15:00 |         0    |    19124

AccurateRip Summary
    All tracks accurately ripped.

Track 01
    Filename : /Music/01.flac
    CRC32 hash (test run)      : ABCDEF01
    CRC32 hash                 : ABCDEF01
    AccurateRip v2 signature   : 12345678
        ->Accurately ripped (v2, confidence 18)
    Statistics
        Read error                           : 0

No errors occurred

End of status report
-----BEGIN XLD SIGNATURE-----
abc123
-----END XLD SIGNATURE-----
''';
      final xld = RipLogParser.parseText(xldLog);
      expect(xld.format, RipLogFormat.xld);
      expect(xld.artist, 'Ryuichi Sakamoto');
      expect(xld.album, '1996');
      expect(xld.extractionMode, 'XLD Secure Ripper');
      expect(xld.hasChecksumSignature, isTrue);
      expect(xld.tracks.single.crcMatched, isTrue);
      expect(xld.tracks.single.accurateRipConfidence, 18);

      const unknown = 'Some custom ripper output\nUnstructured notes';
      final unk = RipLogParser.parseText(unknown);
      expect(unk.format, RipLogFormat.unknown);
      expect(unk.rawText, unknown);
      expect(unk.parseWarnings, isNotEmpty);
    });
  });
}
