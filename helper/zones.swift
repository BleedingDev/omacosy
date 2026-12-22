// Stable, gapless desktop zones. AeroSpace owns workspaces and focus; this
// helper places normal floating windows without changing the tiling tree.
import AppKit
import ApplicationServices
import Darwin
import CryptoKit

@_silgen_name("_AXUIElementGetWindow")
private func zoneWindowID(_ element: AXUIElement, _ id: UnsafeMutablePointer<CGWindowID>) -> AXError

private struct ZonePlacement: Codable, Equatable {
    var slot: Int
    var free = false
    var maximized = false
    var anchored: Bool? // Explicit slot selection overrides automatic lone-window centering.
}

private func zoneRequestedPlacement(_ saved: ZonePlacement?, preferred: Int,
                                    action: String, focused: Bool) -> ZonePlacement {
    var placement = saved ?? ZonePlacement(slot: preferred)
    guard focused else { return placement }
    switch action {
    case "free": placement.free.toggle()
    case "maximize": placement.maximized.toggle(); placement.free = false
    case "left", "center", "right", "step-left", "step-right":
        placement.free = false; placement.maximized = false; placement.anchored = true
    default: break
    }
    return placement
}

private enum ZoneLayout: String, Codable, CaseIterable {
    case half = "quarter-half-quarter", thirds, quarters
    var edges: [CGFloat] {
        switch self {
        case .half: return [0, 0.25, 0.75, 1]
        case .thirds: return [0, 1.0/3, 2.0/3, 1]
        case .quarters: return [0, 0.25, 0.5, 0.75, 1]
        }
    }
    var slots: Int { edges.count - 1 }
    var next: ZoneLayout { self == .half ? .thirds : self == .thirds ? .quarters : .half }
}

// OmniWM raw workspace names (2 vs 12) encode display ownership. Keep
// separate sessions when docked and undocked, independent of boot-local IDs.
private struct ZoneHome: Codable {
    let id: Int
    let title: String
    let workspace: String
    let monitor: String
    var placement: ZonePlacement?
}

private struct ZoneSession: Codable {
    var process: String
    var live: [ZoneHome]
    var pending: [ZoneHome] = []
    var deadline: TimeInterval = 0

    mutating func match(_ windows: [ZoneHome], process next: String, now: TimeInterval) -> [Int: ZoneHome] {
        if process != next {
            pending = live.sorted { $0.id < $1.id }
            live = []
            process = next
            // Allow a launch burst, not unrelated windows opened later.
            deadline = now + 15
        }
        if now > deadline { pending = [] }
        var matches: [Int: ZoneHome] = [:]
        let fresh = windows.filter { w in !live.contains { $0.id == w.id } }.sorted { $0.id < $1.id }
        // Reserve exact titles first. Loading pages and duplicate titles
        // consume remaining positions in creation order, never IPC order.
        for w in fresh where !w.title.isEmpty {
            if let i = pending.firstIndex(where: { $0.title == w.title }) {
                matches[w.id] = pending.remove(at: i)
            }
        }
        for w in fresh where matches[w.id] == nil && !pending.isEmpty {
            matches[w.id] = pending.removeFirst()
        }
        live = windows
        return matches
    }
}

private struct ZoneState: Codable {
    var sessions: [String: ZoneSession]?
    var boot: String
    var thirds = false // Legacy default retained when migrating existing state.
    var layouts: [String: ZoneLayout]?
    func layout(_ workspace: String) -> ZoneLayout {
        layouts?[workspace] ?? (thirds ? .thirds : .half)
    }
    var windows: [String: ZonePlacement] = [:]
}

private func zoneOmniwmActive() -> Bool {
    !NSRunningApplication.runningApplications(withBundleIdentifier: "com.barut.OmniWM").isEmpty
}

private func zoneOmniBinary() -> String {
    FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".local/bin/omacosy-omni").path
}

private func zoneOmniRun(_ args: [String], timeout: TimeInterval = 2) throws -> Data {
    let p = Process(), out = Pipe(), err = Pipe()
    p.executableURL = URL(fileURLWithPath: zoneOmniBinary())
    p.arguments = args
    p.standardOutput = out
    p.standardError = err
    try p.run()
    let limit = Date().addingTimeInterval(timeout)
    while p.isRunning && Date() < limit { Thread.sleep(forTimeInterval: 0.01) }
    if p.isRunning { p.terminate(); throw NSError(domain: "zones: OmniWM timeout", code: 1) }
    let data = out.fileHandleForReading.readDataToEndOfFile()
    guard p.terminationStatus == 0 else {
        let reason = String(data: err.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
        throw NSError(domain: "zones: OmniWM \(args.joined(separator: " ")): \(reason)", code: Int(p.terminationStatus))
    }
    return data
}

private func zoneOmniPayload(_ query: String) throws -> [String: Any] {
    let data = try zoneOmniRun(["query", query])
    guard let root = try JSONSerialization.jsonObject(with: data) as? [String: Any],
          (root["ok"] as? Bool) == true,
          let result = root["result"] as? [String: Any],
          let payload = result["payload"] as? [String: Any] else {
        throw NSError(domain: "zones: invalid OmniWM query response (\(query))", code: 1)
    }
    return payload
}

private var zoneOmniWindowsCache: [[String: Any]]?
private var zoneOmniDisplaysCache: [[String: Any]]?

private func zoneOmniInvalidateCache() {
    zoneOmniWindowsCache = nil
}

private func zoneOmniWindows(useCache: Bool = true) throws -> [[String: Any]] {
    if useCache, let cached = zoneOmniWindowsCache { return cached }
    let windows = try zoneOmniPayload("windows")["windows"] as? [[String: Any]] ?? []
    if useCache { zoneOmniWindowsCache = windows }
    return windows
}

private func zoneOmniDisplays() throws -> [[String: Any]] {
    if let cached = zoneOmniDisplaysCache { return cached }
    let displays = try zoneOmniPayload("displays")["displays"] as? [[String: Any]] ?? []
    zoneOmniDisplaysCache = displays
    return displays
}

private func zoneOmniRow(_ window: [String: Any]) -> [String: Any] {
    let app = window["app"] as? [String: Any] ?? [:]
    let display = window["display"] as? [String: Any] ?? [:]
    let workspace = window["workspace"] as? [String: Any] ?? [:]
    let mode = window["mode"] as? String ?? ""
    let fullscreen = (window["layoutReason"] as? String) == "native-fullscreen"
        || (window["isFullscreen"] as? Bool ?? false)
    let layout = fullscreen ? "macos_native_fullscreen"
        : (mode == "floating" ? "floating" : "tiling")
    return [
        "window-id": window["windowId"] as? Int ?? 0,
        "app-bundle-id": app["bundleId"] as? String ?? "",
        "app-pid": window["pid"] as? Int ?? 0,
        "workspace": workspace["rawName"] as? String ?? "",
        "window-layout": layout,
        "monitor-name": display["name"] as? String ?? "",
        "app-name": app["name"] as? String ?? "",
        "window-title": window["title"] as? String ?? "",
    ]
}

private func zoneOmniRows(_ args: [String]) throws -> [[String: Any]] {
    if args.first == "list-windows" {
        if args.contains("--focused") {
            let focused = (try zoneOmniWindows(useCache: false).first { ($0["isFocused"] as? Bool) == true }).map(zoneOmniRow)
            return focused.map { [$0] } ?? []
        }
        return try zoneOmniWindows().map(zoneOmniRow)
    }
    if args.first == "list-workspaces" {
        let displays = try zoneOmniDisplays()
        var rows: [[String: Any]] = []
        for display in displays {
            guard let workspace = display["activeWorkspace"] as? [String: Any],
                  let raw = workspace["rawName"] as? String,
                  let name = display["name"] as? String else { continue }
            rows.append(["workspace": raw, "monitor-name": name])
        }
        return rows
    }
    throw NSError(domain: "zones: unsupported OmniWM query \(args.joined(separator: " "))", code: 1)
}

private func zoneOmniFloat(windowID: Int) throws -> String {
    let windows = try zoneOmniWindows(useCache: false)
    if let match = windows.first(where: { ($0["windowId"] as? Int) == windowID }) {
        if (match["mode"] as? String) == "floating" { return "" }
    }
    _ = try zoneOmniRun(["toggle-floating", String(windowID)])
    zoneOmniInvalidateCache()
    // Let OmniWM finish dropping the window from its tiling tree before
    // AX writes land on the new floating frame.
    Thread.sleep(forTimeInterval: 0.06)
    return ""
}

private func zoneOmniMove(windowID: Int, destination: String) throws -> String {
    _ = try zoneOmniRun(["move-window-to-workspace", String(windowID), destination])
    zoneOmniInvalidateCache()
    return ""
}

private func zoneCommand(_ args: [String]) throws -> String {
    if zoneOmniwmActive() {
        if args == ["list-workspaces", "--focused"] {
            let payload = try zoneOmniPayload("active-workspace")
            return ((payload["workspace"] as? [String: Any])?["rawName"] as? String) ?? ""
        }
        if args.count >= 4, args[0] == "list-windows", args[1] == "--focused", args.last == "%{workspace}" {
            let focused = try zoneOmniWindows(useCache: false).first { ($0["isFocused"] as? Bool) == true }
            return ((focused?["workspace"] as? [String: Any])?["rawName"] as? String) ?? ""
        }
        if args.count >= 4, args[0] == "layout", args[1] == "--window-id", args[3] == "floating" {
            return try zoneOmniFloat(windowID: Int(args[2]) ?? 0)
        }
        if args.count >= 4, args[0] == "move-node-to-workspace", args[1] == "--window-id" {
            return try zoneOmniMove(windowID: Int(args[2]) ?? 0, destination: args[3])
        }
    }
    let p = Process(), out = Pipe(), err = Pipe()
    let commandID = UUID().uuidString
    let started = ProcessInfo.processInfo.systemUptime
    WindowDiagnostics.shared.record("wm.command.begin", ["command": commandID, "args": args])
    defer { WindowDiagnostics.shared.record("wm.command.end", ["command": commandID,
        "duration": ProcessInfo.processInfo.systemUptime - started,
        "exit": p.isRunning ? -1 : (p.processIdentifier == 0 ? -2 : Int(p.terminationStatus))]) }
    p.executableURL = URL(fileURLWithPath: "/opt/homebrew/bin/aerospace")
    p.arguments = args
    // Explicit IDs below; never inherit a stale callback's target.
    p.environment = ProcessInfo.processInfo.environment.filter { !$0.key.hasPrefix("AEROSPACE_") }
    p.standardOutput = out; p.standardError = err
    try p.run()
    let limit = Date().addingTimeInterval(3)
    while p.isRunning && Date() < limit { Thread.sleep(forTimeInterval: 0.01) }
    if p.isRunning { p.terminate(); throw NSError(domain: "zones: AeroSpace timeout", code: 1) }
    let data = out.fileHandleForReading.readDataToEndOfFile()
    guard p.terminationStatus == 0 else {
        let reason = String(data: err.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
        throw NSError(domain: "zones: \(reason)", code: Int(p.terminationStatus))
    }
    return String(data: data, encoding: .utf8) ?? ""
}

private func zoneRows(_ args: [String]) throws -> [[String: Any]] {
    if zoneOmniwmActive() { return try zoneOmniRows(args) }
    let text = try zoneCommand(args + ["--json"])
    guard let data = text.data(using: .utf8),
          let rows = try JSONSerialization.jsonObject(with: data) as? [[String: Any]]
    else { throw NSError(domain: "zones: invalid AeroSpace response", code: 1) }
    return rows
}

private func zoneAttribute(_ element: AXUIElement, _ key: String) -> CFTypeRef? {
    var value: CFTypeRef?
    guard AXUIElementCopyAttributeValue(element, key as CFString, &value) == .success else { return nil }
    return value
}

private func zoneRect(_ window: AXUIElement) -> CGRect? {
    guard let p = zoneAttribute(window, kAXPositionAttribute), CFGetTypeID(p) == AXValueGetTypeID(),
          let s = zoneAttribute(window, kAXSizeAttribute), CFGetTypeID(s) == AXValueGetTypeID() else { return nil }
    var point = CGPoint.zero, size = CGSize.zero
    guard AXValueGetValue(p as! AXValue, .cgPoint, &point),
          AXValueGetValue(s as! AXValue, .cgSize, &size) else { return nil }
    return CGRect(origin: point, size: size)
}

// Shared rounded boundaries, rather than rounded widths, ensure adjacent
// thirds share the exact same edge even when the width is not divisible by 3.
private func zoneTarget(_ area: CGRect, slot: Int, layout: ZoneLayout, centered: Bool = false) -> CGRect {
    let edges = layout.edges
    let slot = centered ? 1 : min(max(0, slot), layout.slots - 1)
    let left = (area.width * edges[slot]).rounded()
    let right = (area.width * edges[slot + 1]).rounded()
    let x = centered ? area.minX + ((area.width - (right - left)) / 2).rounded() : area.minX + left
    return CGRect(x: x, y: area.minY, width: right - left, height: area.height)
}

// The laptop intentionally uses a full-size stack. Window cycling and
// explicit activation select its front window; layout never changes focus.
private func zoneCompactTarget(_ area: CGRect, slot: Int, count: Int) -> CGRect {
    area
}

private func zoneSame(_ a: CGRect, _ b: CGRect) -> Bool {
    abs(a.minX-b.minX) < 1 && abs(a.minY-b.minY) < 1 &&
    abs(a.width-b.width) < 1 && abs(a.height-b.height) < 1
}

private func zoneConstrainedFrame(_ target: CGRect, size: CGSize) -> CGRect? {
    guard size.width > 0, size.height > 0,
          size.width <= target.width + 1, size.height <= target.height + 1 else { return nil }
    return CGRect(x: target.minX + ((target.width - size.width) / 2).rounded(),
                  y: target.minY, width: size.width, height: size.height)
}

private func zoneSetFrame(_ window: AXUIElement, _ rect: CGRect, context: [String: Any]) -> Bool {
    var p = rect.origin, s = rect.size
    guard let position = AXValueCreate(.cgPoint, &p), let size = AXValueCreate(.cgSize, &s) else { return false }
    func write(_ attribute: String, _ value: AXValue) -> Bool {
        var fields = context
        fields["attribute"] = attribute
        fields["requested"] = diagnosticRect(rect)
        if attribute == kAXPositionAttribute {
            var point = CGPoint.zero
            if AXValueGetValue(value, .cgPoint, &point) { fields["value"] = [point.x, point.y] }
        } else {
            var size = CGSize.zero
            if AXValueGetValue(value, .cgSize, &size) { fields["value"] = [size.width, size.height] }
        }
        // Fullscreen can change even after the final WM snapshot. Recheck
        // natively before every individual AX write, without another WM refresh.
        guard zoneAttribute(window, "AXFullScreen") as? Bool == false,
              zoneAttribute(window, kAXMinimizedAttribute) as? Bool == false else {
            fields["reason"] = "fullscreen-minimized-or-unreadable"
            WindowDiagnostics.shared.record("geometry.skip", fields)
            return false
        }
        fields["before"] = zoneRect(window).map(diagnosticRect) ?? []
        WindowDiagnostics.shared.record("geometry.write.begin", fields)
        let result = AXUIElementSetAttributeValue(window, attribute as CFString, value)
        fields["ax_error"] = result.rawValue
        fields["after"] = zoneRect(window).map(diagnosticRect) ?? []
        WindowDiagnostics.shared.record("geometry.write.end", fields)
        return result == .success
    }
    // Shrink first so macOS does not clamp the position against the old size.
    guard write(kAXSizeAttribute, size), write(kAXPositionAttribute, position),
          write(kAXSizeAttribute, size) else { return false }
    guard let actual = zoneRect(window) else { return false }
    if zoneSame(actual, rect) { return true }
    // Video windows can enforce their aspect ratio even though AXSize is
    // writable. Keep the accepted size inside its zone and center its width;
    // never rewrite the player's preferences or treat letterboxing as failure.
    guard let fitted = zoneConstrainedFrame(rect, size: actual.size) else { return false }
    var fittedPoint = fitted.origin
    guard let fittedPosition = AXValueCreate(.cgPoint, &fittedPoint) else { return false }
    guard write(kAXPositionAttribute, fittedPosition) else { return false }
    return zoneRect(window).map { zoneSame($0, fitted) } ?? false
}

// Fixed-size utility/authentication windows must never take a desktop column.
private func zoneParticipates(subrole: String?, resizable: Bool, app: String, free: Bool = false) -> Bool {
    subrole == kAXStandardWindowSubrole && resizable && !free &&
    !["org.pqrs.Karabiner-Elements.Settings", "com.apple.systempreferences",
      "com.apple.SecurityAgent", "com.apple.authorizationhost",
      "com.apple.LocalAuthentication.UIAgent", "io.tailscale.ipn.macsys"].contains(app)
}

private let zoneBrowsers: Set<String> = ["com.microsoft.edgemac", "com.google.Chrome", "com.apple.Safari"]
private let zonePlayer = "com.colliderli.iina"

private func zonePreferredSlot(app: String, layout: ZoneLayout) -> Int {
    if app == "com.mitchellh.ghostty" { return layout.slots - 1 }
    // Keep the main browser in the middle when it and a newly opened player
    // arrive in the same pass. A lone window is centered independently below.
    if zoneBrowsers.contains(app) { return min(1, layout.slots - 1) }
    // New utility/player windows should consume a side before displacing a
    // browser that already owns the center slot.
    return 0
}

// Two or more normal IINA windows on CR9 share one column, stacked top to
// bottom by window id. The column is the rightmost one no browser requests,
// so browsers keep their slots. When a player closes, the survivor keeps the
// persisted column and the stack collapses to full height.
private func zoneStackColumn(browserSlots: Set<Int>, slots: Int) -> Int {
    (0..<slots).reversed().first { !browserSlots.contains($0) } ?? slots - 1
}

private func zoneStackRow(_ column: CGRect, row: Int, count: Int) -> CGRect {
    let top = (column.height * CGFloat(row) / CGFloat(count)).rounded()
    let bottom = (column.height * CGFloat(row + 1) / CGFloat(count)).rounded()
    return CGRect(x: column.minX, y: column.minY + top, width: column.width, height: bottom - top)
}

private typealias ZoneMember = (key: String, slot: Int, id: Int, persisted: Bool, preferred: Int)

// Allocates one CR9 area. The player stack takes part as a single member that
// wins its column; moves into, out of or within the stack are ignored so the
// next sync cannot flip the plan back.
private func zoneAreaSlots(_ members: [ZoneMember], players: Set<String>, browsers: Set<String>,
                           slots: Int, moving: (key: String, slot: Int)?) -> (slots: [String: Int], rows: [String: Int]) {
    var members = members
    // Reserve the middle before choosing a player stack column. Keep the
    // current browser stable across focus changes and window enumeration.
    if slots == 3, let browser = members.filter({ browsers.contains($0.key) }).min(by: {
        let left = $0.persisted && $0.slot == 1, right = $1.persisted && $1.slot == 1
        return left == right ? $0.id < $1.id : left
    }) {
        let centered = normalizedSlots(members, slots: slots, moving: (browser.key, 1))
        for i in members.indices {
            members[i].slot = centered[members[i].key]!
            members[i].persisted = true
        }
    }
    let stack = members.filter { players.contains($0.key) }.sorted { $0.id < $1.id }
    guard stack.count >= 2, slots > 0 else { return (normalizedSlots(members, slots: slots, moving: moving), [:]) }
    let column = zoneStackColumn(browserSlots: Set(members.filter { browsers.contains($0.key) }.map {
        min(max($0.persisted ? $0.slot : $0.preferred, 0), slots - 1) }), slots: slots)
    let stackKey = "player-stack"
    let rest = members.filter { !players.contains($0.key) }
    let move = moving.flatMap { players.contains($0.key) || min(max($0.slot, 0), slots - 1) == column ? nil : $0 }
    var plan = normalizedSlots(rest + [(key: stackKey, slot: column, id: Int.min, persisted: true, preferred: column)],
                               slots: slots, moving: move)
    let slot = plan.removeValue(forKey: stackKey) ?? column
    var rows: [String: Int] = [:]
    for (row, member) in stack.enumerated() { plan[member.key] = slot; rows[member.key] = row }
    return (plan, rows)
}

// A window can retain a slot from an earlier single-window layout. When a
// second window appears, reusing that stale slot makes both windows occupy the
// same rectangle; whichever app was focused last then hides the other one.
// Preserve valid saved slots, but repair duplicates deterministically before
// placing any window. Overflow is allowed only when there are more windows
// than available zones.
// A valid placement already visible in a vacant slot is authoritative.
// This also accepts native macOS snapping, whose vertical frame includes the
// menu-bar strip. Hidden windows and other monitors are excluded by the caller.
private func zoneObservedPlacement(_ saved: ZonePlacement, actual: CGRect, area: CGRect,
                                   layout: ZoneLayout, occupied: Set<Int>) -> ZonePlacement? {
    guard !saved.free, !saved.maximized else { return nil }
    guard let slot = (0..<layout.slots).first(where: {
        let target = zoneTarget(area, slot: $0, layout: layout)
        return abs(actual.minX - target.minX) <= 2 && abs(actual.width - target.width) <= 2
    }), slot != saved.slot, !occupied.contains(slot) else { return nil }
    var result = saved
    result.slot = slot
    result.anchored = true
    return result
}

private func normalizedSlots(_ members: [(key: String, slot: Int, id: Int, persisted: Bool, preferred: Int)], slots: Int,
                             moving: (key: String, slot: Int)? = nil) -> [String: Int] {
    guard slots > 0 else { return [:] }
    var result: [String: Int] = [:]
    var used = Set<Int>()
    for member in members.sorted(by: {
        // Saved placements describe an intentional user choice. New windows
        // must wait for those placements instead of stealing their slot.
        if $0.persisted != $1.persisted { return $0.persisted }
        let lhs = min(max($0.persisted ? $0.slot : $0.preferred, 0), slots - 1)
        let rhs = min(max($1.persisted ? $1.slot : $1.preferred, 0), slots - 1)
        return lhs == rhs ? $0.id < $1.id : lhs < rhs
    }) {
        let requested = min(max(member.persisted ? member.slot : member.preferred, 0), slots - 1)
        let slot = used.contains(requested)
            ? ((0..<slots).first { !used.contains($0) } ?? requested)
            : requested
        result[member.key] = slot
        used.insert(slot)
    }
    // Apply the move to the whole plan. Moving only the focused window
    // after allocation left it on top of the previous occupant.
    if let moving, let oldSlot = result[moving.key] {
        let newSlot = min(max(moving.slot, 0), slots - 1)
        for (key, slot) in result where key != moving.key && slot == newSlot {
            result[key] = oldSlot
        }
        result[moving.key] = newSlot
    }
    return result
}

func runZones(_ args: [String]) {
    let action = args.first ?? "sync"
    if action == "self-test" {
        for width in [1512.0, 5120.0, 3440.0, 1920.0] {
            for layout in ZoneLayout.allCases {
                let area = CGRect(x: -1796, y: -1406, width: width, height: 1406)
                let frames = (0..<layout.slots).map { zoneTarget(area, slot: $0, layout: layout) }
                precondition(frames[0].minX == area.minX && frames.last!.maxX == area.maxX)
                precondition(zip(frames, frames.dropFirst()).allSatisfy { $0.maxX == $1.minX })
                precondition(frames.allSatisfy { $0.minY == area.minY && $0.height == area.height })
                if layout == .half { precondition(frames[1].width == width / 2) }
                // A stale left/right slot must not pull a lone window off center.
                for slot in 0..<layout.slots {
                    let single = zoneTarget(area, slot: slot, layout: layout, centered: true)
                    precondition(abs(single.midX - area.midX) <= 0.5)
                    precondition(single.width == frames[1].width)
                    precondition(single.minY == area.minY && single.height == area.height)
                }
            }
        }
        // A floating dialog must not turn a centered lone browser into a
        // two-column layout, including dialogs advertising AXStandardWindow.
        let area = CGRect(x: -1796, y: -1406, width: 5120, height: 1406)
        func home(_ id: Int, _ title: String, _ ws: String) -> ZoneHome {
            ZoneHome(id: id, title: title, workspace: ws, monitor: ws == "11" ? "CR9" : "Laptop")
        }
        var session = ZoneSession(process: "old", live: [home(1,"A","11"), home(2,"B","2"), home(3,"C","5")])
        let burst = [home(9,"A","2"), home(8,"loading","2")]
        let matches = session.match(burst, process: "new", now: 0)
        precondition(matches[9]?.workspace == "11" && matches[8]?.workspace == "2")
        let later = burst + [home(10,"C","2")]
        precondition(session.match(later, process: "new", now: 1)[10]?.workspace == "5")
        precondition(session.match(later, process: "new", now: 2).isEmpty)
        precondition(session.match(burst, process: "again", now: 3).count == 2)
        precondition(session.match(later, process: "again", now: 30).isEmpty)
        let browser = zoneParticipates(subrole: kAXStandardWindowSubrole, resizable: true, app: "com.microsoft.edgemac")
        precondition(browser)
        for (role, resizable, app, free) in [
            (kAXDialogSubrole, true, "test.dialog", false),
            (kAXStandardWindowSubrole, false, "test.fixed", false),
            (kAXStandardWindowSubrole, true, "com.apple.SecurityAgent", false),
            (kAXStandardWindowSubrole, true, "io.tailscale.ipn.macsys", false),
            (kAXStandardWindowSubrole, true, "test.free", true)
        ] {
            let extra = zoneParticipates(subrole: role, resizable: resizable, app: app, free: free)
            precondition(!extra)
            let count = [browser, extra].filter { $0 }.count
            precondition(zoneTarget(area, slot: 0, layout: .half, centered: count == 1) ==
                         zoneTarget(area, slot: 0, layout: .half, centered: true))
        }
        // Native snapping moved a saved right-hand browser into a vacant
        // left slot while another browser occupies the center.
        let display = CGRect(x: -1796, y: -1440, width: 5120, height: 1440)
        let left = CGRect(x: -1796, y: -1440, width: 1280, height: 1440)
        let savedRight = ZonePlacement(slot: 2)
        let adopted = zoneObservedPlacement(savedRight, actual: left, area: display,
            layout: .half, occupied: [1])!
        precondition(adopted.slot == 0 && adopted.anchored == true)
        let settled = normalizedSlots([
            (key: "center", slot: 1, id: 2257, persisted: true, preferred: 1),
            (key: "moved", slot: adopted.slot, id: 13969, persisted: true, preferred: 1)
        ], slots: 3)
        precondition(settled["moved"] == 0 && settled["center"] == 1)
        precondition(zoneObservedPlacement(adopted, actual: left, area: display,
            layout: .half, occupied: [1]) == nil) // Idempotent next sync.
        precondition(zoneObservedPlacement(savedRight, actual: left, area: display,
            layout: .half, occupied: [0, 1]) == nil) // Never steal an occupied slot.
        precondition(zoneObservedPlacement(ZonePlacement(slot: 2, free: true), actual: left,
            area: display, layout: .half, occupied: []) == nil)
        precondition(zoneObservedPlacement(ZonePlacement(slot: 2, maximized: true), actual: left,
            area: display, layout: .half, occupied: []) == nil)
        precondition(zoneObservedPlacement(savedRight, actual: left.offsetBy(dx: 30, dy: 0),
            area: display, layout: .half, occupied: []) == nil) // No fuzzy slot guessing.
        let legacyPlacement = try! JSONDecoder().decode(ZonePlacement.self,
            from: Data("{\"slot\":2,\"free\":false,\"maximized\":false}".utf8))
        // A display wake can leave a known floating window owned by a
        // workspace on the MacBook display while its frame is still on CR9.
        // Both new and known windows must be reconciled back to the physical
        // display once its active workspace is visible; while the topology is
        // still catching up the mismatch is detected and geometry is skipped.
        let wakeScreens = [
            ZoneMonitor(name: "Built-in Retina Display", frame: CGRect(x: 0, y: 0, width: 1512, height: 982)),
            ZoneMonitor(name: "C49RG9x", frame: CGRect(x: -1796, y: -1440, width: 5120, height: 1440))
        ]
        let cr9Window = CGRect(x: -516, y: -1406, width: 2560, height: 1406)
        let builtInWindow = CGRect(x: 0, y: 34, width: 1512, height: 948)
        precondition(zoneWindowMonitorMismatch(workspace: "1", monitor: "Built-in Retina Display",
            frame: cr9Window, screens: wakeScreens,
            visible: ["Built-in Retina Display": ["1"], "C49RG9x": ["11"]]))
        precondition(!zoneWindowMonitorMismatch(workspace: "1", monitor: "Built-in Retina Display",
            frame: builtInWindow, screens: wakeScreens,
            visible: ["Built-in Retina Display": ["1"], "C49RG9x": ["11"]]))
        precondition(!zoneWindowMonitorMismatch(workspace: "11", monitor: "C49RG9x",
            frame: cr9Window, screens: wakeScreens,
            visible: ["Built-in Retina Display": ["1"], "C49RG9x": ["11"]]))
        precondition(zoneRestoreDestination(action: "sync", pinned: false, fullscreen: false,
            workspace: "1", monitor: "Built-in Retina Display", frame: cr9Window,
            screens: wakeScreens, visible: ["Built-in Retina Display": ["1"], "C49RG9x": ["11"]]) == "11")
        // While OmniWM has not restored CR9's workspace yet, the mismatch is
        // still detected but there is no destination to move to: leave it.
        precondition(zoneWindowMonitorMismatch(workspace: "1", monitor: "Built-in Retina Display",
            frame: cr9Window, screens: wakeScreens, visible: ["Built-in Retina Display": ["1"]]))
        precondition(zoneRestoreDestination(action: "sync", pinned: false, fullscreen: false,
            workspace: "1", monitor: "Built-in Retina Display", frame: cr9Window,
            screens: wakeScreens, visible: ["Built-in Retina Display": ["1"]]) == nil)
        precondition(zoneRestoreDestination(action: "sync", pinned: true, fullscreen: false,
            workspace: "1", monitor: "Built-in Retina Display", frame: cr9Window,
            screens: wakeScreens, visible: ["Built-in Retina Display": ["1"], "C49RG9x": ["11"]]) == nil)
        precondition(zoneRestoreDestination(action: "sync", pinned: false, fullscreen: true,
            workspace: "1", monitor: "Built-in Retina Display", frame: cr9Window,
            screens: wakeScreens, visible: ["Built-in Retina Display": ["1"], "C49RG9x": ["11"]]) == nil)
        precondition(zoneRestoreDestination(action: "status", pinned: false, fullscreen: false,
            workspace: "1", monitor: "Built-in Retina Display", frame: cr9Window,
            screens: wakeScreens, visible: ["Built-in Retina Display": ["1"], "C49RG9x": ["11"]]) == nil)
        // A frame split between both displays is not evidence of either one.
        let straddling = CGRect(x: -756, y: -200, width: 1512, height: 982)
        precondition(!zoneWindowMonitorMismatch(workspace: "1", monitor: "Built-in Retina Display",
            frame: straddling, screens: wakeScreens,
            visible: ["Built-in Retina Display": ["1"], "C49RG9x": ["11"]]))
        precondition(legacyPlacement.anchored == nil)
        let persistedPlacement = try! JSONDecoder().decode(ZonePlacement.self, from: JSONEncoder().encode(adopted))
        precondition(persistedPlacement == adopted)
        let repaired = normalizedSlots([
            (key: "edge", slot: 1, id: 5331, persisted: true, preferred: 1),
            (key: "marta", slot: 1, id: 11746, persisted: true, preferred: 0)
        ], slots: 3)
        precondition(repaired["edge"] != repaired["marta"])
        precondition(Set(repaired.values).count == 2)
        let swapped = normalizedSlots([
            (key: "edge", slot: 1, id: 1, persisted: true, preferred: 1),
            (key: "marta", slot: 0, id: 2, persisted: true, preferred: 0)
        ], slots: 3, moving: (key: "edge", slot: 0))
        precondition(swapped["edge"] == 0 && swapped["marta"] == 1)
        let freed = zoneRequestedPlacement(ZonePlacement(slot: 1), preferred: 0, action: "free", focused: true)
        precondition(freed.free)
        precondition(!zoneRequestedPlacement(freed, preferred: 0, action: "free", focused: true).free)
        let maximized = ZonePlacement(slot: 1, maximized: true)
        let restored = zoneRequestedPlacement(maximized, preferred: 0, action: "maximize", focused: true)
        precondition(!restored.maximized && !restored.free)
        // A window leaving maximize participates in allocation immediately.
        let restoredSlots = normalizedSlots([
            (key: "edge", slot: 1, id: 1, persisted: true, preferred: 1),
            (key: "restored", slot: restored.slot, id: 2, persisted: true, preferred: 0)
        ], slots: 3)
        precondition(restoredSlots["edge"] != restoredSlots["restored"])
        precondition(zoneRequestedPlacement(maximized, preferred: 0, action: "left", focused: false) == maximized)
        let emptyMove = normalizedSlots([
            (key: "edge", slot: 1, id: 1, persisted: true, preferred: 1)
        ], slots: 3, moving: (key: "edge", slot: 2))
        precondition(emptyMove["edge"] == 2)
        let browserWithNewPlayer = normalizedSlots([
            (key: "edge", slot: 1, id: 5331, persisted: true, preferred: 1),
            (key: "player", slot: 1, id: 100, persisted: false, preferred: 0)
        ], slots: 3)
        precondition(browserWithNewPlayer["edge"] == 1 && browserWithNewPlayer["player"] == 0)
        let freshBrowserAndPlayer = normalizedSlots([
            (key: "edge", slot: 1, id: 5331, persisted: false, preferred: zonePreferredSlot(app: "com.microsoft.edgemac", layout: .half)),
            (key: "iina", slot: 1, id: 100, persisted: false, preferred: zonePreferredSlot(app: "com.colliderli.iina", layout: .half))
        ], slots: 3)
        precondition(freshBrowserAndPlayer["edge"] == 1 && freshBrowserAndPlayer["iina"] == 0)
        precondition(zonePreferredSlot(app: "com.microsoft.edgemac", layout: .half) == 1)
        precondition(zonePreferredSlot(app: "com.colliderli.iina", layout: .half) == 0)
        // Two CR9 players stack in the right column; the browser keeps the
        // center and the displaced terminal takes the vacated left slot.
        let stacked = zoneAreaSlots([
            (key: "edge", slot: 1, id: 2257, persisted: true, preferred: 1),
            (key: "ghostty", slot: 2, id: 300, persisted: true, preferred: 2),
            (key: "iina-a", slot: 0, id: 900, persisted: true, preferred: 0),
            (key: "iina-b", slot: 1, id: 901, persisted: false, preferred: 0)
        ], players: ["iina-a", "iina-b"], browsers: ["edge"], slots: 3, moving: nil)
        precondition(stacked.slots == ["edge": 1, "ghostty": 0, "iina-a": 2, "iina-b": 2], "\(stacked)")
        precondition(stacked.rows == ["iina-a": 0, "iina-b": 1])
        let column = zoneTarget(display, slot: 2, layout: .half)
        let upper = zoneStackRow(column, row: 0, count: 2), lower = zoneStackRow(column, row: 1, count: 2)
        precondition(upper.minY == column.minY && upper.maxY == lower.minY && lower.maxY == column.maxY)
        precondition(upper.minX == column.minX && lower.width == column.width && upper.height == 720)
        let odd = CGRect(x: 0, y: 34, width: 1280, height: 1406)
        precondition(zoneStackRow(odd, row: 0, count: 2).maxY == zoneStackRow(odd, row: 1, count: 2).minY)
        precondition(zoneStackRow(odd, row: 1, count: 2).maxY == odd.maxY)
        let recovered = zoneAreaSlots([
            (key: "edge", slot: 2, id: 1, persisted: true, preferred: 1),
            (key: "other", slot: 0, id: 2, persisted: true, preferred: 1),
            (key: "iina", slot: 1, id: 3, persisted: true, preferred: 0)
        ], players: ["iina"], browsers: ["edge", "other"], slots: 3, moving: nil)
        precondition(recovered.slots == ["edge": 1, "other": 0, "iina": 2])
        // A stale browser slot must not push the player stack into the middle.
        let rightBrowser = zoneAreaSlots([
            (key: "edge", slot: 2, id: 1, persisted: true, preferred: 1),
            (key: "iina-a", slot: 2, id: 2, persisted: true, preferred: 0),
            (key: "iina-b", slot: 2, id: 3, persisted: true, preferred: 0)
        ], players: ["iina-a", "iina-b"], browsers: ["edge"], slots: 3, moving: nil)
        precondition(rightBrowser.slots == ["edge": 1, "iina-a": 2, "iina-b": 2])
        // Moves of stacked players or into the stack column do not flip the plan.
        for move in [(key: "iina-a", slot: 0), (key: "ghostty", slot: 2)] {
            let held = zoneAreaSlots([
                (key: "edge", slot: 1, id: 2257, persisted: true, preferred: 1),
                (key: "ghostty", slot: 0, id: 300, persisted: true, preferred: 2),
                (key: "iina-a", slot: 2, id: 900, persisted: true, preferred: 0),
                (key: "iina-b", slot: 2, id: 901, persisted: true, preferred: 0)
            ], players: ["iina-a", "iina-b"], browsers: ["edge"], slots: 3, moving: move)
            precondition(held.slots == ["edge": 1, "ghostty": 0, "iina-a": 2, "iina-b": 2])
        }
        // Closing one player collapses the stack: the survivor keeps the column at full height.
        let collapsed = zoneAreaSlots([
            (key: "edge", slot: 1, id: 2257, persisted: true, preferred: 1),
            (key: "ghostty", slot: 0, id: 300, persisted: true, preferred: 2),
            (key: "iina-b", slot: 2, id: 901, persisted: true, preferred: 0)
        ], players: ["iina-b"], browsers: ["edge"], slots: 3, moving: nil)
        precondition(collapsed.slots == ["edge": 1, "ghostty": 0, "iina-b": 2] && collapsed.rows.isEmpty)
        let compact = CGRect(x: 0, y: 34, width: 1512, height: 948)
        let video = zoneConstrainedFrame(compact, size: CGSize(width: 1511, height: 850))!
        precondition(compact.contains(video) && abs(video.midX - compact.midX) <= 0.5)
        precondition(zoneConstrainedFrame(compact, size: CGSize(width: 1700, height: 850)) == nil)
        for count in 1...4 {
            let cells = (0..<count).map { zoneCompactTarget(compact, slot: $0, count: count) }
            precondition(cells.allSatisfy { $0 == compact })
        }
        precondition(zoneParticipates(subrole: kAXStandardWindowSubrole, resizable: true, app: "com.mitchellh.ghostty"))
        let legacy = Data("{\"boot\":\"test\",\"thirds\":true,\"windows\":{}}".utf8)
        var migrated = try! JSONDecoder().decode(ZoneState.self, from: legacy)
        precondition(migrated.layout("11") == .thirds)
        migrated.layouts = ["11": .quarters, "12": .half]
        let decoded = try! JSONDecoder().decode(ZoneState.self, from: JSONEncoder().encode(migrated))
        precondition(decoded.layout("11") == .quarters && decoded.layout("12") == .half && decoded.layout("13") == .thirds)
        precondition(ZoneLayout.half.next.next.next == .half)
        print("PASS: gapless external zones, occupied-slot swaps, CR9 player stack, laptop stack, lone-window centering and state round-trip")
        return
    }
    let valid = ["sync", "status", "half", "thirds", "quarters", "toggle", "left", "center", "right", "step-left", "step-right", "free", "maximize"]
    guard valid.contains(action) else { fail("zones: unknown action \(action)") }
    guard AXIsProcessTrusted() else { fail("zones: Accessibility permission is unavailable to this process") }
    let root = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".local/state/omacosy")
    let url = root.appendingPathComponent("zones.json")
    do {
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let requestURL = root.appendingPathComponent("zones.request")
        let completedURL = root.appendingPathComponent("zones.completed")
        if action == "sync" {
            try Data(UUID().uuidString.utf8).write(to: requestURL, options: .atomic)
        }
        let fd = open(root.appendingPathComponent("zones.lock").path, O_CREAT | O_RDWR, 0o600)
        guard fd >= 0 else { fail("zones: cannot open lock") }
        defer { flock(fd, LOCK_UN); close(fd) }
        if action == "sync" {
            guard flock(fd, LOCK_EX) == 0 else { fail("zones: cannot acquire layout lock") }
        } else {
            let deadline = Date().addingTimeInterval(5)
            while flock(fd, LOCK_EX | LOCK_NB) != 0 {
                if Date() >= deadline { fail("zones: busy, retry shortcut") }
                Thread.sleep(forTimeInterval: 0.03)
            }
        }
        let request = action == "sync" ? try? Data(contentsOf: requestURL) : nil
        if let request, request == (try? Data(contentsOf: completedURL)) { return }
        // Pinned windows settle their workspace before this pass reads the
        // window list, or a window the pin moves away would still count as
        // occupying a slot here.
        let pinned = action == "sync" ? reconcilePins() : []
        let pinnedIDs = Set(pinned.compactMap { $0["id"] as? Int })
        var bootTime = timeval(), bootSize = MemoryLayout<timeval>.size
        guard sysctlbyname("kern.boottime", &bootTime, &bootSize, nil, 0) == 0 else { fail("zones: cannot identify boot session") }
        let boot = "\(bootTime.tv_sec)"
        let original = try? Data(contentsOf: url)
        var state = original.flatMap { try? JSONDecoder().decode(ZoneState.self, from: $0) } ?? ZoneState(boot: boot)
        if state.boot != boot { state.boot = boot; state.windows = [:] }
        let knownWindowKeys = Set(state.windows.keys)
        let format = "%{window-id} %{app-bundle-id} %{app-pid} %{workspace} %{window-layout} %{monitor-name}"
        var rows = try zoneRows(["list-windows", "--all", "--format", format])
        let workspaceArgs = ["list-workspaces", "--monitor", "all", "--visible", "--format", "%{workspace} %{monitor-name}"]
        var visibleRows = try zoneRows(workspaceArgs)
        func monitorSnapshot() -> [ZoneMonitor] {
            NSScreen.screens.compactMap { screen in
                guard let id = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber else { return nil }
                return ZoneMonitor(name: screen.localizedName, frame: CGDisplayBounds(id.uint32Value))
            }
        }
        func visibleByMonitor(_ values: [[String: Any]]) -> [String: [String]] {
            var result: [String: [String]] = [:]
            for row in values {
                if let monitor = row["monitor-name"] as? String, let workspace = row["workspace"] as? String {
                    result[monitor, default: []].append(workspace)
                }
            }
            return result.mapValues { $0.sorted() }
        }
        let pass = UUID().uuidString
        let cause = ProcessInfo.processInfo.environment["OMACOSY_EVENT_ID"] ?? "direct-or-workspace-hook"
        WindowDiagnostics.shared.record("zones.begin", ["pass": pass, "action": action, "cause": cause,
            "callback_workspace": ProcessInfo.processInfo.environment["AEROSPACE_FOCUSED_WORKSPACE"] ?? "",
            "callback_previous_workspace": ProcessInfo.processInfo.environment["AEROSPACE_PREV_WORKSPACE"] ?? ""])
        // Resolve AX once. Nothing is moved while enumerating application windows.
        var axWindows: [Int: AXUIElement] = [:]
        let managedRows = rows.filter { $0["app-bundle-id"] as? String != "com.blizzard.worldofwarcraft" }
        for pid in Set(managedRows.compactMap { $0["app-pid"] as? Int }) {
            let app = AXUIElementCreateApplication(pid_t(pid))
            AXUIElementSetMessagingTimeout(app, 0.3)
            for w in zoneAttribute(app, kAXWindowsAttribute) as? [AXUIElement] ?? [] {
                var id: CGWindowID = 0
                if zoneWindowID(w, &id) == .success { axWindows[Int(id)] = w }
            }
        }
        let restoreScreens = monitorSnapshot()
        let restoreVisible = visibleByMonitor(visibleRows)
        var restored = Set<Int>()
        var sessionKeys: [Int: String] = [:]
        if action == "sync", zoneOmniwmActive(), !restoreScreens.isEmpty,
           restoreScreens.map({ $0.name }).sorted() == restoreVisible.keys.sorted() {
            let topology = restoreVisible.keys.sorted().joined(separator: "|")
            var groups: [String: [ZoneHome]] = [:]
            var processes: [String: String] = [:]
            for row in rows {
                guard let id = row["window-id"] as? Int, let pid = row["app-pid"] as? Int,
                      let app = row["app-bundle-id"] as? String, !app.isEmpty, app != zonePlayer,
                      let ws = row["workspace"] as? String, !ws.isEmpty,
                      let monitor = row["monitor-name"] as? String, restoreVisible[monitor] != nil,
                      !pinnedIDs.contains(id), let w = axWindows[id],
                      row["window-layout"] as? String != "macos_native_fullscreen",
                      let launched = NSRunningApplication(processIdentifier: pid_t(pid))?.launchDate else { continue }
                var resizable: DarwinBoolean = false
                guard AXUIElementIsAttributeSettable(w, kAXSizeAttribute as CFString, &resizable) == .success,
                      zoneParticipates(subrole: zoneAttribute(w, kAXSubroleAttribute) as? String,
                                       resizable: resizable.boolValue, app: app) else { continue }
                let key = topology + "|" + app
                let title = row["window-title"] as? String ?? ""
                let digest = title.isEmpty ? "" : Data(SHA256.hash(data: Data(title.utf8))).base64EncodedString()
                groups[key, default: []].append(ZoneHome(id: id, title: digest, workspace: ws, monitor: monitor,
                    placement: state.windows["\(pid):\(id)"]))
                processes[key] = "\(pid):\(launched.timeIntervalSince1970)"
                sessionKeys[id] = key
            }
            var sessions = state.sessions ?? [:]
            var destinations: [String: String] = [:]
            for (key, windows) in groups {
                guard let process = processes[key] else { continue }
                var session = sessions[key] ?? ZoneSession(process: process, live: [])
                let matches = session.match(windows, process: process, now: Date().timeIntervalSince1970)
                for (id, home) in matches {
                    guard let current = windows.first(where: { $0.id == id }), let w = axWindows[id],
                          let pid = rows.first(where: { $0["window-id"] as? Int == id })?["app-pid"] as? Int else { continue }
                    if destinations.isEmpty {
                        for ws in try zoneOmniPayload("workspaces")["workspaces"] as? [[String: Any]] ?? [] {
                            if let name = ws["rawName"] as? String, let display = ws["display"] as? [String: Any] {
                                destinations[name] = display["name"] as? String
                            }
                        }
                    }
                    guard destinations[home.workspace] == home.monitor, monitorSnapshot() == restoreScreens else { return }
                    if current.workspace != home.workspace {
                        let latest = try zoneOmniWindows(useCache: false).map(zoneOmniRow).first { $0["window-id"] as? Int == id }
                        guard zoneWindowStillEligible(id: id, pid: pid, workspace: current.workspace, monitor: current.monitor,
                            current: latest, fullscreen: zoneAttribute(w, "AXFullScreen") as? Bool,
                            minimized: zoneAttribute(w, kAXMinimizedAttribute) as? Bool) else { return }
                        _ = try zoneOmniMove(windowID: id, destination: home.workspace)
                        rows = try zoneOmniWindows().map(zoneOmniRow)
                        guard rows.contains(where: { $0["window-id"] as? Int == id && $0["workspace"] as? String == home.workspace }) else { return }
                    }
                    if let placement = home.placement { state.windows["\(pid):\(id)"] = placement }
                    restored.insert(id)
                }
                sessions[key] = session
            }
            state.sessions = sessions
        }
        var reconciled = false
        for row in rows {
            guard let id = row["window-id"] as? Int, let pid = row["app-pid"] as? Int,
                  let workspace = row["workspace"] as? String, let monitor = row["monitor-name"] as? String,
                  let app = row["app-bundle-id"] as? String, let window = axWindows[id],
                  let frame = zoneRect(window) else { continue }
            let context: [String: Any] = ["pass": pass, "id": id, "pid": pid, "app": app,
                "workspace": workspace, "monitor": monitor, "frame": diagnosticRect(frame),
                "physical_monitor": zonePhysicalMonitor(frame, screens: restoreScreens) ?? "ambiguous-or-hidden",
                "ax": diagnosticAXWindow(window)]
            WindowDiagnostics.shared.record("window.snapshot", context)
            var resizable: DarwinBoolean = false
            guard AXUIElementIsAttributeSettable(window, kAXSizeAttribute as CFString, &resizable) == .success,
                  zoneParticipates(subrole: zoneAttribute(window, kAXSubroleAttribute) as? String, resizable: resizable.boolValue, app: app),
                  let destination = zoneRestoreDestination(action: action,
                    pinned: pinnedIDs.contains(id), fullscreen: row["window-layout"] as? String == "macos_native_fullscreen" ||
                        zoneAttribute(window, "AXFullScreen") as? Bool != false,
                    workspace: workspace, monitor: monitor, frame: frame, screens: restoreScreens, visible: restoreVisible)
            else { continue }
            guard !restored.contains(id) else { continue }
            var decision = context
            decision["destination"] = destination
            decision["reason"] = state.windows["\(pid):\(id)"] != nil
                ? "window-restored-on-physical-display" : "new-window-restored-on-other-display"
            let now = try zoneRows(["list-windows", "--all", "--format", format]).first { $0["window-id"] as? Int == id }
            let nowVisible = try zoneRows(workspaceArgs)
            guard zoneWindowStillEligible(id: id, pid: pid, workspace: workspace, monitor: monitor, current: now,
                    fullscreen: zoneAttribute(window, "AXFullScreen") as? Bool, minimized: zoneAttribute(window, kAXMinimizedAttribute) as? Bool),
                  monitorSnapshot() == restoreScreens, visibleByMonitor(nowVisible) == restoreVisible,
                  zoneRect(window).map({ zoneSame($0, frame) }) == true else {
                decision["reason"] = "restore-snapshot-changed"
                decision["current"] = now ?? [:]
                decision["current_frame"] = zoneRect(window).map(diagnosticRect) ?? []
                decision["current_visible"] = visibleByMonitor(nowVisible)
                WindowDiagnostics.shared.record("workspace.reconcile.skip", decision)
                continue
            }
            WindowDiagnostics.shared.record("workspace.reconcile.begin", decision)
            do {
                _ = try zoneCommand(["move-node-to-workspace", "--window-id", String(id), destination])
            } catch {
                decision["error_code"] = (error as NSError).code
                WindowDiagnostics.shared.record("workspace.reconcile.error", decision)
                throw error
            }
            let after = try zoneRows(["list-windows", "--all", "--format", format])
                .first { $0["window-id"] as? Int == id }
            decision["actual_workspace"] = after?["workspace"] as? String ?? "missing"
            decision["verified"] = after?["workspace"] as? String == destination
            WindowDiagnostics.shared.record("workspace.reconcile.end", decision)
            guard after?["workspace"] as? String == destination else { return }
            reconciled = true
        }
        // A membership change invalidates the whole allocation/focus snapshot.
        if reconciled {
            rows = try zoneRows(["list-windows", "--all", "--format", format])
            visibleRows = try zoneRows(workspaceArgs)
        }
        let visibleSnapshot = Set(visibleRows.compactMap { $0["workspace"] as? String })
        let focus = (try? zoneRows(["list-windows", "--focused", "--format", "%{window-id}"]))?.first?["window-id"] as? Int
        let focused = try zoneCommand(["list-workspaces", "--focused"])
            .split(whereSeparator: \.isNewline).map(String.init)
        let focusedWorkspace = rows.first(where: { $0["window-id"] as? Int == focus })?["workspace"] as? String
            ?? focused.first ?? ""
        // During undocking AeroSpace can temporarily report both the former
        // guest and the actual laptop workspace as visible on one display.
        let visible = NSScreen.screens.count == 1 ? Set([focusedWorkspace]) : visibleSnapshot
        let previousLayout = state.layout(focusedWorkspace)
        let requested: ZoneLayout? = action == "toggle" ? previousLayout.next : ["half": .half, "thirds": .thirds, "quarters": .quarters][action]
        if let requested {
            if state.layouts == nil { state.layouts = [:] }
            state.layouts![focusedWorkspace] = requested
            // Keep empty slots and left/center/right identity. The allocator
            // repairs out-of-range slots only when the slot count shrinks.
        }
        let screens = NSScreen.screens
        let screenSnapshot = monitorSnapshot()
        let workspaceSnapshot = visibleByMonitor(visibleRows)
        WindowDiagnostics.shared.record("zones.snapshot", ["pass": pass, "visible": workspaceSnapshot,
            "focused_workspace": focusedWorkspace, "focused_window": focus ?? -1,
            "screens": screenSnapshot.map { ["name": $0.name, "frame": diagnosticRect($0.frame)] }])
        // A window whose reported workspace belongs to another monitor than
        // the display holding its frame is mid-wake: wait for its destination
        // workspace to become visible (restore ran above) instead of
        // allocating it to, or teleporting it onto, the wrong display.
        var mismatchWindowIDs = Set<Int>()
        if action == "sync" {
            let mismatchVisible = visibleByMonitor(visibleRows)
            for row in rows {
                guard let id = row["window-id"] as? Int,
                      let workspace = row["workspace"] as? String,
                      let monitor = row["monitor-name"] as? String,
                      let window = axWindows[id], let frame = zoneRect(window) else { continue }
                if zoneWindowMonitorMismatch(workspace: workspace, monitor: monitor, frame: frame,
                                             screens: screenSnapshot, visible: mismatchVisible) {
                    mismatchWindowIDs.insert(id)
                }
            }
        }
        let primaryHeight = screens.first(where: { ($0.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value == CGMainDisplayID() })?.frame.maxY ?? 0
        // Only resizable desktop windows participate. Free windows and
        // fixed-size/system dialogs neither occupy slots nor uncenter a peer.
        var normalWindowIDs = Set<Int>()
        var windowCounts: [String: Int] = [:]
        var placements: [String: ZonePlacement] = [:]
        for row in rows {
            guard let id = row["window-id"] as? Int, let pid = row["app-pid"] as? Int,
                  let window = axWindows[id], !mismatchWindowIDs.contains(id),
                  let ws = row["workspace"] as? String, let monitor = row["monitor-name"] as? String,
                  let app = row["app-bundle-id"] as? String,
                  row["window-layout"] as? String != "macos_native_fullscreen",
                  zoneAttribute(window, kAXMinimizedAttribute) as? Bool != true,
                  zoneAttribute(window, "AXFullScreen") as? Bool != true
            else { continue }
            var resizable: DarwinBoolean = false
            guard AXUIElementIsAttributeSettable(window, kAXSizeAttribute as CFString, &resizable) == .success,
                  zoneParticipates(subrole: zoneAttribute(window, kAXSubroleAttribute) as? String,
                                   resizable: resizable.boolValue, app: app) else { continue }
            normalWindowIDs.insert(id)
            let key = "\(pid):\(id)"
            let placement = zoneRequestedPlacement(state.windows[key],
                preferred: zonePreferredSlot(app: app, layout: state.layout(ws)),
                action: action, focused: id == focus)
            placements[key] = placement
            if !placement.free { windowCounts[monitor + ":" + ws, default: 0] += 1 }
        }
        // Repair stale/duplicate saved slots before processing windows. This
        // is the case that made Marta disappear below Edge after a restart:
        // both windows had inherited the center slot from their last
        // single-window layout.
        var membersByArea: [String: [(key: String, slot: Int, id: Int, persisted: Bool, preferred: Int)]] = [:]
        var areaSlots: [String: Int] = [:]
        var playerKeys = Set<String>(), browserKeys = Set<String>()
        for row in rows {
            guard let id = row["window-id"] as? Int, normalWindowIDs.contains(id),
                  !mismatchWindowIDs.contains(id),
                  let pid = row["app-pid"] as? Int,
                  let ws = row["workspace"] as? String, let monitor = row["monitor-name"] as? String,
                  let app = row["app-bundle-id"] as? String else { continue }
            let key = "\(pid):\(id)"
            guard let placement = placements[key], !placement.free, !placement.maximized else { continue }
            let layout = state.layout(ws)
            let preferred = zonePreferredSlot(app: app, layout: layout)
            let area = monitor + ":" + ws
            areaSlots[area] = monitor.contains("C49RG9") ? layout.slots : min(4, max(1, windowCounts[area] ?? 1))
            if monitor.contains("C49RG9"), app == zonePlayer { playerKeys.insert(key) }
            if monitor.contains("C49RG9"), zoneBrowsers.contains(app) { browserKeys.insert(key) }
            membersByArea[area, default: []].append(
                (key: key, slot: placement.slot, id: id,
                 persisted: state.windows[key] != nil, preferred: preferred))
        }
        // Adopt a snapped/moved window before enforcing persisted geometry.
        // Explicit layout/slot commands use their requested plan instead.
        if action == "sync" {
            for (areaKey, originalMembers) in membersByArea {
                var members = originalMembers
                for index in members.indices {
                    let member = members[index]
                    guard member.persisted, let saved = placements[member.key],
                          let row = rows.first(where: { $0["window-id"] as? Int == member.id }),
                          let workspace = row["workspace"] as? String, visible.contains(workspace),
                          let monitor = row["monitor-name"] as? String, monitor.contains("C49RG9"),
                          let screen = screenSnapshot.first(where: { $0.name == monitor }),
                          let window = axWindows[member.id], let actual = zoneRect(window),
                          zonePhysicalMonitor(actual, screens: screenSnapshot) == monitor else { continue }
                    let occupied = Set(members.filter { $0.key != member.key && $0.persisted }.map { $0.slot })
                    guard let adopted = zoneObservedPlacement(saved, actual: actual, area: screen.frame,
                        layout: state.layout(workspace), occupied: occupied) else { continue }
                    placements[member.key] = adopted
                    members[index].slot = adopted.slot
                    WindowDiagnostics.shared.record("zones.placement.adopt", ["pass": pass,
                        "id": member.id, "workspace": workspace, "previous_slot": saved.slot,
                        "slot": adopted.slot, "actual": diagnosticRect(actual), "reason": "visible-vacant-slot"])
                }
                membersByArea[areaKey] = members
            }
        }
        var slotAssignments: [String: Int] = [:]
        var stackRows: [String: (row: Int, count: Int)] = [:]
        for (area, members) in membersByArea {
            let slots = areaSlots[area] ?? 1
            var moving: (key: String, slot: Int)?
            if let member = members.first(where: { $0.id == focus }) {
                let old = zoneAreaSlots(members, players: playerKeys, browsers: browserKeys,
                                        slots: slots, moving: nil).slots[member.key] ?? member.slot
                if let slot = ["left": 0, "center": 1, "right": slots - 1,
                               "step-left": old - 1, "step-right": old + 1][action] {
                    moving = (member.key, slot)
                }
            }
            let plan = zoneAreaSlots(members, players: playerKeys, browsers: browserKeys, slots: slots, moving: moving)
            slotAssignments.merge(plan.slots) { _, new in new }
            for (key, row) in plan.rows { stackRows[key] = (row, plan.rows.count) }
        }
        var liveKeys = Set<String>(), report: [[String: Any]] = [], changed = 0, failed = 0
        for row in rows {
            guard let id = row["window-id"] as? Int, let pid = row["app-pid"] as? Int,
                  let workspace = row["workspace"] as? String,
                  let monitor = row["monitor-name"] as? String else { continue }
            let key = "\(pid):\(id)"
            liveKeys.insert(key)
            if mismatchWindowIDs.contains(id) {
                WindowDiagnostics.shared.record("geometry.skip", ["pass": pass, "action": action,
                    "id": id, "pid": pid, "workspace": workspace, "monitor": monitor,
                    "reason": "awaiting-monitor-restore"])
                report.append(["id": id, "monitor": monitor, "workspace": workspace,
                               "status": "awaiting-monitor-restore"])
                continue
            }
            guard visible.contains(workspace),
                  let screen = screens.first(where: { $0.localizedName == monitor }),
                  monitor.contains("C49RG9") || monitor.lowercased().contains("built-in") else { continue }
            guard let window = axWindows[id] else {
                report.append(["id": id, "status": "AX window unavailable"]); continue
            }
            guard normalWindowIDs.contains(id) else { continue }
            let layout = state.layout(workspace)
            let occupancyKey = monitor + ":" + workspace
            guard var placement = placements[key] else { continue }
            let external = monitor.contains("C49RG9")
            let displaySlot = slotAssignments[key] ?? placement.slot
            // The compact display has a different slot count. Do not persist
            // its temporary slot over the CR9 placement when undocked.
            if external { placement.slot = min(displaySlot, layout.slots - 1) }
            if placement.free {
                state.windows[key] = placement
                report.append(["id": id, "status": "free"])
                continue
            }
            let frame = screen.frame, visibleFrame = screen.visibleFrame
            // Reserve the actual 34-point bar, including the notch/menu strip.
            let top = max(primaryHeight - visibleFrame.maxY, primaryHeight - frame.maxY + 34)
            let area = CGRect(x: visibleFrame.minX, y: top, width: visibleFrame.width,
                              height: primaryHeight - visibleFrame.minY - top)
            let compactSlot = id == focus && ["left", "center", "right", "step-left", "step-right"].contains(action)
                ? placement.slot : displaySlot
            let column = zoneTarget(area, slot: placement.slot, layout: layout,
                centered: windowCounts[occupancyKey] == 1 && placement.anchored != true)
            let target = placement.maximized ? area : (external
                ? stackRows[key].map { zoneStackRow(column, row: $0.row, count: $0.count) } ?? column
                : zoneCompactTarget(area, slot: compactSlot, count: windowCounts[occupancyKey] ?? 1))
            let actualNow = zoneRect(window)
            // Aspect-constrained windows (video players) never reach the full
            // zone size; once a known window sits at the constrained fit of
            // its target, rewriting it every sync just churns AX writes.
            let settledConstrained = !browserKeys.contains(key) && state.windows[key] != nil && actualNow.map { actual in
                !zoneSame(actual, target)
                    && actual.width <= target.width + 1 && actual.height <= target.height + 1
                    && zoneConstrainedFrame(target, size: actual.size).map { zoneSame(actual, $0) } == true
            } == true
            let needsWrite = row["window-layout"] as? String != "floating" || (actualNow.map { !zoneSame($0, target) && !settledConstrained } ?? true)
            if action != "status", needsWrite {
                // AX enumeration can be slow. Never use its old workspace
                // snapshot to pull an already-hidden window back on screen.
                let nowWorkspaces = try zoneRows(workspaceArgs)
                let nowVisible = Set(nowWorkspaces.compactMap { $0["workspace"] as? String })
                let nowFocused = try zoneCommand(["list-workspaces", "--focused"])
                    .split(whereSeparator: \.isNewline).map(String.init)
                let nowWindowWorkspace = try zoneCommand(["list-windows", "--focused", "--format", "%{workspace}"])
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                guard nowVisible == visibleSnapshot, nowFocused == focused,
                      nowWindowWorkspace.isEmpty || nowWindowWorkspace == focusedWorkspace,
                      monitorSnapshot() == screenSnapshot, visibleByMonitor(nowWorkspaces) == workspaceSnapshot else {
                    WindowDiagnostics.shared.record("zones.abort", ["pass": pass, "reason": "workspace-focus-or-displays-changed", "id": id])
                    return
                }
                let context: [String: Any] = ["pass": pass, "action": action, "id": id, "pid": pid,
                    "workspace": workspace, "monitor": monitor, "target": diagnosticRect(target)]
                func stillEligible() throws -> Bool {
                    let current = try zoneRows(["list-windows", "--all", "--format", format])
                        .first { $0["window-id"] as? Int == id }
                    let fullscreen = zoneAttribute(window, "AXFullScreen") as? Bool
                    let minimized = zoneAttribute(window, kAXMinimizedAttribute) as? Bool
                    let eligible = zoneWindowStillEligible(id: id, pid: pid, workspace: workspace, monitor: monitor,
                        current: current, fullscreen: fullscreen, minimized: minimized)
                    WindowDiagnostics.shared.record("geometry.validate", context.merging([
                        "current": current ?? [:], "eligible": eligible,
                        "fullscreen": fullscreen.map { $0 as Any } ?? NSNull(),
                        "minimized": minimized.map { $0 as Any } ?? NSNull(),
                        "current_frame": zoneRect(window).map(diagnosticRect) ?? []
                    ]) { _, new in new })
                    return eligible
                }
                guard try stillEligible() else {
                    WindowDiagnostics.shared.record("geometry.skip", context.merging(["reason": "target-window-changed-or-unreadable"]) { _, new in new })
                    continue
                }
                if row["window-layout"] as? String != "floating",
                   (try? zoneCommand(["layout", "--window-id", String(id), "floating"])) == nil {
                    report.append(["id": id, "status": "cannot float window"])
                    failed += 1
                    continue
                }
                // layout itself can refresh the WM model, so revalidate after it.
                if row["window-layout"] as? String != "floating", try !stillEligible() { continue }
                if let actual = zoneRect(window), !zoneSame(actual, target) {
                    // An unseen window on another screen with no unambiguous
                    // restore destination must not be teleported as a fallback.
                    if action == "sync", !knownWindowKeys.contains(key),
                       let physical = zonePhysicalMonitor(actual, screens: screenSnapshot), physical != monitor,
                       !pinnedIDs.contains(id) {
                        WindowDiagnostics.shared.record("geometry.skip", context.merging(["reason": "unresolved-new-window-monitor-mismatch"]) { _, new in new })
                        state.windows.removeValue(forKey: key)
                        continue
                    }
                    if zoneSetFrame(window, target, context: context) { changed += 1 } else { failed += 1; continue }
                }
            }
            // Do not mark a new window as settled when a stale/fullscreen
            // guard skipped it. A later pass must still reconcile its screen.
            state.windows[key] = placement
            let actual = zoneRect(window) ?? .zero
            let constrained = !zoneSame(actual, target) &&
                (zoneConstrainedFrame(target, size: actual.size).map { zoneSame(actual, $0) } ?? false)
            report.append(["id": id, "monitor": monitor, "workspace": workspace, "layout": layout.rawValue, "slot": placement.slot,
                           "target": [target.minX, target.minY, target.width, target.height],
                           "actual": [actual.minX, actual.minY, actual.width, actual.height],
                           "matches": zoneSame(actual, target), "constrained": constrained])
        }
        for row in rows {
            guard let id = row["window-id"] as? Int, let key = sessionKeys[id],
                  let pid = row["app-pid"] as? Int, let ws = row["workspace"] as? String,
                  let monitor = row["monitor-name"] as? String,
                  let index = state.sessions?[key]?.live.firstIndex(where: { $0.id == id }),
                  let old = state.sessions?[key]?.live[index] else { continue }
            state.sessions?[key]?.live[index] = ZoneHome(id: id, title: old.title, workspace: ws,
                monitor: monitor, placement: state.windows["\(pid):\(id)"])
        }
        state.windows = state.windows.filter { liveKeys.contains($0.key) }
        WindowDiagnostics.shared.record("zones.end", ["pass": pass, "changed": changed, "failed": failed])
        if action != "status" {
            let encoder = JSONEncoder(); encoder.outputFormatting = [.sortedKeys]
            let data = try encoder.encode(state)
            if data != original { try data.write(to: url, options: .atomic) }
        }
        if action != "sync" || failed > 0 {
            let output: [String: Any] = ["layout": state.layout(focusedWorkspace).rawValue, "workspace": focusedWorkspace, "layouts": (state.layouts ?? [:]).mapValues { $0.rawValue }, "changed": changed, "failed": failed, "windows": report]
            let data = try JSONSerialization.data(withJSONObject: output, options: [.sortedKeys])
            print(String(data: data, encoding: .utf8)!)
        }
        if failed > 0 { exit(1) }
        if let request { try request.write(to: completedURL, options: .atomic) }
    } catch { fail("\(error)") }
}
