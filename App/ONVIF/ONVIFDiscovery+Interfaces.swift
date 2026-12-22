import Darwin

internal extension ONVIFDiscovery {
    /// The Mac's IPv4 address on each network the probe goes out on. macOS sends a
    /// multicast packet on one interface only, the default one, so a camera on another
    /// (cameras on an Ethernet segment of their own, with Wi-Fi for everything else)
    /// was never discovered, nor found again after it moved.
    static func probeAddresses() -> [in_addr] {
        var list: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&list) == 0, let first = list else { return [] }
        defer { freeifaddrs(first) }
        return sequence(first: first) { $0.pointee.ifa_next }.compactMap { entry in
            guard takesProbe(flags: entry.pointee.ifa_flags), let address = entry.pointee.ifa_addr,
                  address.pointee.sa_family == sa_family_t(AF_INET) else { return nil }
            return address.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { $0.pointee.sin_addr }
        }
    }

    /// Whether an interface with these flags (`IFF_*`) can lead to a camera: it is up,
    /// and carries multicast to a network of devices. A point-to-point one is a VPN.
    static func takesProbe(flags: UInt32) -> Bool {
        let needed = UInt32(IFF_UP | IFF_RUNNING | IFF_MULTICAST)
        return flags & needed == needed && flags & UInt32(IFF_LOOPBACK | IFF_POINTOPOINT) == 0
    }

    /// Sends the multicast packets `socket` sends next on the interface with `address`.
    static func sendMulticast(on address: in_addr, from socket: Int32) -> Bool {
        var address = address
        return setsockopt(socket, IPPROTO_IP, IP_MULTICAST_IF, &address, socklen_t(MemoryLayout<in_addr>.size)) == 0
    }
}
