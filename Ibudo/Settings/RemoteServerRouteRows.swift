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
  let routes: [RemoteServerRouteState]

  var body: some View {
    ForEach(routes) { route in
      let spoken = [route.kind.title, route.address, route.status?.title].compactMap { $0 }
      HStack(spacing: 10) {
        VStack(alignment: .leading, spacing: 2) {
          Text(route.kind.title).lineLimit(1)
          Text(route.address)
            .font(IbudoTheme.swiftUIFont(size: 11))
            .foregroundStyle(IbudoTheme.secondaryText)
            .lineLimit(1)
            .truncationMode(.middle)
            .help(route.address)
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
      .padding(.leading, RemoteServerRoutesArrow.width + 10)
    }
  }
}
