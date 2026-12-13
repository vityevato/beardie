//
//  NowPlayingModels.swift
//  Beardie
//
//  Copyright © 2026 GPL v3 http://www.gnu.org/licenses/gpl.html
//

import Foundation

/// A command reported by MediaRemote for a now playing client.
struct NowPlayingCommand: Codable, Equatable {
    let identifier: Int
    let name: String?
    let enabled: Bool
}

/// A single MediaRemote client, normalized for use by the app and the XPC service.
struct NowPlayingClient: Codable, Equatable {
    /// Stable key for caching: normalized bundle plus PID when available.
    let sourceIdentifier: String

    let bundleIdentifier: String?
    let parentBundleIdentifier: String?
    let processIdentifier: Int32?
    let displayName: String?

    let title: String?
    let artist: String?
    let album: String?

    let isPlaying: Bool
    let playbackRate: Double?
    let duration: Double?
    let elapsedTime: Double?
    let timestamp: String?

    let supportedCommands: [NowPlayingCommand]

    let artworkMimeType: String?
    let artworkFingerprint: String?

    /// The application bundle to use for matching. WebKit-based browsers report
    /// `com.apple.WebKit.GPU` as their own bundle and the browser as the parent.
    var effectiveBundleIdentifier: String? {
        parentBundleIdentifier ?? bundleIdentifier
    }

    var hasArtwork: Bool {
        artworkRequestIdentifier != nil
    }

    /// Stable key for fetching artwork on demand.
    ///
    /// The snapshot usually carries a content fingerprint. Some clients (for
    /// example Safari through `clients`) report only an artwork MIME type and
    /// omit the bytes; in that case the XPC service can fetch the image through
    /// `get --bundle-id` for this identity and cache it under the same key.
    var artworkRequestIdentifier: String? {
        if let artworkFingerprint, !artworkFingerprint.isEmpty {
            return artworkFingerprint
        }
        guard let artworkMimeType, !artworkMimeType.isEmpty else {
            return nil
        }
        return "request:\(sourceIdentifier)|\(artworkMimeType.lowercased())"
    }

    /// True when any track metadata field has non-whitespace content. A
    /// registered MediaRemote client without metadata is a phantom player, not
    /// a paused track.
    var hasTrackMetadata: Bool {
        [title, artist, album].contains { value in
            guard let value else {
                return false
            }
            return !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
    }

    /// Returns the identifier of an enabled supported command by its
    /// MediaRemote name, for example `LikeTrack`. MediaRemote command numbers
    /// differ between macOS releases, so routing prefers the reported name.
    func commandIdentifier(named name: String) -> Int? {
        let normalized = name.lowercased()
        return supportedCommands.first {
            $0.enabled && ($0.name?.lowercased() == normalized)
        }?.identifier
    }

    /// Returns `nil` when the client does not report supported commands, so
    /// callers can decide whether an unknown command is worth trying.
    func supportsCommand(identifier: Int) -> Bool? {
        guard !supportedCommands.isEmpty else {
            return nil
        }
        return supportedCommands.contains {
            $0.identifier == identifier && $0.enabled
        }
    }
}

/// A point-in-time list of all registered MediaRemote clients.
struct NowPlayingSnapshot: Codable, Equatable {
    let clients: [NowPlayingClient]
    let refreshedAt: Date
    let adapterAvailable: Bool
    let error: String?
}

/// Diagnostic state exposed over XPC without requiring a full MediaRemote read.
struct NowPlayingHealth: Codable, Equatable {
    let adapterAvailable: Bool
    let lastRefreshAt: Date?
    let lastError: String?
    let clientCount: Int
    let resetSupported: Bool
    /// True when the adapter can run a targeted election transaction.
    let targetedCommandsAvailable: Bool
}

/// Result of a targeted MediaRemote command transaction.
struct NowPlayingCommandResult: Codable, Equatable {
    let target: String
    let command: Int
    let elected: Bool
    let sent: Bool
    let error: String?
}

/// Result of pausing every other MediaRemote client through separate
/// transactions. Bundle identifiers are reported for each outcome.
struct NowPlayingPauseOthersResult: Codable, Equatable {
    let paused: [String]
    let failed: [String]
}

/// Capabilities reported by the vendored MediaRemote adapter self-test.
struct NowPlayingCapabilities: Codable, Equatable {
    let readClients: Bool
    let targetedCommands: Bool
    let supportedCommands: Bool
    let electionOverride: Bool
}
