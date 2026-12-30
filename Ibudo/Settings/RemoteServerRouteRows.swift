import IbudoAppShell
import IbudoCore
import SwiftUI

extension RemoteServerRouteState.Status {
  fileprivate var title: String {
    switch self {
    case .inUse: "In use"
    case .ready: "Ready"
    case .unreachable: "Not reachable"
    }
  }
}

struct RemoteServerRoutesArrow: View {
  let name: String
  let isOpen: Bool
  let toggle: () -> Void

  static var width: CGFloat { IbudoTheme.scaled(14) }

  var body: some View {
    Button(action: toggle) {
      Image(systemName: "chevron.right")
        .font(IbudoTheme.iconFont(size: 10, weight: .semibold))
        .foregroundStyle(IbudoTheme.secondaryText)
        .rotationEffect(.degrees(isOpen ? 90 : 0))
        .frame(width: Self.width, height: 32)
        .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .accessibilityLabel("\(isOpen ? "Hide" : "Show") routes for \(name)")
    .accessibilityIdentifier("servers.row.routes")
  }
}

struct RemoteServerRouteRows: View {
  let row: RemoteServerRow
  let isPending: Bool
  /// Adds the SSH route, or changes its profile.
  let chooseProfile: () -> Void
  let removeRoute: () -> Void

  private static var indent: CGFloat { RemoteServerRoutesArrow.width + 10 }
  private static var menuWidth: CGFloat { 22 }

  var body: some View {
    let routes = row.routes
    // Removing the only route is what removing the server is for.
    let hasMenu =
      routes.contains { $0.kind == .ssh } && routes.contains { $0.kind != .ssh }
    ForEach(routes, id: \.self) { route in
      HStack(spacing: 10) {
        summary(route)
        if hasMenu {
          if route.kind == .ssh {
            menu
          } else {
            Color.clear.frame(width: Self.menuWidth, height: 1).accessibilityHidden(true)
          }
        }
      }
      .padding(.leading, Self.indent)
    }
    if row.profileID == nil {
      Button(action: chooseProfile) {
        Label("Add SSH Route…", systemImage: "plus")
          .foregroundStyle(IbudoTheme.accent)
          .frame(maxWidth: .infinity, alignment: .leading)
          .contentShape(Rectangle())
      }
      .buttonStyle(.plain)
      .disabled(isPending)
      .padding(.leading, Self.indent)
      .accessibilityIdentifier("servers.route.add")
    }
  }

  private func summary(_ route: RemoteServerRouteState) -> some View {
    let detail =
      route.kind == .ssh ? row.profileLabel.map { "Profile \($0)" } : route.address
    let spoken = [route.kind.title, detail, route.status?.title].compactMap { $0 }
    return HStack(spacing: 10) {
      VStack(alignment: .leading, spacing: 2) {
        Text(route.kind.title).lineLimit(1)
        if let detail {
          Text(detail)
            .font(IbudoTheme.swiftUIFont(size: 11))
            .foregroundStyle(IbudoTheme.secondaryText)
            .lineLimit(1)
            .truncationMode(.middle)
            .help(detail)
        }
      }
      .frame(maxWidth: .infinity, alignment: .leading)
      if let status = route.status {
        HStack(spacing: 5) {
          if status == .inUse {
            Circle().fill(IbudoTheme.success).frame(width: 6, height: 6)
          }
          Text(status.title).foregroundStyle(IbudoTheme.secondaryText)
        }
        .fixedSize()
      }
    }
    .accessibilityElement(children: .ignore)
    .accessibilityLabel(spoken.joined(separator: ", "))
    .accessibilityIdentifier("servers.route")
  }

  private var menu: some View {
    IbudoMenuButton(items: {
      [
        .action(title: "Change Profile…", isEnabled: !isPending, action: chooseProfile),
        .action(title: "Remove Route", isEnabled: !isPending, action: removeRoute),
      ]
    }) {
      Label("Actions for the SSH route to \(row.displayName)", systemImage: "ellipsis")
        .labelStyle(.iconOnly)
        .frame(width: Self.menuWidth, height: Self.menuWidth)
    }
    .fixedSize()
  }
}
