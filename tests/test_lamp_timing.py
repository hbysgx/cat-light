#!/usr/bin/env python3
"""Exercise the real timing scheduler with an isolated Swift test executable."""
from pathlib import Path
import subprocess
import tempfile

REPO = Path(__file__).resolve().parents[1]
with tempfile.TemporaryDirectory(prefix="cat-light-timing-") as temporary:
    root = Path(temporary)
    (root / "TestMain.swift").write_text('''import Foundation
@main struct TestMain {
    static func main() {
        let green = LampCommand(red: false, green: true)
        let red = LampCommand(red: true, green: false)
        for effect: LampTiming.Effect in [.alternate, .alternateGap] {
            let timing = LampTiming(stages: [.init(effect: effect, minutes: 1)])
            var elapsed = Duration.zero
            for second in 0..<60 {
                precondition(elapsed == .seconds(second), "Scheduler skipped a phase")
                let step = timing.step(after: elapsed)
                let expected: LampCommand? = effect == .alternate
                    ? (second % 2 == 0 ? green : red)
                    : (second % 4 == 0 ? green : (second % 4 == 2 ? red : nil))
                precondition(step.command == expected && step.illuminated == (expected != nil))
                precondition(step.keepConnection)
                precondition(step.nextChange == .seconds(second + 1))
                let fractional = timing.step(after: elapsed + .milliseconds(500))
                precondition(fractional.command == expected && fractional.nextChange == step.nextChange)
                elapsed = step.nextChange!
            }
            precondition(timing.step(after: elapsed).nextChange == nil)
            precondition(!timing.step(after: elapsed).illuminated)
        }
        let stages = LampTiming(stages: [
            .init(effect: .off, minutes: 0), .init(effect: .off, minutes: 1),
            .init(effect: .alternateGap, minutes: 1)
        ])
        precondition(stages.step(after: .seconds(60)).command == green)
        precondition(stages.step(after: .seconds(60)).nextChange == .seconds(61))
        precondition(stages.step(after: .seconds(62)).command == red)
        precondition(stages.step(after: .seconds(120)).nextChange == nil)
        let blink = LampTiming(stages: [.init(effect: .blink5, minutes: 1)])
        precondition(!blink.step(after: .zero).illuminated)
        precondition(blink.step(after: .zero).nextChange == .seconds(5))
        precondition(blink.step(after: .seconds(5)).illuminated)
        precondition(blink.step(after: .seconds(5)).nextChange == .seconds(6))
        let encoded = try! JSONEncoder().encode(stages)
        precondition(try! JSONDecoder().decode(LampTiming.self, from: encoded) == stages)
        print("PASS: alternating phases, fractional times, stage boundaries, blinking, serialization")
    }
}
''')
    executable = root / "test-timing"
    subprocess.run(["swiftc", "-module-cache-path", str(root / "module-cache"), "-o", str(executable),
                    str(root / "TestMain.swift"), str(REPO / "LampTiming.swift"),
                    str(REPO / "LampModule.swift"), str(REPO / "AgentHook.swift")], check=True)
    subprocess.run([str(executable)], check=True)
