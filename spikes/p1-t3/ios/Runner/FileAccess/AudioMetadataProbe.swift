import AVFoundation
import AudioToolbox
import CryptoKit
import Foundation

struct AudioProbeMetadata {
  let codec: String
  let sampleRate: Int
  let bitDepth: Int
  let channels: Int
  let totalPcmFrames: Int64
  let durationMs: Int64
  let title: String
  let artist: String
  let album: String
  let artworkData: Data?
}

enum AudioProbeError: Error, LocalizedError {
  case emptyFile
  case unreadableFormat(String)

  var errorDescription: String? {
    switch self {
    case .emptyFile: return "Zero-byte audio file"
    case .unreadableFormat(let m): return "Unreadable audio file: \(m)"
    }
  }
}

final class AudioMetadataProbe {
  /// Computes partial content hash: SHA-256(uint64_be(fileSize) || head_64KB || tail_64KB).
  /// Caller increments file_content_opens.
  func computePartialContentHash(at url: URL, fileSize: Int64) throws -> String {
    let handle = try FileHandle(forReadingFrom: url)
    defer { try? handle.close() }

    var hasher = SHA256()
    var beSize = UInt64(max(0, fileSize)).bigEndian
    withUnsafeBytes(of: &beSize) { hasher.update(bufferPointer: $0) }

    let window = 65_536
    let head = try handle.read(upToCount: window) ?? Data()
    hasher.update(data: head)

    if fileSize > Int64(window) {
      let tailOffset = UInt64(max(0, fileSize - Int64(window)))
      try handle.seek(toOffset: tailOffset)
      let tail = try handle.read(upToCount: window) ?? Data()
      hasher.update(data: tail)
    }
    return hasher.finalize().map { String(format: "%02x", $0) }.joined()
  }

  /// Computes full file SHA-256 when partial hash + attributes have ambiguity.
  func computeFullContentHash(at url: URL) throws -> String {
    let handle = try FileHandle(forReadingFrom: url)
    defer { try? handle.close() }
    var hasher = SHA256()
    while true {
      let chunk = try handle.read(upToCount: 65_536) ?? Data()
      if chunk.isEmpty { break }
      hasher.update(data: chunk)
    }
    return hasher.finalize().map { String(format: "%02x", $0) }.joined()
  }

  /// Read-only probe of audio technical properties, basic tags, and embedded artwork.
  func probe(at url: URL) throws -> AudioProbeMetadata {
    let attrs = try FileManager.default.attributesOfItem(atPath: url.path)
    let size = (attrs[.size] as? NSNumber)?.int64Value ?? 0
    if size <= 0 {
      throw AudioProbeError.emptyFile
    }
    let ext = url.pathExtension.lowercased()
    switch ext {
    case "flac":
      return try probeFlac(at: url)
    case "wav":
      return try probeWav(at: url, fileSize: size)
    default:
      return try probeViaAppleAudio(at: url, ext: ext)
    }
  }

  func extractEmbeddedArtwork(at url: URL) -> Data? {
    let ext = url.pathExtension.lowercased()
    if ext == "flac" {
      var ptr: UnsafeMutablePointer<UInt8>?
      var sz: Int = 0
      var err = [CChar](repeating: 0, count: 256)
      let rc = url.path.withCString { cPath in
        fidelune_flac_extract_picture(cPath, &ptr, &sz, &err, err.count)
      }
      if rc == 0, let p = ptr, sz > 0 {
        let data = Data(bytes: p, count: sz)
        fidelune_flac_free(p)
        return data
      }
      return nil
    }
    return extractAVAssetArtwork(at: url)
  }

  // MARK: - FLAC via pinned Xiph libFLAC 1.5.0

  private func probeFlac(at url: URL) throws -> AudioProbeMetadata {
    var info = FideluneFlacInfo()
    var err = [CChar](repeating: 0, count: 256)
    let rc = url.path.withCString { cPath in
      fidelune_flac_probe(cPath, &info, &err, err.count)
    }
    guard rc == 0 else {
      let msg = String(cString: err)
      throw AudioProbeError.unreadableFormat("FLAC probe failed: \(msg)")
    }
    // Verify file isn't severely truncated vs STREAMINFO if total_samples == 0
    let sr = Int(info.sample_rate)
    let bd = Int(info.bit_depth)
    let ch = Int(info.channels)
    let frames = Int64(info.total_samples)
    let durMs = sr > 0 ? (frames * 1000) / Int64(sr) : 0

    // Sanity check stream readability of first frame to catch truncated FLAC files cleanly.
    var checkErr = [CChar](repeating: 0, count: 256)
    var decoded: UInt64 = 0
    let checkEnd: UInt64 = info.total_samples > 0 ? min(info.total_samples, 64) : 64
    let decRc = url.path.withCString { cPath in
      fidelune_flac_decode_pcm_stream(cPath, 0, checkEnd, nil, nil, nil, &decoded, &checkErr, checkErr.count)
    }
    if decRc != 0 || decoded == 0 {
      throw AudioProbeError.unreadableFormat("FLAC stream truncated or corrupt: \(String(cString: checkErr))")
    }

    let title = withUnsafeBytes(of: info.title) { ptr in
      String(cString: ptr.bindMemory(to: CChar.self).baseAddress!)
    }
    let artist = withUnsafeBytes(of: info.artist) { ptr in
      String(cString: ptr.bindMemory(to: CChar.self).baseAddress!)
    }
    let album = withUnsafeBytes(of: info.album) { ptr in
      String(cString: ptr.bindMemory(to: CChar.self).baseAddress!)
    }

    var artData: Data?
    if info.has_picture && info.picture_bytes > 0 {
      artData = extractEmbeddedArtwork(at: url)
    }

    let fallbackTitle = url.deletingPathExtension().lastPathComponent
    let fallbackAlbum = url.deletingLastPathComponent().lastPathComponent
    return AudioProbeMetadata(
      codec: "flac",
      sampleRate: sr,
      bitDepth: bd,
      channels: ch,
      totalPcmFrames: frames,
      durationMs: durMs,
      title: title.isEmpty ? fallbackTitle : title,
      artist: artist,
      album: album.isEmpty ? fallbackAlbum : album,
      artworkData: artData
    )
  }

  // MARK: - WAV (Pure Swift RIFF/WAVE PCM Parser)

  private func probeWav(at url: URL, fileSize: Int64) throws -> AudioProbeMetadata {
    guard fileSize >= 44 else {
      throw AudioProbeError.unreadableFormat("WAV too small (\(fileSize) B)")
    }
    let handle = try FileHandle(forReadingFrom: url)
    defer { try? handle.close() }

    guard let header = try handle.read(upToCount: 12), header.count == 12 else {
      throw AudioProbeError.unreadableFormat("Failed reading WAV RIFF header")
    }
    let riff = String(data: header[0..<4], encoding: .ascii)
    let wave = String(data: header[8..<12], encoding: .ascii)
    guard riff == "RIFF", wave == "WAVE" else {
      throw AudioProbeError.unreadableFormat("Invalid RIFF/WAVE magic")
    }

    var sampleRate = 0
    var bitDepth = 0
    var channels = 0
    var blockAlign = 0
    var dataSize: Int64 = 0
    var foundFmt = false
    var foundData = false
    var title = ""
    var artist = ""
    var album = ""

    var offset: UInt64 = 12
    let uSize = UInt64(fileSize)

    while offset + 8 <= uSize {
      try handle.seek(toOffset: offset)
      guard let chunkHdr = try handle.read(upToCount: 8), chunkHdr.count == 8 else { break }
      let chunkId = String(data: chunkHdr[0..<4], encoding: .ascii) ?? ""
      let chunkSize = UInt64(readUInt32LE(chunkHdr, at: 4))
      let payloadStart = offset + 8
      if payloadStart + chunkSize > uSize {
        throw AudioProbeError.unreadableFormat("WAV chunk '\(chunkId)' truncated")
      }

      if chunkId == "fmt " && chunkSize >= 16 {
        guard let fmt = try handle.read(upToCount: Int(min(chunkSize, 40))), fmt.count >= 16 else {
          throw AudioProbeError.unreadableFormat("WAV fmt chunk unreadable")
        }
        channels = Int(readUInt16LE(fmt, at: 2))
        sampleRate = Int(readUInt32LE(fmt, at: 4))
        blockAlign = Int(readUInt16LE(fmt, at: 12))
        bitDepth = Int(readUInt16LE(fmt, at: 14))
        foundFmt = true
      } else if chunkId == "data" {
        dataSize = Int64(chunkSize)
        foundData = true
      } else if chunkId == "LIST" && chunkSize >= 4 && chunkSize <= 65_536 {
        if let listData = try handle.read(upToCount: Int(chunkSize)), listData.count >= 4 {
          let listType = String(data: listData[0..<4], encoding: .ascii)
          if listType == "INFO" {
            var p = 4
            while p + 8 <= listData.count {
              let sid = String(data: listData[p..<(p + 4)], encoding: .ascii) ?? ""
              let slen = Int(readUInt32LE(listData, at: p + 4))
              let sStart = p + 8
              let sEnd = min(sStart + slen, listData.count)
              let rawStr = String(data: listData[sStart..<sEnd], encoding: .utf8)?
                .trimmingCharacters(in: CharacterSet(charactersIn: "\0 \r\n")) ?? ""
              if sid == "INAM" { title = rawStr }
              else if sid == "IART" { artist = rawStr }
              else if sid == "IPRD" { album = rawStr }
              p = sStart + slen + (slen % 2)
            }
          }
        }
      }

      let padded = chunkSize + (chunkSize % 2)
      offset = payloadStart + padded
    }

    guard foundFmt, foundData, sampleRate > 0, channels > 0, blockAlign > 0 else {
      throw AudioProbeError.unreadableFormat("WAV missing fmt or data chunk")
    }
    let totalFrames = dataSize / Int64(blockAlign)
    let durMs = (totalFrames * 1000) / Int64(sampleRate)
    let fallbackTitle = url.deletingPathExtension().lastPathComponent
    let fallbackAlbum = url.deletingLastPathComponent().lastPathComponent

    return AudioProbeMetadata(
      codec: "wav",
      sampleRate: sampleRate,
      bitDepth: bitDepth,
      channels: channels,
      totalPcmFrames: totalFrames,
      durationMs: durMs,
      title: title.isEmpty ? fallbackTitle : title,
      artist: artist,
      album: album.isEmpty ? fallbackAlbum : album,
      artworkData: nil
    )
  }

  // MARK: - Apple Native AudioToolbox + AVURLAsset (ALAC / M4A / MP3 / AAC / AIFF)

  private func probeViaAppleAudio(at url: URL, ext: String) throws -> AudioProbeMetadata {
    var extFile: ExtAudioFileRef?
    let status = ExtAudioFileOpenURL(url as CFURL, &extFile)
    guard status == noErr, let fileRef = extFile else {
      throw AudioProbeError.unreadableFormat("ExtAudioFileOpenURL failed (\(status))")
    }
    defer { ExtAudioFileDispose(fileRef) }

    var asbd = AudioStreamBasicDescription()
    var propSize = UInt32(MemoryLayout<AudioStreamBasicDescription>.size)
    let fmtStatus = ExtAudioFileGetProperty(
      fileRef, kExtAudioFileProperty_FileDataFormat, &propSize, &asbd
    )
    guard fmtStatus == noErr, asbd.mSampleRate > 0, asbd.mChannelsPerFrame > 0 else {
      throw AudioProbeError.unreadableFormat("Invalid AudioStreamBasicDescription (\(fmtStatus))")
    }

    var frameCount: Int64 = 0
    var framePropSize = UInt32(MemoryLayout<Int64>.size)
    _ = ExtAudioFileGetProperty(
      fileRef, kExtAudioFileProperty_FileLengthFrames, &framePropSize, &frameCount
    )

    let sr = Int(asbd.mSampleRate)
    let ch = Int(asbd.mChannelsPerFrame)
    var bd = Int(asbd.mBitsPerChannel)
    var codec = ext
    if asbd.mFormatID == kAudioFormatAppleLossless {
      codec = "alac"
      if bd == 0 {
        switch asbd.mFormatFlags {
        case 1: bd = 16
        case 2: bd = 20
        case 3: bd = 24
        case 4: bd = 32
        default: bd = 16
        }
      }
    } else if asbd.mFormatID == kAudioFormatMPEG4AAC {
      codec = "aac"
      if bd == 0 { bd = 16 }
    } else if asbd.mFormatID == kAudioFormatMPEGLayer3 {
      codec = "mp3"
      if bd == 0 { bd = 16 }
    } else if bd == 0 {
      bd = 16
    }

    let durMs = sr > 0 ? (frameCount * 1000) / Int64(sr) : 0
    let asset = AVURLAsset(url: url)
    var title = ""
    var artist = ""
    var album = ""
    var artData: Data?

    for item in asset.commonMetadata {
      if item.commonKey == .commonKeyTitle, let s = item.stringValue, !s.isEmpty {
        title = s
      } else if item.commonKey == .commonKeyArtist, let s = item.stringValue, !s.isEmpty {
        artist = s
      } else if item.commonKey == .commonKeyAlbumName, let s = item.stringValue, !s.isEmpty {
        album = s
      } else if item.commonKey == .commonKeyArtwork, let d = item.dataValue, !d.isEmpty {
        artData = d
      }
    }

    let fallbackTitle = url.deletingPathExtension().lastPathComponent
    let fallbackAlbum = url.deletingLastPathComponent().lastPathComponent
    return AudioProbeMetadata(
      codec: codec,
      sampleRate: sr,
      bitDepth: bd,
      channels: ch,
      totalPcmFrames: frameCount,
      durationMs: durMs,
      title: title.isEmpty ? fallbackTitle : title,
      artist: artist,
      album: album.isEmpty ? fallbackAlbum : album,
      artworkData: artData
    )
  }

  private func extractAVAssetArtwork(at url: URL) -> Data? {
    let asset = AVURLAsset(url: url)
    for item in asset.commonMetadata where item.commonKey == .commonKeyArtwork {
      if let d = item.dataValue, !d.isEmpty { return d }
    }
    return nil
  }

  private func readUInt16LE(_ data: Data, at offset: Int) -> UInt16 {
    UInt16(data[offset]) | (UInt16(data[offset + 1]) << 8)
  }

  private func readUInt32LE(_ data: Data, at offset: Int) -> UInt32 {
    UInt32(data[offset])
      | (UInt32(data[offset + 1]) << 8)
      | (UInt32(data[offset + 2]) << 16)
      | (UInt32(data[offset + 3]) << 24)
  }
}
