// Workout building blocks: the set buttons you tap through a workout (work sets and warm-ups), the small set
// pills of the history card, the plates-per-side strip, and the weight editor sheet.
import SwiftUI

// MARK: - Set button

/// What a set shows, so every look means one thing: to do (gray, "–/5"), next (outlined), done at its target
/// (filled, "5/5" ✓) or short of it (tinted, "3/5" −2).
enum SetLook: Equatable {
    case todo, next, done, short(Int)

    init(_ s: WorkoutSet, isNext: Bool) {
        if let reps = s.reps { self = reps < s.target ? .short(s.target - reps) : .done }
        else { self = isNext ? .next : .todo }
    }
}

/// A work set, LiftLog-style: reps over target on top (tap: done at the target, again: a rep off, past 1:
/// empty), and its weight underneath (tap: change it). Long-press for exact reps.
struct SetButton: View {
    var workSet: WorkoutSet
    var isNext: Bool
    var weight: String
    var unit: String
    var tap: () -> Void
    var editWeight: () -> Void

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
                        Text(workSet.reps.map(String.init) ?? "–")
                            .numberFont(22, workSet.isDone ? .bold : .medium, relativeTo: .title3)
                            .contentTransition(.numericText(countsDown: true))
                        Text("/\(workSet.target)").numberFont(14, .medium, relativeTo: .footnote).opacity(0.7)
                    }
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
            .accessibilityHint(workSet.isDone ? "Tap to take off a rep" : "Tap when you've done it")

            Button(action: editWeight) {
                Text(TwoTone(weight, " \(unit)"))
                    .numberFont(13, .semibold, relativeTo: .footnote)
                    .lineLimit(1).minimumScaleFactor(0.7)
                    .frame(maxWidth: .infinity, minHeight: 28)
                    .background(Palette.chip, in: UnevenRoundedRectangle(topLeadingRadius: 4, bottomLeadingRadius: 12,
                                                                        bottomTrailingRadius: 12, topTrailingRadius: 4,
                                                                        style: .continuous))
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("\(weight) \(unit)")
            .accessibilityHint("Changes the weight")
        }
    }

    @ViewBuilder private var status: some View {
        switch look {
        case .todo: EmptyView()
        case .next: Text("NEXT").font(.system(size: 9, weight: .bold)).tracking(0.6)
        case .done: Image(systemName: "checkmark").font(.system(size: 10, weight: .heavy))
        case .short(let n): Text("−\(n)").numberFont(11, .bold, relativeTo: .caption2)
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
        switch look {
        case .todo, .next: "Set, \(workSet.target) reps, not done" + (look == .next ? ", next" : "")
        case .done: "Set, \(workSet.target) of \(workSet.target) reps, done"
        case .short(let n): "Set, \(workSet.reps ?? 0) of \(workSet.target) reps, \(n) short"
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

/// A done set in the history card: its reps on a tinted rounded square.
struct SetPill: View {
    var workSet: WorkoutSet
    var body: some View {
        Text(workSet.reps.map(String.init) ?? "–")
            .numberFont(15, .semibold, relativeTo: .subheadline)
            .foregroundStyle(workSet.isDone && !workSet.isMissed ? .white : Palette.accentInk)
            .frame(minWidth: 30, minHeight: 28)
            .background(workSet.isDone && !workSet.isMissed ? Palette.accent : Palette.accent.opacity(0.16),
                        in: .rect(cornerRadius: 9, style: .continuous))
    }
}

// MARK: - Plates

/// The plates for one side of the bar, drawn to scale-ish, with their numbers: "25 · 10 per side".
struct PlateStrip: View {
    var kg: Double
    var unit: BodyWeightUnit
    var showsLabel = true

    var body: some View {
        if let load = Training.platesPerSide(kg, unit: unit) {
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
        if load.plates.isEmpty { return "Empty bar" }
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
                PlateStrip(kg: unit.toKg(value), unit: unit)
                    .frame(height: 40)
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
