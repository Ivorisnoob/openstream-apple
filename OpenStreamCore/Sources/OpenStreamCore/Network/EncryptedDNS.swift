import Foundation
import Network

/// Where the app looks host names up. Some internet providers (several in India) give false
/// answers for TMDB, so the default asks a DNS-over-HTTPS server instead of the network's own.
/// The choices are Android's; AdGuard's is its unfiltered server, as blocking could break sources.
public enum DNSChoice: String, CaseIterable, Identifiable, Sendable {
    case adguard, cloudflare, google, system

    public var id: Self { self }

    public var name: String {
        switch self {
        case .adguard: "AdGuard"
        case .cloudflare: "Cloudflare"
        case .google: "Google"
        case .system: "System"
        }
    }

    /// The server's name, and its addresses so that finding it never needs the network's DNS.
    var server: (name: String, addresses: [String])? {
        switch self {
        case .adguard: ("unfiltered.adguard-dns.com", ["94.140.14.140", "94.140.14.141", "2a10:50c0::1:ff", "2a10:50c0::2:ff"])
        case .cloudflare: ("cloudflare-dns.com", ["1.1.1.1", "1.0.0.1", "2606:4700:4700::1111", "2606:4700:4700::1001"])
        case .google: ("dns.google", ["8.8.8.8", "8.8.4.4", "2001:4860:4860::8888", "2001:4860:4860::8844"])
        case .system: nil
        }
    }
}

/// Encrypted DNS for every lookup the app itself makes, through the Network framework's default
/// privacy context, which `URLSession` follows too. A DNS server or Private Relay the viewer set
/// up for the whole device still comes first. Web pages load in another process and keep the
/// device's DNS.
///
/// The system never falls back by itself: with the server out of reach (a school's network, a
/// hotel's sign-in page) every request would fail. So the server is checked, and while it doesn't
/// answer the network's own DNS is used.
public actor EncryptedDNS {
    public static let shared = EncryptedDNS()

    private var choice = DNSChoice.system
    private var monitor: NWPathMonitor?
    private var check: Task<Void, Never>?

    /// Applies before it returns, so the app's first request already uses it.
    public nonisolated static func use(_ choice: DNSChoice) {
        apply(choice)
        NWParameters.PrivacyContext.default.flushCache()
        Task { await shared.watch(choice) }
    }

    /// For a widget, which is gone before a check could correct it: checks first, then applies.
    public nonisolated static func prepare(_ choice: DNSChoice) async {
        apply(await answers(choice) ? choice : .system)
    }

    private nonisolated static func apply(_ choice: DNSChoice) {
        let context = NWParameters.PrivacyContext.default
        guard let server = choice.server, let url = URL(string: "https://\(server.name)/dns-query") else {
            context.requireEncryptedNameResolution(false, fallbackResolver: nil)
            return
        }
        let addresses = server.addresses.map { NWEndpoint.hostPort(host: NWEndpoint.Host($0), port: 443) }
        context.requireEncryptedNameResolution(true, fallbackResolver: .https(url, serverAddresses: addresses))
    }

    private func watch(_ choice: DNSChoice) {
        self.choice = choice
        monitor?.cancel()
        monitor = nil
        check?.cancel()
        guard choice != .system else { return }
        // Reports the current network at once, then every change of it.
        let monitor = NWPathMonitor()
        monitor.pathUpdateHandler = { path in
            guard path.status == .satisfied else { return }
            Task { await self.recheck() }
        }
        monitor.start(queue: .global(qos: .utility))
        self.monitor = monitor
    }

    private func recheck() {
        check?.cancel()
        let choice = choice
        guard choice != .system else { return }
        check = Task {
            var isReachable = await Self.answers(choice)
            guard !Task.isCancelled else { return }
            Self.apply(isReachable ? choice : .system)
            while !isReachable {
                try? await Task.sleep(for: .seconds(60))
                guard !Task.isCancelled else { return }
                isReachable = await Self.answers(choice)
                if isReachable, !Task.isCancelled { Self.apply(choice) }
            }
        }
    }

    /// Whether any of the server's addresses opens a secure connection under its own name.
    private nonisolated static func answers(_ choice: DNSChoice) async -> Bool {
        guard let server = choice.server else { return true }
        return await withTaskGroup(of: Bool.self) { group in
            for address in server.addresses { group.addTask { await opens(address, as: server.name) } }
            for await isOpen in group where isOpen {
                group.cancelAll()
                return true
            }
            return false
        }
    }

    private nonisolated static func opens(_ address: String, as name: String) async -> Bool {
        let options = NWProtocolTLS.Options()
        sec_protocol_options_set_tls_server_name(options.securityProtocolOptions, name)
        let connection = NWConnection(host: NWEndpoint.Host(address), port: 443, using: NWParameters(tls: options))
        let states = AsyncStream<NWConnection.State> { stream in
            connection.stateUpdateHandler = { stream.yield($0) }
        }
        connection.start(queue: .global(qos: .userInitiated))
        let limit = Task {
            try? await Task.sleep(for: .seconds(4))
            connection.cancel()
        }
        defer {
            limit.cancel()
            connection.cancel()
        }
        for await state in states {
            switch state {
            case .ready: return true
            case .failed, .cancelled: return false
            default: continue
            }
        }
        return false
    }
}
