//
//  AppDelegateQueueTests.swift
//  BeardieTests
//
//  Copyright © 2026 GPL v3 http://www.gnu.org/licenses/gpl.html
//

import AppKit
import XCTest

@testable import Beardie

final class AppDelegateQueueTests: XCTestCase {

    /// Sleep/wake/session notifications arrive on the main queue. They must
    /// enqueue work on the serial working queue without waiting for it; the
    /// working queue synchronously calls activation helpers that need the main
    /// queue, so a synchronous handoff from main deadlocks.
    func testSystemNotificationHandlersDoNotWaitForWorkingQueue() {
        let delegate = AppDelegate()
        let workingStarted = expectation(description: "working queue block started")
        let releaseWorking = DispatchSemaphore(value: 0)
        delegate.workingQueue.async {
            workingStarted.fulfill()
            _ = releaseWorking.wait(timeout: .now() + 5)
        }
        wait(for: [workingStarted], timeout: 1)

        let note = Notification(name: Notification.Name("AppDelegateQueueTest"))
        let handlers: [(String, (AppDelegate) -> Void)] = [
            ("sleep", { $0.receiveSleepNote(note) }),
            ("wake", { $0.receiveWakeNote(note) }),
            ("session resign", { $0.switchUserHandler(note) }),
            ("session active", { $0.activeUserHandler(note) })
        ]

        for (name, handler) in handlers {
            let returned = expectation(description: "\(name) handler returned")
            DispatchQueue.global().async {
                handler(delegate)
                returned.fulfill()
            }
            wait(for: [returned], timeout: 1)
        }

        releaseWorking.signal()

        // Drain the queued notification work after the blocked block finishes.
        let drained = expectation(description: "working queue drained")
        delegate.workingQueue.async {
            drained.fulfill()
        }
        wait(for: [drained], timeout: 1)
    }

    /// The working queue must not require the main queue while it handles a
    /// registry change. When the main queue is busy, the handler still finishes
    /// its working-queue work and schedules the status-menu update later.
    func testControllerRegistryChangeDoesNotWaitForMainQueue() {
        let delegate = AppDelegate()
        delegate.statusMenu = NSMenu()

        let stateLock = NSLock()
        var handlerReturned = false
        let changed = expectation(description: "registry change handled")
        DispatchQueue.global().async {
            delegate.controllerRegistryDidChange(
                Notification(name: ControllerRegistry.didChangeNotification)
            )
            stateLock.lock()
            handlerReturned = true
            stateLock.unlock()
            changed.fulfill()
        }

        // Deliberately keep the main queue blocked while the working queue
        // handles the notification.
        Thread.sleep(forTimeInterval: 0.4)

        stateLock.lock()
        let returnedWhileMainBlocked = handlerReturned
        stateLock.unlock()
        XCTAssertTrue(
            returnedWhileMainBlocked,
            "controllerRegistryDidChange waited synchronously for the main queue"
        )

        wait(for: [changed], timeout: 2)

        // Let any main-queue status updates finish before the test ends.
        let mainDrained = expectation(description: "main queue drained")
        DispatchQueue.main.async {
            mainDrained.fulfill()
        }
        wait(for: [mainDrained], timeout: 1)
    }
}
