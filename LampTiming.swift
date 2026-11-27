import Foundation

struct LampTiming: Equatable {
    static let defaults = LampTiming(steadyMinutes: 5, blinkingMinutes: 1)

    let steadyMinutes: Int
    let blinkingMinutes: Int

    init(steadyMinutes: Int, blinkingMinutes: Int) {
        let maxMinutes = Int.max / 120
        self.steadyMinutes = min(max(0, steadyMinutes), maxMinutes)
        self.blinkingMinutes = min(max(0, blinkingMinutes), maxMinutes)
    }

    struct Step: Equatable {
        let illuminated: Bool
        let nextChange: Duration?
    }

    func step(after elapsed: Duration) -> Step {
        let steady = Duration.seconds(steadyMinutes * 60)
        let end = steady + .seconds(blinkingMinutes * 60)
        if elapsed < steady {
            return Step(illuminated: true, nextChange: steady)
        }
        if elapsed >= end {
            return Step(illuminated: false, nextChange: nil)
        }
        let secondsBlinking = (elapsed - steady).components.seconds
        let isEvenSecond = secondsBlinking.isMultiple(of: 2)
        return Step(
            illuminated: steady == .zero ? isEvenSecond : !isEvenSecond,
            nextChange: min(end, steady + .seconds(secondsBlinking + 1))
        )
    }

    static func load(for status: LampStatus, from preferences: UserDefaults = .standard) -> LampTiming {
        LampTiming(
            steadyMinutes: preferences.object(forKey: key(for: status, field: "steady")) as? Int ?? defaults.steadyMinutes,
            blinkingMinutes: preferences.object(forKey: key(for: status, field: "blinking")) as? Int ?? defaults.blinkingMinutes
        )
    }

    func save(for status: LampStatus, to preferences: UserDefaults = .standard) {
        preferences.set(steadyMinutes, forKey: Self.key(for: status, field: "steady"))
        preferences.set(blinkingMinutes, forKey: Self.key(for: status, field: "blinking"))
    }

    private static func key(for status: LampStatus, field: String) -> String {
        "lampTiming.\(status.rawValue).\(field)"
    }
}
