import Foundation

/// A lock-protected flag that can be flipped from a `withTaskCancellationHandler` and read
/// from AVFoundation / PhotoKit callback queues that have no Swift task context.
final class CancellationFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var value = false

    var isCancelled: Bool {
        lock.lock(); defer { lock.unlock() }
        return value
    }

    func cancel() {
        lock.lock(); value = true; lock.unlock()
    }
}

/// Ensures a checked continuation is resumed exactly once even if a framework callback fires twice.
final class ResumeOnce: @unchecked Sendable {
    private let lock = NSLock()
    private var done = false

    /// Returns `true` the first time it is called, `false` afterwards.
    func claim() -> Bool {
        lock.lock(); defer { lock.unlock() }
        if done { return false }
        done = true
        return true
    }
}

/// Throttles high-frequency progress updates so the UI is not flooded (≈ 15 updates/second).
final class ProgressThrottle: @unchecked Sendable {
    private let lock = NSLock()
    private var last: CFAbsoluteTime = 0
    private let interval: CFAbsoluteTime

    init(interval: CFAbsoluteTime = 1.0 / 15.0) { self.interval = interval }

    func shouldEmit(force: Bool = false) -> Bool {
        lock.lock(); defer { lock.unlock() }
        let now = CFAbsoluteTimeGetCurrent()
        if force || now - last >= interval {
            last = now
            return true
        }
        return false
    }
}

/// Classic disjoint-set with path compression and union by rank.
struct UnionFind {
    private var parent: [Int]
    private var rank: [UInt8]

    init(count: Int) {
        parent = Array(0..<count)
        rank = Array(repeating: 0, count: count)
    }

    mutating func find(_ x: Int) -> Int {
        var root = x
        while parent[root] != root { root = parent[root] }
        var node = x
        while parent[node] != root {
            let next = parent[node]
            parent[node] = root
            node = next
        }
        return root
    }

    @discardableResult
    mutating func union(_ a: Int, _ b: Int) -> Bool {
        let ra = find(a), rb = find(b)
        guard ra != rb else { return false }
        if rank[ra] < rank[rb] {
            parent[ra] = rb
        } else if rank[ra] > rank[rb] {
            parent[rb] = ra
        } else {
            parent[rb] = ra
            rank[ra] += 1
        }
        return true
    }

    /// Returns every set with at least `minimumSize` members, each sorted ascending.
    mutating func groups(minimumSize: Int = 2) -> [[Int]] {
        var buckets: [Int: [Int]] = [:]
        for i in parent.indices { buckets[find(i), default: []].append(i) }
        return buckets.values
            .filter { $0.count >= minimumSize }
            .map { $0.sorted() }
            .sorted { $0[0] < $1[0] }
    }
}
