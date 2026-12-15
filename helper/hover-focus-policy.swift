enum HoverFocusMode: String {
    case automatic
    case suspendedForGame
    case suspendedForScreenshotOverlay

    static func forApplication(bundleID: String?) -> HoverFocusMode {
        switch bundleID {
        case "com.blizzard.worldofwarcraft": .suspendedForGame
        case "org.flameshot.Flameshot": .suspendedForScreenshotOverlay
        default: .automatic
        }
    }
}
