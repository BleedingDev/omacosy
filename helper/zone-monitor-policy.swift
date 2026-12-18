// Pure policy: a window can end up owned by a workspace on another physical
// display than the one its frame actually sits on. That happens for a freshly
// restored window and also for a known floating window when a display wake
// temporarily moves windows on the main display before OmniWM's debounced
// topology change catches up and rebinds their workspace. Reconcile membership
// to the physical display before enforcing geometry, for both new and known
// windows.
import Foundation
import CoreGraphics

struct ZoneMonitor: Equatable {
    let name: String
    let frame: CGRect // CG / AX coordinates, including negative origins.
}

func zonePhysicalMonitor(_ rect: CGRect, screens: [ZoneMonitor]) -> String? {
    guard rect.width > 0, rect.height > 0 else { return nil }
    let area = rect.width * rect.height
    let matches = screens.filter {
        let intersection = rect.intersection($0.frame)
        return !intersection.isNull && intersection.width * intersection.height / area >= 0.7
    }
    // Ambiguous/mostly hidden windows, mirrored screens and stashed slivers
    // are not evidence of a restore destination.
    return matches.count == 1 ? matches[0].name : nil
}

// True while a visible window's reported workspace monitor disagrees with the
// display that actually contains its frame. Such a window is waiting for the
// display topology to settle (or for the restore below); it must not be
// teleported to the reported workspace's target frame in the meantime.
func zoneWindowMonitorMismatch(workspace: String, monitor: String, frame: CGRect,
                               screens: [ZoneMonitor], visible: [String: [String]]) -> Bool {
    guard visible[monitor] == [workspace], screens.count > 1,
          let physical = zonePhysicalMonitor(frame, screens: screens), physical != monitor
    else { return false }
    return true
}

func zoneRestoreDestination(action: String, pinned: Bool, fullscreen: Bool,
                            workspace: String, monitor: String, frame: CGRect,
                            screens: [ZoneMonitor], visible: [String: [String]]) -> String? {
    guard action == "sync", !pinned, !fullscreen,
          zoneWindowMonitorMismatch(workspace: workspace, monitor: monitor, frame: frame,
                                    screens: screens, visible: visible),
          let physical = zonePhysicalMonitor(frame, screens: screens),
          let targets = visible[physical], targets.count == 1, let target = targets.first,
          target != workspace else { return nil }
    return target
}

// One pure predicate is also used by the last check immediately before writes.
func zoneWindowStillEligible(id: Int, pid: Int, workspace: String, monitor: String,
                              current: [String: Any]?, fullscreen: Bool?, minimized: Bool?) -> Bool {
    guard let current, fullscreen == false, minimized == false else { return false }
    return current["window-id"] as? Int == id && current["app-pid"] as? Int == pid &&
        current["workspace"] as? String == workspace && current["monitor-name"] as? String == monitor &&
        current["window-layout"] as? String != "macos_native_fullscreen"
}
