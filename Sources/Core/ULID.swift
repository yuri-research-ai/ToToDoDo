import Foundation

/// Crockford base32 ULID: 48-bit millisecond timestamp + 80 random bits.
/// Monotonic within the process so IDs created in the same millisecond still sort.
public enum ULID {
    private static let alphabet = Array("0123456789ABCDEFGHJKMNPQRSTVWXYZ")
    private static let lock = NSLock()
    nonisolated(unsafe) private static var lastTime: UInt64 = 0
    nonisolated(unsafe) private static var lastRandom: [UInt8] = []

    public static func make(date: Date = Date()) -> String {
        let ms = UInt64(max(0, date.timeIntervalSince1970 * 1000))
        lock.lock()
        defer { lock.unlock() }
        var rnd: [UInt8]
        if ms <= lastTime, lastRandom.count == 10 {
            rnd = lastRandom
            // Increment the 80-bit random part.
            var i = 9
            while i >= 0 {
                if rnd[i] == 0xFF { rnd[i] = 0; i -= 1 } else { rnd[i] += 1; break }
            }
        } else {
            rnd = (0..<10).map { _ in UInt8.random(in: 0...255) }
            lastTime = ms
        }
        lastRandom = rnd
        let t = max(ms, lastTime)
        return encode(time: t, random: rnd)
    }

    static func encode(time: UInt64, random: [UInt8]) -> String {
        var chars = [Character](repeating: "0", count: 26)
        var t = time
        for i in stride(from: 9, through: 0, by: -1) {
            chars[i] = alphabet[Int(t & 31)]
            t >>= 5
        }
        // 80 bits of randomness -> 16 chars.
        for i in 0..<16 {
            var v = 0
            for b in 0..<5 {
                let bit = i * 5 + b
                let byte = random[bit / 8]
                v = (v << 1) | Int((byte >> (7 - UInt8(bit % 8))) & 1)
            }
            chars[10 + i] = alphabet[v]
        }
        return String(chars)
    }
}
