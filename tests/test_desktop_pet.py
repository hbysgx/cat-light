#!/usr/bin/env python3
"""Check the production illustration's layout without changing app preferences."""
from pathlib import Path
import subprocess
import tempfile

REPO = Path(__file__).resolve().parents[1]
source = (REPO / "DesktopPet.swift").read_text()
# Use the real drawing and palette, without the app's BLE/model dependencies.
appearance = source[source.index("enum PetAppearance"):source.index("struct DesktopPet: View")]
illustration = source[source.index("struct CatIllustration: View"):]
with tempfile.TemporaryDirectory(prefix="cat-light-pet-") as temporary:
    root = Path(temporary)
    (root / "Illustration.swift").write_text("import AppKit\nimport SwiftUI\n" + appearance + illustration)
    (root / "TestMain.swift").write_text('''import AppKit
import SwiftUI
@main struct TestMain {
    @MainActor static func main() {
        _ = NSApplication.shared
        precondition(CatIllustration.width == 44 && CatIllustration.height == 44)
        for appearance: PetAppearance in [.disconnected, .connected, .idle, .working, .waiting] {
            let view = NSHostingView(rootView: CatIllustration(appearance: appearance))
            precondition(view.fittingSize == NSSize(width: 44, height: 44))
        }
        let window = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 88, height: 88),
                             styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        window.setContentSize(NSSize(width: CatIllustration.width, height: CatIllustration.height))
        precondition(window.frame.size == NSSize(width: 44, height: 44))
        print("PASS: all pet appearances lay out at 44x44; old 88x88 panel resizes correctly")
    }
}
''')
    executable = root / "test-pet"
    subprocess.run(["swiftc", "-module-cache-path", str(root / "module-cache"), "-o", str(executable),
                    str(root / "TestMain.swift"), str(root / "Illustration.swift"),
                    str(REPO / "AgentHook.swift")], check=True)
    subprocess.run([str(executable)], check=True)
