import Foundation
import Testing
@testable import Core

@Suite struct QuickEntryTests {
    let cal: Calendar = {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "Europe/Moscow")!
        return c
    }()
    var now: Date { cal.date(from: DateComponents(year: 2026, month: 12, day: 10, hour: 12))! }

    @Test func tokens() {
        let e = QuickEntry.parse("Позвонить Пете !1 #работа #дом @сегодня", now: now, calendar: cal)
        #expect(e.title == "Позвонить Пете")
        #expect(e.priority == 1)
        #expect(e.tags == ["работа", "дом"])
        #expect(e.today)
        #expect(e.dueAt == nil)
    }

    @Test func dates() {
        let tomorrow = QuickEntry.parse("x @завтра", now: now, calendar: cal)
        #expect(tomorrow.dueAt == cal.date(from: DateComponents(year: 2026, month: 12, day: 11)))
        let iso = QuickEntry.parse("x @2027-01-05", now: now, calendar: cal)
        #expect(iso.dueAt == cal.date(from: DateComponents(year: 2027, month: 1, day: 5)))
        let dm = QuickEntry.parse("x @05.01", now: now, calendar: cal)
        #expect(dm.dueAt == cal.date(from: DateComponents(year: 2027, month: 1, day: 5)), "past day-month rolls to next year")
        let bad = QuickEntry.parse("email me @someone", now: now, calendar: cal)
        #expect(bad.title == "email me @someone")
    }

    @Test func notTokens() {
        let e = QuickEntry.parse("Fix !important ## heading C#", now: now, calendar: cal)
        #expect(e.priority == nil)
        #expect(e.title == "Fix !important ## heading C#")
    }

    @Test func links() {
        let e = QuickEntry.parse("Глянуть https://yt.example.com/youtrack/issue/ABC-12 срочно", now: now, calendar: cal)
        #expect(e.title == "Глянуть срочно")
        #expect(e.links == [LinkDraft(source: .youtrack, externalID: "ABC-12", url: "https://yt.example.com/youtrack/issue/ABC-12")])

        #expect(LinkExtractor.link(from: "https://github.com/o/r/pull/42")?.externalID == "o/r#42")
        #expect(LinkExtractor.link(from: "https://team.slack.com/archives/C123/p1700000000")?.externalID == "C123/p1700000000")
        #expect(LinkExtractor.link(from: "https://docs.google.com/spreadsheets/d/XYZ/edit")?.source == .gsheet)
        #expect(LinkExtractor.link(from: "https://docs.google.com/document/d/DOC1/edit")?.externalID == "DOC1")
        #expect(LinkExtractor.link(from: "not a url") == nil)
        let onlyLink = QuickEntry.parse("https://example.com/a", now: now, calendar: cal)
        #expect(onlyLink.title == "https://example.com/a")
    }
}
