import CoreFoundation
import Foundation

struct CueTrackSpec: Codable {
  let trackNumber: Int
  let title: String
  let performer: String
  let index00CueFrames: Int64?
  let index01CueFrames: Int64
  let startSampleFrame: Int64
  let endSampleFrame: Int64
  let pregapSampleFrame: Int64?
}

struct ParsedCueSheet: Codable {
  let detectedEncoding: String
  let albumTitle: String
  let albumPerformer: String
  let audioFileName: String
  let nonCddaRoundingApplied: Bool
  let tracks: [CueTrackSpec]
}

enum CueParserError: Error, LocalizedError {
  case unreadableEncoding
  case missingAudioFile
  case noTracksFound
  case invalidIndex(String)

  var errorDescription: String? {
    switch self {
    case .unreadableEncoding: return "Failed to decode CUE text in UTF-8/UTF-16/GB18030/Shift-JIS/Win1252"
    case .missingAudioFile: return "CUE sheet missing FILE directive"
    case .noTracksFound: return "CUE sheet has no AUDIO tracks"
    case .invalidIndex(let s): return "Invalid CUE INDEX time: \(s)"
    }
  }
}

final class CueParser {
  /// Decodes raw CUE bytes trying UTF-8 (BOM/no-BOM), UTF-16, GB18030 (GBK), Shift-JIS, Windows-1252.
  static func decodeCueData(_ data: Data) throws -> (text: String, encodingName: String) {
    if data.starts(with: [0xEF, 0xBB, 0xBF]),
       let s = String(data: data.dropFirst(3), encoding: .utf8) {
      return (s, "UTF-8-BOM")
    }
    if data.starts(with: [0xFF, 0xFE]) || data.starts(with: [0xFE, 0xFF]),
       let s = String(data: data, encoding: .utf16) {
      return (s, "UTF-16")
    }
    if let s = String(data: data, encoding: .utf8) {
      return (s, "UTF-8")
    }
    let gbEnc = String.Encoding(
      rawValue: CFStringConvertEncodingToNSStringEncoding(
        CFStringEncoding(CFStringEncodings.GB_18030_2000.rawValue)
      )
    )
    if let s = String(data: data, encoding: gbEnc) {
      return (s, "GB18030/GBK")
    }
    if let s = String(data: data, encoding: .shiftJIS) {
      return (s, "Shift-JIS")
    }
    if let s = String(data: data, encoding: .windowsCP1252) {
      return (s, "Windows-1252")
    }
    throw CueParserError.unreadableEncoding
  }

  /// Parses MM:SS:FF (75 CUE frames/second) into total CUE frames.
  static func parseCueTimestamp(_ token: String) throws -> Int64 {
    let parts = token.split(separator: ":")
    guard parts.count == 3,
          let mm = Int64(parts[0]),
          let ss = Int64(parts[1]),
          let ff = Int64(parts[2]),
          mm >= 0, ss >= 0, ss < 60, ff >= 0, ff < 75 else {
      throw CueParserError.invalidIndex(token)
    }
    return ((mm * 60) + ss) * 75 + ff
  }

  /// Formats sample frame offset back to MM:SS:FF at given sampleRate.
  static func formatCueTimestamp(sampleFrame: Int64, sampleRate: Int) -> String {
    let cueFrames: Int64
    if sampleRate == 44_100 {
      cueFrames = sampleFrame / 588
    } else {
      cueFrames = (sampleFrame * 75 + Int64(sampleRate / 2)) / Int64(sampleRate)
    }
    let ff = cueFrames % 75
    let totalSec = cueFrames / 75
    let ss = totalSec % 60
    let mm = totalSec / 60
    return String(format: "%02lld:%02lld:%02lld", mm, ss, ff)
  }

  /// Converts CUE frames (1/75s) to exact PCM sample frame index.
  static func cueFramesToSampleFrame(_ cueFrames: Int64, sampleRate: Int) -> (frame: Int64, rounded: Bool) {
    if sampleRate == 44_100 {
      return (cueFrames * 588, false)
    }
    let num = cueFrames * Int64(sampleRate)
    let rounded = (num % 75) != 0
    return ((num + 37) / 75, rounded)
  }

  static func parse(
    cueURL: URL,
    sampleRate: Int,
    totalPcmFrames: Int64
  ) throws -> ParsedCueSheet {
    let raw = try Data(contentsOf: cueURL)
    let (text, encName) = try decodeCueData(raw)
    return try parseText(
      text,
      encodingName: encName,
      sampleRate: sampleRate,
      totalPcmFrames: totalPcmFrames
    )
  }

  static func parseText(
    _ text: String,
    encodingName: String = "UTF-8",
    sampleRate: Int,
    totalPcmFrames: Int64
  ) throws -> ParsedCueSheet {
    var albumTitle = ""
    var albumPerformer = ""
    var audioFileName = ""

    struct DraftTrack {
      var number: Int
      var title: String = ""
      var performer: String = ""
      var index00: Int64?
      var index01: Int64?
    }

    var drafts: [DraftTrack] = []
    var currentIdx: Int?

    let lines = text.replacingOccurrences(of: "\r\n", with: "\n")
      .replacingOccurrences(of: "\r", with: "\n")
      .split(separator: "\n", omittingEmptySubsequences: false)

    for rawLine in lines {
      let line = rawLine.trimmingCharacters(in: .whitespaces)
      if line.isEmpty { continue }
      let upper = line.uppercased()

      if upper.hasPrefix("FILE ") {
        if audioFileName.isEmpty {
          audioFileName = extractFirstQuotedOrToken(after: "FILE", in: line)
        }
      } else if upper.hasPrefix("TRACK ") {
        let tokens = line.split(whereSeparator: { $0.isWhitespace })
        if tokens.count >= 3, tokens[2].uppercased() == "AUDIO", let num = Int(tokens[1]) {
          drafts.append(DraftTrack(number: num))
          currentIdx = drafts.count - 1
        } else {
          currentIdx = nil
        }
      } else if upper.hasPrefix("TITLE ") {
        let val = extractQuotedValue(after: "TITLE", in: line)
        if let idx = currentIdx {
          drafts[idx].title = val
        } else if albumTitle.isEmpty {
          albumTitle = val
        }
      } else if upper.hasPrefix("PERFORMER ") {
        let val = extractQuotedValue(after: "PERFORMER", in: line)
        if let idx = currentIdx {
          drafts[idx].performer = val
        } else if albumPerformer.isEmpty {
          albumPerformer = val
        }
      } else if upper.hasPrefix("INDEX "), let idx = currentIdx {
        let tokens = line.split(whereSeparator: { $0.isWhitespace })
        if tokens.count >= 3 {
          let indexNo = String(tokens[1])
          let ts = try parseCueTimestamp(String(tokens[2]))
          if indexNo == "00" {
            drafts[idx].index00 = ts
          } else if indexNo == "01" {
            drafts[idx].index01 = ts
          }
        }
      }
    }

    guard !audioFileName.isEmpty else { throw CueParserError.missingAudioFile }
    let validDrafts = drafts.filter { $0.index01 != nil }
    guard !validDrafts.isEmpty else { throw CueParserError.noTracksFound }

    var anyRounded = false
    var starts: [Int64] = []
    var pregaps: [Int64?] = []

    for (i, d) in validDrafts.enumerated() {
      let idx01 = d.index01!
      let conv = cueFramesToSampleFrame(idx01, sampleRate: sampleRate)
      if conv.rounded { anyRounded = true }
      // Partition starts at frame 0 for Track 1 so zero leading samples are dropped.
      let startFrame = (i == 0) ? 0 : min(conv.frame, totalPcmFrames)
      starts.append(startFrame)

      if let idx00 = d.index00 {
        let preConv = cueFramesToSampleFrame(idx00, sampleRate: sampleRate)
        if preConv.rounded { anyRounded = true }
        pregaps.append(min(preConv.frame, totalPcmFrames))
      } else {
        pregaps.append(nil)
      }
    }

    var specs: [CueTrackSpec] = []
    for (i, d) in validDrafts.enumerated() {
      let start = starts[i]
      let end = (i + 1 < validDrafts.count) ? starts[i + 1] : totalPcmFrames
      specs.append(CueTrackSpec(
        trackNumber: d.number,
        title: d.title.isEmpty ? String(format: "Track %02d", d.number) : d.title,
        performer: d.performer.isEmpty ? albumPerformer : d.performer,
        index00CueFrames: d.index00,
        index01CueFrames: d.index01!,
        startSampleFrame: start,
        endSampleFrame: max(start, end),
        pregapSampleFrame: pregaps[i]
      ))
    }

    return ParsedCueSheet(
      detectedEncoding: encodingName,
      albumTitle: albumTitle,
      albumPerformer: albumPerformer,
      audioFileName: audioFileName,
      nonCddaRoundingApplied: anyRounded,
      tracks: specs
    )
  }

  static func generateCueText(
    audioFileName: String,
    fileType: String,
    albumTitle: String,
    albumPerformer: String,
    sampleRate: Int,
    tracks: [(trackNumber: Int, title: String, performer: String, startFrame: Int64, pregapStartFrame: Int64?)]
  ) -> String {
    func esc(_ s: String) -> String {
      s.replacingOccurrences(of: "\"", with: "'")
    }
    var lines: [String] = []
    if !albumPerformer.isEmpty {
      lines.append("PERFORMER \"\(esc(albumPerformer))\"")
    }
    lines.append("TITLE \"\(esc(albumTitle))\"")
    lines.append("FILE \"\(esc(audioFileName))\" \(fileType)")
    for t in tracks {
      lines.append(String(format: "  TRACK %02d AUDIO", t.trackNumber))
      lines.append("    TITLE \"\(esc(t.title))\"")
      if !t.performer.isEmpty {
        lines.append("    PERFORMER \"\(esc(t.performer))\"")
      }
      if let pregap = t.pregapStartFrame, pregap < t.startFrame {
        let ts00 = formatCueTimestamp(sampleFrame: pregap, sampleRate: sampleRate)
        lines.append("    INDEX 00 \(ts00)")
      }
      let ts01 = formatCueTimestamp(sampleFrame: t.startFrame, sampleRate: sampleRate)
      lines.append("    INDEX 01 \(ts01)")
    }
    return lines.joined(separator: "\r\n") + "\r\n"
  }

  private static func extractQuotedValue(after keyword: String, in line: String) -> String {
    let rest = line.dropFirst(keyword.count).trimmingCharacters(in: .whitespaces)
    if rest.hasPrefix("\"") && rest.hasSuffix("\"") && rest.count >= 2 {
      return String(rest.dropFirst().dropLast())
    }
    return rest
  }

  private static func extractFirstQuotedOrToken(after keyword: String, in line: String) -> String {
    let rest = line.dropFirst(keyword.count).trimmingCharacters(in: .whitespaces)
    if rest.hasPrefix("\""), let endQuote = rest.dropFirst().firstIndex(of: "\"") {
      return String(rest[rest.index(after: rest.startIndex)..<endQuote])
    }
    return rest.split(whereSeparator: { $0.isWhitespace }).first.map(String.init) ?? ""
  }
}
