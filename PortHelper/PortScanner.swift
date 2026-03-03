import Foundation
import Darwin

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

            guard let pid = Int(cols[1]) else { continue }
            let command = fullProcessName(pid: pid) ?? unescapeLsofName(String(cols[0]))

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

    /// Returns the full process name for a given PID using proc_name(3),
    /// which is not subject to lsof's 10-character COMMAND truncation.
    /// Returns nil if the call fails (e.g. process has exited).
    private func fullProcessName(pid: Int) -> String? {
        var buffer = [CChar](repeating: 0, count: Int(MAXPATHLEN))
        let ret = proc_name(Int32(pid), &buffer, UInt32(buffer.count))
        guard ret > 0 else { return nil }
        let name = String(cString: buffer)
        return name.isEmpty ? nil : name
    }

    /// Converts lsof hex-escaped sequences (e.g. `\x20` → space) in process names.
    private func unescapeLsofName(_ name: String) -> String {
        var result = ""
        var idx = name.startIndex
        while idx < name.endIndex {
            if name[idx] == "\\" {
                let next = name.index(after: idx)
                if next < name.endIndex && name[next] == "x" {
                    let hexStart = name.index(after: next)
                    let hexEnd = name.index(hexStart, offsetBy: 2, limitedBy: name.endIndex) ?? name.endIndex
                    if hexEnd <= name.endIndex,
                       let scalar = UInt32(name[hexStart..<hexEnd], radix: 16),
                       let unicode = Unicode.Scalar(scalar) {
                        result.append(Character(unicode))
                        idx = hexEnd
                        continue
                    }
                }
            }
            result.append(name[idx])
            idx = name.index(after: idx)
        }
        return result
    }
}
