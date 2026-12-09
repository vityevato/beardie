//
//  SonosRoomsController.swift
//  Beardie
//
//  Created by Roman Sokolov on 29.06.2021.
//  Copyright © 2021 GPL v3 http://www.gnu.org/licenses/gpl.html
//

import Cocoa
import CocoaLumberjackSwift
import Darwin
import RxSwift
import RxSonosLib

extension UserDefaultsKeys {
    static let SonosSupport = "SonosSupport" //Bool
    static let DisabledSonosRooms = "DisabledSonosRooms" // [String]
}

@objc(SonosRoom) protocol SonosRoom {
    @objc var displayName: String {get}
    @objc var enabled: Bool {get set}
}

final class SonosRoomsController: NSObject {

    // MARK: Constants

    static let groupObtainTimeout: TimeInterval = 10
    static let requestTimeout: TimeInterval = 2
    static let discoveryRetryInterval: TimeInterval = 10
    static let minimumRefreshInterval: TimeInterval = 2

    @objc static let SonosRoomsChanged = Notification.Name("SonosRoomsChanged")

    // MARK: Public
    @objc static let singleton = SonosRoomsController()

    @objc var tabs = [SonosTabAdapter]()
    @objc var rooms = [SonosRoom]()

    override init() {

        super.init()

        SonosSettings.shared.renewGroupsTimer = Self.groupObtainTimeout
        SonosSettings.shared.renewNetworkDevicesTimer = Self.discoveryRetryInterval
        SonosSettings.shared.requestTimeout = Self.requestTimeout

        if UserDefaults.standard.bool(forKey: UserDefaultsKeys.SonosSupport) {
            self.disabledRoomIds = Set(UserDefaults.standard.stringArray(forKey:UserDefaultsKeys.DisabledSonosRooms) ?? [])
            self.startMonitoringGroups()
            self.queue.asyncAfter(deadline: .now() + 0.5) {
                self.probeLocalNetworkPermission()
            }
        }
    }

    /// Sends one SSDP probe and restarts group monitoring when it is not
    /// running. Called when the app becomes active and when the Controllers
    /// preferences are opened, so a local-network permission granted after
    /// launch does not require an app restart.
    ///
    /// Repeated calls are throttled: opening Controllers, app activation and
    /// waking from sleep can arrive together and must not create several
    /// subscriptions or probes.
    @objc func refresh() {
        self.queue.async {
            guard !self.paused,
                  UserDefaults.standard.bool(forKey: UserDefaultsKeys.SonosSupport) else {
                return
            }
            let now = Date()
            if let lastRefresh = self.lastRefreshDate,
               now.timeIntervalSince(lastRefresh) < Self.minimumRefreshInterval {
                return
            }
            self.lastRefreshDate = now
            self.retryAttempt = 0
            if self.allGroupDisposable == nil {
                self.startMonitoringGroups()
            }
            self.probeLocalNetworkPermission()
        }
    }

    @objc func pause() {
        self.queue.sync {
            if self.paused == false {
                self.retryWorkItem?.cancel()
                self.retryWorkItem = nil
                self.allGroupDisposable?.dispose()
                self.allGroupDisposable = nil
                self.tabs = []
                self.rooms = []
                self.lastGroups = nil
                self.appliedDisabledRoomIdsRevision = nil
                self.lastProbeFailureCode = nil
                self.lastRefreshDate = nil
                self.paused = true
            }
        }
    }

    @objc func resume() {
        self.queue.sync {
            if self.paused {
                self.retryAttempt = 0
                self.lastGroups = nil
                self.appliedDisabledRoomIdsRevision = nil
                self.paused = false
                self.startMonitoringGroups()
                self.probeLocalNetworkPermission()
                self.lastRefreshDate = Date()
            }
        }
    }

    // MARK: File Private

    fileprivate func roomEnabled(_ room: Room) -> Bool {
        self.queue.sync {
            return !self.disabledRoomIds.contains(room.uuid)
        }
    }

    fileprivate func setRoom(_ room: Room, enabled: Bool) {
        self.queue.sync {
            var update = false
            if enabled {
                update = self.disabledRoomIds.remove(room.uuid) != nil
            }
            else {
                (update, _) = self.disabledRoomIds.insert(room.uuid)
            }
            if update {
                self.disabledRoomIdsRevision &+= 1
                UserDefaults.standard.set(Array(self.disabledRoomIds), forKey: UserDefaultsKeys.DisabledSonosRooms)
            }
        }
    }

    // MARK: Private
    private var allGroupDisposable: Disposable?
    private let queue = DispatchQueue(label: "SonosRoomsControllerQueue")
    private var paused = false
    private var retryWorkItem: DispatchWorkItem?
    private var retryAttempt = 0
    private var lastRefreshDate: Date?
    private var lastGroups: [Group]?
    private var disabledRoomIdsRevision: UInt = 0
    private var appliedDisabledRoomIdsRevision: UInt?
    private var lastProbeFailureCode: Int32?
    private var disabledRoomIds = Set<String>() {
        didSet {
            self.queue.async {
                self.startMonitoringGroups()
            }
        }
    }

    private func startMonitoringGroups() {

        self.allGroupDisposable?.dispose()
        self.allGroupDisposable = SonosInteractor.getAllGroups()
            .distinctUntilChanged()
            .subscribe(self.onGroups)

    }

    private func scheduleDiscoveryRetry() {
        self.queue.async {
            guard !self.paused,
                  UserDefaults.standard.bool(forKey: UserDefaultsKeys.SonosSupport),
                  self.retryWorkItem == nil else {
                return
            }
            let item = DispatchWorkItem { [weak self] in
                guard let self = self else {
                    return
                }
                self.retryWorkItem = nil
                guard !self.paused else {
                    return
                }
                self.retryAttempt += 1
                DDLogDebug("Sonos discovery retry \(self.retryAttempt)")
                self.startMonitoringGroups()
                self.probeLocalNetworkPermission()
            }
            self.retryWorkItem = item
            self.queue.asyncAfter(
                deadline: .now() + Self.discoveryRetryInterval,
                execute: item
            )
        }
    }

    /// Sends a single SSDP M-SEARCH. The RxSSDP scan performs the same
    /// operation, but an explicit probe makes the Local Network permission
    /// request happen at a predictable point and lets a granted permission be
    /// picked up by the next discovery retry.
    private func probeLocalNetworkPermission() {
        let socketFD = socket(AF_INET, SOCK_DGRAM, IPPROTO_UDP)
        guard socketFD >= 0 else {
            DDLogError("Sonos local network probe: socket failed")
            return
        }
        defer { close(socketFD) }

        var broadcast: Int32 = 1
        setsockopt(
            socketFD,
            SOL_SOCKET,
            SO_BROADCAST,
            &broadcast,
            socklen_t(MemoryLayout<Int32>.size)
        )

        var address = sockaddr_in()
        address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        address.sin_family = sa_family_t(AF_INET)
        address.sin_port = in_port_t(1900).bigEndian
        address.sin_addr.s_addr = inet_addr("239.255.255.250")

        let message = "M-SEARCH * HTTP/1.1\r\n"
            + "HOST: 239.255.255.250:1900\r\n"
            + "MAN: \"ssdp:discover\"\r\n"
            + "MX: 2\r\n"
            + "ST: urn:schemas-upnp-org:device:ZonePlayer:1\r\n"
            + "\r\n"
        let sent = message.withCString { pointer in
            withUnsafePointer(to: &address) { addressPointer in
                sendto(
                    socketFD,
                    pointer,
                    message.utf8.count,
                    0,
                    UnsafeRawPointer(addressPointer)
                        .bindMemory(to: sockaddr.self, capacity: 1),
                    socklen_t(MemoryLayout<sockaddr_in>.size)
                )
            }
        }
        if sent < 0 {
            let errorCode = errno
            if errorCode == EHOSTUNREACH || errorCode == ENETUNREACH {
                if self.lastProbeFailureCode != errorCode {
                    DDLogError(
                        "Sonos discovery has no route to the local network ("
                            + String(cString: strerror(errorCode))
                            + "). Check Local Network permission and VPN split tunneling for the Sonos subnet."
                    )
                }
                else {
                    DDLogVerbose(
                        "Sonos local network probe still has no route: "
                            + String(cString: strerror(errorCode))
                    )
                }
            }
            else if self.lastProbeFailureCode != errorCode {
                DDLogError(
                    "Sonos local network probe failed: "
                        + String(cString: strerror(errorCode))
                )
            }
            else {
                DDLogVerbose(
                    "Sonos local network probe still failed: "
                        + String(cString: strerror(errorCode))
                )
            }
            self.lastProbeFailureCode = errorCode
        }
        else {
            if self.lastProbeFailureCode != nil {
                DDLogInfo("Sonos local network probe recovered")
                self.lastProbeFailureCode = nil
            }
            DDLogDebug("Sonos local network probe sent")
        }
    }

    private lazy var onGroups: (Event<[Group]>) -> Void = { [weak self] event in
        guard let self = self else {
            return
        }
        DDLogVerbose("New Sonos Group event: \(event)")
        switch event {
        case .next(let groups):
            let groupsChanged = self.lastGroups != groups
            let disabledRoomsChanged =
                self.appliedDisabledRoomIdsRevision != self.disabledRoomIdsRevision

            if groupsChanged {
                self.lastGroups = groups
                self.rooms = groups.flatMap { group in
                    return ([group.master] + group.slaves) as [SonosRoom]
                }
            }

            // Room toggles keep the same group list but change the enabled
            // subset, so rebuild the adapters in that case as well.
            if groupsChanged || disabledRoomsChanged {
                self.tabs = groups
                    .filter({ ([$0.master] + $0.slaves).reduce(false) { $0 || !self.disabledRoomIds.contains($1.uuid) } })
                    .map { SonosTabAdapter($0) }
                self.appliedDisabledRoomIdsRevision = self.disabledRoomIdsRevision
            }

            if groupsChanged {
                DDLogInfo(
                    "Sonos discovered groups=\(groups.count) rooms=\(self.rooms.count) "
                        + "tabs=\(self.tabs.count) ["
                        + self.rooms.map { $0.displayName }.joined(separator: " | ") + "]"
                )
            }

            if groups.isEmpty {
                self.scheduleDiscoveryRetry()
            }
            else {
                self.retryWorkItem?.cancel()
                self.retryWorkItem = nil
                self.retryAttempt = 0
            }

            if groupsChanged {
                self.postRoomsChanged()
            }
        case .error(let err):
            DDLogError("Error obtaing group: \(err)")
            fallthrough
        default:
            let hadGroups = !(self.lastGroups?.isEmpty ?? true)
            self.lastGroups = []
            self.appliedDisabledRoomIdsRevision = self.disabledRoomIdsRevision
            self.tabs = []
            self.rooms = []
            self.scheduleDiscoveryRetry()
            if hadGroups {
                self.postRoomsChanged()
            }
        }
    }

    private func postRoomsChanged() {
        DispatchQueue.main.async {
            NotificationCenter.default.post(name: Self.SonosRoomsChanged, object: nil)
        }
    }
}

// MARK: - SonosRoom extension for Room -

extension Room: SonosRoom {

    var displayName: String {
        "\(self.name)"
    }

    var enabled: Bool {
        get {
            SonosRoomsController.singleton.roomEnabled(self)
        }
        set {
            SonosRoomsController.singleton.setRoom(self, enabled: newValue)
        }
    }


}
