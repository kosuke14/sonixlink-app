import Darwin
import Foundation

final class DiscoveryService: NSObject, NetServiceBrowserDelegate, NetServiceDelegate {
    private let serviceType = "_sonixlink._tcp."
    private let beaconPort: UInt16 = 7801
    private var browser: NetServiceBrowser?
    private var services: [String: NetService] = [:]
    private var callback: ((DiscoveredPlayer) -> Void)?
    private var seen = Set<String>()
    private let seenLock = NSLock()
    private var udpSource: DispatchSourceRead?
    private var udpDescriptor: Int32 = -1

    func start(onFound: @escaping (DiscoveredPlayer) -> Void) {
        stop()
        callback = onFound
        seenLock.lock()
        seen.removeAll()
        seenLock.unlock()

        let browser = NetServiceBrowser()
        browser.delegate = self
        self.browser = browser
        browser.searchForServices(ofType: serviceType, inDomain: "local.")
        startBeaconListener()
    }

    func stop() {
        browser?.stop()
        browser?.delegate = nil
        browser = nil
        for service in services.values {
            service.stop()
            service.delegate = nil
        }
        services.removeAll()
        callback = nil
        if udpDescriptor >= 0 {
            Darwin.close(udpDescriptor)
            udpDescriptor = -1
        }
        udpSource?.cancel()
        udpSource = nil
    }

    func netServiceBrowser(_ browser: NetServiceBrowser, didFind service: NetService, moreComing: Bool) {
        let key = "\(service.name).\(service.type).\(service.domain)"
        services[key] = service
        service.delegate = self
        service.resolve(withTimeout: 5)
    }

    func netServiceBrowser(_ browser: NetServiceBrowser, didRemove service: NetService, moreComing: Bool) {
        let key = "\(service.name).\(service.type).\(service.domain)"
        services.removeValue(forKey: key)?.stop()
    }

    func netServiceDidResolveAddress(_ sender: NetService) {
        guard let rawHost = sender.hostName, sender.port > 0 else { return }
        let host = rawHost.trimmingCharacters(in: CharacterSet(charactersIn: "."))
        guard !host.isEmpty else { return }
        publish(DiscoveredPlayer(name: sender.name.isEmpty ? host : sender.name, host: host, port: sender.port))
    }

    func netService(_ sender: NetService, didNotResolve errorDict: [String: NSNumber]) {
        // The UDP beacon is an independent fallback when a Bonjour name cannot be resolved.
    }

    private func publish(_ player: DiscoveredPlayer) {
        seenLock.lock()
        let isNew = seen.insert(player.id).inserted
        seenLock.unlock()
        guard isNew else { return }
        DispatchQueue.main.async { [weak self] in
            self?.callback?(player)
        }
    }

    private func startBeaconListener() {
        let descriptor = Darwin.socket(AF_INET, SOCK_DGRAM, IPPROTO_UDP)
        guard descriptor >= 0 else { return }

        var reuse: Int32 = 1
        _ = setsockopt(descriptor, SOL_SOCKET, SO_REUSEADDR, &reuse, socklen_t(MemoryLayout<Int32>.size))

        var localAddress = sockaddr_in()
        localAddress.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        localAddress.sin_family = sa_family_t(AF_INET)
        localAddress.sin_port = in_port_t(beaconPort).bigEndian
        localAddress.sin_addr = in_addr(s_addr: in_addr_t(0))
        let bindResult = withUnsafePointer(to: &localAddress) { address in
            address.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.bind(descriptor, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        guard bindResult == 0 else {
            Darwin.close(descriptor)
            return
        }

        udpDescriptor = descriptor
        let source = DispatchSource.makeReadSource(fileDescriptor: descriptor, queue: DispatchQueue.global(qos: .utility))
        source.setEventHandler { [weak self] in
            self?.readBeacon(from: descriptor)
        }
        udpSource = source
        source.resume()
    }

    private func readBeacon(from descriptor: Int32) {
        var buffer = [UInt8](repeating: 0, count: 512)
        var sourceAddress = sockaddr_in()
        var sourceLength = socklen_t(MemoryLayout<sockaddr_in>.size)
        let received = buffer.withUnsafeMutableBytes { bytes -> Int in
            guard let baseAddress = bytes.baseAddress else { return -1 }
            return withUnsafeMutablePointer(to: &sourceAddress) { address in
                address.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                    Darwin.recvfrom(descriptor, baseAddress, bytes.count, 0, $0, &sourceLength)
                }
            }
        }
        guard received > 0 else { return }

        var address = sourceAddress.sin_addr
        var hostBuffer = [CChar](repeating: 0, count: Int(INET_ADDRSTRLEN))
        let converted = hostBuffer.withUnsafeMutableBufferPointer { output in
            inet_ntop(AF_INET, &address, output.baseAddress, socklen_t(INET_ADDRSTRLEN))
        }
        guard converted != nil else { return }
        let host = String(cString: hostBuffer)
        let message = String(decoding: buffer.prefix(received), as: UTF8.self)
        let fields = message.trimmingCharacters(in: .whitespacesAndNewlines)
            .split(separator: " ", maxSplits: 3, omittingEmptySubsequences: true)
        guard fields.count >= 3, fields[0] == "SONIXLINK1", let port = Int(fields[2]), (1...65535).contains(port) else {
            return
        }
        let name = fields.count > 3 && !fields[3].isEmpty ? String(fields[3]) : host
        // The sender's address is more reliable than the address claimed in the datagram.
        publish(DiscoveredPlayer(name: name, host: host, port: port))
    }
}
