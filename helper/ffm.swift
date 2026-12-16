// omacosy-ffm — focus follows mouse for the omacosy tiling setup.
// Event-driven: a global mouseMoved monitor (rides the Accessibility
// grant this binary needs anyway) hit-tests the topmost normal window
// under the cursor and asks AeroSpace to focus its exact window ID without raising it.
// Hover changes the key window without raising it. A parked cursor
// generates no events and cannot steal focus from a launching window.
//
// Deliberately boring: no focus changes while any mouse button is down
// (drags deliver mouseDragged, not mouseMoved), a ~100ms dwell before
// a new window takes focus (no flicker when crossing windows), and
// only layer-0 windows count (menus, popups and the bar never steal
// focus).
import AppKit
import ApplicationServices

@_silgen_name("_AXUIElementGetWindow")
func AXWindowID(_ element: AXUIElement, _ wid: UnsafeMutablePointer<UInt32>) -> AXError

// Focus goes straight to WindowServer's key-window protocol so stock
// AeroSpace needs no local patch. AeroSpace observes the AX focus change
// and updates its own workspace focus model without raising the window.
// Under OmniWM, native fullscreen windows are the exception: OmniWM
// deliberately skips its own hover focus while a display shows a macOS
// fullscreen Space, so ffm asks OmniWM's IPC to focus that window instead.
var focusInFlight = false
func omniwmFocusRawWindow(_ wid: UInt32) -> Bool {
    let p = Process()
    p.executableURL = URL(fileURLWithPath: NSHomeDirectory() + "/.local/bin/omacosy-omni")
    p.arguments = ["focus-raw", String(wid)]
    p.standardOutput = FileHandle.nullDevice
    p.standardError = FileHandle.nullDevice
    do { try p.run() } catch { return false }
    p.waitUntilExit()
    return p.terminationStatus == 0
}

func requestHoverFocus(pid: pid_t, wid: UInt32, viaOmniWM: Bool = false,
                       completion: @escaping (Bool) -> Void) {
    guard refreshHoverFocusMode() == .automatic else { completion(false); return }
    guard !focusInFlight else { completion(false); return }
    focusInFlight = true
    DispatchQueue.global(qos: .userInteractive).async {
        let accepted: Bool
        if viaOmniWM {
            accepted = omniwmFocusRawWindow(wid)
        } else {
            accepted = noRaiseFocusWindow(pid: pid, wid: wid) == .success
        }
        DispatchQueue.main.async {
            focusInFlight = false
            completion(accepted)
        }
    }
}

// Apps that hover must never focus (omarchy's JetBrains-style
// no_follow_mouse). One app name per line, # comments.
let ignoredApps: Set<String> = {
    let f = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent(".config/omacosy/ffm-ignore")
    guard let text = try? String(contentsOf: f, encoding: .utf8) else { return [] }
    return Set(text.split(separator: "\n")
        .map { $0.trimmingCharacters(in: .whitespaces).lowercased() }
        .filter { !$0.isEmpty && !$0.hasPrefix("#") })
}()

// Event-driven: a global mouseMoved monitor replaces the old 80ms
// poll. "Focus follows mouse MOVEMENT, not hover position" (Hyprland
// semantics) is structural now — a stationary cursor produces no
// events, so it can never steal focus (a freshly launched window that
// self-activates under an idle pointer keeps its focus; the poll used
// to deactivate System Settings mid-launch and sink it behind the
// tiles). Drags are excluded for free too: dragging delivers
// mouseDragged, never mouseMoved.
let processMinInterval = 0.04 // hit-test at most ~25Hz during motion
let dwellSeconds = 0.10 // hover this long over a new window to focus it

var pendingKey = ""
var lastProcessAt = 0.0
var dwellWork: DispatchWorkItem? = nil

func displayBounds() -> [CGRect] {
    var ids = [CGDirectDisplayID](repeating: 0, count: 8)
    var n: UInt32 = 0
    guard CGGetActiveDisplayList(8, &ids, &n) == .success else { return [] }
    return (0..<Int(n)).map { CGDisplayBounds(ids[$0]) }
}

// Only a display-sized Dock backing window above an AX-confirmed
// fullscreen content window is transparent to hover hit-testing.
// Ordinary Dock UI and all application panels remain blockers.
func fullscreenBackdrop(_ owner: String, _ layer: Int, _ rect: CGRect,
                        _ screens: [CGRect], _ windows: [[String: Any]]) -> Bool {
    guard owner == "Dock", layer == 20, screens.contains(rect) else { return false }
    for candidate in windows {
        guard candidate["kCGWindowLayer"] as? Int == 0,
              let bounds = candidate["kCGWindowBounds"] as? [String: Any],
              let frame = CGRect(dictionaryRepresentation: bounds as CFDictionary), frame == rect,
              let pid = candidate["kCGWindowOwnerPID"] as? pid_t,
              let wid = candidate["kCGWindowNumber"] as? UInt32 else { continue }
        guard HoverFocusMode.forApplication(bundleID: NSRunningApplication(processIdentifier: pid)?.bundleIdentifier) == .automatic else { continue }
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.1)
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(app, kAXWindowsAttribute as CFString, &value) == .success,
              let elements = value as? [AXUIElement] else { continue }
        for element in elements {
            var id: UInt32 = 0
            guard AXWindowID(element, &id) == .success, id == wid else { continue }
            var fullscreen: CFTypeRef?
            if AXUIElementCopyAttributeValue(element, "AXFullScreen" as CFString, &fullscreen) == .success,
               fullscreen as? Bool == true { return true }
        }
    }
    return false
}

typealias Cand = (pid: pid_t, num: Int, rect: CGRect, owner: String, blocking: Bool)

// Front-to-back layer-0 windows that pass the visibility filter.
// (Side effect vs the old single pass: an ignore-listed
// offscreen-stashed sliver no longer blocks focus — it's filtered
// before the ignore check, which is the behaviour we always wanted.)
func windowCandidates() -> [Cand] {
    guard let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements],
        kCGNullWindowID) as? [[String: Any]] else { return [] }
    let screens = displayBounds()
    let frontPid = NSWorkspace.shared.frontmostApplication?.processIdentifier ?? -1
    // The ordinary windows, collected first because the overlay test below
    // asks whether something in FRONT of them wraps one, and the list runs
    // front to back.
    //
    // 200x200 so a genuinely small panel cannot be excused by happening to
    // enclose some tiny utility window. Nothing a person tiles is that
    // small: a four-way split of a 1440x900 display still leaves 708x438.
    var realWindows: [(pid: pid_t, rect: CGRect)] = []
    for w in list {
        guard let layer = w["kCGWindowLayer"] as? Int, layer == 0,
            let b = w["kCGWindowBounds"] as? [String: Any],
            let x = b["X"] as? CGFloat, let y = b["Y"] as? CGFloat,
            let wd = b["Width"] as? CGFloat, let h = b["Height"] as? CGFloat,
            let pid = w["kCGWindowOwnerPID"] as? pid_t,
            wd >= 200, h >= 200
        else { continue }
        realWindows.append((pid, CGRect(x: x, y: y, width: wd, height: h)))
    }
    var cands: [Cand] = []
    for w in list { // list is front-to-back
        guard let layer = w["kCGWindowLayer"] as? Int,
            let b = w["kCGWindowBounds"] as? [String: Any],
            let x = b["X"] as? CGFloat, let y = b["Y"] as? CGFloat,
            let wd = b["Width"] as? CGFloat, let h = b["Height"] as? CGFloat,
            let pid = w["kCGWindowOwnerPID"] as? pid_t,
            let num = w["kCGWindowNumber"] as? Int
        else { continue }
        let owner = (w["kCGWindowOwnerName"] as? String) ?? ""
        // Windows ABOVE layer 0 are floating panels — 1Password's Touch
        // ID prompt sits at 101 — and hover-focus must not tunnel
        // through them to the tile underneath, which is precisely how
        // that prompt kept losing focus to whatever it covered. They
        // are not focus targets either, so they are carried as blockers:
        // hovering one leaves focus exactly where it is.
        //
        // Two things above layer 0 are emphatically NOT panels, and
        // treating them as such would freeze focus everywhere: our own
        // border overlay, which sits at layer 3 stretched over the
        // focused window, and the Window Server's own windows — the
        // CURSOR is one of them, at layer 2147483630, and it covers the
        // hit-test point by definition.
        let blocking = layer > 0
            && !owner.hasPrefix("omacosy-borders")
            && owner != "Window Server"
        guard layer == 0 || blocking else { continue }
        let rect = CGRect(x: x, y: y, width: wd, height: h)
        if fullscreenBackdrop(owner, layer, rect, screens, list) { continue }
        // A third kind is not a panel either, and cannot be named in
        // advance: an app-wide overlay spanning a whole display.
        // LanguageTool for Desktop ships two, both 1440x900 at layer 3,
        // and either one stops hover focus dead across the entire
        // screen — the hit test meets it first wherever the pointer is
        // and returns "leave focus alone".
        //
        // The panel rule protects a DISCRETE thing: a Touch ID prompt,
        // a HUD. Something covering a display end to end is an overlay,
        // and a rule about not tunnelling under panels cannot have
        // meant "disable hover focus". Drop it from the candidates so
        // it neither blocks nor is a target, and keep looking beneath.
        //
        // Not detectable any other way. These report kCGWindowAlpha 1.0
        // and a normal sharing state; they are transparent where they
        // are drawn, not at the window level, so the window server
        // describes them exactly like a solid window.
        //
        // 0.95 rather than exact equality: menu-bar insets and display
        // scaling leave a window a few points short of its display, and
        // nothing that is genuinely a panel comes close to this.
        //
        // The same overlay also appears WINDOW-sized, which the display
        // test alone does not catch. LanguageTool's third window tracks
        // whichever window is focused, sitting on it with a margin:
        // measured at -64,382 852x582 over a Ghostty window at 8,454
        // 708x438, its frame inflated by 72 points on every side. Hover
        // focus died over that window and nowhere else, which is what made
        // it look random rather than app-wide.
        //
        // So the test is the shape of the thing, not its size: a window
        // that COVERS another application's window is a decoration of it.
        // A panel worth protecting sits over part of the screen and takes
        // only a corner of what is under it. A full-display overlay is the
        // same rule seen from further away, and both are kept because a
        // display with no ordinary window on it has nothing to cover.
        //
        // How much is "covers" was strict containment, and that missed a
        // third shape. Measured: LanguageTool's window at 802,-64 702x1027
        // is anchored to Safari at 714,8 718x883 inflated by 72 points on
        // the top, right and bottom, but starts 88 points inside its left
        // edge. It wraps three sides of four, so containment is false, the
        // window survives as a panel, and hover focus over that Safari
        // window dies while the rest of the display is fine.
        //
        // So the test is a FRACTION of the covered window, not all of it.
        // 0.7 separates the two cases by a wide margin: that overlay takes
        // 630x883 of Safari, 87.7% of it, while a 1Password Touch ID
        // prompt over a half-display tile takes about 19%. Nothing that is
        // genuinely a discrete panel comes near it, which is the argument
        // the 0.95 display test already makes, one level down. It also
        // subsumes containment, the 100% case, so there is one rule here
        // instead of two.
        //
        // The overlay must also be BIGGER than the window it covers. That
        // is what separates a decoration from a panel that merely sits
        // over a small window: a decoration is inflated around its window
        // and so is larger, while a Touch ID prompt or a Raycast panel is
        // not. Without this, the 70% test would drop such a panel over a
        // small window and hover would steal focus from it. By AREA, not
        // both dimensions: the 702x1027 shape above is narrower than the
        // 718x883 Safari it covers (702 < 718) but larger overall.
        //
        // Being larger still is not enough on its own, because "larger"
        // is trivially true for anything over a small enough window. A
        // Raycast panel (750x474) over a 400x300 floating window covers
        // it fully and is larger, so it would be dropped as a decoration
        // and hover would steal focus from the panel. A real decoration
        // is inflated around its window by a fixed margin, so it is
        // larger by a bounded factor, not an arbitrary one: the two
        // shapes measured above are 1.6x and 1.14x the window they
        // cover, while that panel is 2.96x. So 2x by area separates a
        // decoration from a panel that merely happens to be bigger than
        // the small window under it.
        //
        // Same-app is deliberately excluded: an app drawing a shade over
        // its own window is doing it on purpose, and blocking is right.
        // A full-display window of the *frontmost* app is real UI, not a
        // transparent decoration: Flameshot's raised capture overlay lives at
        // a key-window level above layer 0 and must block hover focus rather
        // than letting it tunnel through to the window being screenshotted.
        if blocking, owner != "Dock", pid != frontPid, screens.contains(where: { scr in
            let i = rect.intersection(scr)
            return !i.isNull && i.width * i.height >= scr.width * scr.height * 0.95
        }) { continue }
        if blocking, owner != "Dock", realWindows.contains(where: {
            guard $0.pid != pid else { return false }
            let i = rect.intersection($0.rect)
            return !i.isNull && i.width * i.height >= $0.rect.width * $0.rect.height * 0.7
                && rect.width * rect.height > $0.rect.width * $0.rect.height
                && rect.width * rect.height <= $0.rect.width * $0.rect.height * 2
        }) { continue }
        // AeroSpace hides inactive-workspace windows mostly offscreen
        // with a sliver visible — ignore anything <30% on-screen
        let visible = screens.reduce(CGFloat(0)) { acc, scr in
            let i = rect.intersection(scr)
            return acc + (i.isNull ? 0 : i.width * i.height)
        }
        if rect.width * rect.height > 0, visible / (rect.width * rect.height) < 0.3 {
            continue
        }
        cands.append((pid, num, rect, owner, blocking))
    }
    return cands
}

func topWindowUnder(_ p: CGPoint, _ cands: [Cand]) -> (pid: pid_t, key: String, rect: CGRect, wid: UInt32)? {
    for c in cands {
        guard c.rect.contains(p) else { continue }
        // a floating panel is under the cursor: same stance as the
        // ignore list — leave focus exactly where it is rather than
        // falling through to whatever it covers
        if c.blocking { return nil }
        // topmost window is ignore-listed: leave focus alone entirely
        // (don't fall through to the window beneath)
        if ignoredApps.contains(c.owner.lowercased()) { return nil }
        return (c.pid, "\(c.pid):\(c.num)", c.rect, UInt32(c.num))
    }
    return nil
}

// Hit-testing uses filtered CG windows; focus resolves that exact window ID.
// AX positional hit-testing can return offscreen-stashed windows.
let debug = ProcessInfo.processInfo.environment["OMACOSY_FFM_DEBUG"] != nil
func dbg(_ m: String) {
    if debug { FileHandle.standardError.write((m + "\n").data(using: .utf8)!) }
}

// Shared by motion events and the dwell confirmation: hit-test the
// cursor and either focus (dwell confirmed) or arm the dwell timer.
// The timer path exists because events stop when the cursor stops —
// "glide into a window and rest" must still confirm ~100ms later.
let overlayFlag = "/tmp/omacosy-overlay-active-\(getuid())"

var hoverFocusMode: HoverFocusMode?
@discardableResult
func refreshHoverFocusMode() -> HoverFocusMode {
    let front = NSWorkspace.shared.frontmostApplication
    let mode = HoverFocusMode.forApplication(bundleID: front?.bundleIdentifier)
    if mode != hoverFocusMode {
        hoverFocusMode = mode
        WindowDiagnostics.shared.record("ffm.mode", [
            "mode": mode.rawValue, "front_pid": Int(front?.processIdentifier ?? -1),
            "bundle_id": front?.bundleIdentifier ?? ""])
    }
    return mode
}

// OmniWM has its own focus-follows-mouse, and the two fight. launchd
// starts this agent at every login whichever manager runs, so it stands
// down by itself while OmniWM runs, however it was started. The one
// exception is a macOS native fullscreen Space: OmniWM skips focus-follows-
// mouse there, so ffm forwards that hover to OmniWM's own focus IPC.
let omniwmBundleID = "com.barut.OmniWM"
// Cached for 0.5 s, as in borders.swift: process() runs up to ~25 times a
// second while the mouse moves, and the lookup walks every running app.
var omniwmCached = false
var omniwmCheckedAt = Date.distantPast
func omniwmRunning() -> Bool {
    if Date().timeIntervalSince(omniwmCheckedAt) < 0.5 { return omniwmCached }
    omniwmCheckedAt = Date()
    omniwmCached = !NSRunningApplication.runningApplications(withBundleIdentifier: omniwmBundleID).isEmpty
    return omniwmCached
}

// A window covering a whole display and reporting AXFullScreen is in a
// macOS native fullscreen Space. OmniWM suppresses focus-follows-mouse on
// those displays, so ffm handles this one case while OmniWM is running.
// Cache by window for a short moment: mouse motion can fire at 25 Hz and
// the AX query should not run on every sample.
var nativeFullscreenCache: (key: String, result: Bool, until: Date)?

func windowCoversDisplay(_ rect: CGRect, screens: [CGRect]) -> Bool {
    screens.contains { scr in
        let i = rect.intersection(scr)
        return !i.isNull && i.width * i.height >= scr.width * scr.height * 0.99
    }
}

func nativeFullscreenWindow(pid: pid_t, wid: UInt32, rect: CGRect, screens: [CGRect]) -> Bool {
    guard windowCoversDisplay(rect, screens: screens) else { return false }
    let key = "\(pid):\(wid)"
    let now = Date()
    if let cache = nativeFullscreenCache, cache.key == key, cache.until > now {
        return cache.result
    }
    var result = false
    let app = AXUIElementCreateApplication(pid)
    AXUIElementSetMessagingTimeout(app, 0.1)
    var value: CFTypeRef?
    if AXUIElementCopyAttributeValue(app, kAXWindowsAttribute as CFString, &value) == .success,
       let elements = value as? [AXUIElement] {
        for element in elements {
            var id: UInt32 = 0
            guard AXWindowID(element, &id) == .success, id == wid else { continue }
            var fullscreen: CFTypeRef?
            if AXUIElementCopyAttributeValue(element, "AXFullScreen" as CFString, &fullscreen) == .success,
               fullscreen as? Bool == true { result = true }
            break
        }
    }
    nativeFullscreenCache = (key, result, now.addingTimeInterval(0.25))
    return result
}

func process(confirmed: Bool) {
    guard refreshHoverFocusMode() == .automatic else {
        pendingKey = ""
        dwellWork?.cancel()
        return
    }
    // the workspace overview is up: it holds key focus deliberately,
    // and it floats above layer 0 so the hit-test would tunnel through
    // it and focus the tile underneath — stealing key out from under
    // the user's click. Stand down entirely.
    if FileManager.default.fileExists(atPath: overlayFlag) {
        pendingKey = ""
        return
    }
    // never move focus mid-drag (belt — mouseMoved doesn't fire then,
    // but the dwell timer can)
    if CGEventSource.buttonState(.combinedSessionState, button: .left)
        || CGEventSource.buttonState(.combinedSessionState, button: .right) {
        pendingKey = ""
        return
    }
    guard let e = CGEvent(source: nil) else { return }
    let cands = windowCandidates()
    guard let hit = topWindowUnder(e.location, cands) else {
        pendingKey = ""
        dwellWork?.cancel()
        return
    }
    let omniwm = omniwmRunning()
    let fullscreen = nativeFullscreenWindow(
        pid: hit.pid, wid: hit.wid, rect: hit.rect, screens: displayBounds())
    if omniwm && !fullscreen {
        pendingKey = ""
        dwellWork?.cancel()
        return
    }
    if confirmed && hit.key != pendingKey {
        // A dialog/player appeared after the mouse stopped. A dwell callback
        // is not new mouse intent and must not arm focus behind that window.
        pendingKey = ""
        dwellWork?.cancel()
        return
    }
    // judge "already focused" by reality, not our own bookkeeping — a
    // silently failed focus attempt must be retried, not remembered
    let frontPid = NSWorkspace.shared.frontmostApplication?.processIdentifier ?? -1
    let app = AXUIElementCreateApplication(hit.pid)
    AXUIElementSetMessagingTimeout(app, 0.1)
    var focusedValue: CFTypeRef?
    var focusedID: UInt32 = 0
    if hit.pid == frontPid,
       AXUIElementCopyAttributeValue(app, kAXFocusedWindowAttribute as CFString, &focusedValue) == .success,
       let focusedValue, CFGetTypeID(focusedValue) == AXUIElementGetTypeID(),
       AXWindowID(focusedValue as! AXUIElement, &focusedID) == .success,
       focusedID == hit.wid {
        pendingKey = ""
        dwellWork?.cancel()
        return
    }
    if confirmed, hit.key == pendingKey {
        pendingKey = ""
        guard !focusInFlight else { return }
        let focusID = UUID().uuidString
        WindowDiagnostics.shared.record("ffm.focus.begin", [
            "focus_request": focusID, "id": Int(hit.wid), "pid": Int(hit.pid),
            "front_pid": Int(frontPid), "cursor": [e.location.x, e.location.y],
            "target_frame": diagnosticRect(hit.rect), "stack": diagnosticNativeStack()])
        requestHoverFocus(pid: hit.pid, wid: hit.wid, viaOmniWM: omniwm) { accepted in
            WindowDiagnostics.shared.record("ffm.focus.end", [
                "focus_request": focusID, "id": Int(hit.wid), "pid": Int(hit.pid),
                "manager_accepted": accepted,
                "front_pid": Int(NSWorkspace.shared.frontmostApplication?.processIdentifier ?? -1),
                "stack": diagnosticNativeStack()])
        }
        return
    }
    if hit.key != pendingKey {
        pendingKey = hit.key
        dwellWork?.cancel()
        let work = DispatchWorkItem { process(confirmed: true) }
        dwellWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + dwellSeconds, execute: work)
    }
}

@main
struct OmacosyWindowAgent {
    static func main() {
        guard AXIsProcessTrustedWithOptions(
            ["AXTrustedCheckOptionPrompt": true] as CFDictionary) else {
            FileHandle.standardError.write(Data("omacosy-ffm: waiting for Accessibility permission\n".utf8))
            while !AXIsProcessTrusted() { Thread.sleep(forTimeInterval: 1) }
            exit(2)
        }
        FileHandle.standardError.write(Data("omacosy-ffm: ready; no-raise focus and window lifecycle events\n".utf8))
        let app = NSApplication.shared
        app.setActivationPolicy(.prohibited)
        let windowLifecycle = WindowLifecycle()
        windowLifecycle.start()
        refreshHoverFocusMode()
        var trailingWork: DispatchWorkItem?
        func cancelPendingFocus() {
            pendingKey = ""
            dwellWork?.cancel()
            trailingWork?.cancel()
            trailingWork = nil
        }
        NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didActivateApplicationNotification,
                                                          object: nil, queue: .main) { _ in
            MainActor.assumeIsolated {
                cancelPendingFocus()
                refreshHoverFocusMode()
            }
        }
        NSEvent.addGlobalMonitorForEvents(matching: [.keyDown, .leftMouseDown, .rightMouseDown, .scrollWheel]) { _ in
            cancelPendingFocus()
        }
        NSEvent.addGlobalMonitorForEvents(matching: .mouseMoved) { _ in
            let now = CFAbsoluteTimeGetCurrent()
            if now - lastProcessAt < processMinInterval {
                // trailing edge: a fast flick's FINAL event (the one actually
                // over the new window) can land inside the throttle window —
                // dropping it without a follow-up left the window unfocused
                // until the next twitch of the mouse
                if trailingWork == nil {
                    let work = DispatchWorkItem {
                        trailingWork = nil
                        lastProcessAt = CFAbsoluteTimeGetCurrent()
                        process(confirmed: false)
                    }
                    trailingWork = work
                    DispatchQueue.main.asyncAfter(deadline: .now() + processMinInterval, execute: work)
                }
                return
            }
            trailingWork?.cancel()
            trailingWork = nil
            lastProcessAt = now
            process(confirmed: false)
        }
        withExtendedLifetime(windowLifecycle) { app.run() }
    }
}
