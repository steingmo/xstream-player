import Foundation

/// The TV mode for a stream. Rates up to 30 are doubled where that shows every frame evenly, so
/// going between 25 and 50 fps channels doesn't make the TV change mode each time.
func refreshRate(forFPS fps: Double) -> Float? {
    let modes: [(fps: Double, rate: Float)] = [
        (23.976, 23.976), (24, 24), (25, 50), (29.97, 59.94), (30, 60), (50, 50), (59.94, 59.94), (60, 60),
    ]
    guard let nearest = modes.min(by: { abs($0.fps - fps) < abs($1.fps - fps) }),
          abs(nearest.fps - fps) < 0.3 else { return nil }
    return nearest.rate
}
