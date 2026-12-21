import Foundation

enum SafePathError: Error, LocalizedError, Equatable {
    case emptyPath
    case absolutePathNotAllowed(String)
    case invalidCharacters(String)
    case invalidSegment(String)
    case volumePrefixNotAllowed(String)
    case symlinkNotAllowed(String)
    case escapesRoot(String)
    case notRegularFile(String)

    var errorDescription: String? {
        switch self {
        case .emptyPath:
            return "Relative path must not be empty"
        case .absolutePathNotAllowed(let p):
            return "Absolute path is forbidden: \(p)"
        case .invalidCharacters(let p):
            return "Path contains forbidden characters (NUL or backslash): \(p)"
        case .invalidSegment(let s):
            return "Invalid path segment: \(s)"
        case .volumePrefixNotAllowed(let p):
            return "Volume or URI prefix is forbidden: \(p)"
        case .symlinkNotAllowed(let p):
            return "Symbolic link is not allowed under Music root: \(p)"
        case .escapesRoot(let p):
            return "Resolved path escapes Documents/Music root: \(p)"
        case .notRegularFile(let p):
            return "Target is not a regular file: \(p)"
        }
    }
}

/// Strict POSIX NFC relative path validator anchored under `Documents/Music/`.
/// Rejects absolute paths, empty segments, `.` / `..`, NUL bytes, backslashes,
/// volume/URI prefixes, and symbolic link escapes.
struct SafeRelativePath: Equatable, Hashable {
    let rawSpelling: String
    let normalizedPath: String
    let segments: [String]
    let isRoot: Bool

    init(_ raw: String, allowRoot: Bool = false) throws {
        if raw.isEmpty {
            if allowRoot {
                self.rawSpelling = ""
                self.normalizedPath = ""
                self.segments = []
                self.isRoot = true
                return
            }
            throw SafePathError.emptyPath
        }

        // Reject NUL, backslash, and control characters CR/LF.
        if raw.utf8.contains(0) || raw.contains("\\") || raw.contains("\r") || raw.contains("\n") {
            throw SafePathError.invalidCharacters(raw)
        }

        // Reject absolute POSIX paths or leading/trailing slashes.
        if raw.hasPrefix("/") || raw.hasSuffix("/") {
            throw SafePathError.absolutePathNotAllowed(raw)
        }

        // Reject URI schemes or Windows-like volume prefixes (e.g. "C:", "file://").
        let rawSegments = raw.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        if let first = rawSegments.first, first.contains(":") {
            throw SafePathError.volumePrefixNotAllowed(raw)
        }

        var normalizedSegments: [String] = []
        normalizedSegments.reserveCapacity(rawSegments.count)

        for seg in rawSegments {
            if seg.isEmpty || seg == "." || seg == ".." {
                throw SafePathError.invalidSegment(seg)
            }
            if seg.utf8.contains(0) || seg.contains("\\") {
                throw SafePathError.invalidCharacters(raw)
            }
            let nfc = seg.precomposedStringWithCanonicalMapping
            if nfc.isEmpty || nfc == "." || nfc == ".." || nfc.contains("/") || nfc.contains("\\") {
                throw SafePathError.invalidSegment(seg)
            }
            normalizedSegments.append(nfc)
        }

        self.rawSpelling = raw
        self.segments = normalizedSegments
        self.normalizedPath = normalizedSegments.joined(separator: "/")
        self.isRoot = false
    }

    /// Validates a single safe filename or identifier (used for private staging `opId`, `entryId`, `destFileName`).
    static func validateSingleSegment(_ segment: String) throws -> String {
        guard !segment.isEmpty,
              segment != ".",
              segment != "..",
              !segment.contains("/"),
              !segment.contains("\\"),
              !segment.contains(":"),
              !segment.utf8.contains(0),
              !segment.contains("\r"),
              !segment.contains("\n") else {
            throw SafePathError.invalidSegment(segment)
        }
        let nfc = segment.precomposedStringWithCanonicalMapping
        guard !nfc.isEmpty, nfc != ".", nfc != "..", !nfc.contains("/"), !nfc.contains("\\") else {
            throw SafePathError.invalidSegment(segment)
        }
        return nfc
    }

    /// Resolves this safe path under `rootURL` and verifies no symbolic link or root escape occurs.
    func resolveURL(under rootURL: URL, requireExisting: Bool = false) throws -> URL {
        let canonicalRoot = rootURL.resolvingSymlinksInPath().standardizedFileURL
        let rootPrefix = canonicalRoot.path.hasSuffix("/") ? canonicalRoot.path : canonicalRoot.path + "/"

        if isRoot {
            return canonicalRoot
        }

        var current = canonicalRoot
        var traversedAllExisting = true
        for seg in segments {
            current = current.appendingPathComponent(seg, isDirectory: false)
            var st = stat()
            if lstat(current.path, &st) == 0 {
                if (st.st_mode & S_IFMT) == S_IFLNK {
                    throw SafePathError.symlinkNotAllowed(normalizedPath)
                }
            } else {
                if requireExisting {
                    throw NSError(
                        domain: NSCocoaErrorDomain,
                        code: NSFileReadNoSuchFileError,
                        userInfo: [NSLocalizedDescriptionKey: "File not found: \(normalizedPath)"]
                    )
                }
                traversedAllExisting = false
            }
        }

        if traversedAllExisting {
            let resolved = current.resolvingSymlinksInPath().standardizedFileURL
            guard resolved.path.hasPrefix(rootPrefix) else {
                throw SafePathError.escapesRoot(normalizedPath)
            }
            return resolved
        } else {
            let standardized = current.standardizedFileURL
            guard standardized.path.hasPrefix(rootPrefix) else {
                throw SafePathError.escapesRoot(normalizedPath)
            }
            // Also verify the deepest existing ancestor does not escape root via symlink.
            var ancestor = standardized.deletingLastPathComponent()
            while ancestor.path.count > canonicalRoot.path.count {
                var st = stat()
                if lstat(ancestor.path, &st) == 0 {
                    if (st.st_mode & S_IFMT) == S_IFLNK {
                        throw SafePathError.symlinkNotAllowed(normalizedPath)
                    }
                    let resolvedAncestor = ancestor.resolvingSymlinksInPath().standardizedFileURL
                    guard resolvedAncestor.path == canonicalRoot.path || resolvedAncestor.path.hasPrefix(rootPrefix) else {
                        throw SafePathError.escapesRoot(normalizedPath)
                    }
                    break
                }
                ancestor = ancestor.deletingLastPathComponent()
            }
            return standardized
        }
    }

    /// Computes a validated `SafeRelativePath` from `targetURL` relative to `rootURL`.
    static func from(url targetURL: URL, under rootURL: URL) throws -> SafeRelativePath {
        let canonicalRoot = rootURL.resolvingSymlinksInPath().standardizedFileURL
        let rootPrefix = canonicalRoot.path.hasSuffix("/") ? canonicalRoot.path : canonicalRoot.path + "/"
        let standardizedTarget = targetURL.standardizedFileURL

        guard standardizedTarget.path.hasPrefix(rootPrefix) else {
            // Try resolving symlinks on parent directory in case /var -> /private/var differs.
            let resolvedTarget = targetURL.resolvingSymlinksInPath().standardizedFileURL
            guard resolvedTarget.path.hasPrefix(rootPrefix) else {
                throw SafePathError.escapesRoot(targetURL.path)
            }
            let rel = String(resolvedTarget.path.dropFirst(rootPrefix.count))
            let safe = try SafeRelativePath(rel)
            _ = try safe.resolveURL(under: canonicalRoot, requireExisting: false)
            return safe
        }

        let rel = String(standardizedTarget.path.dropFirst(rootPrefix.count))
        let safe = try SafeRelativePath(rel)
        _ = try safe.resolveURL(under: canonicalRoot, requireExisting: false)
        return safe
    }

    /// Returns true if `candidate` is strictly inside `self` (as a descendant path).
    func isStrictDescendant(of ancestor: SafeRelativePath) -> Bool {
        if ancestor.isRoot { return !self.isRoot }
        guard segments.count > ancestor.segments.count else { return false }
        for i in 0..<ancestor.segments.count {
            if segments[i] != ancestor.segments[i] { return false }
        }
        return true
    }
}
