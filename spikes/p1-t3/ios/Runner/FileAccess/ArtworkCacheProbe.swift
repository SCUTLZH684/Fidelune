import CryptoKit
import Foundation
import ImageIO
import UniformTypeIdentifiers

struct ArtworkCacheResult {
  let sha256: String
  let cachedURL: URL
  let decodedNow: Bool
  let cachedBytes: Int64
}

final class ArtworkCacheProbe {
  private let layout: SandboxLayoutManager
  private let maxPixelSize: Int
  private let jpegQuality: Double

  init(layout: SandboxLayoutManager, maxPixelSize: Int = 512, jpegQuality: Double = 0.82) {
    self.layout = layout
    self.maxPixelSize = maxPixelSize
    self.jpegQuality = jpegQuality
  }

  /// Deduplicates embedded cover art by SHA-256 of raw image bytes.
  /// If a thumbnail already exists in Library/Caches/Fidelune/artwork/<sha256>.jpg,
  /// returns immediately with decodedNow = false (0 ImageIO decode cost).
  func cacheThumbnailIfNeeded(rawArtworkData: Data) throws -> ArtworkCacheResult {
    let digest = SHA256.hash(data: rawArtworkData)
      .map { String(format: "%02x", $0) }
      .joined()
    let targetURL = layout.artworkCacheURL.appendingPathComponent("\(digest).jpg")

    if layout.fileManager.fileExists(atPath: targetURL.path),
       let attrs = try? layout.fileManager.attributesOfItem(atPath: targetURL.path),
       let size = attrs[.size] as? NSNumber,
       size.int64Value > 0 {
      return ArtworkCacheResult(
        sha256: digest,
        cachedURL: targetURL,
        decodedNow: false,
        cachedBytes: size.int64Value
      )
    }

    try layout.fileManager.createDirectory(
      at: layout.artworkCacheURL, withIntermediateDirectories: true
    )

    let sourceOptions: [CFString: Any] = [
      kCGImageSourceShouldCache: false,
    ]
    guard let src = CGImageSourceCreateWithData(rawArtworkData as CFData, sourceOptions as CFDictionary) else {
      throw NSError(
        domain: "FideluneArtwork", code: 1,
        userInfo: [NSLocalizedDescriptionKey: "CGImageSourceCreateWithData failed"]
      )
    }

    let thumbOptions: [CFString: Any] = [
      kCGImageSourceCreateThumbnailFromImageAlways: true,
      kCGImageSourceThumbnailMaxPixelSize: maxPixelSize,
      kCGImageSourceCreateThumbnailWithTransform: true,
      kCGImageSourceShouldCacheImmediately: true,
    ]
    guard let cgImage = CGImageSourceCreateThumbnailAtIndex(src, 0, thumbOptions as CFDictionary) else {
      throw NSError(
        domain: "FideluneArtwork", code: 2,
        userInfo: [NSLocalizedDescriptionKey: "CGImageSourceCreateThumbnailAtIndex failed"]
      )
    }

    let outData = NSMutableData()
    let jpegType = UTType.jpeg.identifier as CFString
    guard let dest = CGImageDestinationCreateWithData(outData, jpegType, 1, nil) else {
      throw NSError(
        domain: "FideluneArtwork", code: 3,
        userInfo: [NSLocalizedDescriptionKey: "CGImageDestinationCreateWithData failed"]
      )
    }
    let destProps: [CFString: Any] = [
      kCGImageDestinationLossyCompressionQuality: jpegQuality,
    ]
    CGImageDestinationAddImage(dest, cgImage, destProps as CFDictionary)
    guard CGImageDestinationFinalize(dest) else {
      throw NSError(
        domain: "FideluneArtwork", code: 4,
        userInfo: [NSLocalizedDescriptionKey: "CGImageDestinationFinalize failed"]
      )
    }

    let finalData = outData as Data
    try finalData.write(to: targetURL, options: .atomic)
    try? layout.fileManager.setAttributes(
      [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication],
      ofItemAtPath: targetURL.path
    )

    return ArtworkCacheResult(
      sha256: digest,
      cachedURL: targetURL,
      decodedNow: true,
      cachedBytes: Int64(finalData.count)
    )
  }

  func rebuildThumbnailForTrackFile(url: URL, probe: AudioMetadataProbe) throws -> ArtworkCacheResult? {
    guard let raw = probe.extractEmbeddedArtwork(at: url), !raw.isEmpty else {
      return nil
    }
    return try cacheThumbnailIfNeeded(rawArtworkData: raw)
  }
}
