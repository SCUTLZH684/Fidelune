import CoreGraphics
import CryptoKit
import Foundation
import ImageIO
import UniformTypeIdentifiers

final class DiagnosticsReporter {
  private let layout: SandboxLayoutManager
  private let queue = DispatchQueue(label: "io.github.scutlzh684.fidelune.p1t3.diag")

  var jsonlURL: URL { layout.diagnosticsURL.appendingPathComponent("p1-t3-diagnostics.jsonl") }
  var reportJsonURL: URL { layout.diagnosticsURL.appendingPathComponent("p1-t3-acceptance-report.json") }
  var reportMdURL: URL { layout.diagnosticsURL.appendingPathComponent("p1-t3-acceptance-report.md") }
  var supplementJsonlURL: URL { layout.diagnosticsURL.appendingPathComponent("p1-t3-supplement-diagnostics.jsonl") }
  var supplementReportJsonURL: URL { layout.diagnosticsURL.appendingPathComponent("p1-t3-supplement-report.json") }
  var supplementReportMdURL: URL { layout.diagnosticsURL.appendingPathComponent("p1-t3-supplement-report.md") }
  private var persistedStateURL: URL { layout.diagnosticsURL.appendingPathComponent("reporter-state.json") }

  private var caseResults: [String: [String: Any]] = [:]
  private var manualObservations: [String: [String: Any]] = [:]
  private var storageTimeline: [StorageSnapshot] = []

  init(layout: SandboxLayoutManager) {
    self.layout = layout
    loadPersistedState()
  }

  private func loadPersistedState() {
    guard let data = try? Data(contentsOf: persistedStateURL),
          let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
      return
    }
    if let cases = obj["case_results"] as? [String: [String: Any]] {
      self.caseResults = cases
    }
    if let obs = obj["manual_observations"] as? [String: [String: Any]] {
      self.manualObservations = obs
    }
    if let timelineObj = obj["storage_timeline"],
       let tData = try? JSONSerialization.data(withJSONObject: timelineObj),
       let decoded = try? JSONDecoder().decode([StorageSnapshot].self, from: tData) {
      self.storageTimeline = decoded
    }
  }

  private func savePersistedStateUnlocked() {
    let encoder = JSONEncoder()
    let timelineObj = (try? JSONSerialization.jsonObject(with: encoder.encode(storageTimeline))) ?? []
    let root: [String: Any] = [
      "case_results": caseResults,
      "manual_observations": manualObservations,
      "storage_timeline": timelineObj,
    ]
    if let data = try? JSONSerialization.data(withJSONObject: sanitizeForRedaction(root), options: [.sortedKeys]) {
      try? data.write(to: persistedStateURL, options: .atomic)
      try? layout.fileManager.setAttributes(
        [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication],
        ofItemAtPath: persistedStateURL.path
      )
    }
  }

  func resetAll() {
    queue.sync {
      caseResults.removeAll()
      manualObservations.removeAll()
      storageTimeline.removeAll()
      try? layout.fileManager.removeItem(at: persistedStateURL)
      try? layout.fileManager.removeItem(at: jsonlURL)
    }
  }

  func recordManualObservation(key: String, label: String, choice: String, note: String? = nil) {
    queue.sync {
      var entry: [String: Any] = [
        "key": key,
        "label": label,
        "choice": choice,
        "recorded_at": ISO8601DateFormatter().string(from: Date()),
      ]
      if let n = note, !n.isEmpty {
        entry["note"] = n
      }
      manualObservations[key] = entry
      savePersistedStateUnlocked()
    }
    logEvent(caseId: "MANUAL", event: key, payload: ["label": label, "choice": choice])
  }

  func logEvent(caseId: String, event: String, payload: [String: Any]) {
    queue.sync {
      var entry: [String: Any] = [
        "ts": ISO8601DateFormatter().string(from: Date()),
        "case": caseId,
        "event": event,
        "payload": sanitizeForRedaction(payload),
      ]
      if let data = try? JSONSerialization.data(withJSONObject: entry, options: [.sortedKeys, .withoutEscapingSlashes]),
         let line = String(data: data, encoding: .utf8) {
        let bytes = Data((line + "\n").utf8)
        if layout.fileManager.fileExists(atPath: jsonlURL.path),
           let fh = try? FileHandle(forWritingTo: jsonlURL) {
          _ = try? fh.seekToEnd()
          try? fh.write(contentsOf: bytes)
          try? fh.close()
        } else {
          try? bytes.write(to: jsonlURL, options: .atomic)
        }
      }
      entry.removeAll()
    }
  }

  func recordCaseResult(caseId: String, status: String, summary: String, details: [String: Any]) {
    queue.sync {
      caseResults[caseId] = [
        "case_id": caseId,
        "status": status,
        "summary": summary,
        "recorded_at": ISO8601DateFormatter().string(from: Date()),
        "details": sanitizeForRedaction(details),
      ]
      savePersistedStateUnlocked()
    }
    logEvent(caseId: caseId, event: "case_result", payload: ["status": status, "summary": summary])
  }

  func appendStorageSnapshot(_ snapshot: StorageSnapshot) {
    queue.sync {
      storageTimeline.append(snapshot)
      savePersistedStateUnlocked()
    }
  }

  func exportReports(store: LibraryStore, buildNumber: String) throws -> [String: String] {
    let counts = try store.quickReadHealthCheck()
    let recentScans = try store.fetchRecentScanRuns(limit: 25)
    let latestStorage = layout.captureStorageSnapshot(label: "export_snapshot")
    let digest = try store.organizationDigest()

    let encoder = JSONEncoder()
    encoder.outputFormatting = [.prettyPrinted, .sortedKeys]

    let scansJsonObj = (try? JSONSerialization.jsonObject(with: encoder.encode(recentScans))) ?? []
    let storageObj = (try? JSONSerialization.jsonObject(with: encoder.encode(latestStorage))) ?? [:]
    let timelineObj = (try? JSONSerialization.jsonObject(with: encoder.encode(queue.sync { storageTimeline }))) ?? []
    let casesObj = queue.sync { caseResults }
    let manualObj = queue.sync { manualObservations }

    let rootReport: [String: Any] = [
      "report_version": 2,
      "generated_at": ISO8601DateFormatter().string(from: Date()),
      "bundle_id": Bundle.main.bundleIdentifier ?? "io.github.scutlzh684.fideluneP1t3",
      "build_number": buildNumber,
      "organization_digest": digest,
      "library_counts": counts,
      "latest_storage_snapshot": storageObj,
      "storage_timeline": timelineObj,
      "recent_scan_runs": scansJsonObj,
      "case_results": casesObj,
      "manual_observations": manualObj,
    ]

    let jsonData = try JSONSerialization.data(
      withJSONObject: sanitizeForRedaction(rootReport),
      options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
    )
    try jsonData.write(to: reportJsonURL, options: .atomic)

    var md = """
      # Fidelune P1-T3 Verification Acceptance Report

      - Generated: `\(ISO8601DateFormatter().string(from: Date()))`
      - Bundle ID: `\(Bundle.main.bundleIdentifier ?? "io.github.scutlzh684.fideluneP1t3")`
      - Build Number: `\(buildNumber)`
      - Organization Digest: `\(digest)`
      - Music Excluded From Backup: `\(latestStorage.musicExcludedFromBackup)`
      - Documents Leaked Internal Files: `\(latestStorage.documentsLeakedInternalFiles.count)`
      - Raw Audio Bytes: `\(latestStorage.rawAudioBytes)` B
      - Duplicate Audio Bytes (Caches+tmp): `\(latestStorage.dupAudioBytes)` B
      - Extra Overhead Bytes: `\(latestStorage.extraBytes)` B (`\(String(format: "%.2f", latestStorage.overheadPercent))%`)
      - Temporary Work Dir Bytes: `\(latestStorage.tmpWork.logicalBytes)` B

      ## Case Summary (FT-01 ~ FT-10)

      | Case | Status | Summary |
      | --- | --- | --- |
      """
    for idx in 1...10 {
      let cid = String(format: "FT-%02d", idx)
      if let entry = casesObj[cid] {
        let st = entry["status"] as? String ?? "PENDING"
        let sum = (entry["summary"] as? String ?? "").replacingOccurrences(of: "|", with: "/")
        md += "\n| `\(cid)` | `\(st)` | \(sum) |"
      } else {
        md += "\n| `\(cid)` | `PENDING` | Not yet executed on this device |"
      }
    }

    if !manualObj.isEmpty {
      md += "\n\n## Manual Observations (Tester Confirmed)\n\n| Item | Choice | Recorded At |\n| --- | --- | --- |"
      for k in manualObj.keys.sorted() {
        if let m = manualObj[k] {
          let label = (m["label"] as? String ?? k).replacingOccurrences(of: "|", with: "/")
          let choice = (m["choice"] as? String ?? "").replacingOccurrences(of: "|", with: "/")
          let ts = m["recorded_at"] as? String ?? ""
          md += "\n| \(label) | `\(choice)` | \(ts) |"
        }
      }
    }

    md += "\n\n## Recent Scan Runs\n\n| Trigger | FullEnum | Stat | Opens | MetaParse | ArtDecode | RedundantRate | StageA ms |\n| --- | --- | ---: | ---: | ---: | ---: | ---: | ---: |"
    for r in recentScans {
      md += "\n| `\(r.trigger)` | `\(r.completedFullEnum)` | \(r.statEntriesInspected) | \(r.fileContentOpens) | \(r.metadataParseCount) | \(r.artworkDecodeCount) | \(String(format: "%.2f%%", r.redundantParseRatePercent)) | \(r.stageAEnumMs) |"
    }
    md += "\n"

    try Data(md.utf8).write(to: reportMdURL, options: .atomic)
    return [
      "json_path": reportJsonURL.path,
      "md_path": reportMdURL.path,
      "jsonl_path": jsonlURL.path,
      "md_preview": md,
    ]
  }

  func exportCheckpointRawState() -> (
    caseResults: [String: [String: Any]],
    manualObservations: [String: [String: Any]],
    jsonlLines: [String]
  ) {
    queue.sync {
      let lines: [String]
      if let text = try? String(contentsOf: jsonlURL, encoding: .utf8) {
        lines = text.split(whereSeparator: \.isNewline).map(String.init)
      } else {
        lines = []
      }
      return (caseResults, manualObservations, lines)
    }
  }

  func mergeImportedCheckpointState(
    caseResults importedCases: [String: [String: Any]],
    manualObservations importedManual: [String: [String: Any]],
    preDeleteJsonlLines: [String]
  ) {
    queue.sync {
      for (k, v) in importedCases where caseResults[k] == nil {
        caseResults[k] = v
      }
      for (k, v) in importedManual where manualObservations[k] == nil {
        manualObservations[k] = v
      }
      savePersistedStateUnlocked()

      var existingLines: [String] = []
      if let text = try? String(contentsOf: jsonlURL, encoding: .utf8) {
        existingLines = text.split(whereSeparator: \.isNewline).map(String.init)
      }
      var merged: [String] = []
      var seen = Set<String>()
      for l in preDeleteJsonlLines + existingLines {
        if !l.isEmpty && !seen.contains(l) {
          seen.insert(l)
          merged.append(l)
        }
      }
      let combined = merged.joined(separator: "\n") + (merged.isEmpty ? "" : "\n")
      try? Data(combined.utf8).write(to: jsonlURL, options: .atomic)
    }
  }

  func exportSupplementalReports(store: LibraryStore, buildNumber: String) throws -> [String: String] {
    let counts = try store.quickReadHealthCheck()
    let recentScans = try store.fetchRecentScanRuns(limit: 25)
    let latestStorage = layout.captureStorageSnapshot(label: "supplement_export_snapshot")
    let digest = try store.organizationDigest()

    let encoder = JSONEncoder()
    encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]

    let scansJsonObj = (try? JSONSerialization.jsonObject(with: encoder.encode(recentScans))) ?? []
    let storageObj = (try? JSONSerialization.jsonObject(with: encoder.encode(latestStorage))) ?? [:]
    let timelineObj = (try? JSONSerialization.jsonObject(with: encoder.encode(queue.sync { storageTimeline }))) ?? []
    let casesObj = queue.sync { caseResults }
    let manualObj = queue.sync { manualObservations }

    let rootReport: [String: Any] = [
      "report_version": 2,
      "report_scope": "p1_t3_supplemental",
      "generated_at": ISO8601DateFormatter().string(from: Date()),
      "bundle_id": Bundle.main.bundleIdentifier ?? "io.github.scutlzh684.fideluneP1t3Iso",
      "build_number": buildNumber,
      "organization_digest": digest,
      "library_counts": counts,
      "latest_storage_snapshot": storageObj,
      "storage_timeline": timelineObj,
      "recent_scan_runs": scansJsonObj,
      "case_results": casesObj,
      "manual_observations": manualObj,
    ]

    let jsonData = try JSONSerialization.data(
      withJSONObject: sanitizeForRedaction(rootReport),
      options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
    )
    try jsonData.write(to: supplementReportJsonURL, options: .atomic)

    if layout.fileManager.fileExists(atPath: jsonlURL.path) {
      let rawJsonl = try Data(contentsOf: jsonlURL)
      try rawJsonl.write(to: supplementJsonlURL, options: .atomic)
    } else {
      try Data().write(to: supplementJsonlURL, options: .atomic)
    }

    var md = """
      # Fidelune P1-T3 Supplemental Verification Report (FT-06 / FT-07 / FT-10)

      - Generated: `\(ISO8601DateFormatter().string(from: Date()))`
      - Bundle ID: `\(Bundle.main.bundleIdentifier ?? "io.github.scutlzh684.fideluneP1t3Iso")`
      - Build Number: `\(buildNumber)`
      - Scope: `FT-06 (External Files App Copy Lock-Screen)` · `FT-07 (External Added File Detection)` · `FT-10 (Container Isolation & Delete/Reinstall Restore)`
      - Organization Digest: `\(digest)`
      - Music Excluded From Backup: `\(latestStorage.musicExcludedFromBackup)`
      - Documents Leaked Internal Files: `\(latestStorage.documentsLeakedInternalFiles.count)`
      - Raw Audio Bytes: `\(latestStorage.rawAudioBytes)` B
      - Duplicate Audio Bytes (Caches+tmp): `\(latestStorage.dupAudioBytes)` B
      - Temporary Work Dir Bytes: `\(latestStorage.tmpWork.logicalBytes)` B

      ## Supplemental Case Summary

      | Case | Status | Summary |
      | --- | --- | --- |
      """
    for cid in ["FT-06", "FT-07", "FT-10", "FT-10-ISOLATION"] {
      if let entry = casesObj[cid] {
        let st = entry["status"] as? String ?? "PENDING"
        let sum = (entry["summary"] as? String ?? "").replacingOccurrences(of: "|", with: "/")
        md += "\n| `\(cid)` | `\(st)` | \(sum) |"
      } else if cid != "FT-10-ISOLATION" {
        md += "\n| `\(cid)` | `PENDING` | Not yet executed on this device |"
      }
    }

    if !manualObj.isEmpty {
      md += "\n\n## Manual Observations (Tester Confirmed)\n\n| Item | Choice | Recorded At |\n| --- | --- | --- |"
      for k in manualObj.keys.sorted() {
        if let m = manualObj[k] {
          let label = (m["label"] as? String ?? k).replacingOccurrences(of: "|", with: "/")
          let choice = (m["choice"] as? String ?? "").replacingOccurrences(of: "|", with: "/")
          let ts = m["recorded_at"] as? String ?? ""
          md += "\n| \(label) | `\(choice)` | \(ts) |"
        }
      }
    }

    md += "\n\n## Recent Scan Runs\n\n| Trigger | FullEnum | Stat | Opens | MetaParse | ArtDecode | RedundantRate | StageA ms |\n| --- | --- | ---: | ---: | ---: | ---: | ---: | ---: |"
    for r in recentScans {
      md += "\n| `\(r.trigger)` | `\(r.completedFullEnum)` | \(r.statEntriesInspected) | \(r.fileContentOpens) | \(r.metadataParseCount) | \(r.artworkDecodeCount) | \(String(format: "%.2f%%", r.redundantParseRatePercent)) | \(r.stageAEnumMs) |"
    }
    md += "\n"

    try Data(md.utf8).write(to: supplementReportMdURL, options: .atomic)
    return [
      "json_path": supplementReportJsonURL.path,
      "md_path": supplementReportMdURL.path,
      "jsonl_path": supplementJsonlURL.path,
      "md_preview": md,
    ]
  }

  private func sanitizeForRedaction(_ value: Any) -> Any {
    if let s = value as? String {
      return redactContainerUUIDs(s)
    }
    if let dict = value as? [String: Any] {
      var out: [String: Any] = [:]
      for (k, v) in dict {
        out[k] = sanitizeForRedaction(v)
      }
      return out
    }
    if let arr = value as? [Any] {
      return arr.map { sanitizeForRedaction($0) }
    }
    return value
  }

  private func redactContainerUUIDs(_ input: String) -> String {
    let patterns = [
      "/var/mobile/Containers/Data/Application/[0-9A-Fa-f-]+",
      "/Users/[^/]+/Library/Developer/CoreSimulator/Devices/[0-9A-Fa-f-]+/data/Containers/Data/Application/[0-9A-Fa-f-]+",
    ]
    var out = input
    for p in patterns {
      if let rx = try? NSRegularExpression(pattern: p) {
        let range = NSRange(out.startIndex..., in: out)
        out = rx.stringByReplacingMatches(in: out, options: [], range: range, withTemplate: "<CONTAINER>")
      }
    }
    return out
  }
}

/// Optional deterministic in-app fixture generator so on-device QA & Simulator tests can generate
/// valid WAV, real libFLAC, shared 2000x2000 JPEG artwork, CUE sheets, overwrite kits, and 500 micro-WAVs
/// directly without needing external tools on device.
final class SyntheticFixtureSeeder {
  private let layout: SandboxLayoutManager

  init(layout: SandboxLayoutManager) {
    self.layout = layout
  }

  func seedCoreFixtures() throws -> [String: Any] {
    let root = layout.musicRootURL

    // 1. Two 20-second WAV tracks for FT-06 lock-screen test + general format batch
    let formatsDir = root.appendingPathComponent("music_batch/formats", isDirectory: true)
    try layout.fileManager.createDirectory(at: formatsDir, withIntermediateDirectories: true)
    try writeSyntheticWav(
      to: formatsDir.appendingPathComponent("lock_track_1_20s.wav"),
      sampleRate: 44_100, bitDepth: 16, channels: 2, frames: 44_100 * 20, freqHz: 440.0,
      title: "Lock Screen Track 1", album: "Formats Suite", artist: "Fidelune"
    )
    try writeSyntheticWav(
      to: formatsDir.appendingPathComponent("lock_track_2_20s.wav"),
      sampleRate: 44_100, bitDepth: 16, channels: 2, frames: 44_100 * 20, freqHz: 523.25,
      title: "Lock Screen Track 2", album: "Formats Suite", artist: "Fidelune"
    )
    // Track C (FLAC for re-tag test) & Track D (WAV for strict same-byte-size overwrite test)
    let trackCPcm = generateSinePcm16Stereo(sampleRate: 44_100, frames: 44_100 * 2, freqHz: 330.0)
    try writeSyntheticFlac(
      to: formatsDir.appendingPathComponent("trackC.flac"),
      pcm: trackCPcm, sampleRate: 44_100, bitDepth: 16, channels: 2,
      title: "Track C Original", album: "Formats Suite", artist: "Fidelune", jpegArtwork: nil
    )
    try writeSyntheticWav(
      to: formatsDir.appendingPathComponent("trackD.wav"),
      sampleRate: 44_100, bitDepth: 16, channels: 2, frames: 44_100 * 2, freqHz: 261.63,
      title: "Track D Original", album: "Formats Suite", artist: "Fidelune"
    )

    // 2. Shared 2000x2000 JPEG artwork (3 FLAC tracks sharing exact identical artwork bytes)
    let artDir = root.appendingPathComponent("music_batch/shared_art", isDirectory: true)
    try layout.fileManager.createDirectory(at: artDir, withIntermediateDirectories: true)
    let largeJpeg = try makeLargeDeterministicJpeg(width: 2000, height: 2000)
    for i in 1...3 {
      let pcm = generateSinePcm16Stereo(sampleRate: 44_100, frames: 44_100, freqHz: 300.0 + Double(i) * 40.0)
      try writeSyntheticFlac(
        to: artDir.appendingPathComponent("shared_art_0\(i).flac"),
        pcm: pcm, sampleRate: 44_100, bitDepth: 16, channels: 2,
        title: "Shared Art Track \(i)", album: "Shared Art Album", artist: "Fidelune",
        jpegArtwork: largeJpeg
      )
    }

    // 3. Same-title different albums (must stay 2 distinct album_ids!)
    for (folder, perf) in [("Mahler_3_VersionA", "Abbado"), ("Mahler_3_VersionB", "Bernstein")] {
      let d = root.appendingPathComponent("music_batch/same_title_albums/\(folder)", isDirectory: true)
      try layout.fileManager.createDirectory(at: d, withIntermediateDirectories: true)
      for i in 1...2 {
        let pcm = generateSinePcm16Stereo(sampleRate: 44_100, frames: 22_050, freqHz: 220.0 + Double(i) * 35.0)
        try writeSyntheticFlac(
          to: d.appendingPathComponent("0\(i)_movement.flac"),
          pcm: pcm, sampleRate: 44_100, bitDepth: 16, channels: 2,
          title: "Movement \(i) (\(perf))", album: "马勒第三交响曲", artist: perf,
          jpegArtwork: nil
        )
      }
    }

    // 4. Deep nested Unicode / Emoji paths
    let nestedDir = root.appendingPathComponent("music_batch/nested/L1/L2/L3", isDirectory: true)
    try layout.fileManager.createDirectory(at: nestedDir, withIntermediateDirectories: true)
    try writeSyntheticWav(
      to: nestedDir.appendingPathComponent("夜想曲 第1番 🎵 (Live).wav"),
      sampleRate: 44_100, bitDepth: 16, channels: 2, frames: 22_050, freqHz: 392.0,
      title: "夜想曲 第1番", album: "Nested Unicode", artist: "Chopin"
    )

    // 5. Edge cases (truncated FLAC, 0-byte FLAC, non-audio txt)
    let edgeDir = root.appendingPathComponent("music_batch/edge_cases", isDirectory: true)
    try layout.fileManager.createDirectory(at: edgeDir, withIntermediateDirectories: true)
    try Data("fLaC\u{00}\u{00}\u{00}\u{22}corrupt_truncated".utf8)
      .write(to: edgeDir.appendingPathComponent("corrupt_truncated.flac"))
    try Data().write(to: edgeDir.appendingPathComponent("zero_bytes.flac"))
    try Data("Not an audio file\n".utf8).write(to: edgeDir.appendingPathComponent("notes.txt"))

    // 6. CUE kit (WAV 3-track + FLAC 3-track, exact 588-sample CDDA frame boundaries)
    let cueDir = root.appendingPathComponent("CueTest", isDirectory: true)
    try layout.fileManager.createDirectory(at: cueDir, withIntermediateDirectories: true)
    try seedCuePair(in: cueDir, baseName: "image_44100_16", codec: "wav")
    try seedCuePair(in: cueDir, baseName: "image_flac", codec: "flac")

    let hashes = try layout.sha256AllMusicAudioFiles()
    return [
      "seeded_files_count": hashes.count,
      "shared_jpeg_bytes": largeJpeg.count,
      "cue_wav_path": "CueTest/image_44100_16.wav",
      "cue_flac_path": "CueTest/image_flac.flac",
    ]
  }

  func seedBulk500Fixtures() throws -> [String: Any] {
    let bulkRoot = layout.musicRootURL.appendingPathComponent("Bulk500", isDirectory: true)
    if layout.fileManager.fileExists(atPath: bulkRoot.path) {
      try layout.fileManager.removeItem(at: bulkRoot)
    }
    var count = 0
    for alb in 1...25 {
      let dir = bulkRoot.appendingPathComponent(String(format: "Album_%02d", alb), isDirectory: true)
      try layout.fileManager.createDirectory(at: dir, withIntermediateDirectories: true)
      for trk in 1...20 {
        // ~4 KB valid WAV (1000 stereo 16-bit frames = 4000 B data + 44 B header = 4044 B)
        let f = dir.appendingPathComponent(String(format: "track_%02d_%02d.wav", alb, trk))
        try writeSyntheticWav(
          to: f, sampleRate: 44_100, bitDepth: 16, channels: 2, frames: 1000,
          freqHz: 200.0 + Double((alb * 20 + trk) % 400),
          title: nil, album: nil, artist: nil
        )
        count += 1
      }
    }
    return ["bulk_files_created": count, "directory": "Bulk500"]
  }

  func applyTrackCRetagOverwrite() throws -> String {
    let target = layout.musicRootURL.appendingPathComponent("music_batch/formats/trackC.flac")
    let pcm = generateSinePcm16Stereo(sampleRate: 44_100, frames: 44_100 * 2, freqHz: 330.0)
    try writeSyntheticFlac(
      to: target, pcm: pcm, sampleRate: 44_100, bitDepth: 16, channels: 2,
      title: "Track C Retagged With Longer Metadata Title (Same Audio PCM)",
      album: "Formats Suite Remastered", artist: "Fidelune QA", jpegArtwork: nil
    )
    return "music_batch/formats/trackC.flac"
  }

  func applyTrackDSameByteSizeOverwrite() throws -> [String: Any] {
    let target = layout.musicRootURL.appendingPathComponent("music_batch/formats/trackD.wav")
    let beforeSize = (try? layout.fileManager.attributesOfItem(atPath: target.path)[.size] as? NSNumber)?.int64Value ?? 0
    // Exact same byte size ("Track D Original" and "Track D DiffSong" are both 16 ASCII bytes), completely different audio PCM!
    try writeSyntheticWav(
      to: target, sampleRate: 44_100, bitDepth: 16, channels: 2, frames: 44_100 * 2, freqHz: 880.0,
      title: "Track D DiffSong", album: "Formats Suite", artist: "Fidelune"
    )
    let futureMtime = Date().addingTimeInterval(2.0)
    try? layout.fileManager.setAttributes([.modificationDate: futureMtime], ofItemAtPath: target.path)
    let finalSize = (try? layout.fileManager.attributesOfItem(atPath: target.path)[.size] as? NSNumber)?.int64Value ?? 0
    return [
      "relative_path": "music_batch/formats/trackD.wav",
      "before_bytes": beforeSize,
      "after_bytes": finalSize,
      "exact_same_size": beforeSize == finalSize,
    ]
  }

  func seedCuePair(in dir: URL, baseName: String, codec: String) throws {
    // 3 tracks aligned to exact 588-sample CDDA frames:
    // Track 1: 00:00:00 -> 00:01:00 (75 CUE frames = 44,100 samples)
    // Track 2: 00:01:00 -> 00:02:15 (90 CUE frames = 52,920 samples)
    // Track 3: 00:02:15 -> 00:03:00 (60 CUE frames = 35,280 samples)
    // Total = 225 CUE frames = 132,300 samples (3.000 s @ 44.1 kHz)
    let f1 = 44_100
    let f2 = 52_920
    let f3 = 35_280
    var fullPcm = Data()
    fullPcm.append(generateSinePcm16Stereo(sampleRate: 44_100, frames: f1, freqHz: 330.0))
    fullPcm.append(generateSinePcm16Stereo(sampleRate: 44_100, frames: f2, freqHz: 440.0))
    fullPcm.append(generateSinePcm16Stereo(sampleRate: 44_100, frames: f3, freqHz: 554.37))

    let audioName = "\(baseName).\(codec)"
    let audioURL = dir.appendingPathComponent(audioName)
    let cueURL = dir.appendingPathComponent("\(baseName).cue")

    if codec == "wav" {
      try writeRawPcmAsWav(to: audioURL, pcm: fullPcm, sampleRate: 44_100, bitDepth: 16, channels: 2)
    } else if codec == "flac" {
      try writeSyntheticFlac(
        to: audioURL, pcm: fullPcm, sampleRate: 44_100, bitDepth: 16, channels: 2,
        title: "CUE Image (\(baseName))", album: "CUE Suite (\(codec.uppercased()))",
        artist: "Fidelune Ensemble", jpegArtwork: nil
      )
    }

    let cueText = CueParser.generateCueText(
      audioFileName: audioName,
      fileType: codec == "wav" ? "WAVE" : "FLAC",
      albumTitle: "CUE Suite (\(codec.uppercased()))",
      albumPerformer: "Fidelune Ensemble",
      sampleRate: 44_100,
      tracks: [
        (1, "Movement I", "Fidelune Ensemble", 0, nil),
        (2, "Movement II", "Fidelune Ensemble", Int64(f1), nil),
        (3, "Movement III", "Fidelune Ensemble", Int64(f1 + f2), nil),
      ]
    )
    try cueText.data(using: .utf8)?.write(to: cueURL, options: .atomic)
  }

  func generateSinePcm16Stereo(sampleRate: Int, frames: Int, freqHz: Double) -> Data {
    var data = Data(count: frames * 4)
    data.withUnsafeMutableBytes { raw in
      let samples = raw.bindMemory(to: Int16.self)
      let twoPiOverSr = 2.0 * Double.pi / Double(sampleRate)
      for i in 0..<frames {
        let phase = Double(i) * freqHz * twoPiOverSr
        let l = Int16(clamping: Int(sin(phase) * 14000.0))
        let r = Int16(clamping: Int(sin(phase * 1.005) * 14000.0))
        samples[i * 2] = l.littleEndian
        samples[i * 2 + 1] = r.littleEndian
      }
    }
    return data
  }

  func writeRawPcmAsWav(to url: URL, pcm: Data, sampleRate: Int, bitDepth: Int, channels: Int) throws {
    let blockAlign = UInt16(channels * (bitDepth / 8))
    let byteRate = UInt32(sampleRate) * UInt32(blockAlign)
    let dataBytes = UInt32(pcm.count)
    var header = Data(capacity: 44)
    func putU16(_ v: UInt16) { var x = v.littleEndian; withUnsafeBytes(of: &x) { header.append(contentsOf: $0) } }
    func putU32(_ v: UInt32) { var x = v.littleEndian; withUnsafeBytes(of: &x) { header.append(contentsOf: $0) } }
    header.append(contentsOf: "RIFF".utf8)
    putU32(36 &+ dataBytes)
    header.append(contentsOf: "WAVE".utf8)
    header.append(contentsOf: "fmt ".utf8)
    putU32(16)
    putU16(1)
    putU16(UInt16(channels))
    putU32(UInt32(sampleRate))
    putU32(byteRate)
    putU16(blockAlign)
    putU16(UInt16(bitDepth))
    header.append(contentsOf: "data".utf8)
    putU32(dataBytes)

    var full = Data(capacity: header.count + pcm.count)
    full.append(header)
    full.append(pcm)
    try full.write(to: url, options: .atomic)
  }

  func writeSyntheticWav(
    to url: URL,
    sampleRate: Int,
    bitDepth: Int,
    channels: Int,
    frames: Int,
    freqHz: Double,
    title: String?,
    album: String?,
    artist: String?
  ) throws {
    let pcm = generateSinePcm16Stereo(sampleRate: sampleRate, frames: frames, freqHz: freqHz)
    if title == nil && album == nil && artist == nil {
      try writeRawPcmAsWav(to: url, pcm: pcm, sampleRate: sampleRate, bitDepth: bitDepth, channels: channels)
      return
    }

    var infoPayload = Data("INFO".utf8)
    func appendSub(_ tag: String, _ val: String?) {
      guard let v = val, !v.isEmpty else { return }
      var bytes = Data(v.utf8)
      bytes.append(0)
      infoPayload.append(contentsOf: tag.utf8)
      var len = UInt32(bytes.count).littleEndian
      withUnsafeBytes(of: &len) { infoPayload.append(contentsOf: $0) }
      infoPayload.append(bytes)
      if bytes.count % 2 == 1 { infoPayload.append(0) }
    }
    appendSub("INAM", title)
    appendSub("IPRD", album)
    appendSub("IART", artist)

    var listChunk = Data("LIST".utf8)
    var listLen = UInt32(infoPayload.count).littleEndian
    withUnsafeBytes(of: &listLen) { listChunk.append(contentsOf: $0) }
    listChunk.append(infoPayload)

    let blockAlign = UInt16(channels * (bitDepth / 8))
    let byteRate = UInt32(sampleRate) * UInt32(blockAlign)
    let dataBytes = UInt32(pcm.count)
    let riffSize = UInt32(4 + 24 + 8 + pcm.count + listChunk.count)

    var out = Data(capacity: Int(riffSize) + 8)
    func putU16(_ v: UInt16) { var x = v.littleEndian; withUnsafeBytes(of: &x) { out.append(contentsOf: $0) } }
    func putU32(_ v: UInt32) { var x = v.littleEndian; withUnsafeBytes(of: &x) { out.append(contentsOf: $0) } }
    out.append(contentsOf: "RIFF".utf8)
    putU32(riffSize)
    out.append(contentsOf: "WAVE".utf8)
    out.append(contentsOf: "fmt ".utf8)
    putU32(16)
    putU16(1)
    putU16(UInt16(channels))
    putU32(UInt32(sampleRate))
    putU32(byteRate)
    putU16(blockAlign)
    putU16(UInt16(bitDepth))
    out.append(contentsOf: "data".utf8)
    putU32(dataBytes)
    out.append(pcm)
    out.append(listChunk)
    try out.write(to: url, options: .atomic)
  }

  func writeSyntheticFlac(
    to url: URL,
    pcm: Data,
    sampleRate: Int,
    bitDepth: Int,
    channels: Int,
    title: String,
    album: String,
    artist: String,
    jpegArtwork: Data?
  ) throws {
    var err = [CChar](repeating: 0, count: 256)
    let rc: Int32 = url.path.withCString { cOut in
      title.withCString { cTitle in
        album.withCString { cAlb in
          artist.withCString { cArt in
            pcm.withUnsafeBytes { pcmRaw in
              let pcmPtr = pcmRaw.bindMemory(to: UInt8.self).baseAddress
              if let art = jpegArtwork, !art.isEmpty {
                return art.withUnsafeBytes { artRaw in
                  let artPtr = artRaw.bindMemory(to: UInt8.self).baseAddress
                  return "image/jpeg".withCString { cMime in
                    fidelune_flac_encode_pcm_bytes(
                      cOut, pcmPtr, pcm.count,
                      UInt32(sampleRate), UInt32(bitDepth), UInt32(channels),
                      cTitle, cAlb, cArt, artPtr, art.count, cMime, &err, err.count
                    )
                  }
                }
              } else {
                return fidelune_flac_encode_pcm_bytes(
                  cOut, pcmPtr, pcm.count,
                  UInt32(sampleRate), UInt32(bitDepth), UInt32(channels),
                  cTitle, cAlb, cArt, nil, 0, nil, &err, err.count
                )
              }
            }
          }
        }
      }
    }
    guard rc == 0 else {
      throw CueTransformError.codecError("Synthetic FLAC encode failed: \(String(cString: err))")
    }
  }

  /// Creates a deterministic high-entropy 2000x2000 JPEG (~1.8–2.2 MB) for artwork dedup testing.
  func makeLargeDeterministicJpeg(width: Int = 2000, height: Int = 2000) throws -> Data {
    let bytesPerRow = width * 4
    var pixels = Data(count: height * bytesPerRow)
    pixels.withUnsafeMutableBytes { raw in
      let buf = raw.bindMemory(to: UInt8.self)
      var state: UInt32 = 0x1234_5678
      for y in 0..<height {
        let rowOff = y * bytesPerRow
        for x in 0..<width {
          state = state &* 1664525 &+ 1013904223
          let off = rowOff + x * 4
          buf[off] = UInt8((state >> 24) & 0xFF)
          buf[off + 1] = UInt8(((state >> 16) ^ UInt32(x & 0xFF)) & 0xFF)
          buf[off + 2] = UInt8(((state >> 8) ^ UInt32(y & 0xFF)) & 0xFF)
          buf[off + 3] = 255
        }
      }
    }
    let cs = CGColorSpaceCreateDeviceRGB()
    guard let provider = CGDataProvider(data: pixels as CFData),
          let cgImg = CGImage(
            width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32,
            bytesPerRow: bytesPerRow, space: cs,
            bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue),
            provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent
          ) else {
      throw NSError(domain: "FideluneFixture", code: 1, userInfo: [NSLocalizedDescriptionKey: "CGImage create failed"])
    }
    let out = NSMutableData()
    guard let dest = CGImageDestinationCreateWithData(out, UTType.jpeg.identifier as CFString, 1, nil) else {
      throw NSError(domain: "FideluneFixture", code: 2, userInfo: [NSLocalizedDescriptionKey: "JPEG dest failed"])
    }
    CGImageDestinationAddImage(dest, cgImg, [kCGImageDestinationLossyCompressionQuality: 0.96] as CFDictionary)
    guard CGImageDestinationFinalize(dest) else {
      throw NSError(domain: "FideluneFixture", code: 3, userInfo: [NSLocalizedDescriptionKey: "JPEG finalize failed"])
    }
    return out as Data
  }
}
