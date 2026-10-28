import AppKit

struct LabAppearance: Decodable {
    let name: String
    let terminalConfig: String
    let colors: [String: String]
    let palette: [String: String]
    let backgroundOpacity: Double
    let backgroundGlass: String
    let cursorStyle: String
    let cursorBlink: Bool

    static let current: LabAppearance = {
        guard let url = Bundle.main.url(forResource: "appearance", withExtension: "json", subdirectory: "appearance"),
              let data = try? Data(contentsOf: url),
              let appearance = try? JSONDecoder().decode(LabAppearance.self, from: data) else {
            fatalError("Missing isolated lab appearance resource")
        }
        return appearance
    }()

    var ghosttyConfig: String {
        ([terminalConfig] + colors.sorted { $0.key < $1.key }.map { "\($0.key) = \($0.value)" }
            + palette.sorted { Int($0.key)! < Int($1.key)! }.map { "palette = \($0.key)=\($0.value)" }
            + ["cursor-style = \(cursorStyle)", "cursor-style-blink = \(cursorBlink)",
               "background-opacity = 0", "background-blur = 0", "shell-integration = none",
               "clipboard-read = deny", "clipboard-write = deny"]).joined(separator: "\n")
    }

    @MainActor
    func addBackground(to root: NSView, window: NSWindow) {
        window.isOpaque = false
        window.backgroundColor = .clear
        window.titlebarAppearsTransparent = true
        let background = NSGlassEffectView(frame: root.bounds)
        background.autoresizingMask = [.width, .height]
        background.style = backgroundGlass == "clear" ? .clear : .regular
        let hex = UInt32(colors["background", default: "#1d2021"].dropFirst(), radix: 16)!
        background.tintColor = NSColor(srgbRed: CGFloat((hex >> 16) & 255) / 255,
                                       green: CGFloat((hex >> 8) & 255) / 255,
                                       blue: CGFloat(hex & 255) / 255, alpha: backgroundOpacity)
        background.cornerRadius = 0
        root.addSubview(background, positioned: .below, relativeTo: nil)
    }
}
