import Foundation
import UIKit
import UniformTypeIdentifiers

/// Coordinated file mutation executor implementing Pigeon `SandboxFileHostApi`.
/// Handles:
/// - Exclusive `NSFileCoordinator` physical moves/renames with non-overwrite & version verification
/// - Folder moves/renames with full manifest validation and root/subtree guards
/// - 3-phase `delete_staging` (`stageDeleteToAppSupport` / `restoreStagedDelete` / `unlinkVerifiedStage`)
/// - Version-verified `shareFile` (`UIActivityViewController`)
/// - `UIDocumentPickerViewController` export & import
/// - Private lyric copy/delete under `Library/Application Support/Fidelune/imported_lyrics/`
/// - Selective cache & orphan tmp cleanup (`clearArtworkCacheAndOrphanJobs(activeJobIds)`)
/// - Storage breakdown measurement & CUE transform delegation
final class FileMutationExecutor: NSObject, SandboxFileHostApi, UIDocumentPickerDelegate {
    private let layout: SandboxLayoutManager
    private let identityTable: OpaqueFileIdentityTable
    private let enumerator: MusicSnapshotEnumerator
    private let artworkGenerator: ArtworkThumbnailGenerator
    private let cueEngine: CueTransformEngine
    private let snapshotApi: SandboxSnapshotFlutterApi

    private enum PendingPickerMode {
        case exportFile(completion: (Result<FileOpResult, Error>) -> Void)
        case importFiles(
            targetSubdirRelPath: String?,
            completion: (Result<[String?], Error>) -> Void
        )
    }

    private var pendingPicker: PendingPickerMode?

    init(
        layout: SandboxLayoutManager,
        identityTable: OpaqueFileIdentityTable,
        snapshotApi: SandboxSnapshotFlutterApi,
        cueEngine: CueTransformEngine? = nil
    ) {
        self.layout = layout
        self.identityTable = identityTable
        self.snapshotApi = snapshotApi
        self.enumerator = MusicSnapshotEnumerator(layout: layout, identityTable: identityTable)
        self.artworkGenerator = ArtworkThumbnailGenerator(layout: layout)
        self.cueEngine = cueEngine ?? CueTransformEngine(layout: layout)
        super.init()
    }

    // MARK: - SandboxLayout & Snapshot Streaming

    func initializeSandboxLayout(completion: @escaping (Result<SandboxLayoutInfo, Error>) -> Void) {
        Task(priority: .utility) { [weak self] in
            guard let self else { return }
            do {
                try self.layout.prepareLayout()
                self.layout.enforceDatabaseProtection()
                let info = self.layout.toPigeonLayoutInfo(identityTable: self.identityTable)
                DispatchQueue.main.async { completion(.success(info)) }
            } catch {
                DispatchQueue.main.async { completion(.failure(error)) }
            }
        }
    }

    func startMusicDirectorySnapshot(
        runId: String,
        chunkSize: Int64,
        completion: @escaping (Result<FileOpResult, Error>) -> Void
    ) {
        let size = Int(chunkSize > 0 ? chunkSize : 200)
        enumerator.startSnapshot(runId: runId, chunkSize: size) { [weak self] chunk in
            DispatchQueue.main.async {
                self?.snapshotApi.onSnapshotChunk(chunk: chunk) { _ in }
            }
        }
        DispatchQueue.main.async {
            completion(.success(FileOpResult(success: true, errorCode: .none, retryable: false, relativePath: nil, detail: nil)))
        }
    }

    func ackSnapshotChunk(
        runId: String,
        chunkSeq: Int64,
        completion: @escaping (Result<Void, Error>) -> Void
    ) {
        enumerator.ackChunk(runId: runId, chunkSeq: chunkSeq)
        DispatchQueue.main.async { completion(.success(())) }
    }

    func cancelMusicDirectorySnapshot(
        runId: String,
        completion: @escaping (Result<Void, Error>) -> Void
    ) {
        enumerator.cancelSnapshot(runId: runId)
        DispatchQueue.main.async { completion(.success(())) }
    }

    // MARK: - Identity & Hashing

    func inspectFileIdentity(
        relativePath: String,
        completion: @escaping (Result<FileIdentityResult, Error>) -> Void
    ) {
        Task(priority: .utility) { [weak self] in
            guard let self else { return }
            let res = self.enumerator.inspectFileIdentity(relativePath: relativePath)
            DispatchQueue.main.async { completion(.success(res)) }
        }
    }

    func computeHashes(
        relativePath: String,
        expected: ExpectedFileVersion?,
        computeQuickHash: Bool,
        computeFullHash: Bool,
        completion: @escaping (Result<FileIdentityResult, Error>) -> Void
    ) {
        Task(priority: .utility) { [weak self] in
            guard let self else { return }
            let res = self.enumerator.computeHashes(
                relativePath: relativePath,
                expected: expected,
                computeQuickHash: computeQuickHash,
                computeFullHash: computeFullHash
            )
            DispatchQueue.main.async { completion(.success(res)) }
        }
    }

    // MARK: - Coordinated Physical File & Folder Moves (Non-Overwrite + Version Verified)

    func movePhysicalFile(
        opId: String,
        srcRelPath: String,
        dstRelPath: String,
        expected: ExpectedFileVersion,
        completion: @escaping (Result<FileOpResult, Error>) -> Void
    ) {
        Task(priority: .utility) { [weak self] in
            guard let self else { return }
            let res = self.executeMovePhysicalFile(
                opId: opId,
                srcRelPath: srcRelPath,
                dstRelPath: dstRelPath,
                expected: expected
            )
            DispatchQueue.main.async { completion(.success(res)) }
        }
    }

    func executeMovePhysicalFile(
        opId: String,
        srcRelPath: String,
        dstRelPath: String,
        expected: ExpectedFileVersion
    ) -> FileOpResult {
        do {
            _ = try SafeRelativePath.validateSingleSegment(opId)
            let srcSafe = try SafeRelativePath(srcRelPath)
            let dstSafe = try SafeRelativePath(dstRelPath)
            guard srcSafe.normalizedPath != dstSafe.normalizedPath else {
                return FileOpResult(success: true, errorCode: .none, retryable: false, relativePath: dstSafe.normalizedPath, detail: nil)
            }

            let srcURL = try srcSafe.resolveURL(under: layout.musicRootURL, requireExisting: true)
            let dstURL = try dstSafe.resolveURL(under: layout.musicRootURL, requireExisting: false)

            // Verify expected file version before moving
            if let mismatch = verifyVersion(at: srcURL, expected: expected) {
                return FileOpResult(
                    success: false,
                    errorCode: .versionMismatch,
                    retryable: false,
                    relativePath: srcSafe.normalizedPath,
                    detail: mismatch
                )
            }

            let coordinator = NSFileCoordinator(filePresenter: nil)
            var coordError: NSError?
            var opFailure: FileOpResult?

            coordinator.coordinate(
                writingItemAt: srcURL,
                options: .forMoving,
                writingItemAt: dstURL,
                options: .forReplacing,
                error: &coordError
            ) { newSrc, newDst in
                do {
                    guard self.layout.fileManager.fileExists(atPath: newSrc.path) else {
                        opFailure = FileOpResult(
                            success: false,
                            errorCode: .notFound,
                            retryable: false,
                            relativePath: srcSafe.normalizedPath,
                            detail: "Source disappeared before coordinated move"
                        )
                        return
                    }
                    // Strict non-overwrite check inside coordination lock
                    if self.layout.fileManager.fileExists(atPath: newDst.path) {
                        opFailure = FileOpResult(
                            success: false,
                            errorCode: .alreadyExists,
                            retryable: false,
                            relativePath: dstSafe.normalizedPath,
                            detail: "Destination already exists"
                        )
                        return
                    }
                    if let mismatch = self.verifyVersion(at: newSrc, expected: expected) {
                        opFailure = FileOpResult(
                            success: false,
                            errorCode: .versionMismatch,
                            retryable: false,
                            relativePath: srcSafe.normalizedPath,
                            detail: mismatch
                        )
                        return
                    }
                    let parent = newDst.deletingLastPathComponent()
                    try self.layout.fileManager.createDirectory(at: parent, withIntermediateDirectories: true)
                    try self.layout.fileManager.moveItem(at: newSrc, to: newDst)
                    coordinator.item(at: newSrc, didMoveTo: newDst)
                } catch {
                    opFailure = FileOpResult(
                        success: false,
                        errorCode: MusicSnapshotEnumerator.classifyError(error),
                        retryable: true,
                        relativePath: dstSafe.normalizedPath,
                        detail: error.localizedDescription
                    )
                }
            }

            if let opFailure { return opFailure }
            if let coordError {
                return FileOpResult(
                    success: false,
                    errorCode: MusicSnapshotEnumerator.classifyError(coordError),
                    retryable: true,
                    relativePath: srcSafe.normalizedPath,
                    detail: coordError.localizedDescription
                )
            }
            return FileOpResult(
                success: true,
                errorCode: .none,
                retryable: false,
                relativePath: dstSafe.normalizedPath,
                detail: nil
            )
        } catch {
            return FileOpResult(
                success: false,
                errorCode: MusicSnapshotEnumerator.classifyError(error),
                retryable: false,
                relativePath: srcRelPath,
                detail: error.localizedDescription
            )
        }
    }

    func moveOrRenameFolder(
        opId: String,
        srcRelPath: String,
        dstRelPath: String,
        manifest: [FolderMoveManifestItem?],
        completion: @escaping (Result<FileOpResult, Error>) -> Void
    ) {
        Task(priority: .utility) { [weak self] in
            guard let self else { return }
            let res = self.executeMoveOrRenameFolder(
                opId: opId,
                srcRelPath: srcRelPath,
                dstRelPath: dstRelPath,
                manifest: manifest.compactMap { $0 }
            )
            DispatchQueue.main.async { completion(.success(res)) }
        }
    }

    func executeMoveOrRenameFolder(
        opId: String,
        srcRelPath: String,
        dstRelPath: String,
        manifest: [FolderMoveManifestItem]
    ) -> FileOpResult {
        do {
            _ = try SafeRelativePath.validateSingleSegment(opId)
            // Root directory moves are strictly forbidden (allowRoot = false).
            let srcSafe = try SafeRelativePath(srcRelPath, allowRoot: false)
            let dstSafe = try SafeRelativePath(dstRelPath, allowRoot: false)

            if dstSafe.normalizedPath == srcSafe.normalizedPath || dstSafe.isStrictDescendant(of: srcSafe) {
                return FileOpResult(
                    success: false,
                    errorCode: .invalidPath,
                    retryable: false,
                    relativePath: dstSafe.normalizedPath,
                    detail: "Cannot move a folder onto itself or inside its own subtree"
                )
            }

            let srcURL = try srcSafe.resolveURL(under: layout.musicRootURL, requireExisting: true)
            let dstURL = try dstSafe.resolveURL(under: layout.musicRootURL, requireExisting: false)

            var isDir: ObjCBool = false
            guard layout.fileManager.fileExists(atPath: srcURL.path, isDirectory: &isDir), isDir.boolValue else {
                return FileOpResult(
                    success: false,
                    errorCode: .notFound,
                    retryable: false,
                    relativePath: srcSafe.normalizedPath,
                    detail: "Source folder does not exist or is not a directory"
                )
            }

            // Pre-flight verification of every manifest entry
            for item in manifest {
                let itemSrcSafe = try SafeRelativePath(item.srcRelPath)
                let itemURL = try itemSrcSafe.resolveURL(under: layout.musicRootURL, requireExisting: true)
                if let mismatch = verifyVersion(at: itemURL, expected: item.expected) {
                    return FileOpResult(
                        success: false,
                        errorCode: .versionMismatch,
                        retryable: false,
                        relativePath: itemSrcSafe.normalizedPath,
                        detail: mismatch
                    )
                }
            }

            let coordinator = NSFileCoordinator(filePresenter: nil)
            var coordError: NSError?
            var opFailure: FileOpResult?

            coordinator.coordinate(
                writingItemAt: srcURL,
                options: .forMoving,
                writingItemAt: dstURL,
                options: .forReplacing,
                error: &coordError
            ) { newSrc, newDst in
                do {
                    if self.layout.fileManager.fileExists(atPath: newDst.path) {
                        opFailure = FileOpResult(
                            success: false,
                            errorCode: .alreadyExists,
                            retryable: false,
                            relativePath: dstSafe.normalizedPath,
                            detail: "Target folder already exists"
                        )
                        return
                    }
                    try self.layout.fileManager.createDirectory(
                        at: newDst.deletingLastPathComponent(),
                        withIntermediateDirectories: true
                    )
                    try self.layout.fileManager.moveItem(at: newSrc, to: newDst)
                    coordinator.item(at: newSrc, didMoveTo: newDst)
                } catch {
                    opFailure = FileOpResult(
                        success: false,
                        errorCode: MusicSnapshotEnumerator.classifyError(error),
                        retryable: true,
                        relativePath: dstSafe.normalizedPath,
                        detail: error.localizedDescription
                    )
                }
            }

            if let opFailure { return opFailure }
            if let coordError {
                return FileOpResult(
                    success: false,
                    errorCode: MusicSnapshotEnumerator.classifyError(coordError),
                    retryable: true,
                    relativePath: srcSafe.normalizedPath,
                    detail: coordError.localizedDescription
                )
            }
            return FileOpResult(success: true, errorCode: .none, retryable: false, relativePath: dstSafe.normalizedPath, detail: nil)
        } catch {
            return FileOpResult(
                success: false,
                errorCode: MusicSnapshotEnumerator.classifyError(error),
                retryable: false,
                relativePath: srcRelPath,
                detail: error.localizedDescription
            )
        }
    }

    // MARK: - 3-Phase Delete Staging (stage -> restore / unlinkVerifiedStage)

    func stageDeleteToAppSupport(
        srcRelPath: String,
        opId: String,
        entryId: String,
        expected: ExpectedFileVersion,
        completion: @escaping (Result<FileOpResult, Error>) -> Void
    ) {
        Task(priority: .utility) { [weak self] in
            guard let self else { return }
            let res = self.executeStageDelete(
                srcRelPath: srcRelPath,
                opId: opId,
                entryId: entryId,
                expected: expected
            )
            DispatchQueue.main.async { completion(.success(res)) }
        }
    }

    func executeStageDelete(
        srcRelPath: String,
        opId: String,
        entryId: String,
        expected: ExpectedFileVersion
    ) -> FileOpResult {
        do {
            let safeOpId = try SafeRelativePath.validateSingleSegment(opId)
            let safeEntryId = try SafeRelativePath.validateSingleSegment(entryId)
            let srcSafe = try SafeRelativePath(srcRelPath)
            let srcURL = try srcSafe.resolveURL(under: layout.musicRootURL, requireExisting: true)

            if let mismatch = verifyVersion(at: srcURL, expected: expected) {
                return FileOpResult(
                    success: false,
                    errorCode: .versionMismatch,
                    retryable: false,
                    relativePath: srcSafe.normalizedPath,
                    detail: mismatch
                )
            }

            var opDir = layout.deleteStagingURL.appendingPathComponent(safeOpId, isDirectory: true)
            try layout.fileManager.createDirectory(at: opDir, withIntermediateDirectories: true)
            var vals = URLResourceValues()
            vals.isExcludedFromBackup = true
            try? opDir.setResourceValues(vals)
            try? layout.fileManager.setAttributes(
                [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication],
                ofItemAtPath: opDir.path
            )

            let stagedURL = opDir.appendingPathComponent("\(safeEntryId).staged")
            let coordinator = NSFileCoordinator(filePresenter: nil)
            var coordError: NSError?
            var opFailure: FileOpResult?

            coordinator.coordinate(writingItemAt: srcURL, options: .forMoving, error: &coordError) { newSrc in
                do {
                    if self.layout.fileManager.fileExists(atPath: stagedURL.path) {
                        opFailure = FileOpResult(
                            success: false,
                            errorCode: .alreadyExists,
                            retryable: false,
                            relativePath: srcSafe.normalizedPath,
                            detail: "Staged entry already exists for \(safeOpId)/\(safeEntryId)"
                        )
                        return
                    }
                    if let mismatch = self.verifyVersion(at: newSrc, expected: expected) {
                        opFailure = FileOpResult(
                            success: false,
                            errorCode: .versionMismatch,
                            retryable: false,
                            relativePath: srcSafe.normalizedPath,
                            detail: mismatch
                        )
                        return
                    }
                    try self.layout.fileManager.moveItem(at: newSrc, to: stagedURL)
                } catch {
                    opFailure = FileOpResult(
                        success: false,
                        errorCode: MusicSnapshotEnumerator.classifyError(error),
                        retryable: true,
                        relativePath: srcSafe.normalizedPath,
                        detail: error.localizedDescription
                    )
                }
            }

            if let opFailure { return opFailure }
            if let coordError {
                return FileOpResult(
                    success: false,
                    errorCode: MusicSnapshotEnumerator.classifyError(coordError),
                    retryable: true,
                    relativePath: srcSafe.normalizedPath,
                    detail: coordError.localizedDescription
                )
            }
            return FileOpResult(success: true, errorCode: .none, retryable: false, relativePath: srcSafe.normalizedPath, detail: nil)
        } catch {
            return FileOpResult(
                success: false,
                errorCode: MusicSnapshotEnumerator.classifyError(error),
                retryable: false,
                relativePath: srcRelPath,
                detail: error.localizedDescription
            )
        }
    }

    func restoreStagedDelete(
        opId: String,
        entryId: String,
        dstRelPath: String,
        expected: ExpectedFileVersion,
        completion: @escaping (Result<FileOpResult, Error>) -> Void
    ) {
        Task(priority: .utility) { [weak self] in
            guard let self else { return }
            let res = self.executeRestoreStagedDelete(
                opId: opId,
                entryId: entryId,
                dstRelPath: dstRelPath,
                expected: expected
            )
            DispatchQueue.main.async { completion(.success(res)) }
        }
    }

    func executeRestoreStagedDelete(
        opId: String,
        entryId: String,
        dstRelPath: String,
        expected: ExpectedFileVersion
    ) -> FileOpResult {
        do {
            let safeOpId = try SafeRelativePath.validateSingleSegment(opId)
            let safeEntryId = try SafeRelativePath.validateSingleSegment(entryId)
            let dstSafe = try SafeRelativePath(dstRelPath)
            let dstURL = try dstSafe.resolveURL(under: layout.musicRootURL, requireExisting: false)
            let opDir = layout.deleteStagingURL.appendingPathComponent(safeOpId, isDirectory: true)
            let stagedURL = opDir.appendingPathComponent("\(safeEntryId).staged")

            guard layout.fileManager.fileExists(atPath: stagedURL.path) else {
                return FileOpResult(
                    success: false,
                    errorCode: .notFound,
                    retryable: false,
                    relativePath: dstSafe.normalizedPath,
                    detail: "Staged delete entry not found"
                )
            }
            if let mismatch = verifyVersion(at: stagedURL, expected: expected) {
                return FileOpResult(
                    success: false,
                    errorCode: .versionMismatch,
                    retryable: false,
                    relativePath: dstSafe.normalizedPath,
                    detail: mismatch
                )
            }

            let coordinator = NSFileCoordinator(filePresenter: nil)
            var coordError: NSError?
            var opFailure: FileOpResult?

            coordinator.coordinate(writingItemAt: dstURL, options: .forReplacing, error: &coordError) { newDst in
                do {
                    if self.layout.fileManager.fileExists(atPath: newDst.path) {
                        opFailure = FileOpResult(
                            success: false,
                            errorCode: .alreadyExists,
                            retryable: false,
                            relativePath: dstSafe.normalizedPath,
                            detail: "Cannot restore staged delete: destination path is already occupied"
                        )
                        return
                    }
                    try self.layout.fileManager.createDirectory(
                        at: newDst.deletingLastPathComponent(),
                        withIntermediateDirectories: true
                    )
                    try self.layout.fileManager.moveItem(at: stagedURL, to: newDst)
                } catch {
                    opFailure = FileOpResult(
                        success: false,
                        errorCode: MusicSnapshotEnumerator.classifyError(error),
                        retryable: true,
                        relativePath: dstSafe.normalizedPath,
                        detail: error.localizedDescription
                    )
                }
            }

            if let opFailure { return opFailure }
            if let coordError {
                return FileOpResult(
                    success: false,
                    errorCode: MusicSnapshotEnumerator.classifyError(coordError),
                    retryable: true,
                    relativePath: dstSafe.normalizedPath,
                    detail: coordError.localizedDescription
                )
            }
            cleanupEmptyDirectoryIfPossible(opDir)
            return FileOpResult(success: true, errorCode: .none, retryable: false, relativePath: dstSafe.normalizedPath, detail: nil)
        } catch {
            return FileOpResult(
                success: false,
                errorCode: MusicSnapshotEnumerator.classifyError(error),
                retryable: false,
                relativePath: dstRelPath,
                detail: error.localizedDescription
            )
        }
    }

    func unlinkVerifiedStage(
        opId: String,
        entryId: String,
        expectedSizeBytes: Int64,
        expectedFullHash: String,
        completion: @escaping (Result<FileOpResult, Error>) -> Void
    ) {
        Task(priority: .utility) { [weak self] in
            guard let self else { return }
            let res = self.executeUnlinkVerifiedStage(
                opId: opId,
                entryId: entryId,
                expectedSizeBytes: expectedSizeBytes,
                expectedFullHash: expectedFullHash
            )
            DispatchQueue.main.async { completion(.success(res)) }
        }
    }

    func executeUnlinkVerifiedStage(
        opId: String,
        entryId: String,
        expectedSizeBytes: Int64,
        expectedFullHash: String
    ) -> FileOpResult {
        do {
            let safeOpId = try SafeRelativePath.validateSingleSegment(opId)
            let safeEntryId = try SafeRelativePath.validateSingleSegment(entryId)
            let opDir = layout.deleteStagingURL.appendingPathComponent(safeOpId, isDirectory: true)
            let stagedURL = opDir.appendingPathComponent("\(safeEntryId).staged")

            // Idempotent if already cleaned after DB commit
            guard layout.fileManager.fileExists(atPath: stagedURL.path) else {
                cleanupEmptyDirectoryIfPossible(opDir)
                return FileOpResult(success: true, errorCode: .none, retryable: false, relativePath: nil, detail: "Already unlinked")
            }

            let attrs = try layout.fileManager.attributesOfItem(atPath: stagedURL.path)
            let actualSize = (attrs[.size] as? NSNumber)?.int64Value ?? -1
            guard actualSize == expectedSizeBytes else {
                return FileOpResult(
                    success: false,
                    errorCode: .versionMismatch,
                    retryable: false,
                    relativePath: nil,
                    detail: "Staged file size mismatch (\(actualSize) != \(expectedSizeBytes))"
                )
            }

            let actualHash = try MusicSnapshotEnumerator.computeFullSha256(at: stagedURL)
            guard actualHash.lowercased() == expectedFullHash.lowercased() else {
                return FileOpResult(
                    success: false,
                    errorCode: .versionMismatch,
                    retryable: false,
                    relativePath: nil,
                    detail: "Staged file SHA-256 mismatch"
                )
            }

            try layout.fileManager.removeItem(at: stagedURL)
            cleanupEmptyDirectoryIfPossible(opDir)
            return FileOpResult(success: true, errorCode: .none, retryable: false, relativePath: nil, detail: nil)
        } catch {
            return FileOpResult(
                success: false,
                errorCode: MusicSnapshotEnumerator.classifyError(error),
                retryable: false,
                relativePath: nil,
                detail: error.localizedDescription
            )
        }
    }

    // MARK: - Artwork Cache & Orphan Tmp Cleanup & Storage Breakdown

    func generateArtworkThumbnail(
        relativePath: String,
        artworkSha256: String,
        maxPx: Int64,
        completion: @escaping (Result<ArtworkThumbResult, Error>) -> Void
    ) {
        Task(priority: .utility) { [weak self] in
            guard let self else { return }
            let res = self.artworkGenerator.generateThumbnail(
                relativePath: relativePath,
                artworkSha256: artworkSha256,
                maxPx: Int(maxPx)
            )
            DispatchQueue.main.async { completion(.success(res)) }
        }
    }

    func clearArtworkCacheAndOrphanJobs(
        activeJobIds: [String?],
        completion: @escaping (Result<FileOpResult, Error>) -> Void
    ) {
        Task(priority: .utility) { [weak self] in
            guard let self else { return }
            let res = self.executeClearArtworkCacheAndOrphanJobs(activeJobIds: activeJobIds.compactMap { $0 })
            DispatchQueue.main.async { completion(.success(res)) }
        }
    }

    func executeClearArtworkCacheAndOrphanJobs(activeJobIds: [String]) -> FileOpResult {
        let protectedIds = Set(activeJobIds)
        do {
            // 1. Clear ONLY Library/Caches/Fidelune/artwork/
            if let items = try? layout.fileManager.contentsOfDirectory(
                at: layout.artworkCacheURL,
                includingPropertiesForKeys: nil
            ) {
                for item in items {
                    try layout.fileManager.removeItem(at: item)
                }
            }
            try layout.fileManager.createDirectory(at: layout.artworkCacheURL, withIntermediateDirectories: true)
            try? layout.fileManager.setAttributes(
                [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication],
                ofItemAtPath: layout.artworkCacheURL.path
            )

            // 2. Clear ONLY orphan job dirs in tmp/fidelune-work/jobs/ NOT in activeJobIds
            if let jobEntries = try? layout.fileManager.contentsOfDirectory(
                at: layout.tmpJobsURL,
                includingPropertiesForKeys: nil
            ) {
                for entry in jobEntries {
                    if protectedIds.contains(entry.lastPathComponent) {
                        continue
                    }
                    try? layout.fileManager.removeItem(at: entry)
                }
            }

            return FileOpResult(success: true, errorCode: .none, retryable: false, relativePath: nil, detail: nil)
        } catch {
            return FileOpResult(
                success: false,
                errorCode: MusicSnapshotEnumerator.classifyError(error),
                retryable: true,
                relativePath: nil,
                detail: error.localizedDescription
            )
        }
    }

    func measureStorageBreakdown(completion: @escaping (Result<StorageBreakdownInfo, Error>) -> Void) {
        Task(priority: .utility) { [weak self] in
            guard let self else { return }
            let info = self.layout.measureStorageBreakdown()
            DispatchQueue.main.async { completion(.success(info)) }
        }
    }

    // MARK: - Share & UIDocumentPicker Export/Import

    func shareFile(
        relativePath: String,
        expected: ExpectedFileVersion,
        completion: @escaping (Result<FileOpResult, Error>) -> Void
    ) {
        Task(priority: .utility) { [weak self] in
            guard let self else { return }
            do {
                let safe = try SafeRelativePath(relativePath)
                let url = try safe.resolveURL(under: self.layout.musicRootURL, requireExisting: true)
                if let mismatch = self.verifyVersion(at: url, expected: expected) {
                    let res = FileOpResult(
                        success: false,
                        errorCode: .versionMismatch,
                        retryable: false,
                        relativePath: safe.normalizedPath,
                        detail: mismatch
                    )
                    DispatchQueue.main.async { completion(.success(res)) }
                    return
                }
                DispatchQueue.main.async {
                    guard let vc = self.topViewController() else {
                        completion(.success(FileOpResult(
                            success: false,
                            errorCode: .busy,
                            retryable: true,
                            relativePath: safe.normalizedPath,
                            detail: "No active view controller available for share sheet"
                        )))
                        return
                    }
                    let sheet = UIActivityViewController(activityItems: [url], applicationActivities: nil)
                    if let pop = sheet.popoverPresentationController {
                        pop.sourceView = vc.view
                        pop.sourceRect = CGRect(x: vc.view.bounds.midX, y: vc.view.bounds.midY, width: 1, height: 1)
                    }
                    sheet.completionWithItemsHandler = { _, completed, _, err in
                        if let err {
                            completion(.success(FileOpResult(
                                success: false,
                                errorCode: .ioError,
                                retryable: true,
                                relativePath: safe.normalizedPath,
                                detail: err.localizedDescription
                            )))
                        } else {
                            completion(.success(FileOpResult(
                                success: true,
                                errorCode: completed ? .none : .cancelled,
                                retryable: false,
                                relativePath: safe.normalizedPath,
                                detail: nil
                            )))
                        }
                    }
                    vc.present(sheet, animated: true)
                }
            } catch {
                let res = FileOpResult(
                    success: false,
                    errorCode: MusicSnapshotEnumerator.classifyError(error),
                    retryable: false,
                    relativePath: relativePath,
                    detail: error.localizedDescription
                )
                DispatchQueue.main.async { completion(.success(res)) }
            }
        }
    }

    func exportFileViaPicker(
        tmpRelPath: String,
        suggestedName: String,
        completion: @escaping (Result<FileOpResult, Error>) -> Void
    ) {
        do {
            let safeTmp = try SafeRelativePath(tmpRelPath)
            let srcURL = try safeTmp.resolveURL(under: layout.tmpWorkURL, requireExisting: true)
            let exportURL: URL
            if !suggestedName.isEmpty,
               let safeName = try? SafeRelativePath.validateSingleSegment(suggestedName),
               srcURL.lastPathComponent != safeName {
                let staged = layout.tmpWorkURL.appendingPathComponent("export-\(UUID().uuidString.prefix(8))", isDirectory: true)
                try layout.fileManager.createDirectory(at: staged, withIntermediateDirectories: true)
                let namedURL = staged.appendingPathComponent(safeName)
                try layout.fileManager.copyItem(at: srcURL, to: namedURL)
                exportURL = namedURL
            } else {
                exportURL = srcURL
            }

            DispatchQueue.main.async { [weak self] in
                guard let self, let vc = self.topViewController() else {
                    completion(.success(FileOpResult(
                        success: false,
                        errorCode: .busy,
                        retryable: true,
                        relativePath: tmpRelPath,
                        detail: "No active view controller available for export picker"
                    )))
                    return
                }
                if self.pendingPicker != nil {
                    completion(.success(FileOpResult(
                        success: false,
                        errorCode: .busy,
                        retryable: true,
                        relativePath: tmpRelPath,
                        detail: "Another document picker is currently active"
                    )))
                    return
                }
                self.pendingPicker = .exportFile(completion: completion)
                let picker = UIDocumentPickerViewController(forExporting: [exportURL], asCopy: true)
                picker.delegate = self
                vc.present(picker, animated: true)
            }
        } catch {
            DispatchQueue.main.async {
                completion(.success(FileOpResult(
                    success: false,
                    errorCode: MusicSnapshotEnumerator.classifyError(error),
                    retryable: false,
                    relativePath: tmpRelPath,
                    detail: error.localizedDescription
                )))
            }
        }
    }

    func importFileViaPicker(
        allowedUtis: [String?],
        targetSubdirRelPath: String?,
        completion: @escaping (Result<[String?], Error>) -> Void
    ) {
        let utis = allowedUtis.compactMap { $0 }.compactMap { UTType($0) }
        let contentTypes = utis.isEmpty ? [UTType.item] : utis

        DispatchQueue.main.async { [weak self] in
            guard let self, let vc = self.topViewController() else {
                completion(.success([]))
                return
            }
            if self.pendingPicker != nil {
                completion(.success([]))
                return
            }
            self.pendingPicker = .importFiles(targetSubdirRelPath: targetSubdirRelPath, completion: completion)
            let picker = UIDocumentPickerViewController(forOpeningContentTypes: contentTypes, asCopy: true)
            picker.allowsMultipleSelection = (targetSubdirRelPath != nil)
            picker.delegate = self
            vc.present(picker, animated: true)
        }
    }

    // MARK: - UIDocumentPickerDelegate

    func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
        guard let mode = pendingPicker else { return }
        pendingPicker = nil

        switch mode {
        case .exportFile(let completion):
            completion(.success(FileOpResult(success: true, errorCode: .none, retryable: false, relativePath: nil, detail: nil)))

        case .importFiles(let targetSubdirRelPath, let completion):
            Task(priority: .utility) { [weak self] in
                guard let self else { return }
                var importedPaths: [String?] = []
                for url in urls {
                    let accessed = url.startAccessingSecurityScopedResource()
                    defer { if accessed { url.stopAccessingSecurityScopedResource() } }
                    let rawName = url.lastPathComponent
                    guard let safeName = try? SafeRelativePath.validateSingleSegment(rawName) else { continue }

                    if let subdir = targetSubdirRelPath {
                        // Copy non-overwriting into Documents/Music/<subdir>/
                        if let dirSafe = try? SafeRelativePath(subdir, allowRoot: true),
                           let destDir = try? dirSafe.resolveURL(under: self.layout.musicRootURL, requireExisting: false) {
                            try? self.layout.fileManager.createDirectory(at: destDir, withIntermediateDirectories: true)
                            let destURL = self.uniqueNonOverwriteURL(in: destDir, preferredName: safeName)
                            if (try? self.layout.fileManager.copyItem(at: url, to: destURL)) != nil,
                               let rel = try? SafeRelativePath.from(url: destURL, under: self.layout.musicRootURL) {
                                importedPaths.append(rel.normalizedPath)
                            }
                        }
                    } else {
                        // Copy to tmp/fidelune-work/imports/<uuid>-<name> for Dart backup/lyric consumer
                        let importsDir = self.layout.tmpWorkURL.appendingPathComponent("imports", isDirectory: true)
                        try? self.layout.fileManager.createDirectory(at: importsDir, withIntermediateDirectories: true)
                        let destURL = importsDir.appendingPathComponent("\(UUID().uuidString.prefix(8))-\(safeName)")
                        if (try? self.layout.fileManager.copyItem(at: url, to: destURL)) != nil {
                            importedPaths.append(destURL.path)
                        }
                    }
                }
                DispatchQueue.main.async { completion(.success(importedPaths)) }
            }
        }
    }

    func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) {
        guard let mode = pendingPicker else { return }
        pendingPicker = nil
        switch mode {
        case .exportFile(let completion):
            completion(.success(FileOpResult(success: false, errorCode: .cancelled, retryable: false, relativePath: nil, detail: "User cancelled export")))
        case .importFiles(_, let completion):
            completion(.success([]))
        }
    }

    // MARK: - Private Imported Lyrics

    func copyImportedLyric(
        externalTempUrl: String,
        destFileName: String,
        completion: @escaping (Result<FileOpResult, Error>) -> Void
    ) {
        Task(priority: .utility) { [weak self] in
            guard let self else { return }
            let res = self.executeCopyImportedLyric(externalTempUrl: externalTempUrl, destFileName: destFileName)
            DispatchQueue.main.async { completion(.success(res)) }
        }
    }

    func executeCopyImportedLyric(externalTempUrl: String, destFileName: String) -> FileOpResult {
        do {
            let safeDestName = try SafeRelativePath.validateSingleSegment(destFileName)
            let srcURL = URL(fileURLWithPath: externalTempUrl)
            guard layout.fileManager.fileExists(atPath: srcURL.path) else {
                return FileOpResult(
                    success: false,
                    errorCode: .notFound,
                    retryable: false,
                    relativePath: safeDestName,
                    detail: "External temp lyric file not found"
                )
            }
            let data = try Data(contentsOf: srcURL)
            try layout.fileManager.createDirectory(at: layout.importedLyricsURL, withIntermediateDirectories: true)
            let destURL = layout.importedLyricsURL.appendingPathComponent(safeDestName)
            try data.write(to: destURL, options: .atomic)
            try? layout.fileManager.setAttributes(
                [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication],
                ofItemAtPath: destURL.path
            )
            return FileOpResult(success: true, errorCode: .none, retryable: false, relativePath: safeDestName, detail: nil)
        } catch {
            return FileOpResult(
                success: false,
                errorCode: MusicSnapshotEnumerator.classifyError(error),
                retryable: false,
                relativePath: destFileName,
                detail: error.localizedDescription
            )
        }
    }

    func deletePrivateLyric(
        fileName: String,
        completion: @escaping (Result<FileOpResult, Error>) -> Void
    ) {
        Task(priority: .utility) { [weak self] in
            guard let self else { return }
            do {
                let safeName = try SafeRelativePath.validateSingleSegment(fileName)
                let target = self.layout.importedLyricsURL.appendingPathComponent(safeName)
                if self.layout.fileManager.fileExists(atPath: target.path) {
                    try self.layout.fileManager.removeItem(at: target)
                }
                DispatchQueue.main.async {
                    completion(.success(FileOpResult(success: true, errorCode: .none, retryable: false, relativePath: safeName, detail: nil)))
                }
            } catch {
                DispatchQueue.main.async {
                    completion(.success(FileOpResult(
                        success: false,
                        errorCode: MusicSnapshotEnumerator.classifyError(error),
                        retryable: false,
                        relativePath: fileName,
                        detail: error.localizedDescription
                    )))
                }
            }
        }
    }

    // MARK: - CUE Lossless Transform Delegation

    func startCueTransform(
        task: CueTransformTask,
        completion: @escaping (Result<CueTransformResult, Error>) -> Void
    ) {
        Task(priority: .utility) { [weak self] in
            guard let self else { return }
            let res = self.cueEngine.startTransform(task: task)
            DispatchQueue.main.async { completion(.success(res)) }
        }
    }

    func verifyCueStagingAndCleanup(
        opId: String,
        expectedOutputs: [CueTransformOutputFile?],
        stagedInputEntryIds: [String?],
        completion: @escaping (Result<FileOpResult, Error>) -> Void
    ) {
        Task(priority: .utility) { [weak self] in
            guard let self else { return }
            let res = self.cueEngine.verifyStagingAndCleanup(
                opId: opId,
                expectedOutputs: expectedOutputs.compactMap { $0 },
                stagedInputEntryIds: stagedInputEntryIds.compactMap { $0 }
            )
            DispatchQueue.main.async { completion(.success(res)) }
        }
    }

    func rollbackCueStaging(
        opId: String,
        completion: @escaping (Result<FileOpResult, Error>) -> Void
    ) {
        Task(priority: .utility) { [weak self] in
            guard let self else { return }
            let res = self.cueEngine.rollbackStaging(opId: opId)
            DispatchQueue.main.async { completion(.success(res)) }
        }
    }

    // MARK: - Version Verification & Helpers

    private func verifyVersion(at url: URL, expected: ExpectedFileVersion) -> String? {
        guard layout.fileManager.fileExists(atPath: url.path) else {
            return "File does not exist"
        }
        let attrs = try? layout.fileManager.attributesOfItem(atPath: url.path)
        let actualSize = (attrs?[.size] as? NSNumber)?.int64Value ?? -1
        if let expSize = expected.fileSizeBytes, expSize != actualSize {
            return "Size mismatch: actual \(actualSize) != expected \(expSize)"
        }
        let actualMtimeNs = MusicSnapshotEnumerator.exactMtimeNs(at: url, fallbackDate: attrs?[.modificationDate] as? Date)
        if let expMtime = expected.mtimeNs, expMtime != actualMtimeNs {
            return "mtimeNs mismatch: actual \(actualMtimeNs) != expected \(expMtime)"
        }
        let ids = identityTable.inspectIdentifiers(at: url)
        if let expVol = expected.volumeKey, let curVol = ids.volumeKey, expVol != curVol {
            return "volumeKey mismatch"
        }
        if let expRes = expected.fsResourceKey, let curRes = ids.fsResourceKey, expRes != curRes {
            return "fsResourceKey mismatch"
        }
        if let expGen = expected.generationId, let curGen = ids.generationId, expGen != curGen {
            return "generationId mismatch"
        }
        if let expQuick = expected.quickContentHash {
            guard let actualQuick = try? MusicSnapshotEnumerator.computeQuickHash4pt192k(at: url),
                  actualQuick.lowercased() == expQuick.lowercased() else {
                return "quickContentHash mismatch"
            }
        }
        if let expFull = expected.fullContentHash {
            guard let actualFull = try? MusicSnapshotEnumerator.computeFullSha256(at: url),
                  actualFull.lowercased() == expFull.lowercased() else {
                return "fullContentHash mismatch"
            }
        }
        return nil
    }

    private func uniqueNonOverwriteURL(in dir: URL, preferredName: String) -> URL {
        let initial = dir.appendingPathComponent(preferredName)
        if !layout.fileManager.fileExists(atPath: initial.path) {
            return initial
        }
        let ext = initial.pathExtension
        let stem = initial.deletingPathExtension().lastPathComponent
        for i in 1...9999 {
            let candidateName = ext.isEmpty ? "\(stem) (\(i))" : "\(stem) (\(i)).\(ext)"
            let candidate = dir.appendingPathComponent(candidateName)
            if !layout.fileManager.fileExists(atPath: candidate.path) {
                return candidate
            }
        }
        return dir.appendingPathComponent("\(UUID().uuidString.prefix(8))-\(preferredName)")
    }

    private func cleanupEmptyDirectoryIfPossible(_ dir: URL) {
        if let contents = try? layout.fileManager.contentsOfDirectory(atPath: dir.path), contents.isEmpty {
            try? layout.fileManager.removeItem(at: dir)
        }
    }

    private func topViewController() -> UIViewController? {
        let window = UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .flatMap { $0.windows }
            .first { $0.isKeyWindow }
        var vc = window?.rootViewController
        while let presented = vc?.presentedViewController {
            vc = presented
        }
        return vc
    }
}
