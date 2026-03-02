import Foundation

struct PortEntry: Identifiable, Equatable {
    var id: String { "\(pid):\(port)" }
    let pid: Int
    let processName: String
    let port: Int
    let proto: String   // "TCP" or "UDP"
    let address: String // "*", "127.0.0.1", "::1", etc.
}
