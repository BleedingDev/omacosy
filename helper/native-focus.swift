import AppKit
import ApplicationServices
import Carbon

@_silgen_name("_AXUIElementGetWindow")
private func nativeAXWindowID(_ element: AXUIElement, _ wid: UnsafeMutablePointer<UInt32>) -> AXError

@_silgen_name("GetProcessForPID")
private func getProcessForPID(_ pid: pid_t, _ psn: UnsafeMutablePointer<ProcessSerialNumber>) -> OSStatus

@_silgen_name("_SLPSSetFrontProcessWithOptions")
private func SLPSSetFrontProcessWithOptions(_ psn: UnsafeMutablePointer<ProcessSerialNumber>, _ wid: UInt32, _ options: UInt32) -> CGError

@_silgen_name("SLPSPostEventRecordTo")
private func SLPSPostEventRecordTo(_ psn: UnsafeMutablePointer<ProcessSerialNumber>, _ bytes: UnsafeMutablePointer<UInt8>) -> CGError

// WindowServer key-window protocol shared with yabai/Amethyst.
// Focus changes the key window and active app without raising or reordering
// the target window. AeroSpace observes the resulting AX focus change.
private func postKeyWindowEvent(_ psn: inout ProcessSerialNumber, wid: UInt32, active: Bool) -> CGError {
    var bytes = [UInt8](repeating: 0, count: 0xf8)
    bytes[0x04] = 0xf8
    bytes[0x08] = 0x0d
    bytes[0x8a] = active ? 0x01 : 0x02
    withUnsafeBytes(of: wid) { raw in
        for i in 0..<4 { bytes[0x3c + i] = raw[i] }
    }
    return bytes.withUnsafeMutableBufferPointer { buffer in
        SLPSPostEventRecordTo(&psn, buffer.baseAddress!)
    }
}

func noRaiseFocusWindow(pid: pid_t, wid: UInt32) -> CGError {
    guard pid > 0, wid != 0 else { return .illegalArgument }
    var psn = ProcessSerialNumber()
    guard getProcessForPID(pid, &psn) == noErr else { return .cannotComplete }
    let active = NSRunningApplication(processIdentifier: pid)?.isActive == true
    if active, let oldWid = focusedWindowID(pid: pid), oldWid != wid {
        let resign = postKeyWindowEvent(&psn, wid: oldWid, active: false)
        guard resign == .success else { return resign }
        // macOS key-event compatibility: same separation yabai uses.
        Thread.sleep(forTimeInterval: 0.040)
        let select = postKeyWindowEvent(&psn, wid: wid, active: true)
        guard select == .success else { return select }
    }
    let error = SLPSSetFrontProcessWithOptions(&psn, wid, 0x200)
    guard error == .success else { return error }
    var bytes = [UInt8](repeating: 0, count: 0xf8)
    bytes[0x04] = 0xf8
    bytes[0x3a] = 0x10
    withUnsafeBytes(of: wid) { raw in
        for i in 0..<4 { bytes[0x3c + i] = raw[i] }
    }
    for i in 0x20..<0x30 { bytes[i] = 0xff }
    bytes[0x08] = 0x01
    var result = bytes.withUnsafeMutableBufferPointer { buffer in
        SLPSPostEventRecordTo(&psn, buffer.baseAddress!)
    }
    guard result == .success else { return result }
    bytes[0x08] = 0x02
    result = bytes.withUnsafeMutableBufferPointer { buffer in
        SLPSPostEventRecordTo(&psn, buffer.baseAddress!)
    }
    return result
}

private func focusedWindowID(pid: pid_t) -> UInt32? {
    let app = AXUIElementCreateApplication(pid)
    AXUIElementSetMessagingTimeout(app, 0.1)
    var value: CFTypeRef?
    guard AXUIElementCopyAttributeValue(app, kAXFocusedWindowAttribute as CFString, &value) == .success,
          let value, CFGetTypeID(value) == AXUIElementGetTypeID() else { return nil }
    var wid: UInt32 = 0
    guard nativeAXWindowID(value as! AXUIElement, &wid) == .success, wid != 0 else { return nil }
    return wid
}
