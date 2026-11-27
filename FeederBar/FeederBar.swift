import SwiftUI
import AppKit

// MARK: - Bridge to feeder.py (bundled in Resources)

struct Meal: Identifiable, Equatable {
    let id = UUID()
    var days: Set<Int>      // 0 = 周一 ... 6 = 周日
    var hour: Int
    var minute: Int
    var portions: Int
    var enabled: Bool

    init(days: Set<Int>, hour: Int, minute: Int, portions: Int, enabled: Bool) {
        self.days = days; self.hour = hour; self.minute = minute
        self.portions = portions; self.enabled = enabled
    }

    init?(json: [String: Any]) {
        guard let h = json["hour"] as? Int, let m = json["minute"] as? Int,
              let p = json["portions"] as? Int else { return nil }
        days = Set((json["days"] as? [Int]) ?? [])
        hour = h; minute = m; portions = p
        enabled = (json["enabled"] as? Bool) ?? true
    }

    var json: [String: Any] {
        ["days": days.sorted(), "hour": hour, "minute": minute,
         "portions": portions, "enabled": enabled]
    }

    func sameContent(as o: Meal) -> Bool {
        days == o.days && hour == o.hour && minute == o.minute
            && portions == o.portions && enabled == o.enabled
    }

    static let dayNames = ["一", "二", "三", "四", "五", "六", "日"]
    var daysText: String {
        if days.count == 7 { return "每天" }
        if days == [0, 1, 2, 3, 4] { return "工作日" }
        if days == [5, 6] { return "周末" }
        return "周" + days.sorted().map { Meal.dayNames[$0] }.joined(separator: "、")
    }
    var timeText: String { String(format: "%02d:%02d", hour, minute) }
}

enum Feeder {
    static let configPath = NSString(string: "~/.config/tuya-feeder/config.json").expandingTildeInPath

    static func run(_ args: [String]) async -> [String: Any] {
        await Task.detached {
            guard let script = Bundle.main.path(forResource: "feeder", ofType: "py") else {
                return ["ok": false, "error": "App 里缺少 feeder.py"]
            }
            let p = Process()
            p.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
            p.arguments = [script] + args
            let out = Pipe()
            p.standardOutput = out
            p.standardError = Pipe()
            do { try p.run() } catch {
                return ["ok": false, "error": "无法运行 python3: \(error.localizedDescription)"]
            }
            let data = out.fileHandleForReading.readDataToEndOfFile()
            p.waitUntilExit()
            let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
            return obj ?? ["ok": false, "error": String(data: data, encoding: .utf8) ?? "无输出"]
        }.value
    }

    /// Schedule editing stays off until the meal_plan byte layout is confirmed
    /// for this device (config key "plan_editing": true).
    static var planEditingEnabled: Bool {
        guard let d = FileManager.default.contents(atPath: configPath),
              let o = (try? JSONSerialization.jsonObject(with: d)) as? [String: Any] else { return false }
        return (o["plan_editing"] as? Bool) ?? false
    }
}

// MARK: - Model

@MainActor
final class FeederModel: ObservableObject {
    @Published var name = "宠物喂食器"
    @Published var online: Bool?
    @Published var status: [String: Any] = [:]
    @Published var meals: [Meal] = []
    @Published var savedMeals: [Meal] = []
    @Published var history: [FeedRecord] = []
    @Published var historySyncedAt: Date?
    @Published var busy = false
    @Published var message: String?
    @Published var isError = false
    @Published var customPortions = 1
    @Published var lastRefresh: Date?

    var planDirty: Bool {
        meals.count != savedMeals.count || !zip(meals, savedMeals).allSatisfy { $0.sameContent(as: $1) }
    }

    func flash(_ text: String, error: Bool = false) {
        message = text; isError = error
        if !error {
            Task { try? await Task.sleep(nanoseconds: 4_000_000_000); if self.message == text { self.message = nil } }
        }
    }

    func refresh() async {
        busy = true; defer { busy = false }
        let r = await Feeder.run(["status"])
        guard r["ok"] as? Bool == true else {
            flash(r["error"] as? String ?? "读取失败", error: true); return
        }
        if let n = r["name"] as? String { name = n }
        online = r["online"] as? Bool
        status = r["status"] as? [String: Any] ?? [:]
        if let ms = r["meals"] as? [[String: Any]] {
            let parsed = ms.compactMap(Meal.init(json:))
            if !planDirty || savedMeals.isEmpty { meals = parsed }
            savedMeals = parsed
        }
        lastRefresh = Date()
        if !isError { message = nil }
        await syncHistory()
    }

    init() {
        // Cloud logs only go back ~7 days, so keep the local archive topped up even
        // when the panel is never opened.
        Task { [weak self] in
            await self?.loadHistory(cached: true)
            while !Task.isCancelled {
                await self?.syncHistory()
                try? await Task.sleep(nanoseconds: 3 * 3600 * 1_000_000_000)
            }
        }
    }

    func syncHistory() async { await loadHistory(cached: false) }

    private func loadHistory(cached: Bool) async {
        let r = await Feeder.run(cached ? ["history", "--cached"] : ["history"])
        guard r["ok"] as? Bool == true, let recs = r["records"] as? [[String: Any]] else { return }
        history = recs.compactMap(FeedRecord.init(json:))
        if let s = r["synced_at"] as? Double, s > 0 { historySyncedAt = Date(timeIntervalSince1970: s / 1000) }
    }

    enum FeedPhase { case idle, sending, done, failed }
    @Published var feedPhase = FeedPhase.idle

    func feed(_ n: Int) async {
        guard feedPhase == .idle else { return }
        feedPhase = .sending
        let r = await Feeder.run(["feed", String(n)])
        let ok = r["ok"] as? Bool == true
        feedPhase = ok ? .done : .failed
        if !ok { flash(r["error"] as? String ?? "喂食失败", error: true) }
        try? await Task.sleep(nanoseconds: 3_000_000_000)
        feedPhase = .idle
        if ok {
            try? await Task.sleep(nanoseconds: 3_000_000_000)
            await refresh()
        }
    }

    func savePlan() async {
        guard let data = try? JSONSerialization.data(withJSONObject: meals.map(\.json)),
              let s = String(data: data, encoding: .utf8) else { return }
        busy = true; defer { busy = false }
        let r = await Feeder.run(["plan-set", s])
        if r["ok"] as? Bool == true {
            savedMeals = meals
            flash("定时计划已保存")
        } else {
            flash(r["error"] as? String ?? "保存失败", error: true)
        }
    }
}

// Views live in Panel.swift (menu bar panel) and History.swift (history window).

@main
struct FeederBarApp: App {
    @StateObject private var model = FeederModel()

    var body: some Scene {
        MenuBarExtra {
            PanelView(model: model)
        } label: {
            Image(systemName: "pawprint.fill")
        }
        .menuBarExtraStyle(.window)

        Window("投喂记录", id: "history") {
            HistoryView(model: model)
        }
        .defaultSize(width: 560, height: 620)
        .windowResizability(.contentMinSize)
        .defaultLaunchBehavior(.suppressed)   // don't pop up at login
        .restorationBehavior(.disabled)
    }
}
