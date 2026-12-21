import CryptoKit
import Foundation

/// Process-scoped opaque file identity comparison table.
///
/// Per Apple Foundation documentation and Fidelune Architecture §2:
/// - `URLResourceKey.fileResourceIdentifierKey` and `.volumeIdentifierKey` return opaque
///   `NSObjectProtocol` values whose `isEqual(_:)` / `hash` semantics are only guaranteed
///   within the same mounted volume and continuous OS/process session.
/// - Debug strings (`String(describing:)`) are STRICTLY forbidden as identity keys.
/// - This table maps opaque volume/resource objects via `NSObject.isEqual` + `hash` into
///   process-session-scoped deterministic comparison keys tied to `identitySession`.
final class OpaqueFileIdentityTable {
    private final class OpaqueKeyBox: Hashable {
        let object: NSObject

        init(_ object: NSObject) {
            self.object = object
        }

        static func == (lhs: OpaqueKeyBox, rhs: OpaqueKeyBox) -> Bool {
            lhs.object.isEqual(rhs.object)
        }

        func hash(into hasher: inout Hasher) {
            hasher.combine(object.hash)
        }
    }

    private struct ScopedResourceBox: Hashable {
        let volumeSlot: Int
        let resource: OpaqueKeyBox
    }

    let identitySession: String
    private let sessionPrefix: String
    private let lock = NSLock()
    private var volumeToSlot: [OpaqueKeyBox: Int] = [:]
    private var resourceToSlot: [ScopedResourceBox: Int] = [:]
    private var nextVolumeSlot: Int = 1
    private var nextResourceSlot: Int = 1

    init(identitySession: String = UUID().uuidString.lowercased()) {
        self.identitySession = identitySession
        self.sessionPrefix = String(identitySession.prefix(8))
    }

    /// Returns a stable process-scoped comparison key for `URLResourceValues.volumeIdentifier`.
    func volumeKey(for opaqueVolume: Any?) -> String? {
        guard let obj = opaqueVolume as? NSObject else { return nil }
        let box = OpaqueKeyBox(obj)
        lock.lock()
        defer { lock.unlock() }
        if let existing = volumeToSlot[box] {
            return "vol:\(sessionPrefix):\(existing)"
        }
        let slot = nextVolumeSlot
        nextVolumeSlot += 1
        volumeToSlot[box] = slot
        return "vol:\(sessionPrefix):\(slot)"
    }

    /// Returns a stable process-scoped comparison key for `URLResourceValues.fileResourceIdentifier`,
    /// scoped to its mounted volume (`volumeIdentifier`).
    func resourceKey(for opaqueResource: Any?, volume opaqueVolume: Any?) -> String? {
        guard let resObj = opaqueResource as? NSObject else { return nil }
        let resBox = OpaqueKeyBox(resObj)
        let volBox = (opaqueVolume as? NSObject).map(OpaqueKeyBox.init)

        lock.lock()
        defer { lock.unlock() }

        let volSlot: Int
        if let volBox {
            if let existing = volumeToSlot[volBox] {
                volSlot = existing
            } else {
                volSlot = nextVolumeSlot
                nextVolumeSlot += 1
                volumeToSlot[volBox] = volSlot
            }
        } else {
            volSlot = 0
        }

        let scoped = ScopedResourceBox(volumeSlot: volSlot, resource: resBox)
        if let existing = resourceToSlot[scoped] {
            return "res:\(sessionPrefix):\(volSlot):\(existing)"
        }
        let slot = nextResourceSlot
        nextResourceSlot += 1
        resourceToSlot[scoped] = slot
        return "res:\(sessionPrefix):\(volSlot):\(slot)"
    }

    /// Encodes `URLResourceValues.generationIdentifier` deterministically without using `String(describing:)`.
    func generationKey(for opaqueGeneration: Any?) -> String? {
        guard let gen = opaqueGeneration else { return nil }
        if let data = gen as? Data {
            return sha256Hex(data)
        }
        if let num = gen as? NSNumber {
            var val = num.int64Value.littleEndian
            let data = withUnsafeBytes(of: &val) { Data($0) }
            return "gen:n:\(sha256Hex(data).prefix(32))"
        }
        if let coding = gen as? NSCoding {
            let archiver = NSKeyedArchiver(requiringSecureCoding: false)
            archiver.encode(coding, forKey: "g")
            archiver.finishEncoding()
            let data = archiver.encodedData
            if !data.isEmpty {
                return "gen:a:\(sha256Hex(data).prefix(32))"
            }
        }
        return nil
    }

    /// Convenience helper inspecting a URL's volume, resource, document, and generation identifiers.
    func inspectIdentifiers(at url: URL) -> (
        volumeKey: String?,
        fsResourceKey: String?,
        documentId: Int64?,
        generationId: String?
    ) {
        let keys: Set<URLResourceKey> = [
            .volumeIdentifierKey,
            .fileResourceIdentifierKey,
            .documentIdentifierKey,
            .generationIdentifierKey,
        ]
        guard let vals = try? url.resourceValues(forKeys: keys) else {
            return (nil, nil, nil, nil)
        }
        let vKey = volumeKey(for: vals.volumeIdentifier)
        let rKey = resourceKey(for: vals.fileResourceIdentifier, volume: vals.volumeIdentifier)
        let docId = vals.documentIdentifier.map { Int64($0) }
        let genId = generationKey(for: vals.generationIdentifier)
        return (vKey, rKey, docId, genId)
    }

    private func sha256Hex(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }
}
