@main
struct HoverFocusPolicyTests {
    static func main() {
        let applications: [String?] = [
            "com.mitchellh.ghostty", "com.blizzard.worldofwarcraft",
            "com.microsoft.edgemac", "org.flameshot.Flameshot",
            "com.blizzard.worldofwarcraft", nil,
        ]
        let expected: [HoverFocusMode] = [
            .automatic, .suspendedForGame, .automatic, .suspendedForScreenshotOverlay, .suspendedForGame, .automatic,
        ]
        precondition(applications.map { HoverFocusMode.forApplication(bundleID: $0) } == expected)
        precondition(HoverFocusMode.forApplication(bundleID: "net.battle.app") == .automatic)
        print("PASS: hover focus pauses for WoW and Flameshot and resumes outside them")
    }
}
