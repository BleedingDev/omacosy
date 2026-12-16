import AppKit
import ApplicationServices

// Native macOS tabs are separate NSWindows. AX exposes only the selected
// window of a Ghostty tab group at a time, but AppKit moves the same
// AXTabGroup element between them. Remember window -> group membership and
// move known siblings through stock AeroSpace's CLI; new tabs adopt the
// group's recorded destination when they are selected.
final class GhosttyTabTracker {
    private let queue = DispatchQueue(label: "com.omacosy.ghostty-tabs")
    private let stateDir = URL(fileURLWithPath: NSHomeDirectory() + "/.local/state/omacosy")
    private var membersURL: URL { stateDir.appendingPathComponent("ghostty-tab-members") }
    private var destinationsURL: URL { stateDir.appendingPathComponent("ghostty-tab-destinations") }
    private var windowGroups: [UInt32: UUID] = [:]
    private var groupElements: [(AXUIElement, UUID)] = []
    private var lastSelected: [pid_t: UInt32] = [:]
    private var loaded = false
    private let bundleID = "com.mitchellh.ghostty"

    func observe(pid: pid_t) {
        guard pid > 0,
              NSRunningApplication(processIdentifier: pid)?.bundleIdentifier == bundleID else { return }
        queue.async { [weak self] in self?.observeOnQueue(pid: pid) }
    }

    func forget(pid: pid_t, wid: UInt32) {
        guard wid != 0, NSRunningApplication(processIdentifier: pid)?.bundleIdentifier == bundleID else { return }
        queue.async { [weak self] in
            guard let self else { return }
            self.loadMembersIfNeeded()
            if self.lastSelected[pid] == wid { self.lastSelected.removeValue(forKey: pid) }
            guard let uuid = self.windowGroups.removeValue(forKey: wid) else { return }
            if !self.windowGroups.values.contains(uuid) {
                self.groupElements.removeAll { $0.1 == uuid }
            }
            self.writeMembers()
        }
    }

    func reset() {
        queue.async { [weak self] in
            guard let self else { return }
            self.loaded = true
            self.windowGroups.removeAll()
            self.groupElements.removeAll()
            self.lastSelected.removeAll()
            self.writeMembers()
        }
    }

    private func loadMembersIfNeeded() {
        guard !loaded else { return }
        loaded = true
        guard let text = try? String(contentsOf: membersURL, encoding: .utf8) else { return }
        for line in text.split(separator: "\n") {
            let parts = line.split(separator: " ")
            guard parts.count == 2, let wid = UInt32(parts[0]),
                  let uuid = UUID(uuidString: String(parts[1])) else { continue }
            windowGroups[wid] = uuid
        }
    }

    private func writeMembers() {
        try? FileManager.default.createDirectory(at: stateDir, withIntermediateDirectories: true)
        let lines = windowGroups.keys.sorted().map { wid in
            "\(wid) \(windowGroups[wid]!.uuidString.lowercased())"
        }.joined(separator: "\n") + (windowGroups.isEmpty ? "" : "\n")
        let temporary = membersURL.path + ".tmp.\(getpid())"
        do {
            try lines.write(toFile: temporary, atomically: false, encoding: .utf8)
            _ = rename(temporary, membersURL.path)
        } catch {
            try? FileManager.default.removeItem(atPath: temporary)
        }
    }

    private func readDestinations() -> [String: String] {
        guard let text = try? String(contentsOf: destinationsURL, encoding: .utf8) else { return [:] }
        var result: [String: String] = [:]
        for line in text.split(separator: "\n") {
            let parts = line.split(separator: " ")
            guard parts.count == 2 else { continue }
            result[String(parts[0]).lowercased()] = String(parts[1])
        }
        return result
    }

    private func observeOnQueue(pid: pid_t) {
        guard NSRunningApplication(processIdentifier: pid)?.bundleIdentifier == bundleID else { return }
        loadMembersIfNeeded()
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.2)
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(app, kAXWindowsAttribute as CFString, &value) == .success,
              let windows = value as? [AXUIElement] else { return }
        var changed = false
        var newlyDiscovered: [UInt32] = []
        var visibleIDs: [UInt32] = []
        for window in windows {
            var wid: UInt32 = 0
            guard AXWindowID(window, &wid) == .success, wid != 0 else { continue }
            var childrenRef: CFTypeRef?
            guard AXUIElementCopyAttributeValue(window, kAXChildrenAttribute as CFString, &childrenRef) == .success,
                  let children = childrenRef as? [AXUIElement] else { continue }
            var group: AXUIElement?
            for child in children {
                var roleRef: CFTypeRef?
                if AXUIElementCopyAttributeValue(child, kAXRoleAttribute as CFString, &roleRef) == .success,
                   (roleRef as? String) == "AXTabGroup" {
                    group = child
                    break
                }
            }
            guard let group else {
                if windowGroups.removeValue(forKey: wid) != nil { changed = true }
                continue
            }
            let wasKnown = windowGroups[wid] != nil
            let uuid: UUID
            if let index = groupElements.firstIndex(where: { CFEqual($0.0, group) }) {
                uuid = groupElements[index].1
                groupElements[index] = (group, uuid)
            } else if let existing = windowGroups[wid] {
                uuid = existing
                groupElements.append((group, uuid))
            } else {
                uuid = UUID()
                groupElements.append((group, uuid))
            }
            if windowGroups[wid] != uuid {
                windowGroups[wid] = uuid
                changed = true
            }
            visibleIDs.append(wid)
            if !wasKnown { newlyDiscovered.append(wid) }
        }
        if changed {
            writeMembers()
            WindowDiagnostics.shared.record("native.tabs", [
                "windows": windowGroups.count,
                "groups": Set(windowGroups.values).count,
            ])
        }
        let destinations = readDestinations()
        let previousSelected = lastSelected[pid]
        if let primary = visibleIDs.first { lastSelected[pid] = primary }
        var toAdopt: [(UInt32, String)] = []
        for wid in newlyDiscovered {
            guard let uuid = windowGroups[wid], let destination = destinations[uuid.uuidString.lowercased()] else { continue }
            toAdopt.append((wid, destination))
        }
        // Selecting a previously known sibling tab must pull it to the
        // group's workspace too: when a group moves, an unselected native
        // tab is invisible to the WM and stays behind until selected.
        if let primary = visibleIDs.first, previousSelected != primary,
           let uuid = windowGroups[primary],
           let destination = destinations[uuid.uuidString.lowercased()],
           !toAdopt.contains(where: { $0.0 == primary }) {
            toAdopt.append((primary, destination))
        }
        for (wid, destination) in toAdopt {
            adopt(wid: wid, destination: destination, attempt: 0)
        }
    }

    private func omniwmActive() -> Bool {
        !NSRunningApplication.runningApplications(withBundleIdentifier: "com.barut.OmniWM").isEmpty
    }

    private func adopt(wid: UInt32, destination: String, attempt: Int) {
        if omniwmActive() {
            adoptOmniWM(wid: wid, destination: destination, attempt: attempt)
            return
        }
        let rows = aerospace(["list-windows", "--all", "--format", "%{window-id}|%{workspace}"])
        guard let rows else { return }
        var current: String?
        for line in rows.split(separator: "\n") {
            let parts = line.split(separator: "|")
            if parts.count >= 2, UInt32(parts[0]) == wid {
                current = String(parts[1])
                break
            }
        }
        if current == destination { return }
        if current == nil, attempt < 3 {
            queue.asyncAfter(deadline: .now() + 0.35) { [weak self] in
                self?.adopt(wid: wid, destination: destination, attempt: attempt + 1)
            }
            return
        }
        _ = aerospace(["move-node-to-workspace", "--focus-follows-window", "--window-id", String(wid), destination])
        WindowDiagnostics.shared.record("native.tabs.adopt", [
            "id": Int(wid), "workspace": destination, "previous": current ?? "",
        ])
    }

    // OmniWM 0.9.5 window IDs are session-scoped opaque tokens; resolve
    // the raw CGWindowID from a query, move the window to the group's
    // workspace, then focus it so a tab switch follows its group.
    private func adoptOmniWM(wid: UInt32, destination: String, attempt: Int) {
        let ctl = "/opt/homebrew/bin/omniwmctl"
        guard let raw = tool(ctl, ["query", "windows", "--fields", "id,window-id,workspace", "--format", "json"]),
              let data = raw.data(using: .utf8),
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let result = root["result"] as? [String: Any],
              let payload = result["payload"] as? [String: Any],
              let windows = payload["windows"] as? [[String: Any]] else { return }
        var opaque: String?
        var current: String?
        for window in windows {
            guard let rawID = window["windowId"] as? Int, rawID == Int(wid),
                  let id = window["id"] as? String else { continue }
            opaque = id
            current = (window["workspace"] as? [String: Any])?["rawName"] as? String
            break
        }
        guard let opaque else {
            if attempt < 3 {
                queue.asyncAfter(deadline: .now() + 0.35) { [weak self] in
                    self?.adoptOmniWM(wid: wid, destination: destination, attempt: attempt + 1)
                }
            }
            return
        }
        if current == destination { return }
        _ = tool(ctl, ["window", "move-to-workspace", opaque, destination, "--format", "json"])
        _ = tool(ctl, ["window", "focus", opaque, "--format", "json"])
        WindowDiagnostics.shared.record("native.tabs.adopt", [
            "id": Int(wid), "workspace": destination, "previous": current ?? "", "manager": "omniwm",
        ])
    }

    private func aerospace(_ arguments: [String]) -> String? {
        tool("/opt/homebrew/bin/aerospace", arguments)
    }

    private func tool(_ path: String, _ arguments: [String]) -> String? {
        let process = Process()
        let output = Pipe()
        process.executableURL = URL(fileURLWithPath: path)
        process.arguments = arguments
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        do { try process.run() } catch { return nil }
        let deadline = Date().addingTimeInterval(1.5)
        while process.isRunning && Date() < deadline { Thread.sleep(forTimeInterval: 0.01) }
        if process.isRunning { process.terminate() }
        process.waitUntilExit()
        guard process.terminationStatus == 0 else { return nil }
        return String(data: output.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8)
    }
}
