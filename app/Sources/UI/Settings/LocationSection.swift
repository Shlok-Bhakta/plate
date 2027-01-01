// Settings → Location history: the switch, what it's doing, and a way to iOS Settings when it lacks access.
// Only in builds with LocationSecrets.swift. Demo mode shows it on, and the switch does nothing.
import SwiftUI

struct LocationSection: View {
    @Environment(Store.self) private var store
    private var tracker: LocationTracker { .shared }

    private var on: Bool { store.isDemo || tracker.on }
    private var needsSettings: Bool {
        !store.isDemo && tracker.wanted && (tracker.access == .denied || tracker.access == .whenInUse || !tracker.precise)
    }

    var body: some View {
        if BuildFeatures.locationServer {
            Section {
                Toggle(isOn: Binding(get: { on }, set: { v in
                    Haptics.selection()
                    guard !store.isDemo else { return }
                    withAnimation(Motion.smooth) { tracker.setWanted(v) }
                })) {
                    HStack(spacing: 12) {
                        Image(systemName: "location.fill")
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundStyle(.white)
                            .frame(width: 29, height: 29)
                            .background(Palette.accent.gradient, in: .rect(cornerRadius: 7, style: .continuous))
                        VStack(alignment: .leading, spacing: 1) {
                            Text("Location history")
                            Text(status).font(.footnote).foregroundStyle(.secondary).monospacedDigit()
                                .contentTransition(.opacity)
                        }
                    }
                }
                .tint(Palette.accent)
                if needsSettings {
                    Button("Open iOS Settings") { tracker.openSettings() }
                }
            } header: {
                Text("Location")
            } footer: {
                Text(footer)
            }
        }
    }

    private var status: String {
        if store.isDemo { return "Last point 2:14 PM" }
        guard tracker.wanted else { return "Off" }
        switch tracker.access {
        case .notAsked: return "Waiting for iOS to ask"
        case .denied: return "Off in iOS Settings"
        case .whenInUse: return "Needs Always access"
        case .always: break
        }
        if tracker.pending > 0, let problem = tracker.problem { return "\(problem), \(tracker.pending) waiting" }
        guard let last = tracker.lastPoint else { return "On, no points yet" }
        let sameDay = Calendar.current.isDateInToday(last)
        return "Last point " + last.formatted(date: sameDay ? .omitted : .abbreviated, time: .shortened)
    }

    private var footer: String {
        if needsSettings && tracker.access != .always { return "In iOS Settings, tap Location and choose Always." }
        if needsSettings { return "Turn on Precise Location in iOS Settings, or places will be off by miles." }
        return "Notes when you arrive, leave or move about 500 m, and sends it only to your own server. iOS needs Always access for that."
    }
}
