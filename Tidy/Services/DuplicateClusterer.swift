import Foundation

/// Groups perceptual hashes that are within a Hamming-distance threshold.
///
/// Uses multi-index hashing: split the 64-bit hash into `threshold + 1` chunks. By the pigeonhole
/// principle, any two hashes within `threshold` bits share at least one identical chunk, so only
/// hashes that collide in some chunk bucket are compared. Near-linear on real photo libraries
/// instead of O(n²).
enum DuplicateClusterer {
    static func cluster(hashes: [UInt64?], threshold: Int) -> [[Int]] {
        precondition(threshold >= 0 && threshold < 64)
        var unionFind = UnionFind(count: hashes.count)
        let chunks = chunkRanges(count: threshold + 1)
        var firstIndexByHash: [UInt64: Int] = [:]
        var representatives: [(index: Int, hash: UInt64)] = []
        for (index, hash) in hashes.enumerated() {
            guard !Task.isCancelled else { return [] }
            guard let hash else { continue }
            if let firstIndex = firstIndexByHash[hash] {
                unionFind.union(firstIndex, index)
            } else {
                firstIndexByHash[hash] = index
                representatives.append((index, hash))
            }
        }

        for range in chunks {
            guard !Task.isCancelled else { return [] }
            var buckets: [UInt64: [Int]] = [:]
            let mask: UInt64 = range.count == 64 ? .max : ((1 << UInt64(range.count)) - 1)
            for (index, hash) in representatives {
                guard !Task.isCancelled else { return [] }
                let key = (hash >> UInt64(range.lowerBound)) & mask
                buckets[key, default: []].append(index)
            }
            for members in buckets.values where members.count > 1 {
                for i in 0..<(members.count - 1) {
                    guard !Task.isCancelled else { return [] }
                    for j in (i + 1)..<members.count {
                        let a = members[i], b = members[j]
                        if unionFind.find(a) == unionFind.find(b) { continue }
                        if let ha = hashes[a], let hb = hashes[b],
                           ImageHasher.hammingDistance(ha, hb) <= threshold {
                            unionFind.union(a, b)
                        }
                    }
                }
            }
        }
        return unionFind.groups()
    }

    /// Splits 64 bits into `count` contiguous, near-equal ranges.
    static func chunkRanges(count: Int) -> [Range<Int>] {
        let count = max(1, min(count, 64))
        var ranges: [Range<Int>] = []
        var start = 0
        for index in 0..<count {
            let size = 64 / count + (index < 64 % count ? 1 : 0)
            ranges.append(start..<(start + size))
            start += size
        }
        return ranges
    }
}

/// Groups photos that were taken close together in time and look alike.
enum SimilarityClusterer {
    /// - Parameters:
    ///   - dates: capture dates, already sorted ascending (nil dates are skipped).
    ///   - window: maximum time gap between two photos that may be compared.
    ///   - maxNeighbors: cap on look-ahead per photo, keeps bursts of hundreds bounded.
    ///   - isSimilar: decides whether two indices are visually similar.
    static func cluster(
        dates: [Date?],
        window: TimeInterval,
        maxNeighbors: Int = 12,
        isSimilar: (Int, Int) -> Bool
    ) -> [[Int]] {
        var unionFind = UnionFind(count: dates.count)
        for i in dates.indices {
            guard !Task.isCancelled else { return [] }
            guard let di = dates[i] else { continue }
            var j = i + 1
            var compared = 0
            while j < dates.count, compared < maxNeighbors {
                guard let dj = dates[j] else { j += 1; continue }
                if dj.timeIntervalSince(di) > window { break }
                if unionFind.find(i) != unionFind.find(j), isSimilar(i, j) {
                    unionFind.union(i, j)
                }
                compared += 1
                j += 1
            }
        }
        return unionFind.groups()
    }

    /// Indices that have at least one other photo within `window` — only these need an
    /// (expensive) Vision feature print.
    static func indicesWithNeighbors(dates: [Date?], window: TimeInterval) -> Set<Int> {
        var result = Set<Int>()
        var previous: (index: Int, date: Date)?
        for (index, date) in dates.enumerated() {
            guard !Task.isCancelled else { return [] }
            guard let date else { continue }
            if let previous, date.timeIntervalSince(previous.date) <= window {
                result.insert(previous.index)
                result.insert(index)
            }
            previous = (index, date)
        }
        return result
    }
}
