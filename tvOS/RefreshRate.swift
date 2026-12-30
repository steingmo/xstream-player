import Foundation

private let modes: [(fps: Double, rate: Float)] = [
    (23.976, 23.976), (24, 24), (25, 50), (29.97, 59.94), (30, 60), (50, 50), (59.94, 59.94), (60, 60),
]

private func nearestMode(toFPS fps: Double) -> (fps: Double, rate: Float)? {
    modes.min { abs($0.fps - fps) < abs($1.fps - fps) }.flatMap { abs($0.fps - fps) < 0.3 ? $0 : nil }
}

/// The TV mode for a stream. Rates up to 30 are doubled where that shows every frame evenly, so
/// going between 25 and 50 fps channels doesn't make the TV change mode each time.
func refreshRate(forFPS fps: Double) -> Float? {
    nearestMode(toFPS: fps)?.rate
}

/// Apple's player measures the frame rate as it goes, so the number climbs at the start and dips
/// now and then. This holds the last rate that stayed put, until another one does.
struct SteadyFPS {
    private(set) var value = 0.0
    private var candidate = 0.0
    private var count = 0

    mutating func add(_ measured: Double) {
        let fps = nearestMode(toFPS: measured)?.fps ?? measured.rounded()
        // 29.97 and 30 are the same rate measured twice.
        if abs(fps - candidate) < 0.1 { count += 1 } else { candidate = fps; count = 0 }
        if count >= 4 && candidate > 0 && abs(candidate - value) >= 0.1 { value = candidate }
    }
}
