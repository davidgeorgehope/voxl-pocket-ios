import Foundation
import Network
import UIKit

/// A voxl server found on a local subnet.
struct NearbyServer: Equatable {
    let ip: String
    var label: String?      // hostname, if reverse lookup gives one
    var url: String { "ws://\(ip):6901/ws" }
}

/// Finds voxl servers without any password: TCP connect to 6901, then an HTTP GET /
/// that must look like voxl (its 401 says Basic realm="voxl").
/// Scans the Personal Hotspot subnet (bridge*/ap* with 172.20.10.x, clients .1-.14)
/// and the Wi-Fi /24 the device is on.
private final class Counter {
    private var n = 0
    private let lock = NSLock()
    func take() -> Int { lock.lock(); defer { lock.unlock() }; let v = n; n += 1; return v }
}

final class NearbyDiscovery {
    static let shared = NearbyDiscovery()
    static let changed = Notification.Name("VoxlNearbyChanged")
    private(set) var servers: [NearbyServer] = []
    private(set) var scanning = false
    private var generation = 0
    private let monitor = NWPathMonitor()
    private var started = false

    func start() {
        guard !started else { return }
        started = true
        monitor.pathUpdateHandler = { [weak self] _ in
            DispatchQueue.main.async { self?.scan() }
        }
        monitor.start(queue: DispatchQueue(label: "voxl.nearby.path"))
        NotificationCenter.default.addObserver(forName: UIApplication.willEnterForegroundNotification, object: nil, queue: .main) { [weak self] _ in
            self?.scan()
        }
    }

    struct Iface { let name: String; let ip: String }

    static func ipv4Interfaces() -> [Iface] {
        var out: [Iface] = []
        var list: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&list) == 0 else { return out }
        defer { freeifaddrs(list) }
        var p = list
        while let cur = p {
            let ifa = cur.pointee
            p = ifa.ifa_next
            guard let sa = ifa.ifa_addr, sa.pointee.sa_family == UInt8(AF_INET),
                  (ifa.ifa_flags & UInt32(IFF_UP)) != 0 else { continue }
            var h = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            guard getnameinfo(sa, socklen_t(sa.pointee.sa_len), &h, socklen_t(h.count), nil, 0, NI_NUMERICHOST) == 0 else { continue }
            out.append(Iface(name: String(cString: ifa.ifa_name), ip: String(cString: h)))
        }
        return out
    }

    /// Addresses to probe. Hotspot clients are 172.20.10.2-.14, but .1 is included too so a
    /// tethered computer acting as the gateway is still found; our own addresses are skipped.
    static func targets() -> [String] {
        var ifs = ipv4Interfaces()
        var extra: [String] = []
        // Simulator check: VOXL_SCAN_SUBNET=192.168.87 also scans that /24.
        if let s = ProcessInfo.processInfo.environment["VOXL_SCAN_SUBNET"], s.split(separator: ".").count == 3 {
            extra.append(s)
        }
        var own = Set(ifs.map(\.ip))
        // Simulator check: the fake server runs on the Mac itself, which shares the simulator's IP.
        if ProcessInfo.processInfo.environment["VOXL_SCAN_SELF"] == "1" { own.removeAll() }
        var result: [String] = []
        func add(_ ip: String) { if !own.contains(ip) && !result.contains(ip) { result.append(ip) } }
        for i in ifs where (i.name.hasPrefix("bridge") || i.name.hasPrefix("ap")) && i.ip.hasPrefix("172.20.10.") {
            for n in 1...14 { add("172.20.10.\(n)") }
        }
        var prefixes = extra
        for i in ifs where i.name == "en0" && !i.ip.hasPrefix("169.254.") {
            prefixes.append(i.ip.split(separator: ".").dropLast().joined(separator: "."))
        }
        for pre in prefixes {
            for n in 1...254 { add("\(pre).\(n)") }
        }
        ifs.removeAll()
        return result
    }

    func scan() {
        if scanning { return }   // a scan is running; its results are current
        generation += 1
        let gen = generation
        scanning = true
        let targets = Self.targets()
        Diagnostics.note("nearby_targets", "\(targets.count) on \(Self.ipv4Interfaces().map { "\($0.name)=\($0.ip)" }.joined(separator: ","))")
        let group = DispatchGroup()
        let lock = NSLock()
        var found: [NearbyServer] = []
        // Fixed pool of worker threads pulling from a shared list: no thread explosion,
        // and at most 32 sockets open at once.
        let workers = 32
        let next = Counter()
        for _ in 0..<workers {
            group.enter()
            DispatchQueue.global(qos: .utility).async {
                while true {
                    let i = next.take()
                    guard i < targets.count else { break }
                    let ip = targets[i]
                    if Self.probeSync(ip, timeoutMs: 800) {
                        var srv = NearbyServer(ip: ip)
                        srv.label = Self.reverseName(ip)
                        lock.lock(); found.append(srv); lock.unlock()
                    }
                }
                group.leave()
            }
        }
        group.notify(queue: .main) { [weak self] in
            guard let self, gen == self.generation else { return }
            self.scanning = false
            let sorted = found.sorted { $0.ip.compare($1.ip, options: .numeric) == .orderedAscending }
            Diagnostics.note("nearby_found", sorted.map { $0.ip + ($0.label.map { " (\($0))" } ?? "") }.joined(separator: ","))
            self.servers = sorted
            NotificationCenter.default.post(name: Self.changed, object: nil)
        }
    }

    /// TCP connect (0.8 s), then GET / and look for voxl's signature.
    /// A plain non-blocking socket with poll(): Network.framework leaves a refused
    /// connection in .waiting (retrying) and keeps the socket in SYN_SENT.
    static func probe(_ ip: String, done: @escaping (Bool) -> Void) {
        DispatchQueue.global(qos: .utility).async { done(probeSync(ip, timeoutMs: 800)) }
    }

    static func probeSync(_ ip: String, timeoutMs: Int32) -> Bool {
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else { return false }
        defer { close(fd) }
        _ = fcntl(fd, F_SETFL, fcntl(fd, F_GETFL) | O_NONBLOCK)
        var addr = sockaddr_in()
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        addr.sin_port = UInt16(6901).bigEndian
        guard inet_pton(AF_INET, ip, &addr.sin_addr) == 1 else { return false }
        let rc = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                connect(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        if rc != 0 {
            guard errno == EINPROGRESS else { return false }
            var pfd = pollfd(fd: fd, events: Int16(POLLOUT), revents: 0)
            guard poll(&pfd, 1, timeoutMs) > 0 else { return false }
            var err: Int32 = 0
            var len = socklen_t(MemoryLayout<Int32>.size)
            guard getsockopt(fd, SOL_SOCKET, SO_ERROR, &err, &len) == 0, err == 0 else { return false }
        }
        var yes: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &yes, socklen_t(MemoryLayout<Int32>.size))
        let req = Array("GET / HTTP/1.1\r\nHost: \(ip):6901\r\nConnection: close\r\n\r\n".utf8)
        var sent = 0
        while sent < req.count {
            var pfd = pollfd(fd: fd, events: Int16(POLLOUT), revents: 0)
            guard poll(&pfd, 1, timeoutMs) > 0 else { return false }
            let n = req.withUnsafeBytes { write(fd, $0.baseAddress! + sent, req.count - sent) }
            guard n > 0 else { return false }
            sent += n
        }
        var buf = [UInt8](repeating: 0, count: 8192)
        var data = Data()
        let deadline = Date().addingTimeInterval(Double(timeoutMs) / 1000 * 2)
        while Date() < deadline {
            var pfd = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
            guard poll(&pfd, 1, timeoutMs) > 0 else { break }
            let n = read(fd, &buf, buf.count)
            if n <= 0 { break }
            data.append(buf, count: n)
            if data.count >= 8192 { break }
        }
        let text = String(decoding: data, as: UTF8.self).lowercased()
        return text.hasPrefix("http/") && text.contains("voxl")
    }

    static func reverseName(_ ip: String) -> String? {
        var addr = sockaddr_in()
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        guard inet_pton(AF_INET, ip, &addr.sin_addr) == 1 else { return nil }
        var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
        let rc = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                getnameinfo($0, socklen_t(MemoryLayout<sockaddr_in>.size), &host, socklen_t(host.count), nil, 0, NI_NAMEREQD)
            }
        }
        guard rc == 0 else { return nil }
        let name = String(cString: host)
        return name.isEmpty || name == ip ? nil : name
    }
}
