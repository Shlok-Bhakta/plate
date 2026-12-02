// Workout building blocks: the set buttons you tap through a workout (work sets and warm-ups), the small set
// pills of the history card, the plates-per-side strip, the weight editor sheet, and the effort sheet (a
// hold's timer, or a max effort's count).
import SwiftUI

// MARK: - Set button

/// What a set shows, so every look means one thing: to do (gray, "–/5"), next (outlined), done at its target
/// (filled, "5/5" ✓) or short of it (tinted, "3/5" −2).
enum SetLook: Equatable {
    case todo, next, done, short(Int)

    init(_ s: WorkoutSet, isNext: Bool) {
        if let reps = s.reps { self = s.isMissed ? .short(s.target - reps) : .done }
        else { self = isNext ? .next : .todo }
    }
}

/// A work set, LiftLog-style: reps over target on top (tap: done at the target, again: a rep off, past 1:
/// empty), and its weight underneath (tap: change it). Long-press for exact reps. A hold shows seconds and a
/// max effort what it has to beat; tapping either opens the effort sheet instead. Bodyweight shows "BW" (or
/// the load added) underneath, a hold "hold" and a timed max effort its limit.
struct SetButton: View {
    var workSet: WorkoutSet
    var kind: ExerciseKind = .weight
    var isNext: Bool
    /// Never beaten at this weight for these reps (Training.records).
    var isRecord = false
    var weight: String
    var unit: String
    var tap: () -> Void
    /// nil when there's no load to change (a hold, a max effort).
    var editWeight: (() -> Void)?

    @State private var taps = 0
    private var look: SetLook { SetLook(workSet, isNext: isNext) }

    var body: some View {
        VStack(spacing: 2) {
            Button {
                taps += 1
                tap()
            } label: {
                VStack(spacing: 1) {
                    HStack(alignment: .firstTextBaseline, spacing: 0) {
                        Text(workSet.reps.map(String.init) ?? (workSet.max ? "MAX" : "–"))
                            .numberFont(workSet.max && !workSet.isDone ? 17 : 22, workSet.isDone ? .bold : .medium, relativeTo: .title3)
                            .contentTransition(.numericText(countsDown: true))
                        if !workSet.max {
                            Text("/\(workSet.target)").numberFont(14, .medium, relativeTo: .footnote).opacity(0.7)
                        }
                        if kind == .hold && (workSet.isDone || !workSet.max) {
                            Text("s").numberFont(14, .medium, relativeTo: .footnote).opacity(0.7)
                        }
                    }
                    .lineLimit(1).minimumScaleFactor(0.7)
                    status.frame(height: 14)
                }
                .foregroundStyle(ink)
                .frame(maxWidth: .infinity, minHeight: 54)
                .background(fill, in: UnevenRoundedRectangle(topLeadingRadius: 14, bottomLeadingRadius: 4,
                                                             bottomTrailingRadius: 4, topTrailingRadius: 14, style: .continuous))
                .overlay {
                    UnevenRoundedRectangle(topLeadingRadius: 14, bottomLeadingRadius: 4, bottomTrailingRadius: 4,
                                           topTrailingRadius: 14, style: .continuous)
                        .strokeBorder(stroke, lineWidth: 2)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(SetPress())
            .animation(.bouncy(duration: 0.3), value: workSet.reps)
            .sensoryFeedback(.impact(weight: .light), trigger: taps)
            .accessibilityLabel(accessibility)
            .accessibilityHint(kind == .hold || workSet.max ? "Opens the timer and count"
                               : workSet.isDone ? "Tap to take off a rep" : "Tap when you've done it")

            Button { editWeight?() } label: {
                Text(TwoTone(weight, unit.isEmpty ? "" : " \(unit)"))
                    .numberFont(13, .semibold, relativeTo: .footnote)
                    .lineLimit(1).minimumScaleFactor(0.7)
                    .foregroundStyle(editWeight == nil ? Palette.secondaryLabel : Palette.label)
                    .frame(maxWidth: .infinity, minHeight: 28)
                    .background(Palette.chip, in: UnevenRoundedRectangle(topLeadingRadius: 4, bottomLeadingRadius: 12,
                                                                        bottomTrailingRadius: 12, topTrailingRadius: 4,
                                                                        style: .continuous))
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(editWeight == nil)
            .accessibilityLabel("\(weight) \(unit)")
            .accessibilityHint(editWeight == nil ? "" : kind == .bodyweight ? "Adds weight" : "Changes the weight")
        }
    }

    @ViewBuilder private var status: some View {
        if workSet.max {
            if workSet.isRecord { Text("NEW BEST").font(.system(size: 9, weight: .heavy)).tracking(0.4) }
            else if workSet.isDone { Image(systemName: "checkmark").font(.system(size: 10, weight: .heavy)) }
            else if workSet.target > 0 { Text("BEAT \(Training.amount(workSet.target, kind))").numberFont(9, .bold, relativeTo: .caption2) }
            else { Text("BASELINE").font(.system(size: 9, weight: .bold)).tracking(0.4) }
        } else {
            switch look {
            case .todo: EmptyView()
            case .next: Text("NEXT").font(.system(size: 9, weight: .bold)).tracking(0.6)
            case .done where isRecord: Text("PR").font(.system(size: 9, weight: .heavy)).tracking(0.6)
            case .done: Image(systemName: "checkmark").font(.system(size: 10, weight: .heavy))
            case .short(let n): Text("−\(n)").numberFont(11, .bold, relativeTo: .caption2)
            }
        }
    }

    private var fill: Color {
        switch look {
        case .todo, .next: Palette.chip
        case .done: Palette.accent
        case .short: Palette.accent.opacity(0.2)
        }
    }
    private var stroke: Color {
        switch look {
        case .next, .short: Palette.accent
        case .todo, .done: .clear
        }
    }
    private var ink: Color {
        switch look {
        case .todo: Palette.secondaryLabel
        case .next: Palette.label
        case .done: .white
        case .short: Palette.accentInk
        }
    }
    private var accessibility: String {
        let units = kind == .hold ? "seconds" : "reps"
        if workSet.max {
            let best = workSet.target > 0 ? ", best \(workSet.target) \(units)" : ""
            return workSet.reps.map { "Max effort, \($0) \(units)" + (workSet.isRecord ? ", new best" : "") }
                ?? "Max effort, not done\(best)"
        }
        switch look {
        case .todo, .next: return "Set, \(workSet.target) \(units), not done" + (look == .next ? ", next" : "")
        case .done: return "Set, \(workSet.reps ?? workSet.target) of \(workSet.target) \(units), done" + (isRecord ? ", personal record" : "")
        case .short(let n): return "Set, \(workSet.reps ?? 0) of \(workSet.target) \(units), \(n) short"
        }
    }
}

/// A warm-up: optional, and not counted in the workout's progress. Tap to tick it off (again to untick).
struct WarmupChip: View {
    var workSet: WorkoutSet
    var weight: String
    var tap: () -> Void

    var body: some View {
        Button(action: tap) {
            HStack(spacing: 3) {
                if workSet.isDone { Image(systemName: "checkmark").font(.system(size: 10, weight: .heavy)) }
                Text("\(weight)×\(workSet.reps ?? workSet.target)").numberFont(13, .semibold, relativeTo: .footnote)
            }
            .foregroundStyle(workSet.isDone ? Palette.accentInk : Palette.secondaryLabel)
            .padding(.horizontal, 10)
            .frame(minHeight: 30)
            .background(workSet.isDone ? Palette.accent.opacity(0.18) : Palette.chip, in: .capsule)
            .contentShape(Capsule())
        }
        .buttonStyle(SetPress())
        .sensoryFeedback(.selection, trigger: workSet.isDone)
        .accessibilityLabel("Warm-up, \(weight) for \(workSet.target), \(workSet.isDone ? "done" : "not done")")
    }
}

/// A quick squash on press, so a tap feels physical.
private struct SetPress: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.92 : 1)
            .animation(.snappy(duration: 0.15), value: configuration.isPressed)
    }
}

// MARK: - History pills

/// A done set in the history card: its reps (a hold's time) on a tinted rounded square, starred when a max
/// effort beat the best before it or a lift set a record.
struct SetPill: View {
    var workSet: WorkoutSet
    var kind: ExerciseKind = .weight
    var isRecord = false
    var body: some View {
        HStack(spacing: 2) {
            if workSet.isRecord || isRecord { Image(systemName: "star.fill").font(.system(size: 9, weight: .bold)) }
            Text(workSet.reps.map { Training.amount($0, kind) } ?? "–")
        }
        .numberFont(15, .semibold, relativeTo: .subheadline)
        .foregroundStyle(workSet.isDone && !workSet.isMissed ? .white : Palette.accentInk)
        .padding(.horizontal, 6)
        .frame(minWidth: 30, minHeight: 28)
        .background(workSet.isDone && !workSet.isMissed ? Palette.accent : Palette.accent.opacity(0.16),
                    in: .rect(cornerRadius: 9, style: .continuous))
    }
}

// MARK: - Plates

/// The compact loading instruction shown beneath every barbell set, including every warm-up.
struct PlateBreakdownLabel: View {
    var kg: Double
    var unit: BodyWeightUnit
    @AppStorage(Training.smallestPlateKey) private var smallestPlate = 0.0

    var body: some View {
        if let text = Training.plateBreakdown(kg, unit: unit, smallestPlate: smallestPlate) {
            Text(text)
                .font(.caption2.weight(.medium))
                .foregroundStyle(.secondary)
                .monospacedDigit()
                .lineLimit(2)
                .minimumScaleFactor(0.75)
                .multilineTextAlignment(.center)
                .frame(maxWidth: .infinity)
                .accessibilityLabel(text)
        }
    }
}

/// The plates for one side of the bar, drawn to scale-ish, with their numbers: "25 · 10 per side".
struct PlateStrip: View {
    var kg: Double
    var unit: BodyWeightUnit
    var showsLabel = true
    @AppStorage(Training.smallestPlateKey) private var smallestPlate = 0.0

    var body: some View {
        if let load = Training.platesPerSide(kg, unit: unit, smallestPlate: smallestPlate) {
            HStack(spacing: 8) {
                HStack(alignment: .center, spacing: 1.5) {
                    Capsule().fill(Palette.mineral.opacity(0.6)).frame(width: 14, height: 5)
                    ForEach(Array(load.plates.enumerated()), id: \.offset) { _, plate in
                        RoundedRectangle(cornerRadius: 2, style: .continuous)
                            .fill(Palette.mineral)
                            .frame(width: plate >= (unit == .lb ? 25 : 10) ? 7 : 5, height: height(plate))
                    }
                    Capsule().fill(Palette.mineral.opacity(0.6)).frame(width: 8, height: 5)
                }
                .frame(height: 34)
                if showsLabel {
                    Text(label(load)).font(.caption).foregroundStyle(.secondary).monospacedDigit().lineLimit(1)
                }
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(label(load))
        }
    }

    private func height(_ plate: Double) -> CGFloat {
        let biggest = unit == .lb ? 45.0 : 25.0
        return 12 + 22 * CGFloat(min(1, sqrt(plate / biggest)))
    }

    private func label(_ load: (plates: [Double], left: Double)) -> String {
        if load.plates.isEmpty { return load.left > 0.01 ? "\(Fmt.trim(load.left)) unavailable per side" : "Empty bar" }
        let plates = load.plates.map(Fmt.trim).joined(separator: " · ")
        return "\(plates) per side" + (load.left > 0.01 ? " (+\(Fmt.trim(load.left)))" : "")
    }
}

// MARK: - Weight editor

/// A set's weight: big steppers by the exercise's increment, a field for exact numbers, the plates it takes,
/// and which sets it changes (this one, the ones after it not done yet, or all of them).
struct WeightEditor: View {
    var title: String
    var subtitle: String
    var kg: Double
    var stepKg: Double
    var scope: Training.WeightScope
    var plates = true
    var save: (Double, Training.WeightScope) -> Void

    @Environment(\.units) private var units
    @Environment(\.dismiss) private var dismiss
    @State private var value: Double = 0
    @State private var text = ""
    @State private var applies: Training.WeightScope = .remaining
    @FocusState private var typing: Bool

    private var unit: BodyWeightUnit { units.weight }
    private var step: Double { max(0.5, (unit.fromKg(stepKg) * 4).rounded() / 4) }

    var body: some View {
        NavigationStack {
            VStack(spacing: Space.l) {
                HStack(spacing: Space.l) {
                    stepButton("minus") { set(value - step) }
                    VStack(spacing: 0) {
                        TextField("0", text: $text)
                            .keyboardType(.decimalPad)
                            .multilineTextAlignment(.center)
                            .numberFont(52, .bold, relativeTo: .largeTitle)
                            .focused($typing)
                            .onChange(of: text) { _, t in if typing, let v = Fmt.parse(t) { value = max(0, v) } }
                        Text(unit == .lb ? "pounds" : "kilograms").font(.subheadline).foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity)
                    stepButton("plus") { set(value + step) }
                }
                if plates {
                    PlateStrip(kg: unit.toKg(value), unit: unit)
                        .frame(height: 40)
                }
                Picker("Change", selection: $applies) {
                    ForEach(Training.WeightScope.allCases) { Text($0.title).tag($0) }
                }
                .pickerStyle(.segmented)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, Space.xl)
            .padding(.top, Space.m)
            .navigationTitle(title)
            .navigationSubtitle(subtitle)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel", role: .cancel) { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save", role: .confirm) {
                        save(unit.toKg(value), applies)
                        dismiss()
                    }
                }
            }
        }
        .onAppear {
            applies = scope
            set((unit.fromKg(kg) * 10).rounded() / 10)
        }
        .presentationDetents([.height(360)])
    }

    private func set(_ v: Double) {
        value = max(0, (v * 100).rounded() / 100)
        text = Fmt.trim(value)
        Haptics.selection()
    }

    private func stepButton(_ symbol: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: 2) {
                Image(systemName: symbol).font(.system(size: 22, weight: .bold))
                Text(Fmt.trim(step)).font(.caption2.weight(.semibold)).monospacedDigit()
            }
            .frame(width: 64, height: 64)
        }
        .buttonStyle(.glass)
        .buttonBorderShape(.circle)
        .accessibilityLabel(symbol == "plus" ? "Add \(Fmt.trim(step)) \(unit.symbol)" : "Take off \(Fmt.trim(step)) \(unit.symbol)")
    }
}

// MARK: - Effort sheet

/// A hold or a max effort. A hold's timer counts up after a 3-second get-ready and buzzes at the target; a
/// timed max effort ("sit-ups in a minute") counts its limit down; then the number can be nudged or typed
/// before saving. An untimed max effort is just the count.
struct EffortSheet: View {
    var title: String
    var subtitle: String
    var kind: ExerciseKind
    /// Seconds or reps to hit; for a max effort, the best to beat (0 when there's none yet).
    var target: Int
    var isMax: Bool
    var capS: Int?
    var initial: Int?
    var save: (Int?) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var value = 0
    @State private var text = ""
    /// When the timer's zero is (3 s after Start), while it runs.
    @State private var zero: Date?
    @FocusState private var typing: Bool

    private static let ready: TimeInterval = 3
    private var isHold: Bool { kind == .hold }
    private var hasTimer: Bool { isHold || capS != nil }
    private var step: Int { isHold ? 5 : 1 }

    var body: some View {
        NavigationStack {
            VStack(spacing: Space.l) {
                if let zero {
                    TimelineView(.animation(minimumInterval: 0.1)) { context in
                        running(since: zero, now: context.date)
                    }
                } else {
                    counter
                    if hasTimer {
                        Button { start() } label: {
                            Label(startTitle, systemImage: "timer").font(.headline).frame(maxWidth: .infinity, minHeight: 36)
                        }
                        .buttonStyle(.glassProminent)
                        .tint(Palette.accent)
                    }
                }
                Text(goal).font(.subheadline).foregroundStyle(.secondary).multilineTextAlignment(.center)
                Spacer(minLength: 0)
                if initial != nil && zero == nil {
                    Button("Not done", role: .destructive) { save(nil); dismiss() }.font(.subheadline)
                }
            }
            .padding(.horizontal, Space.xl)
            .padding(.top, Space.m)
            .navigationTitle(title)
            .navigationSubtitle(subtitle)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel", role: .cancel) { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save", role: .confirm) {
                        if let zero { stop(zero, at: .now) }
                        save(value)
                        dismiss()
                    }
                }
            }
        }
        .onAppear {
            value = initial ?? (isMax ? 0 : target)
            text = "\(value)"
        }
        .interactiveDismissDisabled(zero != nil)
        .presentationDetents([.height(420)])
    }

    private var startTitle: String {
        isHold ? "Start timer" : "Start \(Training.clock(capS ?? 60))"
    }

    private var goal: String {
        let shown = Training.amount(target, kind) + (isHold ? "" : " reps")
        if isMax { return target > 0 ? "Best so far: \(shown). Go until you can't keep good form." : "This one sets your baseline: go until you can't keep good form." }
        return "Target: \(shown)"
    }

    /// The number, with steppers and a field for typing it.
    private var counter: some View {
        HStack(spacing: Space.l) {
            stepButton("minus") { set(value - step) }
            VStack(spacing: 0) {
                if isHold && !typing {
                    Text(Training.clock(value)).numberFont(52, .bold, relativeTo: .largeTitle)
                        .contentTransition(.numericText())
                        .onTapGesture { typing = true }
                } else {
                    TextField("0", text: $text)
                        .keyboardType(.numberPad)
                        .multilineTextAlignment(.center)
                        .numberFont(52, .bold, relativeTo: .largeTitle)
                        .focused($typing)
                        .onChange(of: text) { _, t in if typing, let v = Int(t) { value = max(0, v) } }
                }
                Text(isHold ? "seconds" : "reps").font(.subheadline).foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity)
            stepButton("plus") { set(value + step) }
        }
    }

    /// The get-ready countdown, then the hold counting up (or the limit counting down), and Stop.
    private func running(since zero: Date, now: Date) -> some View {
        let t = now.timeIntervalSince(zero)
        let ready = t < 0
        let elapsed = max(0, Int(t))
        let left = capS.map { $0 - elapsed }
        let reached = isHold ? (!isMax && elapsed >= target) || (isMax && target > 0 && elapsed > target) : (left ?? 1) <= 0
        return VStack(spacing: Space.m) {
            Text(ready ? "Get ready" : isHold ? (reached ? (isMax ? "New best, keep going" : "Target hit") : "Hold") : (reached ? "Time" : "Go"))
                .scaledFont(13, .bold, relativeTo: .caption).tracking(0.8).textCase(.uppercase)
                .foregroundStyle(reached ? Palette.fiberInk : .secondary)
            Text(ready ? "\(Int((-t).rounded(.up)))" : Training.clock(isHold ? elapsed : max(0, left ?? 0)))
                .numberFont(64, .bold, relativeTo: .largeTitle)
                .foregroundStyle(reached ? Palette.fiberInk : .primary)
                .contentTransition(.numericText(countsDown: !isHold))
            if isHold {
                CapsuleBar(fraction: target == 0 ? 0 : min(1, Double(elapsed) / Double(target)), height: 6,
                           fill: reached ? Palette.fiber : Palette.accent)
            }
            Button { stop(zero, at: now) } label: {
                Label(isHold ? "Stop" : (reached ? "Enter count" : "Stop early"), systemImage: "stop.fill")
                    .font(.headline).frame(maxWidth: .infinity, minHeight: 36)
            }
            .buttonStyle(.glassProminent)
            .tint(isHold ? Palette.accent : Palette.secondaryLabel)
        }
        .sensoryFeedback(.impact(weight: .medium), trigger: ready ? Int((-t).rounded(.up)) : 0)
        .sensoryFeedback(.success, trigger: reached) { old, new in !old && new }
    }

    private func start() {
        typing = false
        zero = .now.addingTimeInterval(Self.ready)
        Haptics.medium()
    }

    /// Ends the timer: a hold keeps the time held; a timed max effort keeps the count to fill in.
    private func stop(_ zero: Date, at now: Date) {
        self.zero = nil
        if isHold { set(max(0, Int(now.timeIntervalSince(zero)))) }
        else { typing = true }
    }

    private func set(_ v: Int) {
        value = max(0, v)
        text = "\(value)"
        Haptics.selection()
    }

    private func stepButton(_ symbol: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: 2) {
                Image(systemName: symbol).font(.system(size: 22, weight: .bold))
                Text(isHold ? "\(step)s" : "\(step)").font(.caption2.weight(.semibold)).monospacedDigit()
            }
            .frame(width: 64, height: 64)
        }
        .buttonStyle(.glass)
        .buttonBorderShape(.circle)
        .accessibilityLabel(symbol == "plus" ? "Add \(step)" : "Take off \(step)")
    }
}
