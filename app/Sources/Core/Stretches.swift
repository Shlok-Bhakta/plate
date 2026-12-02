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
    case warmUp, coolDown, mobility
    var id: String { rawValue }
    var title: String { switch self { case .warmUp: "Warm-up"; case .coolDown: "Cool-down"; case .mobility: "Mobility" } }
    var subtitle: String {
        switch self {
        case .warmUp: "Loosen hips, legs and back before you lift"
        case .coolDown: "Long holds for sore legs and hips"
        case .mobility: "Hips, ankles, hamstrings and upper back"
        }
    }
    var symbol: String { self == .coolDown ? "figure.cooldown" : "figure.flexibility" }
    var stretches: [Stretch] { switch self { case .warmUp: Stretches.warmUp; case .coolDown: Stretches.coolDown; case .mobility: Stretches.mobility } }
    var totalSeconds: Int { stretches.reduce(0) { $0 + $1.seconds } }
    /// "5 min".
    var minutesLabel: String { "\(Int((Double(totalSeconds) / 60).rounded())) min" }
}

enum Stretches {
    /// A roughly 11-minute standing-only flow for cardio and rest days.
    static let mobility: [Stretch] = [
        Stretch(name: "March and reach", seconds: 60, cue: "March tall while reaching overhead. Breathe steadily and loosen up.",
                symbol: "figure.walk"),
        Stretch(name: "Standing hip opener", seconds: 75, cue: "Hold the rack. Lift one knee, circle it out, and set it down with control.",
                symbol: "figure.flexibility", perSide: true),
        Stretch(name: "Knee-to-wall ankle rocks", seconds: 75, cue: "Hold a wall or rack, keep the heel down, and drive the knee over the toes.",
                symbol: "figure.step.training", perSide: true),
        Stretch(name: "Front-to-back leg swings", seconds: 75, cue: "Hold the rack and swing one leg smoothly without twisting your torso.",
                symbol: "figure.step.training", perSide: true),
        Stretch(name: "Side-to-side leg swings", seconds: 75, cue: "Face the rack and swing one leg across and open, keeping your hips square.",
                symbol: "figure.step.training", perSide: true),
        Stretch(name: "Bench hamstring hinge", seconds: 75, cue: "Place one heel on a low bench, keep the back long, and hinge forward.",
                symbol: "figure.mind.and.body", perSide: true),
        Stretch(name: "Standing thoracic rotations", seconds: 75, cue: "Feet planted, arms at chest height. Rotate through the upper back both ways.",
                symbol: "figure.pilates"),
        Stretch(name: "Standing side bends", seconds: 60, cue: "Reach one arm overhead and arc sideways without leaning forward.",
                symbol: "figure.flexibility", perSide: true),
        Stretch(name: "Walking lunges", seconds: 90, cue: "Take controlled steps, lower the back knee under control, and stand tall between reps.",
                symbol: "figure.walk"),
    ]

    static let warmUp: [Stretch] = [
        Stretch(name: "March and reach", seconds: 30, cue: "Knees up, arms reaching overhead. Get the blood moving.",
                symbol: "figure.walk"),
        Stretch(name: "Arm circles", seconds: 30, cue: "Small circles growing big, then reverse. Shoulders loose.",
                symbol: "figure.arms.open"),
        Stretch(name: "Arm pull-aparts", seconds: 30, cue: "Hold a light band, or pull empty hands apart hard at chest height.",
                symbol: "figure.arms.open"),
        Stretch(name: "Front-to-back leg swings", seconds: 40, cue: "Hold the rack. Swing one leg forward and back at an easy height.",
                symbol: "figure.step.training", perSide: true),
        Stretch(name: "Side-to-side leg swings", seconds: 40, cue: "Face the rack. Swing one leg across and open while your hips stay square.",
                symbol: "figure.step.training", perSide: true),
        Stretch(name: "Hip circles", seconds: 30, cue: "Hands on hips, big slow circles both ways.",
                symbol: "figure.dance"),
        Stretch(name: "Bodyweight good mornings", seconds: 30, cue: "Hands behind the head, knees soft. Push the hips back with a long spine.",
                symbol: "figure.strengthtraining.functional"),
        Stretch(name: "Walking lunges", seconds: 40, cue: "Step long and lower under control, alternating legs as space allows.",
                symbol: "figure.walk"),
        Stretch(name: "Deep squat hold", seconds: 30,
                cue: "Hold the rack or a light dumbbell and sit deep. Use elbows to open the knees.",
                symbol: "figure.cross.training"),
    ]

    static let coolDown: [Stretch] = [
        Stretch(name: "Standing quad stretch", seconds: 50, cue: "Hold the rack and an ankle behind you, knees together, hips forward.",
                symbol: "figure.cooldown", perSide: true),
        Stretch(name: "Standing hip-flexor stretch", seconds: 50,
                cue: "Take a split stance, tuck the pelvis, squeeze the back glute, and glide forward.",
                symbol: "figure.flexibility", perSide: true),
        Stretch(name: "Bench hamstring stretch", seconds: 50, cue: "Heel on a low bench or box, back long, hinge toward the thigh.",
                symbol: "figure.mind.and.body", perSide: true),
        Stretch(name: "Wall calf and ankle stretch", seconds: 50, cue: "Hands on the wall, back heel down; bend and straighten the knee gently.",
                symbol: "figure.walk", perSide: true),
        Stretch(name: "Rack chest stretch", seconds: 40, cue: "Forearm on a rack upright or doorway, then turn away until the chest opens.",
                symbol: "figure.arms.open"),
        Stretch(name: "Standing thoracic rotations", seconds: 30, cue: "Feet planted, arms crossed at chest height. Turn the upper back both ways.",
                symbol: "figure.pilates"),
        Stretch(name: "Standing side bends", seconds: 30, cue: "Reach one arm overhead and arc sideways, staying tall through the chest.",
                symbol: "figure.flexibility", perSide: true),
    ]
}
