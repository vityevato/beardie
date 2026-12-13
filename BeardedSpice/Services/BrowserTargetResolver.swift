//
//  BrowserTargetResolver.swift
//  Beardie
//
//  Copyright © 2026 GPL v3 http://www.gnu.org/licenses/gpl.html
//

import CocoaLumberjackSwift
import Foundation

/// A browser tab that was matched to a Now Playing client.
struct BrowserResolvedTarget: Equatable {
    let instanceId: String
    let browserBundleIdentifier: String
    let tabId: Int
    let windowId: Int
    let title: String?
    let artist: String?
    let score: Double

    /// Stable identity used to compare the selected bridge tab with the tab
    /// MediaRemote currently exposes.
    var identityKey: String {
        "\(instanceId)#\(tabId)"
    }
}

/// Matches a MediaRemote Now Playing client to a tab reported by the new
/// browser bridge.
///
/// MediaRemote reports browser media through helper processes (for example
/// `com.google.Chrome.helper` or `com.apple.WebKit.GPU`), while the bridge
/// reports the browser bundle and its own tab ids. The resolver therefore:
///
/// - matches the client's effective bundle to a connected bridge instance;
/// - scores every media tab by title, artist, album, playback state, elapsed
///   time, tab activity and data freshness;
/// - returns `nil` when the best candidate is below the confidence floor or
///   when two candidates are too close.
///
/// The same scoring is used in the reverse direction by `resolveClient`, which
/// matches a bridge tab to a MediaRemote client regardless of playback state,
/// so the bridge adapter can prefer system metadata and artwork. Neither
/// direction chooses the current player or overrides `BSActiveTab`.
enum BrowserTargetResolver {

    static let minimumScore: Double = 45
    static let minimumMargin: Double = 8
    static let maximumDataAge: TimeInterval = 15
    /// The bridge adapter keeps an instance for 120 seconds. Paused media does
    /// not emit freshness events, so paused tabs and clients use that lifetime
    /// instead of the 15-second playing-data freshness gate.
    static let maximumPausedDataAge: TimeInterval = 120

    /// Resolves a bridge tab for a player that was already selected by the
    /// app-level player selection. `isPlaying` is not a filter here: a paused
    /// player must resolve exactly like a playing one.
    static func resolve(
        client: NowPlayingClient,
        instances: [BrowserBridgeInstance],
        now: Date = Date()
    ) -> BrowserResolvedTarget? {
        guard normalizedText(client.title) != nil else {
            return nil
        }

        var bestByTab: [String: BrowserResolvedTarget] = [:]

        for instance in instances where isFresh(instance.lastUpdatedAt, now: now) {
            guard bundleMatches(client, instance) else {
                continue
            }
            for tab in instance.tabs {
                guard let target = score(client: client, instance: instance, tab: tab, now: now) else {
                    continue
                }
                let key = "\(target.instanceId)#\(target.tabId)"
                if let existing = bestByTab[key], existing.score >= target.score {
                    continue
                }
                bestByTab[key] = target
            }
        }

        let ranked = bestByTab.values.sorted {
            if $0.score != $1.score {
                return $0.score > $1.score
            }
            if $0.instanceId != $1.instanceId {
                return $0.instanceId < $1.instanceId
            }
            return $0.tabId < $1.tabId
        }

        guard let best = ranked.first, best.score >= minimumScore else {
            return nil
        }
        if ranked.count > 1, best.score - ranked[1].score < minimumMargin {
            DDLogInfo(
                "BrowserTargetResolver: ambiguous target \(best.title ?? "untitled") "
                    + "score=\(Int(best.score)) next=\(Int(ranked[1].score))"
            )
            return nil
        }
        return best
    }

    /// Resolves the MediaRemote client that belongs to one bridge tab,
    /// regardless of playback state. This is the reverse of `resolve` and is
    /// used for System First metadata and artwork: the matched client's fields
    /// take precedence over the page metadata and page artwork.
    ///
    /// The bridge tab and the client do not need to be playing. Playback state
    /// only contributes to the score as a tiebreaker. When the browser instance
    /// has exactly one media tab and exactly one matching client, the pair is
    /// accepted directly. This covers Safari, where the content script only
    /// sees the document title and the system title cannot be matched by text.
    /// In every other case the shared scoring is applied from tab to client, and
    /// an ambiguous or low-confidence result returns `nil`. Paused tabs and
    /// paused clients use the bridge instance lifetime (120 seconds) rather than
    /// the 15-second playing-data freshness gate.
    static func resolveClient(
        instance: BrowserBridgeInstance,
        tab: BrowserBridgeTab,
        clients: [NowPlayingClient],
        now: Date = Date()
    ) -> NowPlayingClient? {
        guard isFresh(instance.lastUpdatedAt, now: now, maxAge: maximumPausedDataAge),
              isFresh(tab.updatedAt, now: now, maxAge: tabFreshness(for: tab)),
              normalizedText(tab.mediaTitle) != nil
        else {
            return nil
        }

        let candidates = clients.filter {
            ($0.isPlaying || $0.hasTrackMetadata || $0.hasArtwork)
                && bundleMatches($0, instance)
        }
        guard !candidates.isEmpty else {
            return nil
        }

        let mediaTabs = instance.tabs.filter {
            normalizedText($0.mediaTitle) != nil
                && isFresh($0.updatedAt, now: now, maxAge: tabFreshness(for: $0))
        }
        if mediaTabs.count == 1,
           mediaTabs[0].tabId == tab.tabId,
           candidates.count == 1 {
            return candidates[0]
        }

        var ranked = candidates.compactMap { client -> (client: NowPlayingClient, score: Double)? in
            guard let score = matchScore(client: client, tab: tab, now: now) else {
                return nil
            }
            return (client, score)
        }
        ranked.sort {
            if $0.score != $1.score {
                return $0.score > $1.score
            }
            return $0.client.sourceIdentifier < $1.client.sourceIdentifier
        }

        guard let best = ranked.first, best.score >= minimumScore else {
            return nil
        }
        if ranked.count > 1, best.score - ranked[1].score < minimumMargin {
            DDLogInfo(
                "BrowserTargetResolver: ambiguous system client \(best.client.title ?? "untitled") "
                    + "score=\(Int(best.score)) next=\(Int(ranked[1].score))"
            )
            return nil
        }

        // The same client must identify this tab among all media tabs in the
        // instance. Two tabs with identical metadata are ambiguous even when
        // only one client is present, so this direction fails closed too.
        let scoredTabs = mediaTabs.compactMap { candidate -> (tabId: Int, score: Double)? in
            guard let score = matchScore(client: best.client, tab: candidate, now: now) else {
                return nil
            }
            return (candidate.tabId, score)
        }.sorted {
            if $0.score != $1.score {
                return $0.score > $1.score
            }
            return $0.tabId < $1.tabId
        }
        guard let bestTab = scoredTabs.first, bestTab.tabId == tab.tabId else {
            return nil
        }
        if scoredTabs.count > 1, bestTab.score - scoredTabs[1].score < minimumMargin {
            DDLogInfo(
                "BrowserTargetResolver: ambiguous system tab \(tab.tabId) "
                    + "score=\(Int(bestTab.score)) next=\(Int(scoredTabs[1].score))"
            )
            return nil
        }
        return best.client
    }

    private static func tabFreshness(for tab: BrowserBridgeTab) -> TimeInterval {
        isPlaying(tab) ? maximumDataAge : maximumPausedDataAge
    }

    // MARK: - Scoring

    private static func score(
        client: NowPlayingClient,
        instance: BrowserBridgeInstance,
        tab: BrowserBridgeTab,
        now: Date
    ) -> BrowserResolvedTarget? {
        guard let score = matchScore(client: client, tab: tab, now: now) else {
            return nil
        }
        return BrowserResolvedTarget(
            instanceId: instance.instanceId,
            browserBundleIdentifier: instance.bundleIdentifier ?? instance.browser,
            tabId: tab.tabId,
            windowId: tab.windowId,
            title: tab.mediaTitle,
            artist: tab.artist,
            score: score
        )
    }

    /// Shared scoring for both matching directions. `client` is the
    /// MediaRemote client and `tab` is the bridge tab; the function returns
    /// `nil` when the pair cannot be the same player.
    private static func matchScore(
        client: NowPlayingClient,
        tab: BrowserBridgeTab,
        now: Date
    ) -> Double? {
        guard isFresh(tab.updatedAt, now: now, maxAge: tabFreshness(for: tab)) else {
            return nil
        }
        guard
            let clientTitle = normalizedText(client.title),
            let tabTitle = normalizedText(tab.mediaTitle)
        else {
            return nil
        }

        var score = titleScore(clientTitle, tabTitle)
        guard score > 0 else {
            return nil
        }

        if let clientArtist = normalizedText(client.artist),
           let tabArtist = normalizedText(tab.artist),
           clientArtist != tabArtist {
            return nil
        }

        score += artistScore(client.artist, tab.artist)
        score += albumScore(client.album, tab.album)

        if isPlaying(tab) {
            score += 10
        }

        let age = max(0, now.timeIntervalSince(tab.updatedAt))
        if age <= 5 {
            score += 4
        } else if age <= maximumDataAge {
            score += 2
        }

        if tab.active {
            score += 2
        }

        if let clientDuration = client.duration, let tabDuration = tab.duration,
           clientDuration > 0, tabDuration > 0 {
            let delta = abs(clientDuration - tabDuration)
            if delta <= 2 {
                score += 4
            } else if delta > 30 {
                score -= 10
            }
        }

        if let elapsed = client.elapsedTime, let position = tab.position {
            let delta = abs(elapsed - position)
            if delta <= 5 {
                score += 6
            } else if delta > 30 {
                score -= 4
            }
        }

        return score
    }

    private static func isPlaying(_ tab: BrowserBridgeTab) -> Bool {
        tab.playbackState?.lowercased() == "playing"
    }

    private static func titleScore(_ client: String, _ tab: String) -> Double {
        if client == tab {
            return 45
        }
        if client.count >= 4, tab.count >= 4, tab.contains(client) || client.contains(tab) {
            return 35
        }

        let overlap = tokenOverlap(client, tab)
        if overlap >= 0.75 {
            return 30
        }
        if overlap >= 0.5 {
            return 22
        }
        return 0
    }

    private static func artistScore(_ client: String?, _ tab: String?) -> Double {
        guard let clientArtist = normalizedText(client) else {
            return 0
        }
        guard let tabArtist = normalizedText(tab) else {
            return -10
        }
        return clientArtist == tabArtist ? 20 : 0
    }

    private static func albumScore(_ client: String?, _ tab: String?) -> Double {
        guard let clientAlbum = normalizedText(client) else {
            return 0
        }
        guard let tabAlbum = normalizedText(tab) else {
            return 0
        }
        if clientAlbum == tabAlbum {
            return 8
        }
        if tokenOverlap(clientAlbum, tabAlbum) >= 0.5 {
            return 4
        }
        return -5
    }

    // MARK: - Matching helpers

    private static func bundleMatches(_ client: NowPlayingClient, _ instance: BrowserBridgeInstance) -> Bool {
        guard let clientBundle = normalizedBundle(client.effectiveBundleIdentifier ?? client.bundleIdentifier) else {
            return false
        }
        guard let instanceBundle = normalizedBundle(instance.bundleIdentifier ?? instance.browser) else {
            return false
        }
        if clientBundle == instanceBundle {
            return true
        }
        return strippedHelperBundle(clientBundle) == strippedHelperBundle(instanceBundle)
    }

    private static func normalizedBundle(_ value: String?) -> String? {
        guard let value else {
            return nil
        }
        let normalized = value.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return normalized.isEmpty ? nil : normalized
    }

    private static func strippedHelperBundle(_ bundle: String) -> String {
        for suffix in [".helper", ".renderer", ".gpu", ".plugin"] where bundle.hasSuffix(suffix) {
            return String(bundle.dropLast(suffix.count))
        }
        return bundle
    }

    private static func isFresh(
        _ date: Date,
        now: Date,
        maxAge: TimeInterval = maximumDataAge
    ) -> Bool {
        let age = now.timeIntervalSince(date)
        return age >= -2 && age <= maxAge
    }

    private static func normalizedText(_ value: String?) -> String? {
        guard let value else {
            return nil
        }
        let folded = value
            .folding(options: [.diacriticInsensitive, .widthInsensitive], locale: .current)
            .lowercased()
        let characters = folded.unicodeScalars.map {
            CharacterSet.alphanumerics.contains($0) ? Character($0) : " "
        }
        let normalized = String(characters).split(separator: " ").joined(separator: " ")
        return normalized.isEmpty ? nil : normalized
    }

    private static func tokenOverlap(_ lhs: String, _ rhs: String) -> Double {
        let left = Set(lhs.split(separator: " ").map(String.init))
        let right = Set(rhs.split(separator: " ").map(String.init))
        guard !left.isEmpty, !right.isEmpty else {
            return 0
        }
        return Double(left.intersection(right).count) / Double(min(left.count, right.count))
    }
}
