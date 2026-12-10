import AppKit
import Core
import SwiftUI

/// Month grid: tasks on their due day (calendar icon) and start day (play icon).
/// Drop a task on a day to set its due date; hold ⌥ while dropping to set the start date.
struct CalendarView: View {
    @EnvironmentObject var model: AppModel
    @LocalState private var month = Calendar.current.dateInterval(of: .month, for: Date())!.start
    @LocalState private var quickLook: String?

    var cal: Calendar { Calendar.current }

    /// Date-based lists would hide most of the month; show all open tasks there.
    var tasks: [TaskItem] {
        switch model.sidebar {
        case .today, .upcoming, .inbox, .waiting, .done: model.items(for: .all)
        default: model.visible
        }
    }

    var days: [Date] {
        let first = cal.dateInterval(of: .weekOfMonth, for: month)!.start
        let last = cal.dateInterval(of: .month, for: month)!.end
        var out: [Date] = []
        var d = first
        while d < last || out.count % 7 != 0 {
            out.append(d)
            d = cal.date(byAdding: .day, value: 1, to: d)!
        }
        return out
    }

    var body: some View {
        HStack(spacing: 0) {
            VStack(spacing: 6) {
                header
                weekdayHeader
                let byDay = index()
                let rows = days.count / 7
                Grid(horizontalSpacing: 1, verticalSpacing: 1) {
                    ForEach(0..<rows, id: \.self) { r in
                        GridRow {
                            ForEach(days[(r * 7)..<(r * 7 + 7)], id: \.self) { d in
                                DayCell(day: d, inMonth: cal.isDate(d, equalTo: month, toGranularity: .month),
                                        entries: byDay[cal.startOfDay(for: d)] ?? [])
                            }
                        }
                    }
                }
                .background(Color.secondary.opacity(0.15))
            }
            .padding(12)
            Divider()
            UnscheduledColumn(tasks: tasks.filter { $0.dueAt == nil && $0.startAt == nil })
                .frame(width: 220)
        }
        .modifier(TaskKeyboard(quickLook: $quickLook))
    }

    var header: some View {
        HStack {
            Text(month.formatted(.dateTime.month(.wide).year())).sFont(.title2, weight: .semibold)
            Spacer()
            Button { shift(-1) } label: { Image(systemName: "chevron.left") }
            Button("Today") { month = cal.dateInterval(of: .month, for: Date())!.start }
            Button { shift(1) } label: { Image(systemName: "chevron.right") }
        }
        .buttonStyle(.borderless)
    }

    var weekdayHeader: some View {
        let symbols = cal.shortWeekdaySymbols
        let order = (0..<7).map { (cal.firstWeekday - 1 + $0) % 7 }
        return HStack(spacing: 1) {
            ForEach(order, id: \.self) { i in
                Text(symbols[i]).sFont(.caption).foregroundStyle(.secondary).frame(maxWidth: .infinity)
            }
        }
    }

    func shift(_ n: Int) { month = cal.date(byAdding: .month, value: n, to: month)! }

    func index() -> [Date: [CalendarEntry]] {
        var out: [Date: [CalendarEntry]] = [:]
        for t in tasks {
            if let d = t.dueAt { out[cal.startOfDay(for: d), default: []].append(CalendarEntry(task: t, isStart: false)) }
            if let s = t.startAt, t.dueAt.map({ !cal.isDate($0, inSameDayAs: s) }) ?? true {
                out[cal.startOfDay(for: s), default: []].append(CalendarEntry(task: t, isStart: true))
            }
        }
        return out.mapValues { $0.sorted { ($0.task.priority, $0.task.sortKey) < ($1.task.priority, $1.task.sortKey) } }
    }
}

struct CalendarEntry: Hashable {
    let task: TaskItem
    let isStart: Bool
}

struct DayCell: View {
    @EnvironmentObject var model: AppModel
    let day: Date
    let inMonth: Bool
    let entries: [CalendarEntry]
    @LocalState private var targeted = false

    static let maxShown = 5

    var body: some View {
        let isToday = Calendar.current.isDateInToday(day)
        VStack(alignment: .leading, spacing: 2) {
            Text(day.formatted(.dateTime.day()))
                .sFont(.caption, weight: isToday ? .bold : .regular)
                .foregroundStyle(isToday ? Color.white : inMonth ? Color.primary : Color.secondary)
                .padding(.horizontal, 5).padding(.vertical, 1)
                .background(Capsule().fill(isToday ? Color.accentColor : .clear))
            ForEach(entries.prefix(Self.maxShown), id: \.self) { e in CalendarChip(entry: e) }
            if entries.count > Self.maxShown {
                Text("+\(entries.count - Self.maxShown) more").sFont(.caption2).foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
        }
        .padding(4)
        .frame(maxWidth: .infinity, minHeight: 90, maxHeight: .infinity, alignment: .topLeading)
        .background(targeted ? Color.accentColor.opacity(0.2) : inMonth ? Color(nsColor: .textBackgroundColor) : Color(nsColor: .windowBackgroundColor))
        .dropDestination(for: String.self) { items, _ in
            let ids = items.compactMap(TaskDrag.ids).flatMap { $0 }
            guard !ids.isEmpty else { return false }
            let d = Calendar.current.startOfDay(for: day)
            if NSEvent.modifierFlags.contains(.option) {
                model.setDates(ids: ids, start: d)
            } else {
                model.setDates(ids: ids, due: d)
            }
            return true
        } isTargeted: { targeted = $0 }
        .help("Drop a task to set its due date; hold ⌥ to set the start date")
    }
}

struct CalendarChip: View {
    @EnvironmentObject var model: AppModel
    let entry: CalendarEntry

    var body: some View {
        let t = entry.task
        let selected = model.selection.contains(t.id)
        HStack(spacing: 3) {
            Image(systemName: entry.isStart ? "play.fill" : "circle.fill")
                .font(.system(size: 6))
                .foregroundStyle(entry.isStart ? Color.teal : PriorityStyle.color(t.priority))
            Text(t.title).lineLimit(1).strikethrough(!t.isOpen)
        }
        .sFont(.caption)
        .foregroundStyle(entry.isStart ? .secondary : .primary)
        .padding(.horizontal, 3)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 3).fill(selected ? Color.accentColor.opacity(0.3) : .clear))
        .contentShape(Rectangle())
        .onTapGesture { model.selection = [t.id] }
        .draggable(TaskDrag.payload([t.id]))
        .help(entry.isStart ? "Starts: \(t.title)" : "Due: \(t.title)")
    }
}

struct UnscheduledColumn: View {
    @EnvironmentObject var model: AppModel
    let tasks: [TaskItem]

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("No date").sFont(.headline).padding([.top, .horizontal], 12)
            Text("Drag onto a day: due date; with ⌥: start date.").sFont(.caption).foregroundStyle(.secondary).padding(.horizontal, 12)
            List(tasks, selection: Binding(get: { model.selection }, set: { model.selection = $0 })) { t in
                HStack(spacing: 6) {
                    Circle().fill(PriorityStyle.color(t.priority)).frame(width: 6, height: 6)
                    Text(t.title).sFont(.callout).lineLimit(2)
                }
                .tag(t.id)
                .draggable(TaskDrag.payload(model.selection.contains(t.id) ? Array(model.selection) : [t.id]))
            }
            .listStyle(.plain)
        }
    }
}
