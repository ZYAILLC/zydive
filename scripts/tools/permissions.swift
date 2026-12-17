// Prints whether the process running it (and so the app that started it,
// such as Terminal) may use Accessibility and Screen Recording, and whether
// the screen can be used right now (not locked, display awake). Asks for
// nothing and shows no dialog. Used by scripts/e2e.sh.
import ApplicationServices
import CoreGraphics

let accessibility = AXIsProcessTrusted()
let screen = CGPreflightScreenCaptureAccess()
let session = CGSessionCopyCurrentDictionary() as? [String: Any] ?? [:]
let locked = (session["CGSSessionScreenIsLocked"] as? Bool) == true
let asleep = CGDisplayIsAsleep(CGMainDisplayID()) != 0
print("accessibility=\(accessibility ? 1 : 0) screen_recording=\(screen ? 1 : 0) screen_locked=\(locked ? 1 : 0) display_asleep=\(asleep ? 1 : 0)")
