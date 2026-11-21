// The guided stretches (Today → Exercise → ⋯): a dynamic warm-up before lifting, aimed at the hips, legs and upper back
// that squats, presses and deadlifts need, and a static cool-down for after (or for sore legs the next day).
// Built in, not synced; a workout records only how long was spent stretching (`stretch_s`).
import Foundation

struct Stretch: Hashable, Identifiable, Sendable {
    var name: String
    /// Seconds in all; a per-side stretch splits them and says when to switch.
    var seconds: Int
    var cue: String
    /// An SF Symbol.
    var symbol: String
    var perSide = false
    var id: String { name }
}

enum StretchKind: String, CaseIterable, Identifiable, Sendable {
    case warmUp, coolDown
    var id: String { rawValue }
    var title: String { self == .warmUp ? "Warm-up" : "Cool-down" }
    var subtitle: String {
        self == .warmUp ? "Loosen hips, legs and back before you lift" : "Long holds for sore legs and hips"
    }
    var symbol: String { self == .warmUp ? "figure.flexibility" : "figure.cooldown" }
    var stretches: [Stretch] { self == .warmUp ? Stretches.warmUp : Stretches.coolDown }
    var totalSeconds: Int { stretches.reduce(0) { $0 + $1.seconds } }
    /// "5 min".
    var minutesLabel: String { "\(Int((Double(totalSeconds) / 60).rounded())) min" }
}

enum Stretches {
    static let warmUp: [Stretch] = [
        Stretch(name: "March in place", seconds: 30, cue: "Knees up, arms swinging. Get the blood moving.",
                symbol: "figure.walk"),
        Stretch(name: "Arm circles", seconds: 30, cue: "Small circles growing big, then reverse. Shoulders loose.",
                symbol: "figure.arms.open"),
        Stretch(name: "Cat-cow", seconds: 30, cue: "On hands and knees, round your back up, then let it sag. Slow breaths.",
                symbol: "figure.pilates"),
        Stretch(name: "Leg swings", seconds: 40, cue: "Hold something steady. Swing one leg forward and back, easy height.",
                symbol: "figure.step.training", perSide: true),
        Stretch(name: "World's greatest stretch", seconds: 50,
                cue: "Long lunge, hand inside the front foot, then reach that arm to the ceiling.",
                symbol: "figure.flexibility", perSide: true),
        Stretch(name: "Hip circles", seconds: 30, cue: "Hands on hips, big slow circles both ways.",
                symbol: "figure.dance"),
        Stretch(name: "Bodyweight squats", seconds: 40, cue: "Ten slow squats. Knees out over the toes, chest up.",
                symbol: "figure.strengthtraining.functional"),
        Stretch(name: "Deep squat hold", seconds: 40,
                cue: "Sit at the bottom of a squat. Elbows push the knees out. Let the hips open.",
                symbol: "figure.cross.training"),
        Stretch(name: "Glute bridges", seconds: 30, cue: "On your back, drive through the heels, squeeze at the top.",
                symbol: "figure.core.training"),
    ]

    static let coolDown: [Stretch] = [
        Stretch(name: "Standing quad stretch", seconds: 60, cue: "Hold an ankle behind you, knees together, hips forward.",
                symbol: "figure.cooldown", perSide: true),
        Stretch(name: "Couch stretch", seconds: 80,
                cue: "Back knee on the floor against a wall or couch, front foot planted. Squeeze the glute.",
                symbol: "figure.flexibility", perSide: true),
        Stretch(name: "Pigeon", seconds: 80, cue: "Front shin across, back leg long. Sink the hips and breathe.",
                symbol: "figure.yoga", perSide: true),
        Stretch(name: "Seated hamstring stretch", seconds: 45, cue: "Legs long, hinge from the hips, reach for your shins or toes.",
                symbol: "figure.mind.and.body"),
        Stretch(name: "Butterfly", seconds: 40, cue: "Soles together, knees drop out. Tall spine, gentle lean.",
                symbol: "figure.mind.and.body"),
        Stretch(name: "Calf stretch", seconds: 60, cue: "Hands on a wall, back heel down, knee straight.",
                symbol: "figure.walk", perSide: true),
        Stretch(name: "Child's pose", seconds: 45, cue: "Knees wide, sit back, arms long. Let the lower back relax.",
                symbol: "figure.yoga"),
        Stretch(name: "Doorway chest stretch", seconds: 30, cue: "Forearms on a doorframe, step through until the chest opens.",
                symbol: "figure.arms.open"),
    ]
}
