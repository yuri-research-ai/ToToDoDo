import Foundation

/// Lexicographic keys for manual ordering: a new key can always be placed between
/// two others without renumbering. Base-62 digits compare correctly as ASCII in
/// both Swift and SQLite (BINARY collation).
public enum FractionalIndex {
    static let digits = Array("0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz")
    static let base = 62
    public static let initial = "V"

    static func decode(_ s: String) -> [Int] {
        s.map { c in digits.firstIndex(of: c) ?? 0 }
    }

    static func encode(_ d: [Int]) -> String { String(d.map { digits[$0] }) }

    /// A key strictly between `a` and `b`; nil means unbounded on that side.
    public static func between(_ a: String?, _ b: String?) -> String {
        if let a, let b, a >= b { return between(a, nil) }
        let da = decode(a ?? "")
        let db = b.map(decode)
        var out: [Int] = []
        var i = 0
        var upperOpen = db == nil
        while true {
            let x = i < da.count ? da[i] : 0
            let y = upperOpen ? base : (i < db!.count ? db![i] : 0)
            if x == y {
                out.append(x)
                i += 1
                continue
            }
            if y - x > 1 {
                out.append((x + y) / 2)
                return encode(out)
            }
            // Adjacent digits: keep x and look for room after a's tail.
            out.append(x)
            i += 1
            upperOpen = true
        }
    }

    /// Key after the last one in an ordered list.
    public static func after(_ a: String?) -> String { between(a, nil) }
    /// Key before the first one in an ordered list.
    public static func before(_ b: String?) -> String { b == nil ? initial : between(nil, b) }
}

/// Default order: overdue → due today → priority → manual order → age.
public enum TaskSorter {
    public static func sorted(_ tasks: [TaskItem], now: Date = Date(), calendar: Calendar = .current) -> [TaskItem] {
        tasks.sorted { less($0, $1, now: now, calendar: calendar) }
    }

    static func urgency(_ t: TaskItem, now: Date, calendar: Calendar) -> Int {
        if t.isOverdue(now: now, calendar: calendar) { return 0 }
        if t.isDueToday(now: now, calendar: calendar) { return 1 }
        return 2
    }

    public static func less(_ a: TaskItem, _ b: TaskItem, now: Date = Date(), calendar: Calendar = .current) -> Bool {
        let ua = urgency(a, now: now, calendar: calendar), ub = urgency(b, now: now, calendar: calendar)
        if ua != ub { return ua < ub }
        if ua == 0, let da = a.dueAt, let db = b.dueAt, da != db { return da < db }
        if a.priority != b.priority { return a.priority < b.priority }
        if a.sortKey != b.sortKey { return a.sortKey < b.sortKey }
        if a.createdAt != b.createdAt { return a.createdAt < b.createdAt }
        return a.id < b.id
    }

}
