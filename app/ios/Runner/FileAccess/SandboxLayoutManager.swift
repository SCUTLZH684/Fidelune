import Foundation
import UIKit

/// Prepares and manages Fidelune's frozen V1.0 iOS sandbox directory layout:
/// - `Documents/Music/`: sole visible media root (excluded from iCloud backup + README)
/// - `Library/Application Support/Fidelune/`: `library.sqlite`, `diagnostics/`,
///   `imported_lyrics/`, `delete_staging/`, `cue_staging/`, `migration_staging/`
///   (`completeUntilFirstUserAuthentication` + excluded from backup)
/// - `Library/Caches/Fidelune/artwork/`: rebuildable cover thumbnails only
/// - `tmp/fidelune-work/jobs/`: disposable transient job artifacts only
final class SandboxLayoutManager {
    static let supportedAudioExtensions: Set<String> = [
        "flac", "alac", "wav", "wv", "mp3", "aac", "m4a", "opus", "ogg",
        "aif", "aiff", "ape", "dsf", "dff", "caf", "wma", "mka",
    ]
    static let cueExtension = "cue"
    static let lyricExtensions: Set<String> = ["lrc", "txt"]
    static let ripLogExtensions: Set<String> = ["log"]
    static let coverImageExtensions: Set<String> = ["jpg", "jpeg", "png", "webp", "heic", "bmp", "gif"]
    static let musicReadmeName = "README-Fidelune-Music.txt"

    let fileManager: FileManager
    let documentsURL: URL
    let musicRootURL: URL
    let appSupportURL: URL
    let databaseURL: URL
    let diagnosticsURL: URL
    let importedLyricsURL: URL
    let deleteStagingURL: URL
    let cueStagingURL: URL
    let migrationStagingURL: URL
    let cachesRootURL: URL
    let artworkCacheURL: URL
    let tmpWorkURL: URL
    let tmpJobsURL: URL

    init(customRootURL: URL? = nil, fileManager: FileManager = .default) throws {
        self.fileManager = fileManager
        if let customRoot = customRootURL {
            self.documentsURL = customRoot.appendingPathComponent("Documents", isDirectory: true)
            self.appSupportURL = customRoot.appendingPathComponent("Library/Application Support/Fidelune", isDirectory: true)
            self.cachesRootURL = customRoot.appendingPathComponent("Library/Caches/Fidelune", isDirectory: true)
            self.tmpWorkURL = customRoot.appendingPathComponent("tmp/fidelune-work", isDirectory: true)
        } else {
            let docs = try fileManager.url(
                for: .documentDirectory,
                in: .userDomainMask,
                appropriateFor: nil,
                create: true
            )
            let support = try fileManager.url(
                for: .applicationSupportDirectory,
                in: .userDomainMask,
                appropriateFor: nil,
                create: true
            ).appendingPathComponent("Fidelune", isDirectory: true)
            let caches = try fileManager.url(
                for: .cachesDirectory,
                in: .userDomainMask,
                appropriateFor: nil,
                create: true
            ).appendingPathComponent("Fidelune", isDirectory: true)
            let tmp = fileManager.temporaryDirectory.appendingPathComponent("fidelune-work", isDirectory: true)

            self.documentsURL = docs
            self.appSupportURL = support
            self.cachesRootURL = caches
            self.tmpWorkURL = tmp
        }

        self.musicRootURL = documentsURL.appendingPathComponent("Music", isDirectory: true)
        self.databaseURL = appSupportURL.appendingPathComponent("library.sqlite", isDirectory: false)
        self.diagnosticsURL = appSupportURL.appendingPathComponent("diagnostics", isDirectory: true)
        self.importedLyricsURL = appSupportURL.appendingPathComponent("imported_lyrics", isDirectory: true)
        self.deleteStagingURL = appSupportURL.appendingPathComponent("delete_staging", isDirectory: true)
        self.cueStagingURL = appSupportURL.appendingPathComponent("cue_staging", isDirectory: true)
        self.migrationStagingURL = appSupportURL.appendingPathComponent("migration_staging", isDirectory: true)
        self.artworkCacheURL = cachesRootURL.appendingPathComponent("artwork", isDirectory: true)
        self.tmpJobsURL = tmpWorkURL.appendingPathComponent("jobs", isDirectory: true)

        try prepareLayout()
    }

    func prepareLayout() throws {
        let allDirs = [
            documentsURL,
            musicRootURL,
            appSupportURL,
            diagnosticsURL,
            importedLyricsURL,
            deleteStagingURL,
            cueStagingURL,
            migrationStagingURL,
            cachesRootURL,
            artworkCacheURL,
            tmpWorkURL,
            tmpJobsURL,
        ]
        for dir in allDirs {
            try fileManager.createDirectory(at: dir, withIntermediateDirectories: true)
        }

        // Exclude Documents/Music/ and internal staging/cache directories from iCloud device backups.
        let backupExcludedDirs = [
            musicRootURL,
            diagnosticsURL,
            deleteStagingURL,
            cueStagingURL,
            migrationStagingURL,
            cachesRootURL,
            artworkCacheURL,
        ]
        for dir in backupExcludedDirs {
            var mutableURL = dir
            var values = URLResourceValues()
            values.isExcludedFromBackup = true
            try? mutableURL.setResourceValues(values)
        }

        // Write README-Fidelune-Music.txt so iOS Files app always surfaces Documents/Music/.
        let readmeURL = musicRootURL.appendingPathComponent(Self.musicReadmeName)
        if !fileManager.fileExists(atPath: readmeURL.path) {
            let content = """
            Fidelune Music Root (Documents/Music/)
            Place your local music albums, audio files, CUE sheets, lyrics, and cover art here
            via the iOS Files app or USB File Sharing.
            Excluded from iCloud device backup by default. Ignored by Fidelune scanner.
            """
            try content.data(using: .utf8)?.write(to: readmeURL, options: .atomic)
        }

        // Enforce completeUntilFirstUserAuthentication on private data and cache directories
        // so lock-screen continuous playback can read SQLite, lyrics, and artwork cleanly.
        let protectedDirs = [
            appSupportURL,
            diagnosticsURL,
            importedLyricsURL,
            deleteStagingURL,
            cueStagingURL,
            migrationStagingURL,
            cachesRootURL,
            artworkCacheURL,
        ]
        for dir in protectedDirs {
            try? fileManager.setAttributes(
                [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication],
                ofItemAtPath: dir.path
            )
        }
    }

    func enforceDatabaseProtection() {
        let paths = [
            databaseURL.path,
            databaseURL.path + "-wal",
            databaseURL.path + "-shm",
        ]
        for p in paths where fileManager.fileExists(atPath: p) {
            try? fileManager.setAttributes(
                [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication],
                ofItemAtPath: p
            )
        }
    }

    func isMusicExcludedFromBackup() -> Bool {
        let values = try? musicRootURL.resourceValues(forKeys: [.isExcludedFromBackupKey])
        return values?.isExcludedFromBackup ?? false
    }

    func isDirectoryExcludedFromBackup(_ url: URL) -> Bool {
        let values = try? url.resourceValues(forKeys: [.isExcludedFromBackupKey])
        return values?.isExcludedFromBackup ?? false
    }

    func availableDiskCapacityBytes() -> Int64 {
        if let vals = try? musicRootURL.resourceValues(
            forKeys: [.volumeAvailableCapacityForImportantUsageKey, .volumeAvailableCapacityKey]
        ) {
            if let imp = vals.volumeAvailableCapacityForImportantUsage, imp > 0 {
                return imp
            }
            if let cap = vals.volumeAvailableCapacity, cap > 0 {
                return Int64(cap)
            }
        }
        if let attrs = try? fileManager.attributesOfFileSystem(forPath: musicRootURL.path),
           let free = attrs[.systemFreeSize] as? NSNumber {
            return free.int64Value
        }
        return 0
    }

    func measureDirectoryLogicalBytes(_ dir: URL) -> Int64 {
        guard fileManager.fileExists(atPath: dir.path) else { return 0 }
        let keys: Set<URLResourceKey> = [.isRegularFileKey, .fileSizeKey]
        guard let enumerator = fileManager.enumerator(
            at: dir,
            includingPropertiesForKeys: Array(keys),
            options: [],
            errorHandler: nil
        ) else {
            return 0
        }
        var total: Int64 = 0
        for case let url as URL in enumerator {
            guard let vals = try? url.resourceValues(forKeys: keys),
                  vals.isRegularFile == true else { continue }
            total += Int64(vals.fileSize ?? 0)
        }
        return total
    }

    func measureStorageBreakdown() -> StorageBreakdownInfo {
        let musicBytes = measureDirectoryLogicalBytes(musicRootURL)
        let dbAndOrgBytes = measureDirectoryLogicalBytes(appSupportURL)
        let artBytes = measureDirectoryLogicalBytes(artworkCacheURL)
        let tmpBytes = measureDirectoryLogicalBytes(tmpWorkURL)
        let availBytes = availableDiskCapacityBytes()
        return StorageBreakdownInfo(
            musicBytes: musicBytes,
            databaseAndOrgBytes: dbAndOrgBytes,
            artworkCacheBytes: artBytes,
            tmpWorkBytes: tmpBytes,
            availableDiskBytes: availBytes
        )
    }

    func toPigeonLayoutInfo(identityTable: OpaqueFileIdentityTable) -> SandboxLayoutInfo {
        let isProtectedAvail: Bool
        if Thread.isMainThread {
            isProtectedAvail = UIApplication.shared.isProtectedDataAvailable
        } else {
            isProtectedAvail = DispatchQueue.main.sync {
                UIApplication.shared.isProtectedDataAvailable
            }
        }
        return SandboxLayoutInfo(
            musicRootPath: musicRootURL.path,
            appSupportPath: appSupportURL.path,
            databasePath: databaseURL.path,
            importedLyricsPath: importedLyricsURL.path,
            deleteStagingPath: deleteStagingURL.path,
            cueStagingPath: cueStagingURL.path,
            migrationStagingPath: migrationStagingURL.path,
            artworkCachePath: artworkCacheURL.path,
            tmpWorkPath: tmpWorkURL.path,
            identitySession: identityTable.identitySession,
            isProtectedDataAvailable: isProtectedAvail
        )
    }

    func findLeakedInternalFilesInDocuments() -> [String] {
        var leaked: [String] = []
        guard let items = try? fileManager.contentsOfDirectory(
            at: documentsURL,
            includingPropertiesForKeys: [.isDirectoryKey]
        ) else {
            return leaked
        }
        for item in items {
            let name = item.lastPathComponent
            if name == "Music" || name == ".Trash" { continue }
            leaked.append(name)
        }
        return leaked
    }
}
