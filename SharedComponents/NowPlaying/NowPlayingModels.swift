//
//  NowPlayingModels.swift
//  Beardie
//
//  Copyright © 2026 GPL v3 http://www.gnu.org/licenses/gpl.html
//

import CryptoKit
import Foundation

/// A JSON value from the MediaRemote command info `options` dictionary.
///
/// The adapter copies the command info options verbatim. The dictionary is not
/// validated upstream and may contain booleans, numbers, strings, arrays and
/// nested dictionaries, so the model keeps every JSON shape instead of
/// narrowing the payload to the keys the app currently reads.
enum NowPlayingCommandOptionValue: Codable, Equatable {
    case number(Double)
    case bool(Bool)
    case string(String)
    case object([String: NowPlayingCommandOptionValue])
    case array([NowPlayingCommandOptionValue])

    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if let value = try? container.decode(Bool.self) {
            self = .bool(value)
        } else if let value = try? container.decode(Double.self) {
            self = .number(value)
        } else if let value = try? container.decode(String.self) {
            self = .string(value)
        } else if let value = try? container.decode([String: NowPlayingCommandOptionValue].self) {
            self = .object(value)
        } else if let value = try? container.decode([NowPlayingCommandOptionValue].self) {
            self = .array(value)
        } else {
            throw DecodingError.dataCorruptedError(
                in: container,
                debugDescription: "Unsupported MediaRemote command option value"
            )
        }
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        switch self {
        case .number(let value):
            try container.encode(value)
        case .bool(let value):
            try container.encode(value)
        case .string(let value):
            try container.encode(value)
        case .object(let value):
            try container.encode(value)
        case .array(let value):
            try container.encode(value)
        }
    }

    var numberValue: Double? {
        switch self {
        case .number(let value):
            return value
        case .string(let value):
            return Double(value)
        case .array(let values):
            return values.compactMap(\.numberValue).first
        case .object(let values):
            return values.values.compactMap(\.numberValue).first
        case .bool:
            return nil
        }
    }
}

/// A command reported by MediaRemote for a now playing client.
struct NowPlayingCommand: Codable, Equatable {
    let identifier: Int
    let name: String?
    let enabled: Bool
    /// Raw `kMRMediaRemoteCommandInfoOptions` payload reported by MediaRemote.
    let options: [String: NowPlayingCommandOptionValue]?

    init(
        identifier: Int,
        name: String?,
        enabled: Bool,
        options: [String: NowPlayingCommandOptionValue]? = nil
    ) {
        self.identifier = identifier
        self.name = name
        self.enabled = enabled
        self.options = options
    }

    /// Preferred intervals in seconds reported in this command's options.
    ///
    /// MediaRemote clients report the interval on the skip command itself, for
    /// example `SkipForward` with
    /// `kMRMediaRemoteCommandInfoPreferredIntervalsKey = (30)`. Some clients
    /// report the same key as a bare number or as a dictionary keyed by command
    /// name, so every shape is accepted. Order is preserved when the payload is
    /// an array.
    var preferredIntervals: [Double] {
        guard let options, !options.isEmpty else {
            return []
        }
        var intervals: [Double] = []
        for (key, value) in options where Self.isPreferredIntervalKey(key) {
            intervals.append(contentsOf: Self.intervalValues(in: value))
        }
        return intervals
    }

    /// The first preferred interval, if the client reported one.
    var preferredInterval: Double? {
        preferredIntervals.first
    }

    private static func isPreferredIntervalKey(_ key: String) -> Bool {
        let normalized = key
            .lowercased()
            .filter { $0.isLetter || $0.isNumber }
        return normalized.hasSuffix("preferredinterval")
            || normalized.hasSuffix("preferredintervals")
            || normalized.hasSuffix("preferredintervalskey")
    }

    private static func intervalValues(in value: NowPlayingCommandOptionValue) -> [Double] {
        switch value {
        case .number(let number):
            return [number]
        case .string(let string):
            return Double(string).map { [$0] } ?? []
        case .array(let values):
            return values.flatMap { intervalValues(in: $0) }
        case .object(let values):
            // A dictionary keyed by command name or command identifier.
            return values.values.flatMap { intervalValues(in: $0) }
        case .bool:
            return []
        }
    }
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
    /// example Safari through `clients`, or any client during the transient
    /// MIME-only window after a track change) report only an artwork MIME
    /// type and omit the bytes; in that case the XPC service can fetch the
    /// image through `get --bundle-id` for this identity and cache it under
    /// the same key.
    ///
    /// The fallback key is scoped to the track identity: without the hash a
    /// client that reports MIME-only snapshots would keep one key for its
    /// whole lifetime, and the file cached for an earlier track would be
    /// served under every later track's metadata. The hash makes the key
    /// change with the track, so a stale file can never be served for a
    /// different track.
    var artworkRequestIdentifier: String? {
        if let artworkFingerprint, !artworkFingerprint.isEmpty {
            return artworkFingerprint
        }
        guard let artworkMimeType, !artworkMimeType.isEmpty else {
            return nil
        }
        let identityHash = SHA256.hash(data: Data(trackIdentityKey.utf8))
            .prefix(8)
            .map { String(format: "%02x", $0) }
            .joined()
        return "\(Self.syntheticArtworkKeyPrefix)\(sourceIdentifier)|\(identityHash)|\(artworkMimeType.lowercased())"
    }

    /// Normalized track identity: trimmed title, artist and album joined
    /// with a unit separator. Mirrors the vendored adapter's item-identity
    /// notion (`isSameItemIdentity` in `Vendor/MediaRemoteAdapter/src/
    /// adapter/stream.m`), which compares title, artist and album (the
    /// bundle and PID are already covered by `sourceIdentifier`) when it
    /// decides whether artwork may carry over between reads.
    var trackIdentityKey: String {
        [title, artist, album]
            .map { $0?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "" }
            .joined(separator: "\u{1F}")
    }

    /// Prefix of the track-scoped request key used by clients that report an
    /// artwork MIME type without bytes.
    static let syntheticArtworkKeyPrefix = "request:"

    /// True for the track-scoped request key. Fingerprint keys are content
    /// hashes and never carry the prefix.
    static func isSyntheticArtworkKey(_ key: String) -> Bool {
        key.hasPrefix(syntheticArtworkKeyPrefix)
    }

    /// The source identifier embedded in a synthetic request key, or nil when
    /// the key is malformed. The source is the first `|`-separated component
    /// after the prefix; bundle identifiers and PIDs never contain `|`.
    static func syntheticArtworkSource(_ key: String) -> String? {
        guard isSyntheticArtworkKey(key) else {
            return nil
        }
        let body = key.dropFirst(syntheticArtworkKeyPrefix.count)
        guard let separator = body.firstIndex(of: "|") else {
            return nil
        }
        let source = body[body.startIndex..<separator]
        return source.isEmpty ? nil : String(source)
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

    /// Returns the enabled command with the given reported name.
    func enabledCommand(named name: String) -> NowPlayingCommand? {
        supportedCommands.first {
            $0.enabled && $0.name?.caseInsensitiveCompare(name) == .orderedSame
        }
    }

    /// Preferred skip interval reported for the next/previous direction.
    ///
    /// The client reports the interval on the seek command it exposes:
    /// `SkipForward`/`SkipBackward` usually carry
    /// `kMRMediaRemoteCommandInfoPreferredIntervalsKey`. Fixed fifteen-second
    /// commands imply 15 seconds; `SeekToPlaybackPosition` is checked last and
    /// normally has no interval. `nil` means the client reported no interval
    /// and the page fallback should use its existing 15-second default.
    func preferredSeekInterval(forward: Bool) -> Double? {
        let names = forward
            ? ["SkipForward", "SkipForward15Seconds", "SkipFifteenSeconds"]
            : ["SkipBackward", "SkipBackward15Seconds", "GoBackFifteenSeconds"]
        let identifiers = forward ? [17, 13] : [18, 12]

        for name in names {
            if let command = enabledCommand(named: name) {
                if let interval = command.preferredInterval {
                    return interval
                }
                if name.hasSuffix("FifteenSeconds") {
                    return 15
                }
            }
        }
        for identifier in identifiers {
            if let command = supportedCommands.first(where: { $0.enabled && $0.identifier == identifier }),
               let interval = command.preferredInterval {
                return interval
            }
            if let command = supportedCommands.first(where: { $0.enabled && $0.identifier == identifier }),
               command.name == nil {
                return 15
            }
        }
        if let seek = enabledCommand(named: "SeekToPlaybackPosition"),
           let interval = seek.preferredInterval {
            return interval
        }
        return nil
    }
}

/// A point-in-time list of all registered MediaRemote clients.
struct NowPlayingSnapshot: Codable, Equatable {
    let clients: [NowPlayingClient]
    let refreshedAt: Date
    let adapterAvailable: Bool
    let error: String?
}

/// One artwork observation for a source: the track identity the bytes were
/// read with and the content fingerprint of those bytes.
struct NowPlayingArtworkObservation: Equatable {
    let trackIdentity: String
    let fingerprint: String
}

/// Decision helpers for the track-scoped (synthetic) artwork key path in the
/// XPC service.
///
/// Clients that report an artwork MIME type without bytes resolve artwork
/// under a synthetic request key. A read taken during the MIME-only window
/// after a track change can return a MIXED read: the new track's metadata
/// paired with the previous track's bytes. Both `clients` and targeted
/// `get --bundle-id` reads were observed mixing on real players, so every
/// decision about accepting bytes goes through these checks.
enum NowPlayingSyntheticArtworkPolicy {

    /// True when `fingerprint` was observed under a different track identity
    /// than `trackIdentity`. The bytes belong to that other track, so a read
    /// pairing them with the current identity is mixed. The observation list
    /// may already contain the mixed pair itself (the poll that produced it
    /// is recorded before this check runs); comparing against the other
    /// identities keeps the check immune to that pollution.
    static func isMixedRead(
        observations: [NowPlayingArtworkObservation],
        trackIdentity: String,
        fingerprint: String
    ) -> Bool {
        observations.contains {
            $0.fingerprint == fingerprint && $0.trackIdentity != trackIdentity
        }
    }

    /// True when a polled snapshot client may satisfy the request: it must
    /// carry the requesting client's source and track identity, actually
    /// report artwork bytes, and not be a mixed read.
    static func acceptsSnapshotArtwork(
        requesting: NowPlayingClient,
        polled: NowPlayingClient,
        observations: [NowPlayingArtworkObservation]
    ) -> Bool {
        guard polled.sourceIdentifier == requesting.sourceIdentifier,
              let fingerprint = polled.artworkFingerprint,
              polled.trackIdentityKey == requesting.trackIdentityKey
        else {
            return false
        }
        return !isMixedRead(
            observations: observations,
            trackIdentity: polled.trackIdentityKey,
            fingerprint: fingerprint
        )
    }

    /// True when a targeted read result may be served and cached under the
    /// requesting client's synthetic key: the read must observe the same
    /// source and track identity, carry artwork bytes, and not be a mixed
    /// read against the recorded observations.
    static func acceptsTargetedRead(
        requesting: NowPlayingClient,
        fetched: NowPlayingClient?,
        observations: [NowPlayingArtworkObservation]
    ) -> Bool {
        guard let fetched,
              let fingerprint = fetched.artworkFingerprint
        else {
            return false
        }
        guard fetched.sourceIdentifier == requesting.sourceIdentifier,
              fetched.trackIdentityKey == requesting.trackIdentityKey
        else {
            return false
        }
        return !isMixedRead(
            observations: observations,
            trackIdentity: fetched.trackIdentityKey,
            fingerprint: fingerprint
        )
    }
}

/// Result of a targeted `get --bundle-id` artwork read.
///
/// One-shot `clients` reads intermittently drop artworkData while keeping the
/// track metadata; the targeted read is the reliable source for those gaps.
/// The payload pairs the bytes with the client identity observed by the read,
/// so the app can verify the artwork belongs to the requested track before
/// caching or showing it.
struct NowPlayingTargetedArtwork: Codable, Equatable {
    let client: NowPlayingClient
    let artworkData: Data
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

/// Target selection for the XPC `pauseOthers` operation. Controllers excluded
/// in the Controllers pane are skipped here as well as in the app-side pause-all
/// inventory. Shared by the app and the controller service.
enum NowPlayingPauseOthersPolicy {
    static func targets(
        clients: [NowPlayingClient],
        excludingBundleIdentifier: String?,
        excludedBundleIdentifiers: Set<String>
    ) -> [String] {
        let excluded = excludingBundleIdentifier?.lowercased()
        let excludedSet = Set(excludedBundleIdentifiers.map { $0.lowercased() })
        var targets: [String] = []
        var seen = Set<String>()

        for client in clients where client.isPlaying {
            guard let bundleIdentifier = client.effectiveBundleIdentifier else {
                continue
            }
            let key = bundleIdentifier.lowercased()
            if key == excluded || excludedSet.contains(key) {
                continue
            }
            guard seen.insert(key).inserted else {
                continue
            }
            targets.append(bundleIdentifier)
        }
        return targets
    }
}

/// Capabilities reported by the vendored MediaRemote adapter self-test.
struct NowPlayingCapabilities: Codable, Equatable {
    let readClients: Bool
    let targetedCommands: Bool
    let supportedCommands: Bool
    let electionOverride: Bool
}
