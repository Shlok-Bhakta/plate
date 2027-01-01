// The barcode scanner's pure logic (UI/Add/BarcodeCamera.swift): the camera reports every code in view on
// every frame, and a food must be looked up once, not thirty times a second.
import Foundation

/// Reports a code when it comes into view, then not again until it has been out of view for `gap` seconds.
struct ScanTracker {
    var gap: TimeInterval = 1
    private var reported: [String: TimeInterval] = [:]

    init(gap: TimeInterval = 1) { self.gap = gap }

    /// `visible` is this frame's codes, best first. Returns the one to act on, if it's new. While paused (a
    /// result is on screen) nothing is reported, but codes already reported still count as in view.
    mutating func read(_ visible: [String], at now: TimeInterval, paused: Bool) -> String? {
        reported = reported.filter { now - $0.value < gap }
        for code in visible where reported[code] != nil { reported[code] = now }
        guard !paused, let code = visible.first, reported[code] == nil else { return nil }
        reported[code] = now
        return code
    }
}

enum ScanZoom {
    /// The starting zoom for a wide camera that can't focus up close (24 cm on recent Pro phones): enough that
    /// at its nearest focus the screen is at most 10 cm of package wide, so a small barcode is still readable.
    /// `fieldOfView` is in degrees along the frame's long side; `nearestFocus` is in mm, or -1 when unknown.
    static func start(fieldOfView: Double, nearestFocus: Double) -> Double {
        guard nearestFocus > 0, fieldOfView > 0, fieldOfView < 180 else { return 1 }
        let long = 2 * nearestFocus * tan(fieldOfView * .pi / 360)
        let visible = long * 0.46 // a portrait iPhone screen's width over its height, which the frame fills
        return min(max(visible / 100, 1), 2)
    }
}
