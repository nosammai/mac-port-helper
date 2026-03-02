import Foundation
import Darwin

final class ProcessKiller {

    enum KillState {
        case waitingForGrace(pid: Int)
        case readyForForce(pid: Int)
    }

    /// pid -> current kill state
    private(set) var states: [Int: KillState] = [:]
    private var timers: [Int: DispatchWorkItem] = [:]

    var onStateChange: (() -> Void)?

    /// Send SIGTERM. Starts 3-second grace period.
    func terminate(pid: Int) {
        Darwin.kill(pid_t(pid), SIGTERM)
        states[pid] = .waitingForGrace(pid: pid)
        onStateChange?()

        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            if self.isAlive(pid: pid) {
                self.states[pid] = .readyForForce(pid: pid)
            } else {
                self.states.removeValue(forKey: pid)
            }
            self.onStateChange?()
        }
        timers[pid] = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 3, execute: work)
    }

    /// Send SIGKILL immediately.
    func forceKill(pid: Int) {
        Darwin.kill(pid_t(pid), SIGKILL)
        timers[pid]?.cancel()
        timers.removeValue(forKey: pid)
        states.removeValue(forKey: pid)
        onStateChange?()
    }

    /// Clear tracked state for a pid (e.g. it disappeared from lsof naturally).
    func clear(pid: Int) {
        timers[pid]?.cancel()
        timers.removeValue(forKey: pid)
        states.removeValue(forKey: pid)
    }

    // MARK: - Private

    private func isAlive(pid: Int) -> Bool {
        // kill(pid, 0) returns 0 if process exists, -1 if not
        return Darwin.kill(pid_t(pid), 0) == 0
    }
}
