import Foundation

// MARK: - Which address islet-hostd should be listening on right now (DESIGN.md §27.2)
//
// As a background service it can't assume Tailscale is up: Tailscale may start later, be switched off and on,
// or hand out a different address after signing in to another account. Every few seconds the service compares
// this machine's address table with what it listens on and does what `next` says.
// Pure function: the caller passes the address table in, so islet-probe can test it with made-up tables.

public enum ListenPlan {
    public enum Step: Equatable, Sendable {
        /// Listening on the right address; nothing to do
        case keep
        /// No Tailscale address on this machine; not listening
        case wait
        /// Start listening on this address
        case listen(String)
        /// The address we listened on is gone and there is no other one: close the listener, then wait
        case stop
        /// The address changed: close the old listener, listen on this one
        case move(String)
    }

    public static func next(current: String?, interfaces: [ListenPolicy.Iface]) -> Step {
        let found = ListenPolicy.tailscaleAddresses(interfaces).map(\.address)
        if let c = current {
            // Stay as long as the address is still there, even when another one now comes first
            if found.contains(where: { ListenPolicy.canonical($0) == ListenPolicy.canonical(c) }) { return .keep }
            return preferred(found).map { .move($0) } ?? .stop
        }
        return preferred(found).map { .listen($0) } ?? .wait
    }

    /// IPv4 first: it is what `tailscale ip` shows first and what people type into the form
    public static func preferred(_ addresses: [String]) -> String? {
        addresses.first { ListenPolicy.ipv4($0) != nil } ?? addresses.first
    }

    /// `100.64.1.2` + 47811 -> `100.64.1.2:47811`; IPv6 gets brackets
    public static func spec(_ address: String, port: Int) -> String {
        address.contains(":") ? "[\(address)]:\(port)" : "\(address):\(port)"
    }
}
