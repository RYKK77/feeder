import SwiftUI
import AppKit

private let cal = Calendar.current
private func hm(_ h: Int, _ m: Int) -> String { String(format: "%02d:%02d", h, m) }
private let weekChars = ["日", "一", "二", "三", "四", "五", "六"]

private func mealKind(_ hour: Int) -> (name: String, symbol: String) {
    switch hour {
    case ..<10: return ("早餐", "sunrise.fill")
    case ..<14: return ("午餐", "sun.max.fill")
    case ..<18: return ("下午", "sunset.fill")
    default: return ("晚餐", "moon.fill")
    }
}

// MARK: - Panel

struct PanelView: View {
    @ObservedObject var model: FeederModel
    @State private var editing = Feeder.planEditingEnabled
    @State private var portions = 1
    @State private var openMeal: UUID?
    @Environment(\.openWindow) private var openWindow

    private var todayRecords: [FeedRecord] { model.history.filter { cal.isDateInToday($0.date) } }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            header
            todayCard
            feedCard
            if let msg = model.message {
                Text(msg).font(.caption).foregroundStyle(model.isError ? Theme.err : Theme.okText)
                    .fixedSize(horizontal: false, vertical: true)
            }
            planCard
            bottomRow
            footer
        }
        .padding(12)
        .frame(width: 340)
        .background(Theme.bg)
        .foregroundStyle(Theme.ink)
        .task { editing = Feeder.planEditingEnabled; await model.refresh() }
    }

    // MARK: header

    var title: String {
        let p = todayRecords.reduce(0) { $0 + $1.portions }
        return p == 0 ? "橘猫还没开饭" : p >= 3 ? "橘猫今天吃得不错" : "橘猫今天吃了一点"
    }

    var header: some View {
        HStack(alignment: .center, spacing: 10) {
            Image(nsImage: Theme.cat).resizable().interpolation(.high).frame(width: 38, height: 35)
                .accessibilityLabel("橘猫插画")
            VStack(alignment: .leading, spacing: 1) {
                Text(title).font(.system(size: 15, weight: .heavy))
                statusLine
            }
            Spacer(minLength: 0)
            Button { Task { await model.refresh() } } label: {
                Group {
                    if model.busy { ProgressView().controlSize(.small) }
                    else { Image(systemName: "arrow.clockwise").font(.system(size: 13, weight: .bold)) }
                }
                .frame(width: 28, height: 28)
                .background(Circle().fill(Theme.card))
            }
            .buttonStyle(.plain).disabled(model.busy).help("刷新")
        }
    }

    var statusLine: some View {
        let online = model.online
        let fs = ["standby": "待机中", "feeding": "出粮中", "done": "刚出完粮"][model.status["feed_state"] as? String ?? ""]
        let text = online == nil ? "读取中…" : "喂食器\(online! ? "在线" : "离线")" + (fs.map { " · " + $0 } ?? "")
        return HStack(spacing: 5) {
            Circle().frame(width: 6, height: 6)
            Text(text)
        }
        .font(.system(size: 11, weight: .medium))
        .foregroundStyle(online == false ? Theme.err : Theme.okText)
    }

    // MARK: today

    var todayCard: some View {
        let recs = todayRecords
        let p = recs.reduce(0) { $0 + $1.portions }
        return VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline, spacing: 4) {
                Text("今天已吃").font(.caption).foregroundStyle(Theme.muted)
                Text("\(p)").font(Theme.num(22, .black))
                Text("份").font(.system(size: 13, weight: .bold))
                Spacer()
                if let last = recs.last {
                    Text("共 \(recs.count) 次 · 最近 \(last.date.formatted(.dateTime.hour(.twoDigits(amPM: .omitted)).minute(.twoDigits)))")
                        .font(.caption).foregroundStyle(Theme.muted)
                } else {
                    Text("还没有出粮记录").font(.caption).foregroundStyle(Theme.muted)
                }
            }
            ticks
        }
        .card(radius: 16, padding: 10)
    }

    /// Today's meals: done = a feed within -5…+20 min of the slot.
    var ticks: some View {
        let now = Date()
        let wd = (cal.component(.weekday, from: now) + 5) % 7  // 0 = 周一
        let todays = model.savedMeals.filter { $0.days.contains(wd) }.sorted { ($0.hour, $0.minute) < ($1.hour, $1.minute) }
        let recs = todayRecords
        return HStack(spacing: 6) {
            if todays.isEmpty {
                Text("今天没有定时餐次").font(.caption).foregroundStyle(Theme.muted)
            }
            ForEach(todays) { m in
                let at = cal.date(bySettingHour: m.hour, minute: m.minute, second: 0, of: now)!
                let state: (String, Color, Color) = {
                    if !m.enabled { return ("minus", Theme.muted, Theme.empty) }
                    if at > now { return ("clock", Theme.muted, Theme.empty) }
                    if recs.contains(where: { $0.date >= at.addingTimeInterval(-300) && $0.date <= at.addingTimeInterval(1200) }) {
                        return ("checkmark", Theme.primary, Theme.soft)
                    }
                    return ("exclamationmark", Theme.muted, Theme.empty)
                }()
                HStack(spacing: 3) {
                    Image(systemName: state.0).font(.system(size: 9, weight: .heavy)).foregroundStyle(state.1)
                    Text(m.timeText).font(Theme.num(12, .heavy))
                        .foregroundStyle(state.2 == Theme.soft ? Theme.ink : Theme.muted)
                }
                .frame(maxWidth: .infinity).padding(.vertical, 5)
                .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(state.2))
            }
        }
    }

    // MARK: feed

    var feedCard: some View {
        let phase = model.feedPhase
        let (fill, ring, symbol, label): (Color, Color, String, String) = {
            switch phase {
            case .sending: return (Theme.busy, Theme.busyRing, "pawprint.fill", "出粮中…")
            case .done: return (Theme.ok, Theme.okRing, "checkmark", "已出粮")
            case .failed: return (Theme.err, Theme.errRing, "exclamationmark", "没喂上")
            case .idle: return (Theme.primary, Theme.ring, "pawprint.fill", "喂 \(portions) 份")
            }
        }()
        return HStack(spacing: 12) {
            Button { Task { await model.feed(portions) } } label: {
                VStack(spacing: 1) {
                    Image(systemName: symbol).font(.system(size: 18, weight: .heavy))
                    Text(label).font(.system(size: 12, weight: .black))
                }
                .foregroundStyle(.white)
                .frame(width: 72, height: 72)
                .background(Circle().fill(fill))
                .overlay(Circle().strokeBorder(ring, lineWidth: 5))
                .shadow(color: phase == .idle ? Theme.primary.opacity(0.3) : .clear, radius: 6, y: 3)
                .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .disabled(phase != .idle)
            .accessibilityLabel("立即喂食 \(portions) 份")

            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 4) {
                    ForEach(1...4, id: \.self) { n in
                        Button("\(n)份") { portions = n }
                            .buttonStyle(Pill(fill: n == portions ? Theme.ink : Theme.bg,
                                              ink: n == portions ? Theme.bg : Theme.ink, height: 28))
                    }
                }
                Stepper(value: $portions, in: 1...12) {
                    Text("更多：\(portions) 份").font(.caption).foregroundStyle(Theme.muted)
                }
                .controlSize(.mini)
            }
        }
        .card(radius: 18, padding: 10)
    }

    // MARK: plan

    var planCard: some View {
        let on = model.savedMeals.filter(\.enabled)
        let allDaily = on.allSatisfy { $0.days.count == 7 }
        let summary = on.isEmpty ? "没有开启的餐次" : "\(on.count) 餐开启 · "
            + (allDaily ? "每天 \(on.reduce(0) { $0 + $1.portions }) 份" : "每周 \(on.reduce(0) { $0 + $1.portions * $1.days.count }) 份")
        return VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .firstTextBaseline) {
                Text("定时计划").font(.system(size: 13, weight: .heavy))
                Text(summary).font(.caption).foregroundStyle(Theme.muted)
                Spacer()
                if editing {
                    Button {
                        let m = Meal(days: Set(0..<7), hour: 12, minute: 0, portions: 1, enabled: true)
                        model.meals.append(m); openMeal = m.id
                    } label: { Label("添加", systemImage: "plus").font(.system(size: 12, weight: .bold)) }
                        .buttonStyle(Pill(fill: Theme.ink, ink: Theme.bg, height: 26))
                        .disabled(model.meals.count >= 10)
                }
            }
            if model.meals.isEmpty {
                Text("没有定时计划").font(.caption).foregroundStyle(Theme.muted)
            }
            ForEach($model.meals) { $meal in
                MealRow(meal: $meal, editable: editing, open: openMeal == meal.id,
                        onToggleOpen: { openMeal = openMeal == meal.id ? nil : meal.id },
                        onDelete: { model.meals.removeAll { $0.id == meal.id } })
            }
            if !editing {
                Text("定时计划为只读（配置文件里 plan_editing 为 false）。").font(.caption2).foregroundStyle(Theme.muted)
            } else if model.planDirty {
                HStack {
                    Button("放弃修改") { model.meals = model.savedMeals; openMeal = nil }
                        .buttonStyle(Pill(fill: Theme.chip, ink: Theme.ink, height: 32))
                    Spacer()
                    Button("保存到喂食器") { Task { await model.savePlan(); openMeal = nil } }
                        .buttonStyle(Pill(fill: Theme.primary, ink: .white, height: 32))
                        .disabled(model.busy)
                }
                .padding(.top, 2)
            }
        }
        .card(radius: 18, padding: 10)
    }

    // MARK: bottom row

    var bottomRow: some View {
        let now = Date()
        var next: (Meal, Date, Int)?
        for off in 0..<8 where next == nil {
            let d = cal.date(byAdding: .day, value: off, to: cal.startOfDay(for: now))!
            let w = (cal.component(.weekday, from: d) + 5) % 7
            next = model.savedMeals.filter { $0.enabled && $0.days.contains(w) }
                .map { ($0, cal.date(bySettingHour: $0.hour, minute: $0.minute, second: 0, of: d)!, off) }
                .filter { $0.1 > now }.min { $0.1 < $1.1 }
        }
        return HStack(spacing: 6) {
            Image(systemName: "clock").font(.system(size: 11, weight: .semibold)).foregroundStyle(Theme.muted)
            if let (m, at, off) = next {
                let when = off == 0 ? "今天" : off == 1 ? "明天" : "周" + weekChars[cal.component(.weekday, from: at) - 1]
                Text("下一餐").font(.caption).foregroundStyle(Theme.muted)
                Text(when).font(.system(size: 12, weight: .bold))
                Text(m.timeText).font(Theme.num(13, .heavy))
                Text("· \(m.portions) 份").font(.caption).foregroundStyle(Theme.muted)
            } else {
                Text(model.savedMeals.isEmpty ? "下一餐 –" : "没有开启的餐次").font(.caption).foregroundStyle(Theme.muted)
            }
            Spacer(minLength: 4)
            Button {
                openWindow(id: "history")
                NSApp.activate(ignoringOtherApps: true)
            } label: {
                Label("日历与趋势", systemImage: "calendar").font(.system(size: 12, weight: .bold))
            }
            .buttonStyle(Pill(fill: Theme.soft, ink: Theme.primary, height: 26))
        }
        .card(radius: 14, padding: 8)
    }

    var footer: some View {
        HStack {
            Button("配置文件") { NSWorkspace.shared.open(URL(fileURLWithPath: Feeder.configPath)) }
            Spacer()
            if let t = model.lastRefresh {
                Text("更新于 " + t.formatted(date: .omitted, time: .shortened)).font(.caption2).foregroundStyle(Theme.muted)
            }
            Spacer()
            Button("退出") { NSApp.terminate(nil) }
        }
        .buttonStyle(.borderless).font(.caption).foregroundStyle(Theme.muted)
    }
}

// MARK: - One meal

struct MealRow: View {
    @Binding var meal: Meal
    let editable: Bool
    let open: Bool
    let onToggleOpen: () -> Void
    let onDelete: () -> Void

    var body: some View {
        let k = mealKind(meal.hour)
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Image(systemName: k.symbol).font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(meal.enabled ? Theme.primary : Theme.muted)
                    .frame(width: 24, height: 24)
                    .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(meal.enabled ? Theme.soft : Theme.chip))
                Button(action: onToggleOpen) {
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Text(meal.timeText).font(Theme.num(16, .heavy))
                            .foregroundStyle(meal.enabled ? Theme.ink : Theme.muted)
                        Text("\(k.name) · \(meal.daysText) · \(meal.portions) 份\(meal.enabled ? "" : " · 已关闭")")
                            .font(.caption2).foregroundStyle(Theme.muted).lineLimit(1)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain).disabled(!editable)
                Toggle("", isOn: $meal.enabled).labelsHidden().toggleStyle(.switch)
                    .controlSize(.mini).tint(Theme.ok).disabled(!editable)
            }
            if open && editable {
                HStack(spacing: 8) {
                    Text("时间").font(.caption).foregroundStyle(Theme.muted)
                    Stepper(value: $meal.hour, in: 0...23) { Text(String(format: "%02d 时", meal.hour)).font(Theme.num(12, .bold)) }
                    Stepper(value: $meal.minute, in: 0...59, step: 5) { Text(String(format: "%02d 分", meal.minute)).font(Theme.num(12, .bold)) }
                }
                .controlSize(.small)
                HStack(spacing: 8) {
                    Text("份数").font(.caption).foregroundStyle(Theme.muted)
                    Stepper(value: $meal.portions, in: 1...12) { Text("\(meal.portions) 份").font(Theme.num(12, .bold)) }
                        .controlSize(.small)
                    Spacer()
                    Button(role: .destructive, action: onDelete) { Text("删除这一餐").font(.caption) }
                        .buttonStyle(.borderless).foregroundStyle(Theme.err)
                }
                HStack(spacing: 4) {
                    ForEach(0..<7) { d in
                        let on = meal.days.contains(d)
                        Button(Meal.dayNames[d]) {
                            if on { if meal.days.count > 1 { meal.days.remove(d) } } else { meal.days.insert(d) }
                        }
                        .buttonStyle(Pill(fill: on ? Theme.primary : Theme.chip, ink: on ? .white : Theme.ink, height: 26))
                    }
                }
            }
        }
        .padding(.horizontal, 8).padding(.vertical, 5)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous)
            .fill(meal.enabled ? Theme.bg.opacity(0.6) : Theme.empty))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous)
            .strokeBorder(open ? Theme.ring : .clear, lineWidth: 2))
    }
}
