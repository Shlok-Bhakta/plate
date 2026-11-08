// WAVE 2: replace with DESIGN 4.10 Settings (editable goals with auto/override badges, meal split,
// limits, micronutrient targets). Writes go through `Store.updateGoals`. This placeholder shows the
// server status, the current goals and their basis read-only, and About.
import SwiftUI

struct SettingsView: View {
    @Environment(Store.self) private var store
    @State private var syncing = false

    var body: some View {
        Form {
            Section("Server") {
                HStack {
                    Circle().fill(dotColor).frame(width: 8, height: 8)
                    Text(statusText)
                    Spacer()
                    if let last = store.lastSyncAt {
                        Text(last, style: .relative).foregroundStyle(.secondary).font(.subheadline)
                    }
                }
                HStack {
                    Text(store.serverLabel)
                    Spacer()
                    Text("v \(store.version.formatted())")
                }
                .font(.footnote.monospaced())
                .foregroundStyle(.secondary)
                LabeledContent("Pending changes", value: "\(store.pendingCount)")
                Button(syncing ? "Syncing…" : "Sync now") {
                    syncing = true
                    Task { await store.syncNow(); syncing = false }
                }
                .disabled(syncing || store.isDemo)
            }
            if let g = store.goals {
                Section("Goals") {
                    LabeledContent("Mode", value: g.mode.capitalizedFirst)
                    LabeledContent("Plan", value: g.plan.capitalizedFirst)
                    ForEach(["kcal", "protein", "carbs", "fat", "fiber"], id: \.self) { key in
                        HStack {
                            Text(Nutrients.info(key)?.name ?? key)
                            Spacer()
                            Text(Fmt.amountWithUnit(g.target(key), key: key)).monospacedDigit().foregroundStyle(.secondary)
                            Text(g.overrides[key] != nil ? "override" : "auto")
                                .font(.system(size: 11, weight: .semibold))
                                .foregroundStyle(g.overrides[key] != nil ? Palette.accentInk : .secondary)
                                .padding(.horizontal, 6).padding(.vertical, 2)
                                .background(g.overrides[key] != nil ? Palette.accent.opacity(0.15) : Palette.chip, in: Capsule())
                        }
                    }
                    LabeledContent("Water", value: "\(Fmt.liters(g.water, decimals: 1)) L")
                }
                if let b = g.basis {
                    Section("How your goal is set") {
                        VStack(alignment: .leading, spacing: 6) {
                            if let bmr = b.bmr {
                                Text("BMR \(Fmt.whole(bmr)) kcal")
                                Text("Mifflin–St Jeor" + [b.weightKg.map { " · \(Fmt.trim($0)) kg" }, b.heightCm.map { " · \(Fmt.whole($0)) cm" },
                                                           b.age.map { " · \(Fmt.whole($0))" }].compactMap { $0 }.joined())
                                    .font(.footnote).foregroundStyle(.secondary)
                            }
                            if let a = b.activeKcalAvg14 { Text("+ Active energy \(Fmt.whole(a)) kcal (14-day avg)") }
                            if let t = b.tdee { Text("= TDEE \(Fmt.whole(t)) kcal") }
                            if let at = b.computedAt {
                                Text("Updated \(Date(timeIntervalSince1970: Double(at) / 1000), style: .relative) ago")
                                    .font(.footnote).foregroundStyle(.secondary)
                            }
                            if let note = b.note { Text(note).font(.footnote).foregroundStyle(.secondary) }
                        }
                        .numberFont(15, relativeTo: .subheadline)
                    }
                }
            }
            Section("About") {
                LabeledContent("Version", value: Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "1.0")
                LabeledContent("Token", value: Secrets.token.isEmpty || Secrets.token == "placeholder" ? "Missing" : "Token set")
                Text("Built for Shlok").foregroundStyle(.secondary)
            }
        }
        .navigationTitle("Settings")
    }

    private var statusText: String {
        switch store.connection {
        case .synced: "Connected"
        case .syncing: "Syncing"
        case .offline: "Offline"
        case .authFailed: "Sign-in failed"
        case .demo: "Demo mode"
        }
    }

    private var dotColor: Color {
        switch store.connection {
        case .synced, .demo: Palette.fiber
        case .syncing, .offline: .gray
        case .authFailed: Palette.over
        }
    }
}
