import AppKit
import ApplicationServices

@_silgen_name("_AXUIElementGetWindow")
private func wowAXWindowID(_ element: AXUIElement, _ id: UnsafeMutablePointer<CGWindowID>) -> AXError

struct WoWDisplayTarget {
    let name: String
    let frame: CGRect
    let pixels: CGSize
    let builtin: Bool
}

func preferredWoWDisplay(_ displays: [WoWDisplayTarget]) -> WoWDisplayTarget? {
    displays.first { $0.name.lowercased().contains("c49rg9") }
        ?? displays.first { $0.builtin } ?? displays.first
}

func wowDisplayFrameMatches(_ frame: CGRect, _ target: CGRect) -> Bool {
    abs(frame.minX - target.minX) <= 2 && abs(frame.minY - target.minY) <= 2
        && abs(frame.width - target.width) <= 2 && abs(frame.height - target.height) <= 2
}

private func wowWorkspace(_ target: WoWDisplayTarget) -> String {
    target.name.lowercased().contains("c49rg9") ? "12" : "2"
}

private func wowAeroSpace(_ arguments: [String]) -> String {
    let process = Process(), output = Pipe(), errors = Pipe()
    process.executableURL = URL(fileURLWithPath: "/opt/homebrew/bin/aerospace")
    process.arguments = arguments
    process.standardOutput = output; process.standardError = errors
    do { try process.run() } catch { fail("wow-display: AeroSpace unavailable: \(error)") }
    let deadline = Date().addingTimeInterval(3)
    while process.isRunning && Date() < deadline { Thread.sleep(forTimeInterval: 0.01) }
    if process.isRunning { process.terminate(); fail("wow-display: AeroSpace timed out") }
    let result = String(data: output.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
    let message = String(data: errors.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
    guard process.terminationStatus == 0 else {
        WindowDiagnostics.shared.record("wow.display.failed", ["args": arguments, "error": message])
        fail("wow-display: \(arguments.joined(separator: " ")): \(message)")
    }
    return result
}

private func wowDisplays() -> [WoWDisplayTarget] {
    NSScreen.screens.compactMap { screen in
        guard let id = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber else { return nil }
        let display = CGDirectDisplayID(id.uint32Value)
        return WoWDisplayTarget(name: screen.localizedName, frame: CGDisplayBounds(display),
            pixels: CGSize(width: CGDisplayPixelsWide(display), height: CGDisplayPixelsHigh(display)),
            builtin: CGDisplayIsBuiltin(display) != 0)
    }
}

func runWoWDisplay(_ args: [String]) {
    let action = args.first ?? "status"
    if action == "self-test" {
        let laptop = WoWDisplayTarget(name: "Built-in Retina Display", frame: CGRect(x: 0, y: 0, width: 1512, height: 982), pixels: CGSize(width: 3024, height: 1964), builtin: true)
        let cr9 = WoWDisplayTarget(name: "C49RG9x", frame: CGRect(x: -1796, y: -1440, width: 5120, height: 1440), pixels: CGSize(width: 5120, height: 1440), builtin: false)
        precondition(preferredWoWDisplay([laptop, cr9])?.name == cr9.name)
        precondition(preferredWoWDisplay([cr9, laptop])?.name == cr9.name)
        precondition(preferredWoWDisplay([laptop])?.builtin == true)
        precondition(preferredWoWDisplay([]) == nil)
        precondition(wowWorkspace(cr9) == "12")
        precondition(wowWorkspace(laptop) == "2")
        precondition(!wowDisplayFrameMatches(laptop.frame, cr9.frame))
        precondition(!wowDisplayFrameMatches(CGRect(x: -1796, y: -1440, width: 1512, height: 982), cr9.frame))
        precondition(wowDisplayFrameMatches(cr9.frame, cr9.frame))
        print("PASS: CR9 preferred across enumeration changes; laptop fallback; full display bounds; no-op when aligned")
        return
    }
    guard action == "sync" || action == "status" else { fail("wow-display: use status, sync or self-test") }
    guard let target = preferredWoWDisplay(wowDisplays()) else { fail("wow-display: no active display") }
    let apps = NSRunningApplication.runningApplications(withBundleIdentifier: "com.blizzard.worldofwarcraft")
    let pids = Set(apps.map { $0.processIdentifier })
    let candidates = (CGWindowListCopyWindowInfo(.excludeDesktopElements, kCGNullWindowID) as? [[String: Any]] ?? []).compactMap { row -> (pid_t, UInt32, CGRect)? in
        guard let pid = row["kCGWindowOwnerPID"] as? pid_t, pids.contains(pid),
              row["kCGWindowLayer"] as? Int == 0, let id = row["kCGWindowNumber"] as? UInt32,
              let bounds = row["kCGWindowBounds"] as? [String: Any],
              let frame = CGRect(dictionaryRepresentation: bounds as CFDictionary),
              frame.width >= 400, frame.height >= 300 else { return nil }
        return (pid, id, frame)
    }
    var report: [String: Any] = ["monitor": target.name, "target": diagnosticRect(target.frame),
        "resolution": [Int(target.pixels.width), Int(target.pixels.height)], "running": !apps.isEmpty]
    guard let (pid, id, current) = candidates.max(by: { $0.2.width * $0.2.height < $1.2.width * $1.2.height }) else {
        if action == "status" { print(String(data: try! JSONSerialization.data(withJSONObject: report), encoding: .utf8)!) }
        return
    }
    report["pid"] = Int(pid); report["id"] = Int(id); report["frame"] = diagnosticRect(current)
    let workspace = wowWorkspace(target)
    let managed = wowAeroSpace(["list-windows", "--monitor", "all", "--pid", String(pid), "--format", "%{window-id} %{workspace}"])
        .split(separator: "\n").map { $0.split(separator: " ").map(String.init) }
        .first { $0.first == String(id) }
    let currentWorkspace = managed?.last
    report["workspace"] = currentWorkspace ?? "unmanaged"
    report["target_workspace"] = workspace
    let aligned = wowDisplayFrameMatches(current, target.frame) && currentWorkspace == workspace
    report["aligned"] = aligned
    if action == "status" {
        print(String(data: try! JSONSerialization.data(withJSONObject: report), encoding: .utf8)!)
        return
    }
    guard !aligned else { return }
    guard currentWorkspace != nil else {
        WindowDiagnostics.shared.record("wow.display.failed", ["id": Int(id), "error": "unmanaged game window; select Windowed display mode"])
        fail("wow-display: game window is not managed by AeroSpace; select Windowed display mode")
    }
    let follow = NSWorkspace.shared.frontmostApplication?.processIdentifier == pid
    if currentWorkspace != workspace {
        var move = ["move-node-to-workspace", "--window-id", String(id)]
        if follow { move.append("--focus-follows-window") }
        move.append(workspace)
        _ = wowAeroSpace(move)
    }
    let app = AXUIElementCreateApplication(pid)
    AXUIElementSetMessagingTimeout(app, 0.3)
    var value: CFTypeRef?
    guard AXUIElementCopyAttributeValue(app, kAXWindowsAttribute as CFString, &value) == .success,
          let windows = value as? [AXUIElement], let window = windows.first(where: { element in
              var found: CGWindowID = 0
              return wowAXWindowID(element, &found) == .success && found == id
          }) else { fail("wow-display: managed game window unavailable") }
    var point = target.frame.origin, size = target.frame.size
    let position = AXValueCreate(.cgPoint, &point)!, dimensions = AXValueCreate(.cgSize, &size)!
    for (attribute, requested) in [(kAXPositionAttribute, position), (kAXSizeAttribute, dimensions), (kAXPositionAttribute, position)] {
        let result = AXUIElementSetAttributeValue(window, attribute as CFString, requested)
        guard result == .success else { fail("wow-display: \(attribute) failed: \(result.rawValue)") }
    }
    WindowDiagnostics.shared.record("wow.display.restored", report)
}
