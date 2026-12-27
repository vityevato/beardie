//
//  MediaRemoteStreamRunner.swift
//  BeardedSpiceControllers
//
//  Copyright © 2026 GPL v3 http://www.gnu.org/licenses/gpl.html
//

import CocoaLumberjackSwift
import Foundation

/// Thread-safe accumulator for a process pipe, drained while the process
/// runs so a chatty child cannot fill the OS pipe buffer and block.
private final class StreamPipeReadBuffer {
    private let lock = NSLock()
    private var data = Data()

    func store(_ value: Data) {
        lock.lock()
        data = value
        lock.unlock()
    }

    var value: Data {
        lock.lock()
        defer { lock.unlock() }
        return data
    }
}

/// Runs the vendored MediaRemote adapter `stream` command as a long-lived
/// process and delivers its stdout line by line.
///
/// The stream is a SEPARATE process slot from the one-shot
/// `MediaRemoteAdapterRunner`: it must never occupy the serial launch queue
/// that guarantees non-overlap of one-shot runs (reset/clients/transaction).
/// The stream only reads MediaRemote notifications; targeted transactions
/// run concurrently with it by design (verified in the 2026-12-26 spike).
///
/// The helper framework is loaded only by the Perl process; Beardie and the
/// XPC service never link against MediaRemote.
final class MediaRemoteStreamRunner: MediaRemoteStreamRunning {

    private let scriptURL: URL
    private let frameworkURL: URL

    private let stateLock = NSLock()
    private var process: Process?

    /// Stdout line buffering, guarded by `bufferLock`. The readability
    /// handler appends available data and splits complete lines; the adapter
    /// prints one JSON object per line and flushes after every line.
    private let bufferLock = NSLock()
    private var lineBuffer = Data()

    init?() {
        guard
            let scriptURL = Bundle.main.url(forResource: "mediaremote-adapter", withExtension: "pl"),
            let frameworksURL = Bundle.main.privateFrameworksURL
        else {
            return nil
        }

        let frameworkURL = frameworksURL.appendingPathComponent("MediaRemoteAdapter.framework")
        guard FileManager.default.fileExists(atPath: frameworkURL.path) else {
            return nil
        }

        self.scriptURL = scriptURL
        self.frameworkURL = frameworkURL
    }

    var isRunning: Bool {
        stateLock.lock()
        defer { stateLock.unlock() }
        return process?.isRunning ?? false
    }

    func start(
        lineHandler: @escaping (Data) -> Void,
        terminationHandler: @escaping (MediaRemoteStreamTermination) -> Void
    ) {
        // Never run two streams: stop any previous process first.
        stop()

        bufferLock.lock()
        lineBuffer = Data()
        bufferLock.unlock()

        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/perl")
        process.arguments = [
            scriptURL.path,
            frameworkURL.path,
            "stream",
            "--no-diff",
            "--no-artwork",
            "--debounce=200"
        ]

        let outputPipe = Pipe()
        let errorPipe = Pipe()
        process.standardOutput = outputPipe
        process.standardError = errorPipe

        let outputReader = outputPipe.fileHandleForReading
        let errorBuffer = StreamPipeReadBuffer()

        // Drain stderr concurrently so the child cannot block on a full pipe.
        DispatchQueue.global(qos: .utility).async {
            let data = errorPipe.fileHandleForReading.readDataToEndOfFile()
            errorBuffer.store(data)
        }

        // The termination handler waits on this semaphore so buffered lines
        // are delivered before the controller sees the process exit.
        let readerDone = DispatchSemaphore(value: 0)

        // Deliver complete stdout lines as they arrive.
        outputReader.readabilityHandler = { [weak self] handle in
            let data = handle.availableData
            if data.isEmpty {
                // EOF: flush any trailing partial line, then stop reading.
                handle.readabilityHandler = nil
                self?.flushRemainingLine(lineHandler: lineHandler)
                readerDone.signal()
                return
            }

            var lines: [Data] = []
            if let self {
                self.bufferLock.lock()
                self.lineBuffer.append(data)
                while let index = self.lineBuffer.firstIndex(of: 0x0A) {
                    let line = self.lineBuffer.subdata(in: self.lineBuffer.startIndex..<index)
                    self.lineBuffer.removeSubrange(self.lineBuffer.startIndex...index)
                    if !line.isEmpty {
                        lines.append(line)
                    }
                }
                self.bufferLock.unlock()
            }

            for line in lines {
                lineHandler(line)
            }
        }

        process.terminationHandler = { [weak self] terminated in
            // Give the readability handler a short window to deliver the last
            // lines and reach EOF before reporting the termination.
            _ = readerDone.wait(timeout: .now() + 1)
            let errorMessage = String(
                data: errorBuffer.value,
                encoding: .utf8
            )?
                .trimmingCharacters(in: .whitespacesAndNewlines)
            self?.stateLock.lock()
            if self?.process === terminated {
                self?.process = nil
            }
            self?.stateLock.unlock()
            terminationHandler(
                MediaRemoteStreamTermination(
                    status: terminated.terminationStatus,
                    errorMessage: errorMessage?.isEmpty == false ? errorMessage : nil
                )
            )
        }

        do {
            try process.run()
        } catch {
            outputReader.readabilityHandler = nil
            outputPipe.fileHandleForWriting.closeFile()
            errorPipe.fileHandleForWriting.closeFile()
            DDLogError("MediaRemote stream launch failed: \(error.localizedDescription)")
            terminationHandler(
                MediaRemoteStreamTermination(
                    status: -1,
                    errorMessage: error.localizedDescription
                )
            )
            return
        }

        // The child owns its copies of the write ends now. Closing the parent
        // copies lets the reader see EOF when the child exits.
        outputPipe.fileHandleForWriting.closeFile()
        errorPipe.fileHandleForWriting.closeFile()

        stateLock.lock()
        self.process = process
        stateLock.unlock()

        DDLogDebug("MediaRemote stream started pid=\(process.processIdentifier)")
    }

    func stop() {
        stateLock.lock()
        let running = process
        process = nil
        stateLock.unlock()

        guard let running, running.isRunning else {
            return
        }

        // SIGTERM stops the adapter run loop cleanly (verified in the spike).
        running.terminate()
        DispatchQueue.global(qos: .utility).async {
            for _ in 0..<20 {
                if !running.isRunning {
                    return
                }
                usleep(100_000)
            }
            if running.isRunning {
                DDLogError("MediaRemote stream ignored SIGTERM; sending SIGKILL")
                kill(running.processIdentifier, SIGKILL)
            }
        }
    }

    /// Flushes a trailing partial line at EOF (the adapter always terminates
    /// lines with a newline, so this is a safety net).
    private func flushRemainingLine(lineHandler: @escaping (Data) -> Void) {
        bufferLock.lock()
        let remainder = lineBuffer
        lineBuffer = Data()
        bufferLock.unlock()
        if !remainder.isEmpty {
            lineHandler(remainder)
        }
    }
}
