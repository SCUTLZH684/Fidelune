import Foundation
import os

final class DiagnosticsLogger: DiagnosticsSink {
    static let shared = DiagnosticsLogger()

    private let osLog = Logger(subsystem: "io.github.scutlzh684.fidelune", category: "audio")
    private let queue = DispatchQueue(label: "io.github.scutlzh684.fidelune.diagnostics", qos: .utility)
    private var fileHandle: FileHandle?
    private(set) var logFileURL: URL?
    private var ringBuffer: [[String: Any]] = []
    private let maxRingEntries = 500
    private let maxLogFileBytes: UInt64 = 4 * 1024 * 1024
    private let dateFormatter: ISO8601DateFormatter

    init() {
        let fmt = ISO8601DateFormatter()
        fmt.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        self.dateFormatter = fmt
    }

    @discardableResult
    func prepareStorage(customAppSupportURL: URL? = nil) -> URL? {
        queue.sync {
            if let existing = logFileURL, customAppSupportURL == nil {
                return existing
            }
            let fm = FileManager.default
            let baseAppSupport: URL
            if let custom = customAppSupportURL {
                baseAppSupport = custom
            } else {
                guard let support = try? fm.url(
                    for: .applicationSupportDirectory,
                    in: .userDomainMask,
                    appropriateFor: nil,
                    create: true
                ) else {
                    return nil
                }
                baseAppSupport = support.appendingPathComponent("Fidelune", isDirectory: true)
            }

            var diagnosticsDir = baseAppSupport.appendingPathComponent("diagnostics", isDirectory: true)
            do {
                try fm.createDirectory(at: diagnosticsDir, withIntermediateDirectories: true)
                var values = URLResourceValues()
                values.isExcludedFromBackup = true
                try? diagnosticsDir.setResourceValues(values)
                try? fm.setAttributes(
                    [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication],
                    ofItemAtPath: diagnosticsDir.path
                )
            } catch {
                return nil
            }

            let fileURL = diagnosticsDir.appendingPathComponent("fidelune-diagnostics.jsonl")
            if !fm.fileExists(atPath: fileURL.path) {
                try? Data().write(to: fileURL, options: .atomic)
                try? fm.setAttributes(
                    [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication],
                    ofItemAtPath: fileURL.path
                )
            }
            rotateIfNeededLocked(at: fileURL)

            if let existingHandle = fileHandle {
                try? existingHandle.close()
                fileHandle = nil
            }
            if let fh = try? FileHandle(forWritingTo: fileURL) {
                _ = try? fh.seekToEnd()
                fileHandle = fh
            }
            logFileURL = fileURL
            return fileURL
        }
    }

    func log(event: String, category: String = "audio", message: String, fields: [String: Any] = [:]) {
        let now = Date()
        let uptime = ProcessInfo.processInfo.systemUptime
        let memory = Self.currentMemoryFootprintBytes()

        osLog.notice("FIDELUNE [\(category, privacy: .public)] \(event, privacy: .public): \(message, privacy: .public)")

        queue.async { [weak self] in
            guard let self else { return }
            let entry: [String: Any] = [
                "timestamp": self.dateFormatter.string(from: now),
                "unixTime": now.timeIntervalSince1970,
                "uptimeSeconds": uptime,
                "category": category,
                "event": event,
                "message": message,
                "fields": fields,
                "memoryBytes": memory,
            ]
            self.ringBuffer.append(entry)
            if self.ringBuffer.count > self.maxRingEntries {
                self.ringBuffer.removeFirst(self.ringBuffer.count - self.maxRingEntries)
            }
            if self.fileHandle == nil, let url = self.logFileURL {
                if let fh = try? FileHandle(forWritingTo: url) {
                    _ = try? fh.seekToEnd()
                    self.fileHandle = fh
                }
            }
            guard let fh = self.fileHandle,
                  JSONSerialization.isValidJSONObject(entry),
                  var line = try? JSONSerialization.data(withJSONObject: entry, options: [.sortedKeys]) else {
                return
            }
            line.append(0x0A)
            try? fh.write(contentsOf: line)
            if let url = self.logFileURL,
               let attrs = try? FileManager.default.attributesOfItem(atPath: url.path),
               let sz = attrs[.size] as? NSNumber,
               sz.uint64Value >= self.maxLogFileBytes {
                try? fh.close()
                self.fileHandle = nil
                self.rotateIfNeededLocked(at: url)
                if let newFh = try? FileHandle(forWritingTo: url) {
                    _ = try? newFh.seekToEnd()
                    self.fileHandle = newFh
                }
            }
        }
    }

    func recentEvents(limit: Int = 200) -> [[String: Any]] {
        queue.sync {
            if ringBuffer.count <= limit {
                return ringBuffer
            }
            return Array(ringBuffer.suffix(max(0, limit)))
        }
    }

    private func rotateIfNeededLocked(at fileURL: URL) {
        let fm = FileManager.default
        guard let attrs = try? fm.attributesOfItem(atPath: fileURL.path),
              let sz = attrs[.size] as? NSNumber,
              sz.uint64Value >= maxLogFileBytes else {
            return
        }
        let backupURL = fileURL.deletingLastPathComponent().appendingPathComponent("fidelune-diagnostics.1.jsonl")
        try? fm.removeItem(at: backupURL)
        try? fm.moveItem(at: fileURL, to: backupURL)
        try? Data().write(to: fileURL, options: .atomic)
        try? fm.setAttributes(
            [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication],
            ofItemAtPath: fileURL.path
        )
    }

    static func currentMemoryFootprintBytes() -> UInt64 {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<integer_t>.size)
        let status = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
            }
        }
        return status == KERN_SUCCESS ? info.phys_footprint : 0
    }
}
