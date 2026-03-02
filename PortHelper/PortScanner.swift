import Foundation

final class PortScanner: Sendable {

    /// Runs `lsof` synchronously and returns deduplicated PortEntry list,
    /// filtering to ports >= 1024 only.
    func scan() -> [PortEntry] {
        let output = runLsof()
        let parsed = parse(output: output)
        return deduplicated(parsed)
    }

    // MARK: - Private

    private func runLsof() -> String {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/sbin/lsof")
        process.arguments = ["-nP", "-iTCP", "-sTCP:LISTEN"]

        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = Pipe() // discard stderr

        do {
            try process.run()
        } catch {
            return ""
        }

        process.waitUntilExit()

        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        return String(data: data, encoding: .utf8) ?? ""
    }

    private func parse(output: String) -> [PortEntry] {
        var entries: [PortEntry] = []
        let lines = output.components(separatedBy: "\n").dropFirst() // skip header

        for line in lines {
            let cols = line.split(separator: " ", omittingEmptySubsequences: true)
            // lsof columns: COMMAND PID USER FD TYPE DEVICE SIZE/OFF NODE NAME (LISTEN)
            // NAME is second-to-last column; last column is "(LISTEN)"
            guard cols.count >= 9 else { continue }

            let command = String(cols[0])
            guard let pid = Int(cols[1]) else { continue }

            // NAME is the second-to-last column, format: address:port
            let name = String(cols[cols.count - 2])
            guard let colonIdx = name.lastIndex(of: ":") else { continue }

            let address = String(name[name.startIndex..<colonIdx])
            let portStr = String(name[name.index(after: colonIdx)...])
            guard let port = Int(portStr), port >= 1024 else { continue }

            entries.append(PortEntry(
                pid: pid,
                processName: command,
                port: port,
                proto: "TCP",
                address: address
            ))
        }

        return entries
    }

    /// Collapses duplicate (pid, port) pairs (e.g. IPv4 + IPv6) into one entry.
    private func deduplicated(_ entries: [PortEntry]) -> [PortEntry] {
        var seen = Set<String>()
        var result: [PortEntry] = []
        for entry in entries {
            let key = "\(entry.pid):\(entry.port)"
            if seen.insert(key).inserted {
                result.append(entry)
            }
        }
        return result.sorted { $0.port < $1.port }
    }
}
