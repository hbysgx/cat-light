import Foundation

struct LampTiming: Codable, Equatable {
    enum Effect: Int, CaseIterable, Codable {
        case steady = -1
        case blink1 = 1
        case blink2 = 2
        case blink5 = 5
        case blink10 = 10
        case blink30 = 30
        case blink60 = 60
        case off = 0

        var title: String {
            switch self {
            case .steady: "常亮"
            case .off: "熄灭"
            default: "\(rawValue) 秒闪烁"
            }
        }
    }

    struct Stage: Codable, Equatable, Identifiable {
        var id = UUID()
        var effect: Effect
        var minutes: Int
    }

    static let defaults = LampTiming(stages: [
        Stage(effect: .blink1, minutes: 1),
        Stage(effect: .blink60, minutes: 10)
    ])

    var stages: [Stage]

    struct Step: Equatable {
        let illuminated: Bool
        let nextChange: Duration?
        var keepConnection = false
    }

    func step(after elapsed: Duration) -> Step {
        var start = Duration.zero
        for stage in stages {
            guard stage.minutes > 0 else { continue }
            let end = start + .seconds(min(stage.minutes, Int(Int32.max)) * 60)
            if elapsed < end {
                switch stage.effect {
                case .steady:
                    return Step(illuminated: true, nextChange: end)
                case .off:
                    return Step(illuminated: false, nextChange: end)
                default:
                    let darkSeconds = Int64(stage.effect.rawValue)
                    let seconds = (elapsed - start).components.seconds
                    let position = seconds % (darkSeconds + 1)
                    let illuminated = position == darkSeconds
                    let next = start + .seconds(seconds + (illuminated ? 1 : darkSeconds - position))
                    return Step(illuminated: illuminated, nextChange: min(end, next), keepConnection: darkSeconds <= 5)
                }
            }
            start = end
        }
        return Step(illuminated: false, nextChange: nil)
    }

    static func load(for status: LampStatus, from preferences: UserDefaults = .standard) -> LampTiming {
        if let data = preferences.data(forKey: key(for: status, field: "stages")),
           let timing = try? JSONDecoder().decode(LampTiming.self, from: data) {
            return timing
        }
        let regular = preferences.object(forKey: key(for: status, field: "steady")) as? Int
        let idle = preferences.object(forKey: key(for: status, field: "blinking")) as? Int
        guard regular != nil || idle != nil else { return .defaults }
        return LampTiming(stages: [
            Stage(effect: .blink1, minutes: regular ?? 5),
            Stage(effect: .blink5, minutes: idle ?? 1)
        ])
    }

    func save(for status: LampStatus, to preferences: UserDefaults = .standard) {
        if let data = try? JSONEncoder().encode(self) {
            preferences.set(data, forKey: Self.key(for: status, field: "stages"))
        }
    }

    private static func key(for status: LampStatus, field: String) -> String {
        "lampTiming.\(status.rawValue).\(field)"
    }
}
