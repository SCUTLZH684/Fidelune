import Foundation
import MediaPlayer
import UIKit

enum RemoteControlCommandKind: String {
    case play
    case pause
    case togglePlayPause = "toggle_play_pause"
    case nextTrack = "next_track"
    case previousTrack = "previous_track"
    case seek
}

protocol RemoteCommandDelegate: AnyObject {
    func remoteDidReceiveCommand(_ command: RemoteControlCommandKind, seekPositionMs: Int64?)
}

final class NowPlayingAndRemoteController {
    weak var delegate: RemoteCommandDelegate?
    var onRemoteCommand: ((RemoteControlCommandKind, Int64?) -> Void)?

    private let logger: DiagnosticsSink
    private let artworkLoadQueue = DispatchQueue(label: "io.github.scutlzh684.fidelune.nowplaying.art", qos: .utility)
    private var commandsRegistered = false
    private var hasActiveTrack = false

    private var lastPublishedTrackId: String?
    private var lastPublishedTitle: String = ""
    private var lastPublishedArtist: String = ""
    private var lastPublishedAlbum: String = ""
    private var lastPublishedIsPlaying: Bool?
    private var lastPublishedDuration: Double = -1
    private var lastPublishedPosition: Double = 0
    private var lastPublishTime: Date = .distantPast
    private var cachedArtworkPath: String?
    private var cachedArtwork: MPMediaItemArtwork?

    init(logger: DiagnosticsSink = DiagnosticsLogger.shared) {
        self.logger = logger
    }

    private func onMain(_ work: @escaping () -> Void) {
        if Thread.isMainThread {
            work()
        } else {
            DispatchQueue.main.async(execute: work)
        }
    }

    func registerRemoteCommands() {
        onMain { [weak self] in
            guard let self, !self.commandsRegistered else { return }
            self.commandsRegistered = true

            UIApplication.shared.beginReceivingRemoteControlEvents()
            let center = MPRemoteCommandCenter.shared()

            func bind(
                _ command: MPRemoteCommand,
                _ kind: RemoteControlCommandKind,
                extractSeekMs: @escaping (MPRemoteCommandEvent) -> Int64? = { _ in nil }
            ) {
                command.removeTarget(nil)
                command.isEnabled = true
                command.addTarget { [weak self] event in
                    guard let self else { return .commandFailed }
                    // Allow play/toggle/next/prev even when paused on a ban-skip anchor (06A);
                    // Dart controller enforces exact state-machine semantics.
                    let seekMs = extractSeekMs(event)
                    if kind == .seek && !self.hasActiveTrack {
                        return .noActionableNowPlayingItem
                    }
                    self.onMain {
                        self.logger.log(
                            event: "remote-command",
                            category: "remote",
                            message: "Received lock-screen command: \(kind.rawValue)",
                            fields: seekMs.map { ["seekPositionMs": $0] } ?? [:]
                        )
                        self.delegate?.remoteDidReceiveCommand(kind, seekPositionMs: seekMs)
                        self.onRemoteCommand?(kind, seekMs)
                    }
                    return .success
                }
            }

            bind(center.playCommand, .play)
            bind(center.pauseCommand, .pause)
            bind(center.togglePlayPauseCommand, .togglePlayPause)
            bind(center.nextTrackCommand, .nextTrack)
            bind(center.previousTrackCommand, .previousTrack)
            bind(center.changePlaybackPositionCommand, .seek) { event in
                guard let posEvent = event as? MPChangePlaybackPositionCommandEvent,
                      posEvent.positionTime.isFinite else {
                    return nil
                }
                return max(0, Int64((posEvent.positionTime * 1000.0).rounded()))
            }

            self.logger.log(
                event: "remote-commands-registered",
                category: "remote",
                message: "MPRemoteCommandCenter registered on main thread"
            )
        }
    }

    func clearNowPlaying() {
        onMain { [weak self] in
            guard let self else { return }
            self.hasActiveTrack = false
            self.lastPublishedTrackId = nil
            self.lastPublishedTitle = ""
            self.lastPublishedArtist = ""
            self.lastPublishedAlbum = ""
            self.lastPublishedIsPlaying = nil
            self.lastPublishedDuration = -1
            self.lastPublishedPosition = 0
            self.cachedArtworkPath = nil
            self.cachedArtwork = nil
            let center = MPNowPlayingInfoCenter.default()
            center.nowPlayingInfo = nil
            center.playbackState = .stopped
        }
    }

    func updateNowPlayingMeta(_ meta: NowPlayingMetadata?, force: Bool = false) {
        guard let meta else {
            clearNowPlaying()
            return
        }

        let artworkPath = meta.artworkFilePath
        let needsArtworkLoad: Bool = {
            if let path = artworkPath, !path.isEmpty {
                return path != cachedArtworkPath
            }
            return false
        }()

        if needsArtworkLoad, let path = artworkPath {
            artworkLoadQueue.async { [weak self] in
                guard let self else { return }
                let loaded: MPMediaItemArtwork?
                if FileManager.default.fileExists(atPath: path),
                   let image = UIImage(contentsOfFile: path) {
                    loaded = MPMediaItemArtwork(boundsSize: image.size) { _ in image }
                } else {
                    loaded = nil
                }
                self.onMain {
                    self.cachedArtworkPath = path
                    self.cachedArtwork = loaded
                    self.publishOnMain(meta: meta, force: true)
                }
            }
        } else {
            onMain { [weak self] in
                guard let self else { return }
                if artworkPath == nil || artworkPath?.isEmpty == true {
                    self.cachedArtworkPath = nil
                    self.cachedArtwork = nil
                }
                self.publishOnMain(meta: meta, force: force)
            }
        }
    }

    private func publishOnMain(meta: NowPlayingMetadata, force: Bool) {
        hasActiveTrack = true
        let positionSec = max(0.0, Double(meta.positionMs) / 1000.0)
        let durationSec = max(0.0, Double(meta.durationMs) / 1000.0)
        let albumDisplay = (meta.routeSummary?.isEmpty == false)
            ? (meta.album.isEmpty ? meta.routeSummary! : "\(meta.album) · \(meta.routeSummary!)")
            : meta.album

        let expectedElapsed: Double = (lastPublishedIsPlaying == true)
            ? lastPublishedPosition + max(0, Date().timeIntervalSince(lastPublishTime))
            : lastPublishedPosition
        let unchanged = !force &&
            meta.trackId == lastPublishedTrackId &&
            meta.title == lastPublishedTitle &&
            meta.artist == lastPublishedArtist &&
            albumDisplay == lastPublishedAlbum &&
            meta.isPlaying == lastPublishedIsPlaying &&
            abs(durationSec - lastPublishedDuration) < 0.05 &&
            abs(positionSec - expectedElapsed) < 1.5
        if unchanged {
            return
        }

        let changedTrackOrState = (meta.trackId != lastPublishedTrackId) || (meta.isPlaying != lastPublishedIsPlaying)
        lastPublishedTrackId = meta.trackId
        lastPublishedTitle = meta.title
        lastPublishedArtist = meta.artist
        lastPublishedAlbum = albumDisplay
        lastPublishedIsPlaying = meta.isPlaying
        lastPublishedDuration = durationSec
        lastPublishedPosition = positionSec
        lastPublishTime = Date()

        var info: [String: Any] = [
            MPMediaItemPropertyTitle: meta.title,
            MPMediaItemPropertyArtist: meta.artist,
            MPMediaItemPropertyAlbumTitle: albumDisplay,
            MPMediaItemPropertyPlaybackDuration: durationSec,
            MPNowPlayingInfoPropertyElapsedPlaybackTime: positionSec,
            MPNowPlayingInfoPropertyPlaybackRate: meta.isPlaying ? 1.0 : 0.0,
            MPNowPlayingInfoPropertyMediaType: MPNowPlayingInfoMediaType.audio.rawValue,
        ]
        if let artwork = cachedArtwork {
            info[MPMediaItemPropertyArtwork] = artwork
        }

        let center = MPNowPlayingInfoCenter.default()
        center.nowPlayingInfo = info
        center.playbackState = meta.isPlaying ? .playing : .paused

        let cmdCenter = MPRemoteCommandCenter.shared()
        cmdCenter.nextTrackCommand.isEnabled = meta.canSkipNext
        cmdCenter.previousTrackCommand.isEnabled = meta.canSkipPrev

        if changedTrackOrState {
            logger.log(
                event: "now-playing-updated",
                category: "remote",
                message: "NowPlaying updated: \(meta.title) (\(meta.isPlaying ? "playing" : "paused"))",
                fields: ["trackId": meta.trackId, "isPlaying": meta.isPlaying]
            )
        }
    }
}
