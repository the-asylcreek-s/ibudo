import AppKit

struct WindowAppearancePlan: Equatable {
    let title: String
    let isOpaque: Bool
    let backgroundColor: NSColor
    let prefersLiquidGlass: Bool
    let usesPrivateCompositorBlur: Bool

    static let `default` = WindowAppearancePlan(
        title: "Ibudo",
        isOpaque: false,
        backgroundColor: .clear,
        prefersLiquidGlass: true,
        usesPrivateCompositorBlur: false
    )
}

final class WindowAppearanceController {
    private let recorder: AppLifecycleRecording

    init(recorder: AppLifecycleRecording = AppLifecycleLogger.shared) {
        self.recorder = recorder
    }

    @MainActor
    func apply(_ plan: WindowAppearancePlan = .default, to window: NSWindow?) {
        guard let window else {
            recorder.record(.warning("window_appearance_missing_window"))
            return
        }

        window.title = plan.title
        window.isOpaque = plan.isOpaque
        window.backgroundColor = plan.backgroundColor

        if plan.prefersLiquidGlass {
            window.titlebarAppearsTransparent = true
            window.titleVisibility = .hidden
            window.styleMask.insert(.fullSizeContentView)
        }
    }
}
