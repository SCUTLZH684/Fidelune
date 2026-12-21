import AVFoundation
import CryptoKit
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// ImageIO thumbnail generator (512 px / 1200 px) with decode size guard, SHA-256 deduplication,
/// and atomic write into `Library/Caches/Fidelune/artwork/`.
/// Raw image bytes NEVER cross the Dart bridge.
final class ArtworkThumbnailGenerator {
    static let maxAllowedRawBytes = 32 * 1024 * 1024 // 32 MB raw guard
    static let maxAllowedDimensionPx = 16_384
    static let maxAllowedTotalPixels = 64_000_000 // ~64 MP decode guard

    private let layout: SandboxLayoutManager
    private let jpegQuality: Double

    init(layout: SandboxLayoutManager, jpegQuality: Double = 0.84) {
        self.layout = layout
        self.jpegQuality = jpegQuality
    }

    func generateThumbnail(
        relativePath: String,
        artworkSha256: String,
        maxPx: Int
    ) -> ArtworkThumbResult {
        let clampedPx = max(64, min(maxPx, 2048))
        let safeSha = artworkSha256.lowercased().filter { $0.isHexDigit }
        guard !safeSha.isEmpty else {
            return ArtworkThumbResult(
                success: false,
                cacheRelPath: nil,
                sizeBytes: 0,
                width: 0,
                height: 0,
                errorCode: .invalidArgument,
                detail: "artworkSha256 must be a non-empty hex string"
            )
        }

        let cacheFileName = "\(safeSha)_\(clampedPx).jpg"
        let targetURL = layout.artworkCacheURL.appendingPathComponent(cacheFileName)

        // Fast deduplication hit: if already cached and non-empty, return with 0 ImageIO decode cost.
        if layout.fileManager.fileExists(atPath: targetURL.path),
           let attrs = try? layout.fileManager.attributesOfItem(atPath: targetURL.path),
           let sz = (attrs[.size] as? NSNumber)?.int64Value,
           sz > 0 {
            let dims = readDimensions(ofFile: targetURL)
            return ArtworkThumbResult(
                success: true,
                cacheRelPath: cacheFileName,
                sizeBytes: sz,
                width: Int64(dims.width),
                height: Int64(dims.height),
                errorCode: .none,
                detail: nil
            )
        }

        let safePath: SafeRelativePath
        let sourceURL: URL
        do {
            safePath = try SafeRelativePath(relativePath)
            sourceURL = try safePath.resolveURL(under: layout.musicRootURL, requireExisting: true)
        } catch {
            return ArtworkThumbResult(
                success: false,
                cacheRelPath: nil,
                sizeBytes: 0,
                width: 0,
                height: 0,
                errorCode: MusicSnapshotEnumerator.classifyError(error),
                detail: error.localizedDescription
            )
        }

        guard let rawImageData = loadArtworkBytes(from: sourceURL) else {
            return ArtworkThumbResult(
                success: false,
                cacheRelPath: nil,
                sizeBytes: 0,
                width: 0,
                height: 0,
                errorCode: .notFound,
                detail: "No embedded or file artwork found at \(safePath.normalizedPath)"
            )
        }

        return decodeAndCache(
            rawArtworkData: rawImageData,
            expectedSha256: safeSha,
            maxPx: clampedPx,
            targetURL: targetURL,
            cacheFileName: cacheFileName
        )
    }

    func decodeAndCache(
        rawArtworkData: Data,
        expectedSha256: String? = nil,
        maxPx: Int = 512,
        targetURL: URL? = nil,
        cacheFileName: String? = nil
    ) -> ArtworkThumbResult {
        guard !rawArtworkData.isEmpty, rawArtworkData.count <= Self.maxAllowedRawBytes else {
            return ArtworkThumbResult(
                success: false,
                cacheRelPath: nil,
                sizeBytes: 0,
                width: 0,
                height: 0,
                errorCode: .corruptFormat,
                detail: "Artwork byte size out of bounds (\(rawArtworkData.count) B)"
            )
        }

        let computedSha = SHA256.hash(data: rawArtworkData).map { String(format: "%02x", $0) }.joined()
        let finalSha = expectedSha256 ?? computedSha
        let finalName = cacheFileName ?? "\(finalSha)_\(maxPx).jpg"
        let finalURL = targetURL ?? layout.artworkCacheURL.appendingPathComponent(finalName)

        let sourceOptions: [CFString: Any] = [kCGImageSourceShouldCache: false]
        guard let src = CGImageSourceCreateWithData(rawArtworkData as CFData, sourceOptions as CFDictionary) else {
            return ArtworkThumbResult(
                success: false,
                cacheRelPath: nil,
                sizeBytes: 0,
                width: 0,
                height: 0,
                errorCode: .corruptFormat,
                detail: "CGImageSourceCreateWithData failed"
            )
        }

        // Decode size guard: inspect header properties BEFORE allocating pixel buffers.
        if let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any] {
            let w = (props[kCGImagePropertyPixelWidth] as? NSNumber)?.intValue ?? 0
            let h = (props[kCGImagePropertyPixelHeight] as? NSNumber)?.intValue ?? 0
            if w <= 0 || h <= 0 ||
                w > Self.maxAllowedDimensionPx ||
                h > Self.maxAllowedDimensionPx ||
                Int64(w) * Int64(h) > Int64(Self.maxAllowedTotalPixels) {
                return ArtworkThumbResult(
                    success: false,
                    cacheRelPath: nil,
                    sizeBytes: 0,
                    width: 0,
                    height: 0,
                    errorCode: .corruptFormat,
                    detail: "Artwork dimensions rejected by decode guard (\(w)x\(h))"
                )
            }
        }

        let thumbOptions: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPx,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
        ]
        guard let cgImage = CGImageSourceCreateThumbnailAtIndex(src, 0, thumbOptions as CFDictionary) else {
            return ArtworkThumbResult(
                success: false,
                cacheRelPath: nil,
                sizeBytes: 0,
                width: 0,
                height: 0,
                errorCode: .corruptFormat,
                detail: "CGImageSourceCreateThumbnailAtIndex failed"
            )
        }

        let outData = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(outData, UTType.jpeg.identifier as CFString, 1, nil) else {
            return ArtworkThumbResult(
                success: false,
                cacheRelPath: nil,
                sizeBytes: 0,
                width: 0,
                height: 0,
                errorCode: .ioError,
                detail: "CGImageDestinationCreateWithData failed"
            )
        }
        let destProps: [CFString: Any] = [
            kCGImageDestinationLossyCompressionQuality: jpegQuality,
        ]
        CGImageDestinationAddImage(dest, cgImage, destProps as CFDictionary)
        guard CGImageDestinationFinalize(dest) else {
            return ArtworkThumbResult(
                success: false,
                cacheRelPath: nil,
                sizeBytes: 0,
                width: 0,
                height: 0,
                errorCode: .ioError,
                detail: "CGImageDestinationFinalize failed"
            )
        }

        do {
            try layout.fileManager.createDirectory(at: layout.artworkCacheURL, withIntermediateDirectories: true)
            let finalBytes = outData as Data
            try finalBytes.write(to: finalURL, options: .atomic)
            try? layout.fileManager.setAttributes(
                [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication],
                ofItemAtPath: finalURL.path
            )
            return ArtworkThumbResult(
                success: true,
                cacheRelPath: finalName,
                sizeBytes: Int64(finalBytes.count),
                width: Int64(cgImage.width),
                height: Int64(cgImage.height),
                errorCode: .none,
                detail: nil
            )
        } catch {
            return ArtworkThumbResult(
                success: false,
                cacheRelPath: nil,
                sizeBytes: 0,
                width: 0,
                height: 0,
                errorCode: MusicSnapshotEnumerator.classifyError(error),
                detail: error.localizedDescription
            )
        }
    }

    private func loadArtworkBytes(from url: URL) -> Data? {
        let ext = url.pathExtension.lowercased()
        if SandboxLayoutManager.coverImageExtensions.contains(ext) {
            if let attrs = try? layout.fileManager.attributesOfItem(atPath: url.path),
               let sz = (attrs[.size] as? NSNumber)?.intValue,
               sz > 0, sz <= Self.maxAllowedRawBytes {
                return try? Data(contentsOf: url, options: .mappedIfSafe)
            }
            return nil
        }

        // Primary extraction via TagLib 2.3.2 bridge (covers FLAC, MP3, M4A/ALAC, AIFF, WAV, WV, OGG, Opus, APE, DSF, etc.)
        var rawPtr: UnsafeMutablePointer<UInt8>?
        var rawLen: Int = 0
        let rc = url.path.withCString { cPath in
            fidelune_meta_extract_artwork(cPath, &rawPtr, &rawLen)
        }
        if rc == 0, let ptr = rawPtr, rawLen > 0 {
            let data = Data(bytes: ptr, count: rawLen)
            fidelune_meta_free_buffer(ptr)
            return data
        }
        if let ptr = rawPtr {
            fidelune_meta_free_buffer(ptr)
        }

        // Secondary fallback for FLAC via libFLAC
        if ext == "flac" {
            var flacPtr: UnsafeMutablePointer<UInt8>?
            var flacLen: Int = 0
            var err = [CChar](repeating: 0, count: 256)
            let frc = url.path.withCString { cPath in
                fidelune_flac_extract_picture(cPath, &flacPtr, &flacLen, &err, err.count)
            }
            if frc == 0, let p = flacPtr, flacLen > 0 {
                let data = Data(bytes: p, count: flacLen)
                fidelune_flac_free(p)
                return data
            }
        }

        // Tertiary fallback via AVURLAsset
        let asset = AVURLAsset(url: url)
        for item in asset.commonMetadata where item.commonKey == .commonKeyArtwork {
            if let data = item.dataValue, !data.isEmpty {
                return data
            }
        }
        return nil
    }

    private func readDimensions(ofFile url: URL) -> (width: Int, height: Int) {
        guard let src = CGImageSourceCreateWithURL(url as CFURL, nil),
              let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any] else {
            return (0, 0)
        }
        let w = (props[kCGImagePropertyPixelWidth] as? NSNumber)?.intValue ?? 0
        let h = (props[kCGImagePropertyPixelHeight] as? NSNumber)?.intValue ?? 0
        return (w, h)
    }
}
