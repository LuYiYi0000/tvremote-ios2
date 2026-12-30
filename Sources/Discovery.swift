import Foundation
import Darwin

/// 局域网扫描：拿到本机 /24 网段，逐个探测电视的 6466 / 6467 端口
enum Discovery {
    static func localSubnet() -> (prefix: String, netmask: String)? {
        var pointer: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&pointer) == 0, let first = pointer else { return nil }
        defer { freeifaddrs(pointer) }

        var fallback: (String, String)?
        var current: UnsafeMutablePointer<ifaddrs>? = first
        while let interface = current {
            let flags = Int32(interface.pointee.ifa_flags)
            let isUp = (flags & IFF_UP) != 0
            let isLoopback = (flags & IFF_LOOPBACK) != 0
            if isUp && !isLoopback, let address = interface.pointee.ifa_addr,
               address.pointee.sa_family == UInt8(AF_INET),
               let mask = interface.pointee.ifa_netmask {
                var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
                if getnameinfo(address, socklen_t(address.pointee.sa_len), &host, socklen_t(host.count),
                               nil, 0, NI_NUMERICHOST) == 0 {
                    let ip = String(cString: host)
                    let maskPointer = UnsafeRawPointer(mask).assumingMemoryBound(to: sockaddr_in.self)
                    let maskValue = UInt32(bigEndian: maskPointer.pointee.sin_addr.s_addr)
                    let name = String(cString: interface.pointee.ifa_name)
                    let result = (ip, "\(maskValue)")
                    if name.hasPrefix("en") { return result }
                    if fallback == nil { fallback = result }
                }
            }
            current = interface.pointee.ifa_next
        }
        return fallback
    }

    static func candidates(limit: Int = 254) -> [String] {
        guard let (ip, maskValue) = localSubnet(), let mask = UInt32(maskValue) else { return [] }
        let parts = ip.split(separator: ".").compactMap { UInt32($0) }
        guard parts.count == 4 else { return [] }
        let ipValue = (parts[0] << 24) | (parts[1] << 16) | (parts[2] << 8) | parts[3]
        let network = ipValue & mask
        var hosts: [String] = []
        // 只扫 /24，够用且快
        let base = network & 0xFFFFFF00
        let prefixString = "\((base >> 24) & 0xFF).\((base >> 16) & 0xFF).\((base >> 8) & 0xFF)"
        for offset in 1...min(254, limit) {
            if base + UInt32(offset) == ipValue { continue }
            hosts.append("\(prefixString).\(offset)")
        }
        return hosts
    }

    /// 非阻塞 connect + select 超时，返回端口是否开放
    static func probe(host: String, port: UInt16, timeout: Double) -> Bool {
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else { return false }
        defer { close(fd) }

        var address = sockaddr_in()
        address.sin_family = sa_family_t(AF_INET)
        address.sin_port = in_port_t(bigEndian: port)
        guard inet_pton(AF_INET, host, &address.sin_addr) == 1 else { return false }

        let flags = fcntl(fd, F_GETFL, 0)
        _ = fcntl(fd, F_SETFL, flags | O_NONBLOCK)

        let result = withUnsafePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                connect(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        if result == 0 { return true }
        if errno != EINPROGRESS { return false }

        var descriptor = pollfd(fd: fd, events: Int16(POLLOUT), revents: 0)
        let milliseconds = Int32(timeout * 1000)
        let ready = poll(&descriptor, 1, milliseconds)
        if ready <= 0 { return false }

        var error: Int32 = 0
        var length = socklen_t(MemoryLayout<Int32>.size)
        getsockopt(fd, SOL_SOCKET, SO_ERROR, &error, &length)
        return error == 0
    }

    static func scan(progress: @escaping (Int, Int) -> Void,
                     found: @escaping (String) -> Void,
                     completion: @escaping () -> Void) {
        let hosts = candidates()
        guard !hosts.isEmpty else {
            completion()
            return
        }
        let total = hosts.count
        var done = 0
        let lock = NSLock()
        let semaphore = DispatchSemaphore(value: 32)

        for host in hosts {
            semaphore.wait()
            DispatchQueue.global(qos: .userInitiated).async {
                let pairingOpen = probe(host: host, port: PairingClient.port, timeout: 0.45)
                let remoteOpen = pairingOpen ? true : probe(host: host, port: RemoteClient.port, timeout: 0.45)
                if remoteOpen {
                    DispatchQueue.main.async { found(host) }
                }
                semaphore.signal()
                lock.lock()
                done += 1
                let snapshot = done
                lock.unlock()
                DispatchQueue.main.async { progress(snapshot, total) }
                if snapshot == total {
                    DispatchQueue.main.async { completion() }
                }
            }
        }
    }
}
