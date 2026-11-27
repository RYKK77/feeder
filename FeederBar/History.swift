import SwiftUI
import Charts

// MARK: - Data

struct FeedRecord: Identifiable {
    let date: Date
    let portions: Int
    let manual: Bool
    var id: Date { date }

    init?(json: [String: Any]) {
        guard let t = json["t"] as? Double, let n = json["n"] as? Int else { return nil }
        date = Date(timeIntervalSince1970: t / 1000)
        portions = n
        manual = (json["src"] as? String) == "manual"
    }
}

struct PeriodStat: Identifiable {
    let date: Date        // start of the day / month
    let portions: Int
    let feeds: Int
    let days: Int         // covered days in the period (for the monthly average)
    var id: Date { date }
}

private let cal: Calendar = {
    var c = Calendar(identifier: .gregorian)
    c.locale = Locale(identifier: "zh_CN")
    c.firstWeekday = 2 // 周一
    return c
}()

private func startOfMonth(_ d: Date) -> Date { cal.date(from: cal.dateComponents([.year, .month], from: d))! }

/// Aggregation over the local archive. Days before the first archived record (or in
/// the future) are "not covered": they are left out instead of drawn as zero.
struct HistoryStats {
    let records: [FeedRecord]
    let byDay: [Date: [FeedRecord]]
    let coverageStart: Date?
    let today = cal.startOfDay(for: Date())

    init(_ records: [FeedRecord]) {
        self.records = records
        byDay = Dictionary(grouping: records) { cal.startOfDay(for: $0.date) }
        coverageStart = records.first.map { cal.startOfDay(for: $0.date) }
    }

    func covered(_ day: Date) -> Bool {
        guard let s = coverageStart else { return false }
        return day >= s && day <= today
    }

    func dayStat(_ day: Date) -> PeriodStat {
        let r = byDay[day] ?? []
        return PeriodStat(date: day, portions: r.reduce(0) { $0 + $1.portions }, feeds: r.count, days: 1)
    }

    func days(inMonth month: Date) -> [Date] {
        let range = cal.range(of: .day, in: .month, for: month)!
        return range.map { cal.date(byAdding: .day, value: $0 - 1, to: month)! }
    }

    func dailySeries(month: Date) -> [PeriodStat] {
        days(inMonth: month).filter(covered).map(dayStat)
    }

    func monthlySeries(endingAt month: Date, count: Int = 12) -> [PeriodStat] {
        (0..<count).reversed().compactMap { back -> PeriodStat? in
            let m = cal.date(byAdding: .month, value: -back, to: month)!
            let ds = days(inMonth: m).filter(covered)
            guard !ds.isEmpty else { return nil }
            let stats = ds.map(dayStat)
            return PeriodStat(date: m, portions: stats.reduce(0) { $0 + $1.portions },
                              feeds: stats.reduce(0) { $0 + $1.feeds }, days: ds.count)
        }
    }
}


// MARK: - Window

struct HistoryView: View {
    @ObservedObject var model: FeederModel
    @Environment(\.colorScheme) private var scheme

    enum Tab: String, CaseIterable { case calendar = "日历", chart = "图表" }
    enum Dimension: String, CaseIterable { case day = "按日", month = "按月" }
    enum Style: String, CaseIterable { case bar = "柱状图", line = "折线图" }

    @State private var tab: Tab
    @State private var dimension: Dimension
    @State private var style: Style
    @State private var month = startOfMonth(Date())
    @State private var selectedDay: Date?
    @State private var chartSelection: Date?
    @State private var syncing = false

    init(model: FeederModel, tab: Tab = .calendar, dimension: Dimension = .day, style: Style = .bar) {
        self.model = model
        _tab = State(initialValue: tab)
        _dimension = State(initialValue: dimension)
        _style = State(initialValue: style)
    }

    var stats: HistoryStats { HistoryStats(model.history) }

    var body: some View {
        let s = stats
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                Picker("", selection: $tab) {
                    ForEach(Tab.allCases, id: \.self) { Text($0.rawValue) }
                }
                .pickerStyle(.segmented).labelsHidden().fixedSize()
                Spacer()
                if let t = model.historySyncedAt {
                    Text("同步于 " + t.formatted(date: .omitted, time: .shortened))
                        .font(.caption).foregroundStyle(.secondary)
                }
                Button {
                    Task { syncing = true; await model.syncHistory(); syncing = false }
                } label: {
                    if syncing { ProgressView().controlSize(.small) } else { Image(systemName: "arrow.clockwise") }
                }
                .buttonStyle(.borderless).disabled(syncing).help("从云端同步最新记录")
            }

            summary(s)

            if tab == .calendar {
                monthNav
                CalendarGrid(stats: s, month: month, selectedDay: $selectedDay)
                    .card(radius: 22, padding: 12)
            } else {
                HStack {
                    Picker("", selection: $dimension) {
                        ForEach(Dimension.allCases, id: \.self) { Text($0.rawValue) }
                    }.pickerStyle(.segmented).labelsHidden().fixedSize()
                    Picker("", selection: $style) {
                        ForEach(Style.allCases, id: \.self) { Text($0.rawValue) }
                    }.pickerStyle(.segmented).labelsHidden().fixedSize()
                    Spacer()
                }
                if dimension == .day { monthNav }
                chart(s).card(radius: 22, padding: 16)
            }

            Spacer(minLength: 0)
            if let start = s.coverageStart {
                Text("云端只保留最近 7 天的记录，本地从 \(start.formatted(.dateTime.month().day())) 起开始积累；更早的日子不显示。")
                    .font(.caption2).foregroundStyle(.secondary)
            }
        }
        .padding(20)
        .frame(minWidth: 520, minHeight: 580)
        .background(Theme.bg)
        .foregroundStyle(Theme.ink)
        .onChange(of: dimension) { chartSelection = nil }
        .onChange(of: month) { chartSelection = nil; selectedDay = nil }
    }

    // MARK: summary tiles

    @ViewBuilder func summary(_ s: HistoryStats) -> some View {
        let today = s.dayStat(s.today)
        if tab == .chart && dimension == .month {
            let ms = s.monthlySeries(endingAt: startOfMonth(Date()))
            let total = ms.reduce(0) { $0 + $1.portions }, days = ms.reduce(0) { $0 + $1.days }
            HStack(spacing: 12) {
                tile("近 12 个月合计", "\(total)", "份")
                tile("日均", days > 0 ? String(format: "%.1f", Double(total) / Double(days)) : "–", "份")
                tile("今天", "\(today.portions)", "份 · \(today.feeds) 次")
            }
        } else {
            let ds = s.dailySeries(month: month)
            let total = ds.reduce(0) { $0 + $1.portions }
            HStack(spacing: 12) {
                tile("\(cal.component(.month, from: month)) 月合计", "\(total)", "份 · \(ds.reduce(0) { $0 + $1.feeds }) 次")
                tile("日均", ds.isEmpty ? "–" : String(format: "%.1f", Double(total) / Double(ds.count)), "份")
                tile("今天", "\(today.portions)", "份 · \(today.feeds) 次")
            }
        }
    }

    func tile(_ title: String, _ value: String, _ unit: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title).font(.caption).foregroundStyle(.secondary)
            HStack(alignment: .firstTextBaseline, spacing: 3) {
                Text(value).font(Theme.num(24, .black))
                Text(unit).font(.caption).foregroundStyle(.secondary)
            }
        }
        .card(radius: 16, padding: 12)
    }

    var monthNav: some View {
        let current = startOfMonth(Date())
        return HStack {
            Button { month = cal.date(byAdding: .month, value: -1, to: month)! } label: { Image(systemName: "chevron.left") }
                .buttonStyle(.borderless)
            Text(month.formatted(.dateTime.year().month(.wide))).font(.headline).frame(minWidth: 110)
            Button { month = cal.date(byAdding: .month, value: 1, to: month)! } label: { Image(systemName: "chevron.right") }
                .buttonStyle(.borderless).disabled(month >= current)
            Spacer()
            if month != current { Button("回到本月") { month = current }.buttonStyle(.borderless).font(.caption) }
        }
    }

    // MARK: chart

    @ViewBuilder func chart(_ s: HistoryStats) -> some View {
        let unit: Calendar.Component = dimension == .day ? .day : .month
        let series = dimension == .day ? s.dailySeries(month: month)
                                       : s.monthlySeries(endingAt: startOfMonth(Date()))
        let tone = Theme.mark
        let selected = chartSelection.flatMap { sel in
            series.first { cal.isDate($0.date, equalTo: sel, toGranularity: unit) }
        }
        if series.isEmpty {
            Text("这段时间还没有记录").foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, minHeight: 300)
        } else {
            Chart {
                ForEach(series) { p in
                    if style == .bar {
                        BarMark(x: .value("日期", p.date, unit: unit), y: .value("份数", p.portions),
                                width: .ratio(0.7))
                            .foregroundStyle(tone)
                            .cornerRadius(4)
                            .opacity(selected == nil || selected?.id == p.id ? 1 : 0.45)
                    } else {
                        LineMark(x: .value("日期", p.date, unit: unit), y: .value("份数", p.portions))
                            .foregroundStyle(tone)
                            .lineStyle(StrokeStyle(lineWidth: 2))
                            .interpolationMethod(.linear)
                        PointMark(x: .value("日期", p.date, unit: unit), y: .value("份数", p.portions))
                            .foregroundStyle(tone)
                            .symbolSize(selected?.id == p.id ? 90 : 36)
                    }
                }
                if let sel = selected {
                    RuleMark(x: .value("选中", sel.date, unit: unit))
                        .foregroundStyle(.secondary.opacity(0.35))
                        .zIndex(-1)
                        .annotation(position: .top, spacing: 4,
                                    overflowResolution: .init(x: .fit(to: .chart), y: .disabled)) {
                            tooltip(sel)
                        }
                }
            }
            .chartXScale(domain: xDomain)
            .chartXSelection(value: $chartSelection)
            .chartYScale(domain: .automatic(includesZero: true))
            .chartYAxis {
                AxisMarks(position: .leading) { _ in
                    AxisGridLine().foregroundStyle(Theme.line)
                    AxisValueLabel()
                }
            }
            .chartXAxis {
                if dimension == .day {
                    AxisMarks(values: .stride(by: .day, count: 5)) { _ in
                        AxisValueLabel(format: .dateTime.day())
                    }
                } else {
                    AxisMarks(values: .stride(by: .month)) { _ in
                        AxisValueLabel(format: .dateTime.month(.defaultDigits))
                    }
                }
            }
            .frame(minHeight: 300)
        }
    }

    /// Whole month (按日) or the last 12 months (按月), so gaps stay visible.
    var xDomain: ClosedRange<Date> {
        if dimension == .day {
            return month...cal.date(byAdding: .month, value: 1, to: month)!
        }
        let end = cal.date(byAdding: .month, value: 1, to: startOfMonth(Date()))!
        return cal.date(byAdding: .month, value: -12, to: end)!...end
    }

    func tooltip(_ p: PeriodStat) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(dimension == .day ? p.date.formatted(.dateTime.month().day().weekday())
                                   : p.date.formatted(.dateTime.year().month()))
                .font(.caption).foregroundStyle(.secondary)
            Text("\(p.portions) 份 · \(p.feeds) 次").font(.callout.bold())
            if dimension == .month {
                Text(String(format: "日均 %.1f 份（%d 天）", Double(p.portions) / Double(max(p.days, 1)), p.days))
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .padding(8)
        .background(RoundedRectangle(cornerRadius: 10).fill(Theme.card).shadow(color: .black.opacity(0.12), radius: 4, y: 1))
    }
}

// MARK: - Calendar

struct CalendarGrid: View {
    let stats: HistoryStats
    let month: Date
    @Binding var selectedDay: Date?

    var body: some View {
        let days = stats.days(inMonth: month)
        let lead = (cal.component(.weekday, from: month) - cal.firstWeekday + 7) % 7
        let maxP = max(1, days.map { stats.dayStat($0).portions }.max() ?? 1)
        let cols = Array(repeating: GridItem(.flexible(), spacing: 6), count: 7)
        LazyVGrid(columns: cols, spacing: 6) {
            ForEach(["一", "二", "三", "四", "五", "六", "日"], id: \.self) {
                Text($0).font(.caption).foregroundStyle(.secondary)
            }
            ForEach(0..<lead, id: \.self) { _ in Color.clear.frame(height: 50) }
            ForEach(days, id: \.self) { day in
                cell(day, maxP: maxP)
            }
        }
    }

    func cell(_ day: Date, maxP: Int) -> some View {
        let covered = stats.covered(day)
        let s = stats.dayStat(day)
        let isToday = day == stats.today
        let r = Double(s.portions) / Double(maxP)
        let fill: Color = s.portions == 0 ? (covered ? Theme.chip : Theme.empty)
            : r <= 0.6 ? Theme.s1 : r <= 0.85 ? Theme.s2 : Theme.s3
        return VStack(spacing: 1) {
            Text("\(cal.component(.day, from: day))").font(Theme.num(14, .bold))
                .foregroundStyle(covered ? Theme.ink : Theme.emptyInk)
            Text(covered ? "\(s.portions) 份" : " ").font(.system(size: 10, weight: .bold))
                .foregroundStyle(s.portions > 0 ? Theme.ink : Theme.muted)
        }
        .frame(maxWidth: .infinity, minHeight: 50)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(fill))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous)
            .strokeBorder(selectedDay == day ? Theme.ink : isToday ? Theme.primary : .clear, lineWidth: 2))
        .contentShape(Rectangle())
        .onTapGesture { selectedDay = day }
        .popover(isPresented: Binding(get: { selectedDay == day }, set: { if !$0 { selectedDay = nil } }),
                 arrowEdge: .bottom) {
            DayDetail(day: day, records: stats.byDay[day] ?? [], covered: covered)
        }
        .help(covered ? "\(s.portions) 份 · \(s.feeds) 次" : "")
    }
}

struct DayDetail: View {
    let day: Date
    let records: [FeedRecord]
    let covered: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(day.formatted(.dateTime.month().day().weekday()) + " · \(records.reduce(0) { $0 + $1.portions }) 份")
                .font(.headline)
            if records.isEmpty {
                Text(covered ? "这天没有出粮记录" : "这天还没开始记录").foregroundStyle(.secondary)
            }
            ForEach(records.sorted { $0.date < $1.date }) { r in
                HStack(spacing: 10) {
                    Text(r.date.formatted(.dateTime.hour(.twoDigits(amPM: .omitted)).minute(.twoDigits)))
                        .font(Theme.num(17, .heavy))
                    Text("\(r.portions) 份")
                    if r.manual {
                        Text("手动").font(.system(size: 11, weight: .bold)).foregroundStyle(Theme.tagInk)
                            .padding(.horizontal, 8).padding(.vertical, 2)
                            .background(Capsule().fill(Theme.soft))
                    }
                    Spacer()
                }
            }
        }
        .padding(14)
        .frame(minWidth: 200)
    }
}
