import Foundation

struct LampTiming: Equatable {
    static let defaults = LampTiming(regularMinutes: 5, idleMinutes: 1)

    let regularMinutes: Int
    let idleMinutes: Int

    init(regularMinutes: Int, idleMinutes: Int) {
        let maxMinutes = Int.max / 120
        self.regularMinutes = min(max(0, regularMinutes), maxMinutes)
        self.idleMinutes = min(max(0, idleMinutes), maxMinutes)
    }

    struct Step: Equatable {
        let illuminated: Bool
        let nextChange: Duration?
    }

    func step(after elapsed: Duration) -> Step {
        let regularEnd = Duration.seconds(regularMinutes * 60)
        let end = regularEnd + .seconds(idleMinutes * 60)
        guard elapsed < end else { return Step(illuminated: false, nextChange: nil) }

        let isRegular = elapsed < regularEnd
        let phaseStart = isRegular ? Duration.zero : regularEnd
        let phaseEnd = isRegular ? regularEnd : end
        let cycleSeconds: Int64 = isRegular ? 2 : 6
        let secondsIntoPhase = (elapsed - phaseStart).components.seconds
        let secondsIntoCycle = secondsIntoPhase % cycleSeconds
        let illuminated = secondsIntoCycle == 0
        let nextChange = secondsIntoPhase + (illuminated ? 1 : cycleSeconds - secondsIntoCycle)
        return Step(illuminated: illuminated, nextChange: min(phaseEnd, phaseStart + .seconds(nextChange)))
    }

    // 保留旧偏好键，沿用用户已设置的阶段时长。
    static func load(for status: LampStatus, from preferences: UserDefaults = .standard) -> LampTiming {
        LampTiming(
            regularMinutes: preferences.object(forKey: key(for: status, field: "steady")) as? Int ?? defaults.regularMinutes,
            idleMinutes: preferences.object(forKey: key(for: status, field: "blinking")) as? Int ?? defaults.idleMinutes
        )
    }

    func save(for status: LampStatus, to preferences: UserDefaults = .standard) {
        preferences.set(regularMinutes, forKey: Self.key(for: status, field: "steady"))
        preferences.set(idleMinutes, forKey: Self.key(for: status, field: "blinking"))
    }

    private static func key(for status: LampStatus, field: String) -> String {
        "lampTiming.\(status.rawValue).\(field)"
    }
}
