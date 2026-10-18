//
//  Blocking.swift
//  IPSweepCore · IPSweep
//
//  Bridges blocking BSD-socket work onto GCD so it never stalls the Swift concurrency pool.
//

import Darwin
import Foundation
import os

/// A thread-safe flag that blocking loops poll to honour Swift task cancellation.
public final class CancellationToken: Sendable {
    private let state = OSAllocatedUnfairLock(initialState: false)

    public init() {}

    public var isCancelled: Bool { state.withLock { $0 } }

    public func cancel() { state.withLock { $0 = true } }
}

/// Runs blocking socket and resolver calls off the Swift cooperative thread pool.
enum Blocking {
    private static let queue = DispatchQueue(label: "IPSweep.blocking", qos: .userInitiated,
                                             attributes: .concurrent)

    /// Runs `work` on a GCD worker thread and cancels its token when the calling task is cancelled.
    ///
    /// Socket sweeps sit in `poll()` for seconds at a time; running them on the cooperative
    /// pool would starve other tasks, so they get a dedicated GCD thread instead.
    static func run<T: Sendable>(_ work: @escaping @Sendable (CancellationToken) -> T) async -> T {
        let token = CancellationToken()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                queue.async { continuation.resume(returning: work(token)) }
            }
        } onCancel: {
            token.cancel()
        }
    }
}

/// Process-wide resource tweaks needed before running wide socket sweeps.
public enum ResourceLimits {
    /// Raises the soft open-file limit (256 by default on macOS) so port scans can keep
    /// a few hundred sockets in flight. Failure is harmless: the prober just runs narrower.
    public static func raiseFileDescriptorLimit(to target: rlim_t = 4096) {
        var limit = rlimit()
        guard getrlimit(RLIMIT_NOFILE, &limit) == 0, limit.rlim_cur < target else { return }
        limit.rlim_cur = min(target, limit.rlim_max)
        setrlimit(RLIMIT_NOFILE, &limit)
    }

    /// Current soft open-file limit.
    static var fileDescriptorLimit: Int {
        var limit = rlimit()
        guard getrlimit(RLIMIT_NOFILE, &limit) == 0 else { return 256 }
        return Int(min(limit.rlim_cur, rlim_t(Int32.max)))
    }
}

// MARK: - Socket helpers

extension String {
    /// Decodes a NUL-terminated C buffer filled in by a libc call.
    init(nulTerminated buffer: [CChar]) {
        self.init(decoding: buffer.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)
    }
}

/// A socket syscall failure, carrying the `errno` it reported.
enum SocketError: Error, CustomStringConvertible {
    case create(Int32)
    case option(String, Int32)

    var description: String {
        switch self {
        case .create(let code): "socket() failed: \(String(cString: strerror(code)))"
        case .option(let name, let code): "\(name) failed: \(String(cString: strerror(code)))"
        }
    }
}

extension Int32 {
    /// Puts the descriptor into non-blocking mode; returns false on failure.
    @discardableResult
    func setNonBlocking() -> Bool {
        let flags = fcntl(self, F_GETFL, 0)
        return flags >= 0 && fcntl(self, F_SETFL, flags | O_NONBLOCK) == 0
    }

    /// Sets an integer socket option; returns false on failure.
    @discardableResult
    func setOption(_ level: Int32, _ name: Int32, _ value: Int32) -> Bool {
        var v = value
        return setsockopt(self, level, name, &v, socklen_t(MemoryLayout<Int32>.size)) == 0
    }
}

/// Calls `sendto` with an IPv4 destination; returns the raw result.
func sendDatagram(_ fd: Int32, _ bytes: [UInt8], to host: IPv4, port: UInt16) -> Int {
    var sa = host.socketAddress(port: port)
    return bytes.withUnsafeBytes { buffer in
        withUnsafePointer(to: &sa) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                sendto(fd, buffer.baseAddress, buffer.count, 0, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
    }
}

/// Reads one datagram without blocking; returns the payload and sender, or nil when none is queued.
func receiveDatagram(_ fd: Int32, into buffer: inout [UInt8]) -> (bytes: ArraySlice<UInt8>, from: IPv4)? {
    var from = sockaddr_in()
    var fromLength = socklen_t(MemoryLayout<sockaddr_in>.size)
    let count = buffer.withUnsafeMutableBytes { raw in
        withUnsafeMutablePointer(to: &from) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                recvfrom(fd, raw.baseAddress, raw.count, 0, $0, &fromLength)
            }
        }
    }
    guard count > 0 else { return nil }
    return (buffer[0..<count], IPv4(inAddr: from.sin_addr))
}

/// Waits up to one `maxSlice` (bounded by `deadline`) for `fd` to become readable.
///
/// Returns false on a quiet slice, so callers loop until their deadline and can check
/// cancellation in between. A pending socket error (ICMP unreachable on UDP) also
/// reports readable, so the caller's `recvfrom` clears it instead of spinning.
func waitReadable(_ fd: Int32, until deadline: Date, maxSlice: TimeInterval = 0.05) -> Bool {
    let remaining = deadline.timeIntervalSinceNow
    guard remaining > 0 else { return false }
    var pfd = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
    let ms = Int32(max(1, min(remaining, maxSlice) * 1000))
    return poll(&pfd, 1, ms) > 0 && pfd.revents & Int16(POLLIN | POLLERR) != 0
}
