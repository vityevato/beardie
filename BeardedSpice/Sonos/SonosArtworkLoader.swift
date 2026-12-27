//
//  SonosArtworkLoader.swift
//  Beardie
//
//  Copyright © 2026 GPL v3 http://www.gnu.org/licenses/gpl.html
//

import CocoaLumberjackSwift
import CryptoKit
import Foundation
import RxSwift
import RxSonosLib

/// Loads Sonos track artwork with visible failures and a local cache.
///
/// RxSonosLib's `SonosInteractor.singleImage` swallows download errors:
/// `TransportRepositoryImpl.getImage(for:)` runs the request through
/// `asMaybe()`, so a failed artwork (for example a Bandcamp service track
/// whose getaa URL answers HTTP 404) degrades to `Maybe.empty()` and the
/// app log only shows "image: none" — no URL, no status, no reason. The
/// dependency is frozen (no updates allowed), so Beardie performs the
/// request itself and logs the URL plus the outcome at debug level.
///
/// The artwork URL is an internal RxSonosLib property (`imageUri` on the
/// internal `TrackImage` protocol, conformed by the provider tracks); there
/// is no public accessor, so it is obtained by tracked reflection
/// (`Mirror`). If reflection ever stops finding the property, the loader
/// degrades safely to the original `SonosInteractor.singleImage(track)`
/// path instead of failing.
///
/// Caching mirrors the previous RxSonosLib behavior: `trackInfo()` runs on
/// every notification and the bounded 6 s wait relies on instant cache hits
/// after the first successful fetch. Successful bodies are kept in memory
/// and on disk (temporary directory), keyed by the artwork URL; a hit
/// returns immediately without a request. RxSonosLib cache files are never
/// read or deleted.
final class SonosArtworkLoader {

    /// Outcome of one artwork load, independent of the transport.
    ///
    /// `succeeded` keeps the RxSonosLib result semantics: HTTP 200/204 with
    /// a non-empty body; everything else (other statuses, empty bodies,
    /// transport errors, cancellation) yields `Maybe.empty()`.
    struct Outcome {
        let data: Data?
        let statusCode: Int?
        let mimeType: String?
        /// Transport failure description; nil when the request completed.
        let errorDescription: String?
        let cancelled: Bool

        var succeeded: Bool {
            guard let data, !data.isEmpty else {
                return false
            }
            guard let statusCode else {
                return true
            }
            return statusCode == 200 || statusCode == 204
        }
    }

    /// Transport seam: performs one artwork GET. Production uses
    /// `URLSessionFetcher`; tests inject a fake and stay offline.
    protocol Fetching {
        func fetch(_ url: URL) async -> Outcome
    }

    /// Production transport: one URLSession GET.
    struct URLSessionFetcher: Fetching {
        /// Request bound; the 6 s `trackInfo` wait normally returns first
        /// and the late outcome only reaches the (disposed) observer.
        var timeout: TimeInterval = 8.0

        func fetch(_ url: URL) async -> Outcome {
            do {
                var request = URLRequest(url: url)
                request.timeoutInterval = timeout
                let (data, response) = try await URLSession.shared.data(for: request)
                let http = response as? HTTPURLResponse
                return Outcome(
                    data: data,
                    statusCode: http?.statusCode,
                    mimeType: http?.value(forHTTPHeaderField: "Content-Type"),
                    errorDescription: nil,
                    cancelled: false
                )
            } catch is CancellationError {
                return Outcome(
                    data: nil,
                    statusCode: nil,
                    mimeType: nil,
                    errorDescription: nil,
                    cancelled: true
                )
            } catch {
                return Outcome(
                    data: nil,
                    statusCode: nil,
                    mimeType: nil,
                    errorDescription: error.localizedDescription,
                    cancelled: false
                )
            }
        }
    }

    static let shared = SonosArtworkLoader()

    private let fetcher: Fetching
    private let cacheLock = NSLock()
    private var memoryCache: [String: Data] = [:]
    private let diskCacheDirectory: URL

    /// Test seam: observes every outcome (production leaves it nil; the
    /// debug log below is the product-visible evidence).
    var outcomeObserver: ((URL, Outcome) -> Void)?

    init(
        fetcher: Fetching = URLSessionFetcher(),
        diskCacheDirectory: URL? = nil
    ) {
        self.fetcher = fetcher
        if let diskCacheDirectory {
            self.diskCacheDirectory = diskCacheDirectory
        } else {
            self.diskCacheDirectory = FileManager.default.temporaryDirectory
                .appendingPathComponent(
                    "land.calm.mac.beardie-sonos-artwork",
                    isDirectory: true
                )
        }
        try? FileManager.default.createDirectory(
            at: self.diskCacheDirectory,
            withIntermediateDirectories: true
        )
    }

    /// The artwork URL of a track via tracked reflection: `imageUri` is an
    /// internal RxSonosLib stored property (internal `TrackImage` protocol)
    /// with no public accessor, and the dependency is frozen.
    static func artworkURL(for track: Track) -> URL? {
        for child in Mirror(reflecting: track).children {
            if child.label == "imageUri", let url = child.value as? URL {
                return url
            }
        }
        return nil
    }

    /// The artwork Maybe for `trackInfo()`: a cache hit returns immediately;
    /// a known URL performs one logged request; a track without an artwork
    /// URL falls back to the original `SonosInteractor.singleImage` path.
    func singleImage(for track: Track) -> Maybe<Data> {
        guard let artworkURL = Self.artworkURL(for: track) else {
            DDLogDebug(
                "SonosArtworkLoader: track \(track.uri) exposes no artwork URL; "
                    + "falling back to SonosInteractor.singleImage"
            )
            return SonosInteractor.singleImage(track)
        }
        if let cached = cachedData(for: artworkURL) {
            DDLogDebug("SonosArtworkLoader: cache hit url=\(artworkURL.absoluteString)")
            return .just(cached)
        }
        return Maybe<Data>.create { observer in
            let task = Task {
                let start = Date()
                let outcome = await self.fetcher.fetch(artworkURL)
                let elapsedMs = Int(Date().timeIntervalSince(start) * 1000)
                self.logOutcome(artworkURL, outcome, elapsedMs: elapsedMs)
                self.outcomeObserver?(artworkURL, outcome)
                if outcome.succeeded, let data = outcome.data {
                    self.store(data, for: artworkURL)
                    observer(.success(data))
                } else {
                    observer(.completed)
                }
            }
            return Disposables.create { task.cancel() }
        }
    }

    // MARK: Cache

    private func cachedData(for url: URL) -> Data? {
        let key = Self.cacheKey(for: url)
        cacheLock.lock()
        let memoryHit = memoryCache[key]
        cacheLock.unlock()
        if let memoryHit {
            return memoryHit
        }
        let file = diskCacheDirectory.appendingPathComponent(key)
        guard let data = try? Data(contentsOf: file) else {
            return nil
        }
        cacheLock.lock()
        memoryCache[key] = data
        cacheLock.unlock()
        return data
    }

    private func store(_ data: Data, for url: URL) {
        let key = Self.cacheKey(for: url)
        cacheLock.lock()
        memoryCache[key] = data
        cacheLock.unlock()
        let file = diskCacheDirectory.appendingPathComponent(key)
        try? data.write(to: file)
    }

    private static func cacheKey(for url: URL) -> String {
        let digest = SHA256.hash(data: Data(url.absoluteString.utf8))
        return digest.map { String(format: "%02x", $0) }.joined()
    }

    // MARK: Logging

    private func logOutcome(_ url: URL, _ outcome: Outcome, elapsedMs: Int) {
        let urlString = url.absoluteString
        if outcome.cancelled {
            DDLogDebug("SonosArtworkLoader: cancelled url=\(urlString) after \(elapsedMs) ms")
            return
        }
        if let error = outcome.errorDescription {
            DDLogDebug(
                "SonosArtworkLoader: transport error url=\(urlString) "
                    + "error=\(error) after \(elapsedMs) ms"
            )
            return
        }
        if let status = outcome.statusCode, status != 200, status != 204 {
            DDLogDebug(
                "SonosArtworkLoader: failed url=\(urlString) status=\(status) "
                    + "after \(elapsedMs) ms"
            )
            return
        }
        guard let data = outcome.data, !data.isEmpty else {
            DDLogDebug(
                "SonosArtworkLoader: empty body url=\(urlString) "
                    + "status=\(outcome.statusCode.map(String.init) ?? "none") "
                    + "after \(elapsedMs) ms"
            )
            return
        }
        DDLogDebug(
            "SonosArtworkLoader: fetched url=\(urlString) "
                + "status=\(outcome.statusCode.map(String.init) ?? "none") "
                + "type=\(outcome.mimeType ?? "unknown") "
                + "bytes=\(data.count) in \(elapsedMs) ms"
        )
    }
}