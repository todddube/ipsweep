//
//  TCPProber.swift
//  IPSweepCore · IPSweep
//
//  Non-blocking TCP connect scanner used for port scans and liveness checks.
//

import Darwin
import Foundation

/// A host and TCP port pair.
public struct Endpoint: Hashable, Sendable {
    public let host: IPv4
    public let port: UInt16

    public init(host: IPv4, port: UInt16) {
        self.host = host
        self.port = port
    }
}

/// The outcome of one TCP connection attempt.
public enum PortState: String, Sendable, Codable {
    /// The handshake completed.
    case open
    /// The host answered with a reset, so it is up but nothing listens there.
    case closed
    /// No answer before the timeout, or the network reported the host unreachable.
    case filtered
}

/// Runs many concurrent TCP connects with `poll()`, using a full handshake
/// (no raw sockets), so it works unprivileged and inside the app.
public enum TCPProber {
    /// Attempts a connection to each endpoint.
    ///
    /// - Parameters:
    ///   - targets: Endpoints to try.
    ///   - timeout: Per-batch connect timeout.
    ///   - concurrency: Sockets in flight at once; capped below the open-file limit.
    ///   - token: Checked between batches and poll rounds; unfinished endpoints are dropped.
    ///   - progress: Called with the number of completed endpoints after each batch.
    public static func probe(_ targets: [Endpoint], timeout: TimeInterval = 1.0,
                             concurrency: Int = 256,
                             token: CancellationToken = CancellationToken(),
                             progress: ((Int) -> Void)? = nil) -> [Endpoint: PortState] {
        let width = max(1, min(concurrency, ResourceLimits.fileDescriptorLimit - 64))
        var results: [Endpoint: PortState] = [:]
        var start = 0
        while start < targets.count, !token.isCancelled {
            let batch = targets[start..<min(start + width, targets.count)]
            results.merge(probeBatch(batch, timeout: timeout, token: token)) { $1 }
            start += batch.count
            progress?(start)
        }
        return results
    }

    private static func probeBatch(_ batch: ArraySlice<Endpoint>, timeout: TimeInterval,
                                   token: CancellationToken) -> [Endpoint: PortState] {
        var results: [Endpoint: PortState] = [:]
        var pending: [(fd: Int32, endpoint: Endpoint)] = []
        defer { pending.forEach { close($0.fd) } }

        for endpoint in batch {
            let fd = socket(AF_INET, SOCK_STREAM, IPPROTO_TCP)
            guard fd >= 0 else {
                results[endpoint] = .filtered
                continue
            }
            fd.setNonBlocking()
            fd.setOption(SOL_SOCKET, SO_NOSIGPIPE, 1)
            var sa = endpoint.host.socketAddress(port: endpoint.port)
            let rc = withUnsafePointer(to: &sa) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                    connect(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
                }
            }
            let code = errno
            if rc == 0 {
                results[endpoint] = .open
                close(fd)
            } else if code == EINPROGRESS {
                pending.append((fd, endpoint))
            } else {
                results[endpoint] = code == ECONNREFUSED ? .closed : .filtered
                close(fd)
            }
        }

        let deadline = Date().addingTimeInterval(timeout)
        while !pending.isEmpty, !token.isCancelled {
            let remaining = deadline.timeIntervalSinceNow
            guard remaining > 0 else { break }
            var pollSet = pending.map { pollfd(fd: $0.fd, events: Int16(POLLOUT), revents: 0) }
            let ready = poll(&pollSet, nfds_t(pollSet.count), Int32(max(1, min(remaining, 0.1) * 1000)))
            guard ready > 0 else { continue }

            var stillPending: [(fd: Int32, endpoint: Endpoint)] = []
            for (entry, polled) in zip(pending, pollSet) {
                guard polled.revents != 0 else {
                    stillPending.append(entry)
                    continue
                }
                var error: Int32 = 0
                var length = socklen_t(MemoryLayout<Int32>.size)
                getsockopt(entry.fd, SOL_SOCKET, SO_ERROR, &error, &length)
                results[entry.endpoint] = switch error {
                case 0: .open
                case ECONNREFUSED: .closed
                default: .filtered
                }
                close(entry.fd)
            }
            pending = stillPending
        }
        for entry in pending { results[entry.endpoint] = .filtered }
        return results
    }
}
