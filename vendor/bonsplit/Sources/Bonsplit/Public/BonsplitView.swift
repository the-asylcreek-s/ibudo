import SwiftUI

/// Adopt on an AppKit pane descendant that needs to respond to a user's divider drag.
@MainActor
public protocol SplitDividerResizeObserver: AnyObject {
    /// Called after a divider drag leaves the view with a different bounds size.
    func splitDividerDidResize()
}

/// Main entry point for the Bonsplit library
///
/// Usage:
/// ```swift
/// struct MyApp: View {
///     @State private var controller = BonsplitController()
///
///     var body: some View {
///         BonsplitView(controller: controller) { tab, paneId in
///             MyContentView(for: tab)
///                 .onTapGesture { controller.focusPane(paneId) }
///         } emptyPane: { paneId in
///             Text("Empty pane")
///         }
///     }
/// }
/// ```
public struct BonsplitView<Content: View, EmptyContent: View>: View {
    @Bindable private var controller: BonsplitController
    private let contentBuilder: (Tab, PaneID) -> Content
    private let emptyPaneBuilder: (PaneID) -> EmptyContent

    /// Initialize with a controller, content builder, and empty pane builder
    /// - Parameters:
    ///   - controller: The BonsplitController managing the tab state
    ///   - content: A ViewBuilder closure that provides content for each tab. Receives the tab and pane ID.
    ///   - emptyPane: A ViewBuilder closure that provides content for empty panes
    public init(
        controller: BonsplitController,
        @ViewBuilder content: @escaping (Tab, PaneID) -> Content,
        @ViewBuilder emptyPane: @escaping (PaneID) -> EmptyContent
    ) {
        self.controller = controller
        self.contentBuilder = content
        self.emptyPaneBuilder = emptyPane
    }

    public var body: some View {
        // Keep the owner and its pane tree together when SwiftUI reuses a native host.
        // Inherited environment values can still name the previous controller during a swap.
        SplitViewContainer(
            bonsplitController: controller,
            contentBuilder: { tabItem, paneId in
                contentBuilder(Tab(from: tabItem), PaneID(id: paneId.id))
            },
            emptyPaneBuilder: { internalPaneId in
                emptyPaneBuilder(PaneID(id: internalPaneId.id))
            },
            appearance: controller.configuration.appearance,
            showSplitButtons: controller.configuration.allowSplits && controller.configuration.appearance.showSplitButtons,
            contentViewLifecycle: controller.configuration.contentViewLifecycle,
            onGeometryChange: { [weak controller] isDragging in
                controller?.notifyGeometryChange(isDragging: isDragging)
            },
            enableAnimations: controller.configuration.appearance.enableAnimations,
            animationDuration: controller.configuration.appearance.animationDuration
        )
        .environment(controller)
        .environment(controller.internalController)
    }
}

// MARK: - Convenience initializer with default empty view

extension BonsplitView where EmptyContent == DefaultEmptyPaneView {
    /// Initialize with a controller and content builder, using the default empty pane view
    /// - Parameters:
    ///   - controller: The BonsplitController managing the tab state
    ///   - content: A ViewBuilder closure that provides content for each tab. Receives the tab and pane ID.
    public init(
        controller: BonsplitController,
        @ViewBuilder content: @escaping (Tab, PaneID) -> Content
    ) {
        self.controller = controller
        self.contentBuilder = content
        self.emptyPaneBuilder = { _ in
            DefaultEmptyPaneView(appearance: controller.configuration.appearance)
        }
    }
}

/// Default view shown when a pane has no tabs
public struct DefaultEmptyPaneView: View {
    private let appearance: BonsplitConfiguration.Appearance

    public init(appearance: BonsplitConfiguration.Appearance = .default) {
        self.appearance = appearance
    }

    public var body: some View {
        VStack(spacing: 16) {
            Image(systemName: "doc.text")
                .font(.system(size: 48))
                .foregroundStyle(TabBarColors.inactiveText(for: appearance).opacity(0.6))

            Text("No Open Tabs")
                .font(
                    appearance.tabTitleFontName != nil
                        ? appearance.tabFont(size: 13, weight: .semibold)
                        : .headline
                )
                .foregroundStyle(TabBarColors.inactiveText(for: appearance))
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
