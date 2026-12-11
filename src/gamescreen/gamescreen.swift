// gamescreen <w> <h>: puts an external main display in that mode until CS2 quits, then macOS restores it.
// Prints "ok" once set, or "no" (built-in panel, or no such mode) and exits 1.
import AppKit
import Foundation
let a = CommandLine.arguments, d = CGMainDisplayID()
guard a.count == 3, let w = Int(a[1]), let h = Int(a[2]), CGDisplayIsBuiltin(d) == 0 else { print("no"); exit(1) }
let modes = (CGDisplayCopyAllDisplayModes(d, [kCGDisplayShowDuplicateLowResolutionModes: kCFBooleanTrue!] as CFDictionary) as? [CGDisplayMode] ?? [])
  .filter { $0.width == w && $0.height == h && $0.isUsableForDesktopGUI() }.sorted { $0.refreshRate > $1.refreshRate }
guard let m = modes.first else { print("no"); exit(1) }
var c: CGDisplayConfigRef?
CGBeginDisplayConfiguration(&c); CGConfigureDisplayWithDisplayMode(c, d, m, nil)
guard CGCompleteDisplayConfiguration(c, .forAppOnly) == .success else { print("no"); exit(1) }
print("ok \(m.refreshRate)"); fflush(stdout)
func running() -> Bool { let p = Process(); p.executableURL = URL(fileURLWithPath: "/usr/bin/pgrep"); p.arguments = ["-f", "^C:.*cs2\\.exe"]; p.standardOutput = FileHandle.nullDevice; try? p.run(); p.waitUntilExit(); return p.terminationStatus == 0 }
var t = 0; while !running() && t < 120 { sleep(2); t += 2 }
// Bring the game in front: it can open behind other windows
for _ in 0..<10 { sleep(3); if let g = NSWorkspace.shared.runningApplications.first(where: { ($0.localizedName ?? "").lowercased().contains("cs2") }) { g.activate(options: [.activateAllWindows]); if g.isActive { break } } }
var miss = 0; while miss < 2 { sleep(2); miss = running() ? 0 : miss + 1 }
