//
//  SonosTabAdapter.swift
//  Beardie
//
//  Created by Roman Sokolov on 02.07.2021.
//  Copyright © 2021 GPL v3 http://www.gnu.org/licenses/gpl.html
//

import Cocoa
import CocoaLumberjackSwift
import RxSwift
import RxSonosLib

extension UserDefaultsKeys {
    static let SonosSeekOnPodcast = "SonosSeekOnPodcast" //Bool
    static let SonosSeekOnLongTrack = "SonosSeekOnLongTrack" //Bool
}

final class SonosTabAdapter: TabAdapter, BSVolumeControlProtocol {

    // MARK: Constants
    static let bundleId = "com.sonos.macController2"
    static let seekOffset: Int = 30 //seconrds
    static let offsetFromStartWhenWorkPrevious: Int = 2 //seconrds
    static let seekDebounceTime: RxTimeInterval = 0.5 // seconds
    static let sonosMaxVolume = 100
    static let sonosVolumeStep = 2
    /// Upper bound for synchronous Sonos status/state reads used during player
    /// selection and pause-all. These reads still poll the network; on timeout
    /// or error they fall back to cached/safe values so selection is never
    /// blocked by an unreachable room.
    static let boundedRequestTimeout: TimeInterval = 0.5

    /// Network operations used by the synchronous selection reads. Production
    /// instances use the live SonosInteractor; tests can inject closures.
    struct Operations {
        let singleTrack: () -> Single<Track?>
        let singleTransportState: () -> Single<TransportState>
        let getTransportState: () -> Observable<TransportState>
        let setTransport: (TransportState) -> Completable

        static func live(for group: Group) -> Operations {
            Operations(
                singleTrack: { SonosInteractor.singleTrack(group) },
                singleTransportState: { SonosInteractor.singleTransportState(group) },
                getTransportState: { SonosInteractor.getTransportState(group) },
                setTransport: { state in
                    SonosInteractor.setTransport(state: state, for: group)
                }
            )
        }
    }

    private enum WaitOutcome<T> {
        case success(T)
        case failure(Swift.Error)
        case timeout
    }

    // MARK: Init
    
    init(_ group: Group) {
        self.group = group
        self.groupName = group.name
        self.groupURLString = group.master.ip.absoluteString
        self.groupKeyString = group.slaves.reduce(group.master.uuid) { $0 + $1.uuid }
        self.operations = Operations.live(for: group)
        
        super.init()
        
        
        DDLogDebug("Init tab for group: \(group.name)")
    }

    /// Test seam for the bounded Sonos selection reads. Production code uses
    /// `init(_ group:)`; this initializer avoids requiring a live Group/room.
    init(
        displayName: String,
        url: String = "",
        key: String = "",
        operations: Operations
    ) {
        self.group = nil
        self.groupName = displayName
        self.groupURLString = url
        self.groupKeyString = key
        self.operations = operations
        super.init()
        DDLogDebug("Init tab for group: \(displayName)")
    }
    
    // MARK: Public
    @objc var displayName: String {"\(self.groupName) Sonos"}
    
    // MARK: Overrides
    
    override var application: runningSBApplication! {
        return runningSBApplication.sharedApplication(forBundleIdentifier: Self.bundleId)
    }
    
    override func activateApp(withHoldFrontmost hold: Bool) -> Bool {
        if self.application == nil {
            guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: Self.bundleId),
                  let _ = try? NSWorkspace.shared.launchApplication(at: url, options: [.withoutActivation], configuration: [:]) else {
                return false
            }
        }
        return super.activateApp(withHoldFrontmost: hold)
    }
    
    override func title() -> String! {
        switch waitForSingle(operations.singleTrack()) {
        case .success(let track):
            let title: String?
            if track?.contentType == .lineInHomeTheater {
                title = BSLocalizedString("sonos-adapter-track-title-tv", nil)
            }
            else {
                title = track?.title
            }
            rememberTitle(title)
            return formattedTitle(title)
        case .failure(let error):
            return fallbackTitle(
                reason: "failed (\(error.localizedDescription))"
            )
        case .timeout:
            return fallbackTitle(
                reason: "timed out after \(Int(Self.boundedRequestTimeout * 1000)) ms"
            )
        }
    }
    
    override func url() -> String! {
        return self.groupURLString
    }
    override func key() -> String! {
        return self.groupKeyString
    }
    
    override func autoSelectable() -> Bool {
        switch waitForSingle(operations.singleTrack()) {
        case .success(let track):
            let result: Bool
            if let track = track {
                switch track.contentType {
                case .lineInHomeTheater:
                    result = false
                default:
                    result = true
                }
            }
            else {
                result = true
            }
            rememberAutoSelectable(result)
            return result
        case .failure(let error):
            return fallbackAutoSelectable(
                reason: "failed (\(error.localizedDescription))"
            )
        case .timeout:
            return fallbackAutoSelectable(
                reason: "timed out after \(Int(Self.boundedRequestTimeout * 1000)) ms"
            )
        }
    }
    override func activateTab() -> Bool {
        self.wasActivated = true
        return self.wasActivated
    }
    override func deactivateTab() -> Bool {
        defer {
            self.wasActivated = false
        }
        return self.wasActivated && super.deactivateTab()
    }
    override func isActivated() -> Bool {
        return self.wasActivated && super.isActivated()
    }
    override func toggleTab() {
        
        let result = self.deactivateTab()
        if result {
            self.deactivateApp()
        }
        if !result {
            
            _ = self.activateApp(withHoldFrontmost: true)
            _ = self.activateTab()
        }
        
    }
    override func frontmost() -> Bool {
        super.frontmost() && wasActivated
    }
    
    override func toggle() -> Bool {
        self.switchState()
    }
    override func pause() -> Bool {
        self.switchState(onlyPause: true)
    }
    
    override func next() -> Bool {
        var result = false
        let sync = DispatchGroup()
        let bag = DisposeBag()
        
        if self.seek(Self.seekOffset, sync) {
            return true
        }
        
        sync.enter()
        SonosInteractor.setNextTrack(self.group)
            .subscribe { event in
                if case .completed = event { result = true }
                sync.leave()
            }
            .disposed(by: bag)
        
        sync.wait()
        
        self.needNoti = result && !self.isPlaying()
        
        return result
    }
    
    override func previous() -> Bool {
        
        var result = false
        let sync = DispatchGroup()
        let bag = DisposeBag()
        
        if self.seek(-(Self.seekOffset), sync) {
            return true
        }
        
        sync.enter()
        SonosInteractor.setPreviousTrack(self.group)
            .observeOn(self.queue)
            .subscribe { event in
                if case .completed = event { result = true }
                sync.leave()
            }
            .disposed(by: bag)
        
        sync.wait()

        self.needNoti = result && !self.isPlaying()

        return result
    }
    
    override func isPlaying() -> Bool {
        switch waitForSingle(operations.singleTransportState().observeOn(self.queue)) {
        case .success(let val):
            let result = val == .playing || val == .transitioning
            DDLogDebug("isPlaying result: \(result)")
            return result
        case .failure(let error):
            DDLogDebug(
                "SonosTabAdapter.isPlaying failed for \(displayName): "
                    + "\(error.localizedDescription); treating as not playing"
            )
            DDLogDebug("isPlaying result: false")
            return false
        case .timeout:
            DDLogDebug(
                "SonosTabAdapter.isPlaying timed out after "
                    + "\(Int(Self.boundedRequestTimeout * 1000)) ms for \(displayName); "
                    + "treating as not playing"
            )
            DDLogDebug("isPlaying result: false")
            return false
        }
    }
    
    override func showNotifications() -> Bool {
        defer {
            self.needNoti = true
        }
        return self.application == nil || self.needNoti
    }
    
    override func trackInfo() -> BSTrack! {
        var result: BSTrack! = BSTrack()
        let localBag = DisposeBag()
        let sync = DispatchGroup()
        sync.enter()
        SonosInteractor.singleTrack(self.group)
            .observeOn(self.queue)
            .subscribe { [weak self] event in
                defer {
                    sync.leave()
                }
                guard let self = self else {return}
                DDLogDebug("Progress Event: \(event)")
                switch event {
                case .success(let track):
                    guard let track = track else {
                        result = nil
                        return
                    }
                    if let progress = track.progress, progress.duration > 0 {
                        result.progress = "\(progress.timeString) of \(progress.durationString)"
                    }
                    switch track.contentType {
                    
                    case .audioBroadcast:
                        result.track = track.information
                        if result.track?.isEmpty ?? true {
                            result.track = track.title
                            result.artist = track.artist
                        }
                        else {
                            result.artist = track.title
                        }
                        result.album = track.album
                    case .lineIn:
                        result.track = "\(self.displayName) | \(track.title ?? BSLocalizedString("sonos-adapter-track-title-line-in", nil))"
                    case .lineInHomeTheater:
                        result.track = "\(self.displayName) | \(BSLocalizedString("sonos-adapter-track-title-tv", nil))"
                    case .podcast, .longMusicTrack:
                        // here don't define album, this leads to we display `progress` for long track
                        result.track = track.title
                        result.artist = track.artist
                        
                    default:
                        result.track = track.title
                        result.artist = track.artist
                        result.album = track.album
                        // for default tracks remove progress value if its no need for showing
                        if UserDefaults.standard.bool(forKey: BeardedSpiceShowProgress) == false {
                            result.progress = nil
                        }
                    }
                    sync.enter()
                    SonosInteractor.singleImage(track)
                        .observeOn(self.queue)
                        .subscribe { [weak self] event in
                            defer {
                                sync.leave()
                            }
                            guard let self = self else { return }
                            switch event {
                            case .success(let data):
                                result?.image = NSImage(data: data)
                            default:
                                result?.image = nil
                            }
                            DDLogDebug("Group (\(self.group.name)) image track: \(String(describing: result))")
                        }
                        .disposed(by: localBag)
                    
                default:
                    result = nil
                }
                DDLogDebug("Group (\(self.group.name)) track: \(String(describing: result))")
                
            }
            .disposed(by: localBag)
        
        sync.wait()
        
        return result
    }
    
    // MARK: BSVolumeControlProtocol Implementation
    
    func volumeUp() -> BSVolumeControlResult {
        return self.volumeAction(.up)
    }
    
    func volumeDown() -> BSVolumeControlResult {
        return self.volumeAction(.down)
    }
    func volumeMute() -> BSVolumeControlResult {

        let bag = DisposeBag()
        var result = BSVolumeControlResult.unavailable
        let sync = DispatchGroup()
        sync.enter()
        SonosInteractor.singleMute(self.group)
            .observeOn(self.queue)
            .subscribe { event in
                defer {
                    sync.leave()
                }
                switch event {
                case .success(let val):
                    sync.enter()
                    Observable<Group>.just(self.group)
                        .observeOn(self.queue)
                        .set(mute: !val)
                        .subscribe { event in
                            switch event {
                            case .completed:
                                result = val ? .unmute : .mute
                            default:
                                result = .unavailable
                            }
                            sync.leave()
                        }
                        .disposed(by: bag)
                default:
                    result = .unavailable
                }
            }
            .disposed(by: bag)
        
        sync.wait()
        return result
    }
    

    // MARK: Private Helper

    private func waitForSingle<T>(_ single: Single<T>) -> WaitOutcome<T> {
        let sync = DispatchGroup()
        let outcomeLock = NSLock()
        var outcome: WaitOutcome<T>?
        sync.enter()
        let subscription = single.subscribe { event in
            outcomeLock.lock()
            switch event {
            case .success(let value):
                outcome = .success(value)
            case .error(let error):
                outcome = .failure(error)
            }
            outcomeLock.unlock()
            sync.leave()
        }
        let waitResult = sync.wait(timeout: .now() + Self.boundedRequestTimeout)
        subscription.dispose()
        if waitResult == .timedOut {
            return .timeout
        }
        outcomeLock.lock()
        defer { outcomeLock.unlock() }
        return outcome ?? .failure(Error.noResult)
    }

    private func rememberTitle(_ title: String?) {
        cacheLock.lock()
        lastKnownTitle = title
        hasLastKnownTitle = true
        cacheLock.unlock()
    }

    private func formattedTitle(_ title: String?) -> String {
        if let title = title {
            return "\(displayName) | \(title)"
        }
        return "\(displayName)"
    }

    private func fallbackTitle(reason: String) -> String {
        cacheLock.lock()
        let hasCache = hasLastKnownTitle
        let title = lastKnownTitle
        cacheLock.unlock()
        DDLogDebug(
            "SonosTabAdapter.title \(reason) for \(displayName); "
                + (hasCache ? "using cached title" : "using neutral default")
        )
        return formattedTitle(hasCache ? title : nil)
    }

    private func rememberAutoSelectable(_ value: Bool) {
        cacheLock.lock()
        lastKnownAutoSelectable = value
        cacheLock.unlock()
    }

    private func fallbackAutoSelectable(reason: String) -> Bool {
        cacheLock.lock()
        let cached = lastKnownAutoSelectable
        cacheLock.unlock()
        let result = cached ?? false
        DDLogDebug(
            "SonosTabAdapter.autoSelectable \(reason) for \(displayName); "
                + (cached == nil ? "using neutral default false" : "using cached \(result)")
        )
        return result
    }
    
    private enum Error: Swift.Error {
        case seek
        case noResult
    }

    private let queue = SerialDispatchQueueScheduler(internalSerialQueueName: "SonosTabAdapterQueue")
    private var group: Group!
    private let groupName: String
    private let groupURLString: String
    private let groupKeyString: String
    private let operations: Operations
    private let cacheLock = NSLock()
    private var lastKnownTitle: String?
    private var hasLastKnownTitle = false
    private var lastKnownAutoSelectable: Bool?
    private var wasActivated = false
    private var needNoti = true
    private var seekSubject: BehaviorSubject<(pos: UInt, duration: UInt)>?
    private var seekBag: DisposeBag!
    
    private func switchState(onlyPause: Bool = false) -> Bool {
        let sync = DispatchGroup()
        let bag = CompositeDisposable()
        defer {
            bag.dispose()
        }
        let stateLock = NSLock()
        var timedOut = false
        var result = false
        sync.enter()
        bag.insert(
            operations.getTransportState()
                .first()
                .catchErrorJustReturn(nil)
                .map { (state) -> TransportState? in
                    return (state ?? .stopped) == .playing ? .paused : state?.reverseState()
                }
                .asObservable()
                .asSingle()
                .observeOn(self.queue)
                .subscribe { [weak self] event in
                    defer {
                        sync.leave()
                    }
                    guard let self = self else {return}
                    stateLock.lock()
                    let isTimedOut = timedOut
                    stateLock.unlock()
                    guard !isTimedOut else { return }
                    if case .success(let state) = event {
                        if let state = state {
                           if state == .paused || !onlyPause {
                            sync.enter()
                            bag.insert(
                                self.operations.setTransport(state)
                                    .observeOn(self.queue)
                                    .subscribe { event in
                                        stateLock.lock()
                                        if case .completed = event { result = true }
                                        let currentResult = result
                                        stateLock.unlock()

                                        self.needNoti = currentResult && state == .paused

                                        sync.leave()
                                    }
                            )
                           }
                           else {
                               stateLock.lock()
                               result = true
                               stateLock.unlock()
                           }
                        }
                    }
                }
        )
        
        let waitResult = sync.wait(timeout: .now() + Self.boundedRequestTimeout)
        if waitResult == .timedOut {
            stateLock.lock()
            timedOut = true
            stateLock.unlock()
            bag.dispose()
            DDLogDebug(
                "SonosTabAdapter.switchState timed out after "
                    + "\(Int(Self.boundedRequestTimeout * 1000)) ms for \(displayName)"
            )
            return false
        }
        stateLock.lock()
        let finalResult = result
        stateLock.unlock()
        return finalResult
    }
    private func volumeAction(_ direction: BSVolumeControlResult) -> BSVolumeControlResult {
        var action: (Int) -> Int = { $0 }
        var complated: (Int) -> BSVolumeControlResult = { _ in .unavailable }
        switch direction {
        case .up:
            action = { min($0 +  Self.sonosVolumeStep, Self.sonosMaxVolume) }
            complated = { $0 == Self.sonosMaxVolume ? .unavailable : .up}
        case .down:
            action = { max($0 -  Self.sonosVolumeStep, 0) }
            complated = {$0 == 0 ? .mute : .down}
        default:
            return .notSupported
        }
        
        let bag = DisposeBag()
        var result = BSVolumeControlResult.unavailable
        let sync = DispatchGroup()
        sync.enter()
        SonosInteractor.singleVolume(self.group)
            .observeOn(self.queue)
            .subscribe {  event in
                defer {
                    sync.leave()
                }
                switch event {
                case .success(let val):
                    guard val < Self.sonosMaxVolume else {
                        return
                    }
                    sync.enter()
                    let newVal = action(val)
                    Observable<Group>.just(self.group)
                        .observeOn(self.queue)
                        .set(mute: false)
                        .andThen(SonosInteractor.change(volume: newVal,
                                                        for: self.group))
                        .subscribe { event in
                            if case .completed = event {
                                result = complated(newVal)
                            }
                            sync.leave()
                        }
                        .disposed(by: bag)
                default:
                    result = .unavailable
                }
            }
            .disposed(by: bag)
        sync.wait()
        DDLogDebug("Volume action result: \(result)")
        return result
    }
    
    private func secondsToTimeString(_ seconds: Int) -> String {
        let sec = abs(seconds)
        return String(format: "%@%02d:%02d:%02d", seconds < 0 ? "-" : "", sec / 3600, (sec % 3600) / 60, (sec % 3600) % 60)
    }
    
    private func seek(_ seek: Int, _ sync: DispatchGroup) -> Bool {
        
        guard UserDefaults.standard.bool(forKey: UserDefaultsKeys.SonosSeekOnLongTrack)
                || UserDefaults.standard.bool(forKey: UserDefaultsKeys.SonosSeekOnPodcast) else {
            return false
        }
        
        if let seekSubject = self.seekSubject, let val = try? seekSubject.value() {
            var newPos = Int(val.pos) + seek
            if newPos < 0 {
                if val.pos <= Self.offsetFromStartWhenWorkPrevious {
                    seekSubject.onError(Error.seek)
                    return false
                }
                newPos = 0
            }
            if newPos > val.duration {
                newPos = Int(val.duration)
            }

            seekSubject.onNext((UInt(newPos), val.duration))
            return true
        }
        
        sync.enter()
        var result = false
        let bag = DisposeBag()
        // getting track type
        SonosInteractor.singleTrack(self.group)
            .observeOn(self.queue)
            .subscribe(onSuccess: { track in
                guard let track = track,
                      (track.contentType == .podcast && UserDefaults.standard.bool(forKey: UserDefaultsKeys.SonosSeekOnPodcast))
                        || (track.contentType == .longMusicTrack && UserDefaults.standard.bool(forKey: UserDefaultsKeys.SonosSeekOnLongTrack)) else {
                    // We don't accumulate commands
                    result = false
                    sync.leave()
                    return
                }
                if let pos = track.progress?.time,
                   let duration = track.progress?.duration {
                    self.seekSubject = BehaviorSubject(value: (pos: pos, duration: duration))
                    self.seekBag = DisposeBag()
                    self.seekSubject?
                        .debounce(Self.seekDebounceTime, scheduler: self.queue)
                        .flatMap({ (pos, _)  -> Completable in
                            self.seekSubject = nil
                            self.needNoti = true
                            return SonosInteractor.seekTrack(time: self.secondsToTimeString(Int(pos)), for: self.group)
                        })
                        .subscribe()
                        .disposed(by: self.seekBag)
                    result = self.seek(seek, sync) // emmits new value
                }
                sync.leave()
            }, onError: { error in
                DDLogError("Error occurs: \(error)")
                sync.leave()
            })
            .disposed(by: bag)
            
        sync.wait()
        return result
    }

}
