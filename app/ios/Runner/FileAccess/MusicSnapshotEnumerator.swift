import CryptoKit
import Darwin
import Foundation

/// Handles Stage A chunked directory snapshot streaming (200 items/chunk with backpressure & cancel)
/// as well as single-open pre/post-stat-verified `4pt_192k_v1` quick hashing and full SHA-256 hashing.
final class MusicSnapshotEnumerator {
    static let quickHashAlgo = "4pt_192k_v1"
    static let quickHashThresholdBytes: Int64 = 196_608 // 192 KiB

    private final class ActiveRun {
        let runId: String
        let lock = NSLock()
        private var cancelled = false
        private var lastAckedChunkSeq: Int64 = -1
        private let ackSemaphore = DispatchSemaphore(value: 0)

        init(runId: String) {
            self.runId = runId
        }

        var isCancelled: Bool {
            lock.lock()
            defer { lock.unlock() }
            return cancelled
        }

        func cancel() {
            lock.lock()
            cancelled = true
            lock.unlock()
            ackSemaphore.signal()
        }

        func ack(chunkSeq: Int64) {
            lock.lock()
            if chunkSeq > lastAckedChunkSeq {
                lastAckedChunkSeq = chunkSeq
            }
            lock.unlock()
            ackSemaphore.signal()
        }

        func waitForAck(chunkSeq: Int64, timeoutSec: TimeInterval = 30.0) -> Bool {
            let deadline = Date().addingTimeInterval(timeoutSec)
            while true {
                lock.lock()
                let done = cancelled || lastAckedChunkSeq >= chunkSeq
                let wasCancelled = cancelled
                lock.unlock()
                if done {
                    return !wasCancelled
                }
                let remaining = deadline.timeIntervalSinceNow
                if remaining <= 0 {
                    return false
                }
                _ = ackSemaphore.wait(timeout: .now() + min(remaining, 0.5))
            }
        }
    }

    private let layout: SandboxLayoutManager
    private let identityTable: OpaqueFileIdentityTable
    private let runLock = NSLock()
    private var activeRuns: [String: ActiveRun] = [:]

    init(layout: SandboxLayoutManager, identityTable: OpaqueFileIdentityTable) {
        self.layout = layout
        self.identityTable = identityTable
    }

    // MARK: - Chunked Snapshot Streaming with Backpressure & Cancel

    func startSnapshot(
        runId: String,
        chunkSize: Int,
        emitChunk: @escaping (SnapshotChunk) -> Void
    ) {
        let clampedChunkSize = max(1, min(chunkSize, 1000))
        let run = ActiveRun(runId: runId)

        runLock.lock()
        activeRuns[runId] = run
        runLock.unlock()

        Task(priority: .utility) { [weak self] in
            guard let self else { return }
            defer {
                self.runLock.lock()
                self.activeRuns.removeValue(forKey: runId)
                self.runLock.unlock()
            }
            self.runEnumeration(run: run, chunkSize: clampedChunkSize, emitChunk: emitChunk)
        }
    }

    func ackChunk(runId: String, chunkSeq: Int64) {
        runLock.lock()
        let run = activeRuns[runId]
        runLock.unlock()
        run?.ack(chunkSeq: chunkSeq)
    }

    func cancelSnapshot(runId: String) {
        runLock.lock()
        let run = activeRuns[runId]
        runLock.unlock()
        run?.cancel()
    }

    private func runEnumeration(
        run: ActiveRun,
        chunkSize: Int,
        emitChunk: @escaping (SnapshotChunk) -> Void
    ) {
        let keys: Set<URLResourceKey> = [
            .isDirectoryKey,
            .isRegularFileKey,
            .isSymbolicLinkKey,
            .fileSizeKey,
            .contentModificationDateKey,
            .volumeIdentifierKey,
            .fileResourceIdentifierKey,
            .documentIdentifierKey,
            .generationIdentifierKey,
            .fileProtectionKey,
        ]

        var chunkBuffer: [SnapshotEntry?] = []
        chunkBuffer.reserveCapacity(chunkSize)
        var chunkSeq: Int64 = 0
        var fatalErrorMessage: String?
        var completedFull = true

        guard let enumerator = layout.fileManager.enumerator(
            at: layout.musicRootURL,
            includingPropertiesForKeys: Array(keys),
            options: [.skipsHiddenFiles],
            errorHandler: { url, error in
                let rel = (try? SafeRelativePath.from(url: url, under: self.layout.musicRootURL).normalizedPath)
                    ?? url.lastPathComponent
                let entry = SnapshotEntry(
                    kind: .inaccessible,
                    relativePath: rel,
                    pathSpelling: rel,
                    fileSizeBytes: 0,
                    mtimeNs: 0,
                    errorCode: Self.classifyError(error),
                    errorDetail: error.localizedDescription
                )
                chunkBuffer.append(entry)
                completedFull = false
                return true
            }
        ) else {
            emitChunk(
                SnapshotChunk(
                    runId: run.runId,
                    chunkSeq: 0,
                    isLast: true,
                    completedFullEnum: false,
                    entries: [],
                    errorMessage: "Failed to create directory enumerator for Documents/Music"
                )
            )
            return
        }

        func flush(isLast: Bool) -> Bool {
            let chunk = SnapshotChunk(
                runId: run.runId,
                chunkSeq: chunkSeq,
                isLast: isLast,
                completedFullEnum: isLast && completedFull && !run.isCancelled && fatalErrorMessage == nil,
                entries: chunkBuffer,
                errorMessage: isLast ? fatalErrorMessage : nil
            )
            chunkBuffer.removeAll(keepingCapacity: !isLast)
            emitChunk(chunk)
            let seqSent = chunkSeq
            chunkSeq += 1
            if !isLast {
                return run.waitForAck(chunkSeq: seqSent)
            }
            return true
        }

        for case let url as URL in enumerator {
            if run.isCancelled {
                completedFull = false
                break
            }

            if url.lastPathComponent == SandboxLayoutManager.musicReadmeName &&
                url.deletingLastPathComponent().standardizedFileURL == layout.musicRootURL.standardizedFileURL {
                continue
            }

            let vals: URLResourceValues
            do {
                vals = try url.resourceValues(forKeys: keys)
            } catch {
                let rel = url.lastPathComponent
                chunkBuffer.append(
                    SnapshotEntry(
                        kind: .inaccessible,
                        relativePath: rel,
                        pathSpelling: rel,
                        fileSizeBytes: 0,
                        mtimeNs: 0,
                        errorCode: Self.classifyError(error),
                        errorDetail: error.localizedDescription
                    )
                )
                completedFull = false
                if chunkBuffer.count >= chunkSize, !flush(isLast: false) {
                    completedFull = false
                    break
                }
                continue
            }

            // Reject symbolic links immediately and do not descend into them.
            if vals.isSymbolicLink == true {
                enumerator.skipDescendants()
                let rawRel = url.path.replacingOccurrences(of: layout.musicRootURL.path + "/", with: "")
                chunkBuffer.append(
                    SnapshotEntry(
                        kind: .inaccessible,
                        relativePath: rawRel,
                        pathSpelling: rawRel,
                        fileSizeBytes: 0,
                        mtimeNs: 0,
                        errorCode: .invalidPath,
                        errorDetail: "Symbolic links under Documents/Music are ignored"
                    )
                )
                if chunkBuffer.count >= chunkSize, !flush(isLast: false) {
                    completedFull = false
                    break
                }
                continue
            }

            let safe: SafeRelativePath
            do {
                safe = try SafeRelativePath.from(url: url, under: layout.musicRootURL)
            } catch {
                if vals.isDirectory == true {
                    enumerator.skipDescendants()
                }
                chunkBuffer.append(
                    SnapshotEntry(
                        kind: .inaccessible,
                        relativePath: url.lastPathComponent,
                        pathSpelling: url.lastPathComponent,
                        fileSizeBytes: 0,
                        mtimeNs: 0,
                        errorCode: .invalidPath,
                        errorDetail: error.localizedDescription
                    )
                )
                if chunkBuffer.count >= chunkSize, !flush(isLast: false) {
                    completedFull = false
                    break
                }
                continue
            }

            let kind: SnapshotEntryKind
            if vals.isDirectory == true {
                kind = .directory
            } else if vals.isRegularFile == true {
                kind = Self.classifyFileExtension(url.pathExtension.lowercased())
            } else {
                continue
            }

            let vKey = identityTable.volumeKey(for: vals.volumeIdentifier)
            let rKey = identityTable.resourceKey(for: vals.fileResourceIdentifier, volume: vals.volumeIdentifier)
            let genId = identityTable.generationKey(for: vals.generationIdentifier)
            let docId = vals.documentIdentifier.map { Int64($0) }
            let mtimeNs = Self.exactMtimeNs(at: url, fallbackDate: vals.contentModificationDate)

            chunkBuffer.append(
                SnapshotEntry(
                    kind: kind,
                    relativePath: safe.normalizedPath,
                    pathSpelling: safe.rawSpelling == safe.normalizedPath ? nil : safe.rawSpelling,
                    fileSizeBytes: Int64(vals.fileSize ?? 0),
                    mtimeNs: mtimeNs,
                    volumeKey: vKey,
                    fsResourceKey: rKey,
                    documentId: docId,
                    generationId: genId,
                    fileProtection: vals.fileProtection?.rawValue,
                    errorCode: nil,
                    errorDetail: nil
                )
            )

            if chunkBuffer.count >= chunkSize {
                if !flush(isLast: false) {
                    completedFull = false
                    break
                }
            }
        }

        _ = flush(isLast: true)
    }

    // MARK: - Single-Open Identity Inspection & Hashing (4pt_192k_v1 + Full SHA-256)

    func inspectFileIdentity(relativePath: String) -> FileIdentityResult {
        let safe: SafeRelativePath
        do {
            safe = try SafeRelativePath(relativePath)
        } catch {
            return FileIdentityResult(
                exists: false,
                relativePath: relativePath,
                errorCode: .invalidPath,
                errorDetail: error.localizedDescription
            )
        }

        let url: URL
        do {
            url = try safe.resolveURL(under: layout.musicRootURL, requireExisting: true)
        } catch {
            let code = Self.classifyError(error)
            return FileIdentityResult(
                exists: false,
                relativePath: safe.normalizedPath,
                errorCode: code,
                errorDetail: error.localizedDescription
            )
        }

        let keys: Set<URLResourceKey> = [
            .isRegularFileKey,
            .fileSizeKey,
            .contentModificationDateKey,
            .volumeIdentifierKey,
            .fileResourceIdentifierKey,
            .documentIdentifierKey,
            .generationIdentifierKey,
            .fileProtectionKey,
        ]
        do {
            let vals = try url.resourceValues(forKeys: keys)
            let vKey = identityTable.volumeKey(for: vals.volumeIdentifier)
            let rKey = identityTable.resourceKey(for: vals.fileResourceIdentifier, volume: vals.volumeIdentifier)
            let docId = vals.documentIdentifier.map { Int64($0) }
            let genId = identityTable.generationKey(for: vals.generationIdentifier)
            let mtimeNs = Self.exactMtimeNs(at: url, fallbackDate: vals.contentModificationDate)
            return FileIdentityResult(
                exists: true,
                relativePath: safe.normalizedPath,
                pathSpelling: safe.rawSpelling == safe.normalizedPath ? nil : safe.rawSpelling,
                fileSizeBytes: Int64(vals.fileSize ?? 0),
                mtimeNs: mtimeNs,
                volumeKey: vKey,
                fsResourceKey: rKey,
                documentId: docId,
                generationId: genId,
                fileProtection: vals.fileProtection?.rawValue,
                quickContentHash: nil,
                fullContentHash: nil,
                errorCode: .none,
                errorDetail: nil
            )
        } catch {
            return FileIdentityResult(
                exists: false,
                relativePath: safe.normalizedPath,
                errorCode: Self.classifyError(error),
                errorDetail: error.localizedDescription
            )
        }
    }

    /// Computes `4pt_192k_v1` quick hash and/or full SHA-256 from ONE stable open file descriptor,
    /// verifying pre-read and post-read `fstat` + path `lstat` match to prevent torn/raced digests.
    func computeHashes(
        relativePath: String,
        expected: ExpectedFileVersion?,
        computeQuickHash: Bool,
        computeFullHash: Bool
    ) -> FileIdentityResult {
        let safe: SafeRelativePath
        do {
            safe = try SafeRelativePath(relativePath)
        } catch {
            return FileIdentityResult(
                exists: false,
                relativePath: relativePath,
                errorCode: .invalidPath,
                errorDetail: error.localizedDescription
            )
        }

        let url: URL
        do {
            url = try safe.resolveURL(under: layout.musicRootURL, requireExisting: true)
        } catch {
            return FileIdentityResult(
                exists: false,
                relativePath: safe.normalizedPath,
                errorCode: Self.classifyError(error),
                errorDetail: error.localizedDescription
            )
        }

        let fd = open(url.path, O_RDONLY | O_NOFOLLOW)
        if fd < 0 {
            let errNo = errno
            return FileIdentityResult(
                exists: errNo != ENOENT,
                relativePath: safe.normalizedPath,
                errorCode: Self.classifyErrno(errNo),
                errorDetail: String(cString: strerror(errNo))
            )
        }
        defer { close(fd) }

        var preStat = stat()
        guard fstat(fd, &preStat) == 0 else {
            let errNo = errno
            return FileIdentityResult(
                exists: false,
                relativePath: safe.normalizedPath,
                errorCode: Self.classifyErrno(errNo),
                errorDetail: String(cString: strerror(errNo))
            )
        }
        guard (preStat.st_mode & S_IFMT) == S_IFREG else {
            return FileIdentityResult(
                exists: true,
                relativePath: safe.normalizedPath,
                errorCode: .invalidPath,
                errorDetail: "Target is not a regular file"
            )
        }

        let fileSize = Int64(preStat.st_size)
        let mtimeNs = Self.statMtimeNs(preStat)
        let ids = identityTable.inspectIdentifiers(at: url)
        let prot = (try? url.resourceValues(forKeys: [.fileProtectionKey]).fileProtection?.rawValue)

        // Pre-read expected version check
        if let exp = expected {
            if let expSize = exp.fileSizeBytes, expSize != fileSize {
                return mismatchResult(safe: safe, fileSize: fileSize, mtimeNs: mtimeNs, ids: ids, prot: prot, reason: "fileSizeBytes mismatch")
            }
            if let expMtime = exp.mtimeNs, expMtime != mtimeNs {
                return mismatchResult(safe: safe, fileSize: fileSize, mtimeNs: mtimeNs, ids: ids, prot: prot, reason: "mtimeNs mismatch")
            }
            if let expVol = exp.volumeKey, let curVol = ids.volumeKey, expVol != curVol {
                return mismatchResult(safe: safe, fileSize: fileSize, mtimeNs: mtimeNs, ids: ids, prot: prot, reason: "volumeKey mismatch")
            }
            if let expRes = exp.fsResourceKey, let curRes = ids.fsResourceKey, expRes != curRes {
                return mismatchResult(safe: safe, fileSize: fileSize, mtimeNs: mtimeNs, ids: ids, prot: prot, reason: "fsResourceKey mismatch")
            }
            if let expGen = exp.generationId, let curGen = ids.generationId, expGen != curGen {
                return mismatchResult(safe: safe, fileSize: fileSize, mtimeNs: mtimeNs, ids: ids, prot: prot, reason: "generationId mismatch")
            }
        }

        var quickHash: String?
        var fullHash: String?

        do {
            if computeQuickHash {
                quickHash = try Self.computeQuickHash4pt192k(fd: fd, fileSize: fileSize)
            }
            if computeFullHash {
                fullHash = try Self.computeFullSha256(fd: fd)
            }
        } catch {
            return FileIdentityResult(
                exists: true,
                relativePath: safe.normalizedPath,
                fileSizeBytes: fileSize,
                mtimeNs: mtimeNs,
                volumeKey: ids.volumeKey,
                fsResourceKey: ids.fsResourceKey,
                documentId: ids.documentId,
                generationId: ids.generationId,
                fileProtection: prot,
                errorCode: Self.classifyError(error),
                errorDetail: error.localizedDescription
            )
        }

        // Post-read stability verification: fstat(fd) and lstat(path) must match preStat!
        var postStat = stat()
        var pathStat = stat()
        guard fstat(fd, &postStat) == 0,
              lstat(url.path, &pathStat) == 0,
              Self.statsMatch(preStat, postStat),
              Self.statsMatch(preStat, pathStat) else {
            return mismatchResult(
                safe: safe,
                fileSize: fileSize,
                mtimeNs: mtimeNs,
                ids: ids,
                prot: prot,
                reason: "File changed during hash computation"
            )
        }

        // Verify expected hashes if supplied
        if let exp = expected {
            if let expQuick = exp.quickContentHash, let curQuick = quickHash, expQuick != curQuick {
                return mismatchResult(safe: safe, fileSize: fileSize, mtimeNs: mtimeNs, ids: ids, prot: prot, reason: "quickContentHash mismatch")
            }
            if let expFull = exp.fullContentHash, let curFull = fullHash, expFull != curFull {
                return mismatchResult(safe: safe, fileSize: fileSize, mtimeNs: mtimeNs, ids: ids, prot: prot, reason: "fullContentHash mismatch")
            }
        }

        return FileIdentityResult(
            exists: true,
            relativePath: safe.normalizedPath,
            pathSpelling: safe.rawSpelling == safe.normalizedPath ? nil : safe.rawSpelling,
            fileSizeBytes: fileSize,
            mtimeNs: mtimeNs,
            volumeKey: ids.volumeKey,
            fsResourceKey: ids.fsResourceKey,
            documentId: ids.documentId,
            generationId: ids.generationId,
            fileProtection: prot,
            quickContentHash: quickHash,
            fullContentHash: fullHash,
            errorCode: .none,
            errorDetail: nil
        )
    }

    /// Exact `4pt_192k_v1` quick content hash (Architecture §2):
    /// - If `S <= 196_608`: read all `S` bytes from offset 0 and SHA-256.
    /// - Else: read exact slices at:
    ///   - offset `0`, len `32_768`
    ///   - offset `floor(0.33 * S)` (exact integer `(S/100)*33 + ((S%100)*33)/100`), len `65_536`
    ///   - offset `floor(0.66 * S)` (exact integer `(S/100)*66 + ((S%100)*66)/100`), len `65_536`
    ///   - offset `S - 32_768`, len `32_768`
    static func computeQuickHash4pt192k(at url: URL) throws -> String {
        let fd = open(url.path, O_RDONLY | O_NOFOLLOW)
        guard fd >= 0 else {
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
        }
        defer { close(fd) }
        var st = stat()
        guard fstat(fd, &st) == 0 else {
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
        }
        return try computeQuickHash4pt192k(fd: fd, fileSize: Int64(st.st_size))
    }

    static func computeQuickHash4pt192k(fd: Int32, fileSize: Int64) throws -> String {
        var hasher = SHA256()
        if fileSize <= quickHashThresholdBytes {
            try feedSlice(fd: fd, offset: 0, length: Int(max(0, fileSize)), into: &hasher)
        } else {
            let q = fileSize / 100
            let r = fileSize % 100
            let off33 = q * 33 + (r * 33) / 100
            let off66 = q * 66 + (r * 66) / 100
            let offTail = fileSize - 32_768

            try feedSlice(fd: fd, offset: 0, length: 32_768, into: &hasher)
            try feedSlice(fd: fd, offset: off33, length: 65_536, into: &hasher)
            try feedSlice(fd: fd, offset: off66, length: 65_536, into: &hasher)
            try feedSlice(fd: fd, offset: offTail, length: 32_768, into: &hasher)
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    static func computeFullSha256(at url: URL) throws -> String {
        let fd = open(url.path, O_RDONLY | O_NOFOLLOW)
        guard fd >= 0 else {
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
        }
        defer { close(fd) }
        return try computeFullSha256(fd: fd)
    }

    static func computeFullSha256(fd: Int32) throws -> String {
        var hasher = SHA256()
        var buffer = [UInt8](repeating: 0, count: 65_536)
        var offset: off_t = 0
        while true {
            let n = buffer.withUnsafeMutableBytes { raw -> ssize_t in
                pread(fd, raw.baseAddress, raw.count, offset)
            }
            if n < 0 {
                if errno == EINTR { continue }
                throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
            }
            if n == 0 { break }
            hasher.update(bufferPointer: UnsafeRawBufferPointer(start: buffer, count: Int(n)))
            offset += off_t(n)
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    private static func feedSlice(fd: Int32, offset: Int64, length: Int, into hasher: inout SHA256) throws {
        guard length > 0 else { return }
        var remaining = length
        var cursor = off_t(offset)
        var buffer = [UInt8](repeating: 0, count: min(length, 65_536))
        while remaining > 0 {
            let want = min(remaining, buffer.count)
            let n = buffer.withUnsafeMutableBytes { raw -> ssize_t in
                pread(fd, raw.baseAddress, want, cursor)
            }
            if n < 0 {
                if errno == EINTR { continue }
                throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
            }
            if n == 0 {
                throw NSError(
                    domain: "FideluneHash",
                    code: 409,
                    userInfo: [NSLocalizedDescriptionKey: "Unexpected EOF while reading file slice at offset \(offset)"]
                )
            }
            hasher.update(bufferPointer: UnsafeRawBufferPointer(start: buffer, count: Int(n)))
            remaining -= Int(n)
            cursor += off_t(n)
        }
    }

    private func mismatchResult(
        safe: SafeRelativePath,
        fileSize: Int64,
        mtimeNs: Int64,
        ids: (volumeKey: String?, fsResourceKey: String?, documentId: Int64?, generationId: String?),
        prot: String?,
        reason: String
    ) -> FileIdentityResult {
        FileIdentityResult(
            exists: true,
            relativePath: safe.normalizedPath,
            fileSizeBytes: fileSize,
            mtimeNs: mtimeNs,
            volumeKey: ids.volumeKey,
            fsResourceKey: ids.fsResourceKey,
            documentId: ids.documentId,
            generationId: ids.generationId,
            fileProtection: prot,
            quickContentHash: nil,
            fullContentHash: nil,
            errorCode: .versionMismatch,
            errorDetail: reason
        )
    }

    static func statsMatch(_ a: stat, _ b: stat) -> Bool {
        a.st_dev == b.st_dev &&
            a.st_ino == b.st_ino &&
            a.st_size == b.st_size &&
            a.st_mtimespec.tv_sec == b.st_mtimespec.tv_sec &&
            a.st_mtimespec.tv_nsec == b.st_mtimespec.tv_nsec
    }

    static func statMtimeNs(_ st: stat) -> Int64 {
        Int64(st.st_mtimespec.tv_sec) * 1_000_000_000 + Int64(st.st_mtimespec.tv_nsec)
    }

    static func exactMtimeNs(at url: URL, fallbackDate: Date?) -> Int64 {
        var st = stat()
        if lstat(url.path, &st) == 0 {
            return statMtimeNs(st)
        }
        return Int64((fallbackDate?.timeIntervalSince1970 ?? 0) * 1_000_000_000)
    }

    static func classifyFileExtension(_ ext: String) -> SnapshotEntryKind {
        if SandboxLayoutManager.supportedAudioExtensions.contains(ext) {
            return .audioFile
        }
        if ext == SandboxLayoutManager.cueExtension {
            return .cueSheet
        }
        if SandboxLayoutManager.lyricExtensions.contains(ext) {
            return .lyricFile
        }
        if SandboxLayoutManager.ripLogExtensions.contains(ext) {
            return .ripLog
        }
        if SandboxLayoutManager.coverImageExtensions.contains(ext) {
            return .coverImage
        }
        return .otherFile
    }

    static func classifyErrno(_ errNo: Int32) -> PlatformErrorCode {
        switch errNo {
        case ENOENT: return .notFound
        case EACCES, EPERM: return .permissionDenied
        case ELOOP: return .invalidPath
        case ENOSPC: return .insufficientSpace
        case EBUSY: return .busy
        default: return .ioError
        }
    }

    static func classifyError(_ error: Error) -> PlatformErrorCode {
        if error is SafePathError { return .invalidPath }
        let ns = error as NSError
        if ns.domain == "FideluneHash" && ns.code == 409 { return .versionMismatch }
        if ns.domain == NSPOSIXErrorDomain {
            return classifyErrno(Int32(ns.code))
        }
        if ns.domain == NSCocoaErrorDomain {
            switch ns.code {
            case NSFileReadNoSuchFileError, NSFileNoSuchFileError:
                return .notFound
            case NSFileReadNoPermissionError, NSFileWriteNoPermissionError:
                return .permissionDenied
            case NSFileWriteOutOfSpaceError:
                return .insufficientSpace
            case NSFileWriteFileExistsError:
                return .alreadyExists
            default:
                return .ioError
            }
        }
        return .ioError
    }
}
