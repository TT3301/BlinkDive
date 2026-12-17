import Foundation
#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif

public struct DeviceReceipt: Codable, Sendable, Equatable {
    public let count: Int
    public let label: String
    public let value: String
    public let returned: Bool
    public let fault: String?
    /// Bounded visible-control context captured after a stop. It is not part of
    /// execution proof and is only used to help the owner review a correction.
    public let scene: PhoneScene?
    /// Completed-step durations in milliseconds. Diagnostic benchmark data,
    /// not execution proof; omitted by older runners.
    public let stepMilliseconds: [Int]?
    public init(count: Int, label: String, value: String, returned: Bool, fault: String? = nil,
                scene: PhoneScene? = nil, stepMilliseconds: [Int]? = nil) {
        self.count = count
        self.label = label
        self.value = value
        self.returned = returned
        self.fault = fault
        self.scene = scene
        self.stepMilliseconds = stepMilliseconds
    }
    public func verifies(_ plan: PhonePlan) -> Bool {
        guard fault == nil, plan.steps.count == count, plan.alternatives(plan.expected).contains(label),
              value.count <= 180, value.rangeOfCharacter(from: .controlCharacters) == nil else { return false }
        if plan.steps[0].value == "com.apple.Preferences", plan.alternatives(plan.expected).contains("Serial Number") {
            return value.range(of: #"^[A-Za-z0-9]{8,16}$"#, options: .regularExpression) != nil
        }
        if plan.steps[0].value == "com.apple.Preferences", plan.alternatives(plan.expected).contains("Model Name") {
            return !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
        if plan == .verification || (plan.steps[0].value == "com.apple.Preferences" &&
            plan.alternatives(plan.expected).contains("iOS Version")) {
            return value.range(of: #"[0-9]+\.[0-9]+"#, options: .regularExpression) != nil
        }
        return true
    }
}

/// Each endpoint knows both random challenges through the XCTest launch environment.
/// Only the owner knows the plan. No command text or device credentials in launch arguments.
public struct DeviceTicket: Sendable {
    public let port: UInt16
    fileprivate let client: String, server: String
    public var text: String { "\(port)|\(client)|\(server)" }
    public init(port: UInt16) {
        self.port = port
        client = UUID().uuidString
        server = UUID().uuidString
    }
    public init?(_ text: String) {
        let parts = text.components(separatedBy: "|")
        guard parts.count == 3, let port = UInt16(parts[0]), port > 1024,
              let c = UUID(uuidString: parts[1]), let s = UUID(uuidString: parts[2]), c != s else { return nil }
        self.port = port
        client = c.uuidString
        server = s.uuidString
    }
}

public struct DeviceOrder: Codable, Sendable {
    public let plan: PhonePlan
    public let owner: String
    public let live: LiveNavigation?
    fileprivate let id: UUID
    fileprivate let challenge: String
    fileprivate var valid: Bool { live == nil || live?.plan == plan }
}

private final class LocalStream {
    let fd: Int32
    let interrupted: () -> Bool
    init(accepted: Int32? = nil, interrupted: @escaping () -> Bool) throws {
        #if canImport(Darwin)
        let descriptor = accepted ?? socket(AF_INET, SOCK_STREAM, 0)
        #else
        let descriptor = accepted ?? socket(AF_INET, Int32(SOCK_STREAM.rawValue), 0)
        #endif
        guard descriptor >= 0 else { throw PhoneIssue.disconnected }
        fd = descriptor
        self.interrupted = interrupted
        #if canImport(Darwin)
        var yes: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &yes, socklen_t(MemoryLayout<Int32>.size))
        #endif
        var timeout = timeval(tv_sec: 3, tv_usec: 0)
        setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
    }
    deinit { close(fd) }
    func address(_ port: UInt16, listenHere: Bool) throws -> UInt16 {
        var addr = sockaddr_in()
        #if canImport(Darwin)
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        #endif
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = port.bigEndian
        addr.sin_addr = in_addr(s_addr: inet_addr("127.0.0.1"))
        var n = socklen_t(MemoryLayout<sockaddr_in>.size)
        try withUnsafeMutablePointer(to: &addr) { raw in
            try raw.withMemoryRebound(to: sockaddr.self, capacity: 1) { ptr in
                if listenHere {
                    guard bind(fd, ptr, n) == 0, listen(fd, 1) == 0, getsockname(fd, ptr, &n) == 0 else {
                        throw PhoneIssue.busy
                    }
                } else if connect(fd, ptr, n) != 0 { throw PhoneIssue.disconnected }
            }
        }
        return UInt16(bigEndian: addr.sin_port)
    }

    func readable(until deadline: TimeInterval) throws {
        while ProcessInfo.processInfo.systemUptime < deadline {
            if interrupted() { throw CancellationError() }
            var item = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
            let result = poll(&item, 1, 100)
            if result > 0 { return }
            if result < 0 && errno != EINTR { throw PhoneIssue.disconnected }
        }
        throw PhoneIssue.timeout
    }
    func put<T: Encodable>(_ value: T) throws {
        let data = try JSONEncoder().encode(value)
        guard data.count < 32768, !interrupted() else { throw PhoneIssue.rejected }
        var n = UInt32(data.count).bigEndian
        let frame = Data(bytes: &n, count: 4) + data
        try frame.withUnsafeBytes { raw in
            var offset = 0
            while offset < raw.count {
                #if canImport(Darwin)
                let flags: Int32 = 0
                #else
                let flags = Int32(MSG_NOSIGNAL)
                #endif
                let sent = send(fd, raw.baseAddress!.advanced(by: offset), raw.count - offset, flags)
                guard sent > 0 else { throw PhoneIssue.disconnected }
                offset += sent
            }
        }
    }
    func get<T: Decodable>(_ type: T.Type, until deadline: TimeInterval) throws -> T {
        func bytes(_ length: Int) throws -> Data {
            guard (1...32768).contains(length) else { throw PhoneIssue.rejected }
            var data = Data(count: length)
            try data.withUnsafeMutableBytes { raw in
                var offset = 0
                while offset < length {
                    try readable(until: deadline)
                    let n = recv(fd, raw.baseAddress!.advanced(by: offset), length - offset, 0)
                    guard n > 0 else { throw PhoneIssue.disconnected }
                    offset += n
                }
            }
            return data
        }
        let size = try bytes(4).reduce(0) { $0 * 256 + Int($1) }
        return try JSONDecoder().decode(type, from: bytes(size))
    }
}

private struct RunnerEvent: Codable {
    let order: UUID
    let index: Int
    var receipt: DeviceReceipt? = nil
}

/// Manual orders are one-shot. A live session can reuse its authenticated
/// peer only for another whitelisted navigation order from the same owner.
/// Each command has an independent ID, monotonic step checks and a receipt.
public final class DeviceListener: @unchecked Sendable {
    private let socket: LocalStream
    public let ticket: DeviceTicket
    public init(ticket: DeviceTicket? = nil, interrupted: @escaping @Sendable () -> Bool) throws {
        socket = try LocalStream(interrupted: interrupted)
        let port = try socket.address(ticket?.port ?? 0, listenHere: true)
        self.ticket = ticket ?? DeviceTicket(port: port)
    }
    private let serial = NSLock()
    private var parked: (LocalStream, String)?
    private var consumed = false

    public func receive(plan: PhonePlan, owner: String, live: LiveNavigation? = nil, progress: (Int) -> Void) throws -> DeviceReceipt {
        guard serial.try() else { throw PhoneIssue.busy }
        defer { serial.unlock() }
        let order = DeviceOrder(plan: plan, owner: owner, live: live, id: UUID(), challenge: ticket.server)
        guard order.valid else { throw PhoneIssue.rejected }
        let deadline = ProcessInfo.processInfo.systemUptime + 95
        let peer: LocalStream
        if let (prior, app) = parked {
            guard live != nil, app == owner else { throw PhoneIssue.rejected }
            peer = prior
            parked = nil
        } else {
            guard !consumed else { throw PhoneIssue.rejected }
            consumed = true
            try socket.readable(until: deadline)
            peer = try LocalStream(accepted: accept(socket.fd, nil, nil), interrupted: socket.interrupted)
            guard try peer.get(String.self, until: ProcessInfo.processInfo.systemUptime + 4) == ticket.client
            else { throw PhoneIssue.untrusted }
        }
        try peer.put(order)
        var next = 0
        while true {
            let event = try peer.get(RunnerEvent.self, until: deadline)
            guard event.order == order.id else { throw PhoneIssue.untrusted }
            if let receipt = event.receipt {
                guard event.index == next, receipt.count <= next,
                      receipt.fault != nil || (next == plan.steps.count && receipt.verifies(plan))
                else { throw PhoneIssue.rejected }
                if live != nil && receipt.fault == nil { parked = (peer, owner) }
                return receipt
            }
            guard event.index == next, next < plan.steps.count else { throw PhoneIssue.rejected }
            progress(next)
            try peer.put(next)
            next += 1
        }
    }
}

public final class RunnerChannel {
    private let socket: LocalStream
    public private(set) var order: DeviceOrder
    private var finished = false
    private var next = 0
    public init(ticket: DeviceTicket) throws {
        socket = try LocalStream(interrupted: { false })
        _ = try socket.address(ticket.port, listenHere: false)
        try socket.put(ticket.client)
        order = try socket.get(DeviceOrder.self, until: ProcessInfo.processInfo.systemUptime + 6)
        guard order.valid, order.challenge == ticket.server else { throw PhoneIssue.untrusted }
    }
    public func authorize(_ index: Int) throws {
        guard !finished, index == next, index < order.plan.steps.count else { throw PhoneIssue.rejected }
        try socket.put(RunnerEvent(order: order.id, index: index))
        guard try socket.get(Int.self, until: ProcessInfo.processInfo.systemUptime + 5) == index
        else { throw PhoneIssue.rejected }
        next += 1
    }
    public func finish(_ receipt: DeviceReceipt) throws {
        guard !finished else { throw PhoneIssue.rejected }
        try socket.put(RunnerEvent(order: order.id, index: next, receipt: receipt))
        finished = true
    }
    public func nextLiveOrder() throws {
        guard finished, order.live != nil else { throw PhoneIssue.rejected }
        let following = try socket.get(DeviceOrder.self, until: ProcessInfo.processInfo.systemUptime + 48)
        guard following.id != order.id, following.live != nil, following.valid,
              following.owner == order.owner, following.challenge == order.challenge else { throw PhoneIssue.untrusted }
        order = following
        finished = false
        next = 0
    }
}
