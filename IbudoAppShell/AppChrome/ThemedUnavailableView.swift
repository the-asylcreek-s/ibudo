import SwiftUI

/// `ContentUnavailableView` with the configured UI font. The system initialisers use the system
/// font, and a `.font` on the whole view does not reach its title or description.
public struct ThemedUnavailableView: View {
  let title: String
  let systemImage: String
  let description: String?

  public init(_ title: String, systemImage: String, description: String? = nil) {
    self.title = title
    self.systemImage = systemImage
    self.description = description
  }

  public var body: some View {
    ContentUnavailableView {
      Label {
        Text(title).font(IbudoTheme.swiftUIFont(size: 13, weight: .semibold))
      } icon: {
        Image(systemName: systemImage).font(IbudoTheme.iconFont(size: 38))
      }
    } description: {
      if let description {
        Text(description).font(IbudoTheme.swiftUIFont(size: 13))
      }
    }
  }
}
