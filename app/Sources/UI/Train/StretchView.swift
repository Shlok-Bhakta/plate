// Guided stretches, full screen: an overview of what's coming, then each stretch with a countdown ring, its
// cue and (for one-sided ones) a nudge to switch sides halfway, with pause, back and skip. Before a workout
// the time spent is added to it (`stretch_s`), and "Start lifting" leads into the workout.
import SwiftUI

struct StretchView: View {
    var request: StretchRequest
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @State private var started = false
    @State private var finished = false
    @State private var index = 0
    /// When the current stretch ends, while running; nil while paused.
    @State private var endsAt: Date?
    @State private var pausedLeft: Double?
    @State private var segmentStart: Date?
    @State private var spent: Double = 0
    @State private var recorded = false
    @State private var switched = 0

    private var stretches: [Stretch] { request.kind.stretches }
    private var current: Stretch { stretches[min(index, stretches.count - 1)] }

    var body: some View {
        ZStack {
            background
            if finished { done } else if started { running } else { intro }
        }
        .animation(Motion.smooth, value: started)
        .animation(Motion.smooth, value: finished)
        .onAppear {
            UIApplication.shared.isIdleTimerDisabled = true
            if UserDefaults.standard.bool(forKey: "PlateStretchStart") && !started { start() }
        }
        .onDisappear {
            // A running workout's screen underneath keeps the phone awake.
            let session = WorkoutCenter.shared.presented.flatMap { Store.shared.workout(id: $0) }
            UIApplication.shared.isIdleTimerDisabled = session?.isActive == true
        }
        .task(id: endsAt) { await tick() }
        .sensoryFeedback(.impact(weight: .medium), trigger: switched)
    }

    private var background: some View {
        ZStack {
            Palette.background
            RadialGradient(colors: [Palette.accent.opacity(0.22), .clear], center: .top, startRadius: 0, endRadius: 520)
        }
        .ignoresSafeArea()
    }

    // MARK: Overview

    private var intro: some View {
        VStack(spacing: 0) {
            HStack {
                closeButton
                Spacer()
            }
            .padding(.horizontal, Space.l)
            ScrollView {
                VStack(alignment: .leading, spacing: Space.l) {
                    Image(systemName: request.kind.symbol)
                        .font(.system(size: 44, weight: .semibold))
                        .foregroundStyle(Palette.accent)
                    VStack(alignment: .leading, spacing: Space.xs) {
                        Text(request.kind.title).font(.system(.largeTitle, design: .rounded, weight: .bold))
                        Text("\(request.kind.subtitle). \(request.kind.minutesLabel), \(stretches.count) stretches.")
                            .foregroundStyle(.secondary)
                    }
                    VStack(spacing: 0) {
                        ForEach(Array(stretches.enumerated()), id: \.offset) { i, s in
                            if i > 0 { Divider().padding(.leading, 44) }
                            HStack(spacing: Space.m) {
                                Image(systemName: s.symbol).font(.system(size: 20)).foregroundStyle(Palette.accent)
                                    .frame(width: 32)
                                Text(s.name)
                                Spacer()
                                Text(s.perSide ? "\(Training.clock(s.seconds / 2)) each side" : Training.clock(s.seconds))
                                    .font(.subheadline).foregroundStyle(.secondary).monospacedDigit()
                            }
                            .padding(.vertical, 10)
                        }
                    }
                    .card(padding: Space.m)
                }
                .padding(Space.l)
            }
            VStack(spacing: Space.s) {
                Button { start() } label: {
                    Label("Start", systemImage: "play.fill").font(.headline).frame(maxWidth: .infinity, minHeight: 40)
                }
                .buttonStyle(.glassProminent)
                .tint(Palette.accent)
                if request.workoutID != nil {
                    Button("Skip stretches") { dismiss() }.font(.subheadline.weight(.medium)).tint(.secondary)
                }
            }
            .padding(.horizontal, Space.l)
            .padding(.bottom, Space.m)
        }
    }

    // MARK: Running

    private var running: some View {
        VStack(spacing: Space.l) {
            HStack {
                closeButton
                Spacer()
                Text("\(request.kind.title) · \(index + 1) of \(stretches.count)")
                    .font(.subheadline.weight(.semibold)).foregroundStyle(.secondary).monospacedDigit()
                Spacer()
                Color.clear.frame(width: 44, height: 44)
            }
            HStack(spacing: 4) {
                ForEach(stretches.indices, id: \.self) { i in
                    Capsule().fill(i <= index ? Palette.accent : Palette.track).frame(height: 4)
                }
            }
            Spacer(minLength: 0)
            TimelineView(.periodic(from: .now, by: 0.25)) { context in
                let left = remaining(at: context.date)
                let total = Double(current.seconds)
                ZStack {
                    ProgressRing(progress: total == 0 ? 1 : 1 - left / total, lineWidth: 12, fill: Palette.accent)
                    VStack(spacing: Space.s) {
                        Image(systemName: current.symbol)
                            .font(.system(size: 64, weight: .regular))
                            .foregroundStyle(Palette.accent)
                            .symbolEffect(.breathe, options: .repeating, isActive: endsAt != nil && !reduceMotion)
                        Text(Training.clock(Int(left.rounded(.up))))
                            .numberFont(44, .bold, relativeTo: .largeTitle)
                            .contentTransition(.numericText(countsDown: true))
                            .animation(.snappy, value: Int(left.rounded(.up)))
                    }
                }
                .frame(width: 250, height: 250)
                .overlay(alignment: .bottom) {
                    if current.perSide {
                        Text(left > total / 2 ? "First side" : "Other side")
                            .font(.subheadline.weight(.semibold))
                            .padding(.horizontal, Space.m).padding(.vertical, 6)
                            .glassEffect(.regular.tint(Palette.accent.opacity(0.25)), in: .capsule)
                            .offset(y: 18)
                            .contentTransition(.opacity)
                            .animation(Motion.smooth, value: left > total / 2)
                    }
                }
            }
            VStack(spacing: Space.s) {
                Text(current.name).font(.system(.title, design: .rounded, weight: .bold)).multilineTextAlignment(.center)
                Text(current.cue).font(.body).foregroundStyle(.secondary).multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.top, Space.l)
            .id(index)
            .transition(.opacity.combined(with: .move(edge: .trailing)))
            Spacer(minLength: 0)
            HStack(spacing: Space.xl) {
                control("backward.fill", label: "Previous stretch", size: 60) { go(to: index - 1) }
                    .disabled(index == 0)
                Button { endsAt == nil ? resume() : pause() } label: {
                    Image(systemName: endsAt == nil ? "play.fill" : "pause.fill")
                        .font(.system(size: 30, weight: .bold))
                        .frame(width: 84, height: 84)
                        .contentTransition(.symbolEffect(.replace))
                }
                .buttonStyle(.glassProminent)
                .buttonBorderShape(.circle)
                .tint(Palette.accent)
                .accessibilityLabel(endsAt == nil ? "Resume" : "Pause")
                control("forward.fill", label: "Next stretch", size: 60) { go(to: index + 1) }
            }
            Text(index + 1 < stretches.count ? "Up next · \(stretches[index + 1].name)" : "Last one")
                .font(.footnote).foregroundStyle(.secondary)
        }
        .padding(.horizontal, Space.l)
        .padding(.bottom, Space.m)
        .animation(Motion.smooth, value: index)
    }

    // MARK: Done

    private var done: some View {
        VStack(spacing: Space.l) {
            Spacer()
            Image(systemName: "checkmark.seal.fill")
                .font(.system(size: 80))
                .foregroundStyle(Palette.fiber)
                .symbolEffect(.bounce, value: finished)
            Text("\(request.kind.title) done").font(.system(.largeTitle, design: .rounded, weight: .bold))
            Text("\(max(1, Int((spent / 60).rounded()))) min of stretching. "
                 + (request.kind == .warmUp ? "Now go lift." : "Drink some water, and go easy on the stairs."))
                .foregroundStyle(.secondary).multilineTextAlignment(.center)
            Spacer()
            Button { dismiss() } label: {
                Text(request.workoutID != nil && request.kind == .warmUp ? "Start lifting" : "Done")
                    .font(.headline).frame(maxWidth: .infinity, minHeight: 40)
            }
            .buttonStyle(.glassProminent)
            .tint(Palette.accent)
        }
        .padding(Space.l)
    }

    private var closeButton: some View {
        Button { finishEarly() } label: { Image(systemName: "xmark").font(.system(size: 16, weight: .semibold)).frame(width: 44, height: 44) }
            .buttonStyle(.glass)
            .buttonBorderShape(.circle)
            .accessibilityLabel("Close")
    }

    private func control(_ symbol: String, label: String, size: CGFloat, action: @escaping () -> Void) -> some View {
        Button(action: action) { Image(systemName: symbol).font(.system(size: 20, weight: .semibold)).frame(width: size, height: size) }
            .buttonStyle(.glass)
            .buttonBorderShape(.circle)
            .accessibilityLabel(label)
    }

    // MARK: Timing

    private func remaining(at date: Date) -> Double {
        if let endsAt { return max(0, endsAt.timeIntervalSince(date)) }
        return pausedLeft ?? Double(current.seconds)
    }

    private func start() {
        started = true
        go(to: 0)
    }

    private func go(to i: Int) {
        account()
        guard stretches.indices.contains(i) else { return complete() }
        index = i
        pausedLeft = nil
        endsAt = Date().addingTimeInterval(Double(stretches[i].seconds))
        segmentStart = Date()
    }

    private func pause() {
        account()
        pausedLeft = remaining(at: Date())
        endsAt = nil
        Haptics.soft()
    }

    private func resume() {
        endsAt = Date().addingTimeInterval(pausedLeft ?? Double(current.seconds))
        pausedLeft = nil
        segmentStart = Date()
        Haptics.light()
    }

    /// Adds the running stretch's time so far to the total.
    private func account() {
        if let start = segmentStart { spent += Date().timeIntervalSince(start) }
        segmentStart = nil
    }

    private func complete() {
        account()
        endsAt = nil
        finished = true
        Haptics.success()
        record()
    }

    private func finishEarly() {
        account()
        endsAt = nil
        record()
        dismiss()
    }

    /// Before a workout, the time goes on it.
    private func record() {
        guard let id = request.workoutID, spent >= 10, !recorded else { return }
        let seconds = Int(spent)
        recorded = true
        WorkoutCenter.shared.update(id) { $0.stretchS = ($0.stretchS ?? 0) + seconds }
    }

    /// Sleeps to the halfway point of a one-sided stretch (switch sides), then to its end, then moves on.
    /// The continuous clock keeps counting while the app is suspended, so coming back catches up.
    private func tick() async {
        guard let endsAt else { return }
        let half = endsAt.addingTimeInterval(-Double(current.seconds) / 2)
        if current.perSide, half.timeIntervalSinceNow > 0.3 {
            try? await Task.sleep(until: .now + .seconds(half.timeIntervalSinceNow), clock: .continuous)
            guard !Task.isCancelled else { return }
            switched += 1
        }
        try? await Task.sleep(until: .now + .seconds(max(0, endsAt.timeIntervalSinceNow)), clock: .continuous)
        guard !Task.isCancelled else { return }
        Haptics.success()
        go(to: index + 1)
    }
}
