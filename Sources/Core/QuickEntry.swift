import Foundation

/// Parses quick-entry text: `Call Pete !1 #work @tomorrow https://…` (Russian date words work too).
///
/// - `!0`…`!3` (or `!p0`…) — priority
/// - `#tag` — tag
/// - `@сегодня`/`@today` — flag for today; `@завтра`/`@tomorrow`, `@2026-12-31`, `@31.12` — due date
/// - a URL — attached as a link to its source
public struct QuickEntry: Equatable, Sendable {
    public var title: String
    public var priority: Int?
    public var tags: [String] = []
    public var today = false
    public var dueAt: Date?
    public var links: [LinkDraft] = []

    public static func parse(_ text: String, now: Date = Date(), calendar: Calendar = .current) -> QuickEntry {
        var e = QuickEntry(title: "")
        var words: [String] = []
        for raw in text.split(whereSeparator: { $0 == " " || $0 == "\t" || $0 == "\n" }) {
            let w = String(raw)
            let lower = w.lowercased()
            if lower.hasPrefix("!"), let p = Int(lower.dropFirst().trimmingCharacters(in: CharacterSet(charactersIn: "p"))), (0...3).contains(p), lower.count <= 3 {
                e.priority = p
            } else if w.hasPrefix("#"), w.count > 1, !w.dropFirst().hasPrefix("#") {
                e.tags.append(String(w.dropFirst()))
            } else if w.hasPrefix("@"), w.count > 1, let r = parseWhen(String(lower.dropFirst()), now: now, calendar: calendar) {
                switch r {
                case .today: e.today = true
                case .date(let d): e.dueAt = d
                }
            } else if let link = LinkExtractor.link(from: w) {
                e.links.append(link)
            } else {
                words.append(w)
            }
        }
        e.title = words.joined(separator: " ")
        if e.title.isEmpty, let l = e.links.first { e.title = l.externalTitle ?? l.url ?? l.externalID }
        return e
    }

    enum When { case today, date(Date) }

    static func parseWhen(_ s: String, now: Date, calendar: Calendar) -> When? {
        switch s {
        case "сегодня", "today": return .today
        case "завтра", "tomorrow":
            return calendar.date(byAdding: .day, value: 1, to: calendar.startOfDay(for: now)).map(When.date)
        case "послезавтра":
            return calendar.date(byAdding: .day, value: 2, to: calendar.startOfDay(for: now)).map(When.date)
        default: break
        }
        // 2026-12-31
        let iso = s.split(separator: "-").compactMap { Int($0) }
        if iso.count == 3, iso[0] > 1900 {
            return calendar.date(from: DateComponents(year: iso[0], month: iso[1], day: iso[2])).map(When.date)
        }
        // 31.12 or 31.12.2026
        let dm = s.split(separator: ".").compactMap { Int($0) }
        if (dm.count == 2 || dm.count == 3), (1...31).contains(dm[0]), (1...12).contains(dm[1]) {
            var year = dm.count == 3 ? dm[2] : calendar.component(.year, from: now)
            if year < 100 { year += 2000 }
            guard var d = calendar.date(from: DateComponents(year: year, month: dm[1], day: dm[0])) else { return nil }
            if dm.count == 2, d < calendar.startOfDay(for: now) {
                d = calendar.date(byAdding: .year, value: 1, to: d) ?? d
            }
            return .date(d)
        }
        return nil
    }
}

/// Turns a URL into a link with a stable external id per source.
public enum LinkExtractor {
    public static func link(from s: String) -> LinkDraft? {
        let trimmed = s.trimmingCharacters(in: CharacterSet(charactersIn: "<>()[]\"'.,;"))
        guard let url = URL(string: trimmed), let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https",
              url.host != nil else { return nil }
        return link(from: url)
    }

    public static func link(from url: URL) -> LinkDraft {
        let source = LinkSource.guess(url: url)
        let comps = url.pathComponents.filter { $0 != "/" }
        var id = url.absoluteString
        switch source {
        case .youtrack:
            if let i = comps.firstIndex(of: "issue"), i + 1 < comps.count { id = comps[i + 1] }
        case .github:
            if comps.count >= 4, comps[2] == "issues" || comps[2] == "pull" { id = "\(comps[0])/\(comps[1])#\(comps[3])" }
        case .slack:
            if let i = comps.firstIndex(of: "archives"), i + 2 < comps.count { id = "\(comps[i + 1])/\(comps[i + 2])" }
        case .gdoc, .gsheet:
            if let i = comps.firstIndex(of: "d"), i + 1 < comps.count { id = comps[i + 1] }
        case .other:
            break
        }
        return LinkDraft(source: source, externalID: id, url: url.absoluteString)
    }
}
