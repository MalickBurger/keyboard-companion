import Charts
import CompanionCore
import SwiftUI

/// One quicker way at a time: where its key is, and whether it sticks. For both keyboards together, on all your Macs.
struct HabitsView: View {
    @EnvironmentObject private var model: CompanionModel
    @State private var hovered: String?

    private struct Found {
        let habit: Habit
        let keys: Habit.Keys?
        let progress: HabitProgress
    }

    var body: some View {
        let _ = model.totalsVersion
        let plan = model.habits
        let all = Habit.allCases.map { habit in
            Found(habit: habit, keys: model.bothTotals.keys(of: habit), progress: HabitProgress(habit, days: model.bothTotals.days(of: habit), since: plan.current == habit ? plan.since : nil))
        }
        let current = all.first { $0.habit == plan.current }
        Page(title: "Habits", note: "One quicker way at a time, until it sticks · both keyboards together") {
            now(current, stuck: current.map { plan.stuck($0.habit) != nil || $0.progress.state == .stuck } ?? false)
            HStack(alignment: .top, spacing: Theme.gap) {
                chart(current).frame(width: 640)
                VStack(spacing: Theme.gap) {
                    StatTile(title: "Before", value: current.map { rate($0.progress.before) } ?? "–", detail: "in every 1,000 presses")
                    StatTile(title: "Now", value: current?.progress.now.map(rate) ?? "–", detail: "your last \(HabitProgress.daysToTell) days of typing")
                    StatTile(title: "The quick way", value: current.map { times($0.progress.quick) } ?? "–", detail: plan.since.map { "since \(Words.shortDay($0))" } ?? " ")
                }
            }
            .frame(height: 278)
            list(all, plan: plan)
            found(model.bothTotals.foundRuns())
        }
    }

    // MARK: The one you are working on

    private func now(_ current: Found?, stuck: Bool) -> some View {
        let content = KeymapContent(model: model)
        let keys = current.flatMap { model.habitKeys($0.habit) }, layer = keys?.layer ?? 0
        return Card {
            HStack(alignment: .top, spacing: 24) {
                VStack(alignment: .leading, spacing: 8) {
                    Text(current?.habit.title ?? "Nothing yet").font(.system(size: 20, weight: .bold))
                    Text(keys?.steps ?? "After \(HabitProgress.daysToPick) days of typing, this page picks the detour that costs you the most presses.")
                        .fixedSize(horizontal: false, vertical: true)
                    if current?.habit == .words {
                        Text("Alacritty needs a few lines in its settings for this. They are on the Clipboard page.")
                            .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer(minLength: 0)
                    if let current {
                        Label(verdict(current.progress, stuck: stuck), systemImage: stuck ? "checkmark.circle.fill" : "circle.dotted")
                            .foregroundStyle(stuck ? Theme.good : Color.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                Board(keys: content.keys, unit: 40, gap: 4) { key in
                    let held = content.isHeld(key, on: layer), quick = keys?.quick.contains(content.position(key)) == true
                    LayerCap(legend: content.legend(key, on: layer), fill: quick ? Theme.good : held ? Theme.layer(layer) : Theme.key,
                             edge: quick || held ? .clear : Theme.keyEdge, ink: quick || held ? Theme.onColor : nil, size: 14)
                }
            }
        }
        .frame(height: 224)
    }

    private func verdict(_ progress: HabitProgress, stuck: Bool) -> String {
        if stuck { return "It stuck. Pick the next one below." }
        let tell = HabitProgress.daysToTell
        switch progress.state {
        case .early(let days): return "Day \(days) of \(tell). It sticks when you go the long way half as often as before."
        case .stuck, .notYet: return "Not yet: it sticks when you go the long way half as often as before."
        }
    }

    // MARK: How it goes

    private func chart(_ current: Found?) -> some View {
        let days = Array((current?.progress.days ?? []).suffix(14)), since = model.habits.since ?? "9"
        let goal = (current?.progress.before ?? 0) / 2
        return Card(title: current.map { "\($0.habit.detour), in every 1,000 presses" } ?? "How it goes",
                    info: "The last 14 days on which you typed \(HabitDay.enough) keys or more. The line is half of what it was before you started: when \(HabitProgress.daysToTell) days together stay under it, the habit has stuck. It starts counting the day after you started. \(note(current?.habit))") {
            Chart {
                ForEach(days, id: \.day) { day in
                    BarMark(x: .value("Day", day.day), y: .value("Times", day.rate), width: .fixed(24))
                        .foregroundStyle((day.day >= since ? Theme.data : Color.secondary.opacity(0.55)).opacity(hovered == nil || hovered == day.day ? 1 : 0.4))
                        .clipShape(UnevenRoundedRectangle(topLeadingRadius: 4, topTrailingRadius: 4))
                }
                if goal > 0 {
                    RuleMark(y: .value("Half of before", goal))
                        .foregroundStyle(Theme.good)
                        .lineStyle(StrokeStyle(lineWidth: 1.5, dash: [5, 4]))
                }
                if let hovered, let day = days.first(where: { $0.day == hovered }) {
                    RuleMark(x: .value("Day", hovered))
                        .foregroundStyle(.clear)
                        .annotation(position: .top, overflowResolution: .init(x: .fit, y: .fit)) {
                            ChartTip(title: Words.day(day.day), lines: ["\(times(day.detours)) the long way", "\(times(day.quick)) the quick way"])
                        }
                }
            }
            .chartXSelection(value: $hovered)
            .chartXAxis {
                AxisMarks(values: days.map(\.day)) { value in
                    AxisValueLabel { Text(Words.weekday(value.as(String.self) ?? "")) }
                }
            }
            .chartYAxis { quietAxis { $0.formatted(.number.precision(.fractionLength(0...1))) } }
        }
    }

    private func note(_ habit: Habit?) -> String {
        switch habit {
        case .words: "One or two arrow presses are often right, so they never go away altogether."
        case .lines: "Three words are sometimes just what you want, so they never go away altogether."
        case .deleting: "The first Backspace after a slip is left out: that one is right."
        case .deletingLines: "It counts words deleted one after the other, and lines selected to delete them."
        case .selecting: "It counts the presses of Shift with an arrow, three or more in a row, and words selected from one end to the other."
        case .numbers: "The quick way is every number that ended without the key."
        case nil: ""
        }
    }

    // MARK: All of them

    private func list(_ all: [Found], plan: HabitPlan) -> some View {
        Card(title: "All of them", info: "What each would save on a usual day, going by how many presses you make in a row. On days without that count, half of the arrows and Backspaces are taken to have been the right key.") {
            VStack(spacing: 0) {
                ForEach(all, id: \.habit) { found in
                    HStack(spacing: 12) {
                        Text(found.habit.title).fontWeight(.semibold).frame(width: 220, alignment: .leading)
                        Text(worth(found)).foregroundStyle(.secondary)
                        Spacer(minLength: 8)
                        state(found, plan: plan).frame(width: 170, alignment: .trailing)
                    }
                    .font(.callout)
                    .lineLimit(1)
                    .frame(height: 36)
                    if found.habit != all.last?.habit { Divider() }
                }
            }
        }
        .frame(height: 24 + 12 + 32 + CGFloat(all.count) * 37)
    }

    private func worth(_ found: Found) -> String {
        guard found.progress.days.count >= HabitProgress.daysToPick else { return "Not enough typing yet to tell" }
        return found.progress.worth < HabitPlan.worthwhile ? "You hardly ever go the long way" : "Saves about \(found.progress.worth.formatted()) presses a day"
    }

    // MARK: What nobody thought of

    private func found(_ runs: [FoundRun]) -> some View {
        Card(title: "Found in your typing", info: "Keys you press one after the other time and again, that no habit above covers, in the last 7 days. Only keys that type nothing are looked at, such as arrows and shortcuts: what you type is never part of it. A run can get a key of its own in the keymap; ask Claude for it.") {
            ZStack(alignment: .topLeading) {
                Text(!model.bothTotals.hasRuns ? "The keyboards count this from the new firmware on. You can update them on the Firmware page."
                    : model.bothTotals.runs(.week).days < HabitProgress.daysToPick ? "After \(HabitProgress.daysToPick) days of typing, what you do most shows up here."
                    : "Nothing stands out. No run costs you \(HabitPlan.worthwhile) presses a day.")
                    .font(.callout).foregroundStyle(.secondary).padding(.top, 6)
                    .opacity(runs.isEmpty ? 1 : 0)
                    .accessibilityHidden(!runs.isEmpty)
                VStack(spacing: 0) {
                    ForEach(runs) { run in
                        HStack(spacing: 12) {
                            HStack(spacing: 5) {
                                ForEach(Array(run.pattern.steps.enumerated()), id: \.offset) { _, step in
                                    LayerCap(legend: Legend(Keycodes.label(step.key)), size: 14).frame(width: 46, height: 36)
                                }
                                if run.quicker == .hold { Text("\(run.length) in a row").foregroundStyle(.secondary).padding(.leading, 4) }
                            }
                            .frame(width: 220, alignment: .leading)
                            Text(times(run.times) + " a day").frame(width: 130, alignment: .leading)
                            Text(run.quicker == .hold ? "Hold it down and it repeats: saves about \(run.saves.formatted()) presses" : "One key for all of it would save about \(run.saves.formatted()) presses")
                                .foregroundStyle(.secondary)
                            Spacer(minLength: 0)
                        }
                        .font(.callout)
                        .lineLimit(1)
                        .frame(height: 48)
                        if run.id != runs.last?.id { Divider() }
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .topLeading)
        }
    }

    @ViewBuilder private func state(_ found: Found, plan: HabitPlan) -> some View {
        if found.keys?.isOffered != true {
            Text("Needs the new firmware").foregroundStyle(.secondary)
        } else if let day = plan.stuck(found.habit) {
            Label("Stuck since \(Words.shortDay(day))", systemImage: "checkmark").foregroundStyle(Theme.good)
        } else if plan.current == found.habit {
            Text("Working on it").foregroundStyle(.secondary)
        } else {
            Button("Work on this") { model.startHabit(found.habit) }
        }
    }

    private func rate(_ value: Double) -> String { value.formatted(.number.precision(.fractionLength(value < 10 ? 1 : 0))) }
    private func times(_ n: Int) -> String { n == 1 ? "1 time" : "\(n.formatted()) times" }
}

extension CompanionModel {
    /// Where the keys of a habit are on the keyboard in use, or on the other one until its firmware has them.
    func habitKeys(_ habit: Habit) -> Habit.Keys? {
        let here = totals(inUse).keys(of: habit)
        return here?.isOffered == true ? here : bothTotals.keys(of: habit) ?? here
    }
}
