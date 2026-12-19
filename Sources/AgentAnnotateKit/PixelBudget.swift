import CoreGraphics
import Synchronization

final class PixelBudget: Sendable {
    static let decodedCaptures = 256 * 1024 * 1024

    private struct State {
        var used = 0
        var peak = 0
        var waiting: [(bytes: Int, resume: CheckedContinuation<Void, Never>)] = []

        mutating func take(_ bytes: Int, limit: Int) -> Bool {
            guard used == 0 || used + bytes <= limit else { return false }
            used += bytes
            peak = max(peak, used)
            return true
        }
    }

    let limit: Int
    private let state = Mutex(State())

    init(limit: Int = PixelBudget.decodedCaptures) { self.limit = limit }

    var used: Int { state.withLock { $0.used } }
    var peak: Int { state.withLock { $0.peak } }

    func lease(_ bytes: Int) async -> PixelLease {
        await withCheckedContinuation { (resume: CheckedContinuation<Void, Never>) in
            let granted = state.withLock { state in
                if state.waiting.isEmpty, state.take(bytes, limit: limit) { return true }
                state.waiting.append((bytes, resume))
                return false
            }
            if granted { resume.resume() }
        }
        return PixelLease(self, bytes: bytes)
    }

    fileprivate func giveBack(_ bytes: Int) {
        let granted = state.withLock { state in
            state.used -= bytes
            var granted: [CheckedContinuation<Void, Never>] = []
            while let next = state.waiting.first, state.take(next.bytes, limit: limit) {
                granted.append(next.resume)
                state.waiting.removeFirst()
            }
            return granted
        }
        for resume in granted { resume.resume() }
    }
}

final class PixelLease: Sendable {
    private let budget: PixelBudget
    private let bytes: Int

    fileprivate init(_ budget: PixelBudget, bytes: Int) {
        self.budget = budget
        self.bytes = bytes
    }

    deinit { budget.giveBack(bytes) }
}
