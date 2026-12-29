import IbudoAppShell
import SwiftUI

/// The surfaces and lines of Settings, all made from the theme. The page is the window's own
/// background, the sidebar and cards are a step away from it, and controls a step more.
@MainActor
enum SettingsStyle {
  static var line: Color { IbudoTheme.foreground.opacity(0.10) }
  static var sidebarFill: Color { IbudoTheme.foreground.opacity(0.035) }
  /// Cards are lighter than the page. A light theme has nothing lighter than its own background, so
  /// there the cards have that and the page is darker.
  static var pageFill: Color { isLight ? IbudoTheme.foreground.opacity(0.05) : .clear }
  static var cardFill: Color {
    isLight ? IbudoTheme.background.opacity(0.75) : IbudoTheme.foreground.opacity(0.055)
  }
  static var controlFill: Color { IbudoTheme.foreground.opacity(0.11) }
  static var fieldFill: Color { IbudoTheme.foreground.opacity(0.06) }
  /// Darker than the card and the page, so a sample does not read as a row.
  static var sampleFill: Color {
    isLight
      ? IbudoTheme.foreground.opacity(0.07) : IbudoTheme.background.mix(with: .black, by: 0.3)
  }
  static var selectedFill: Color { IbudoTheme.accent.opacity(0.22) }
  static let margin: CGFloat = 22
  static let cardRadius: CGFloat = 10
  static let cardPadding: CGFloat = 14
  /// The strip that holds the window's buttons and the page title.
  static let titleHeight: CGFloat = 52

  private static var isLight: Bool { ThemeState.shared.theme.appearance == .light }
}

/// A settings page: titled cards of rows. The system's grouped form paints a page and cards of its
/// own, whatever the theme.
struct SettingsForm<Content: View>: View {
  @ViewBuilder let content: Content

  var body: some View {
    GeometryReader { page in
      ScrollView {
        SettingsSections { content }
          .padding(.horizontal, SettingsStyle.margin).padding(.bottom, IbudoTheme.scaled(28))
          .settingsPageWidth(page.size.width)
      }
    }
  }
}

extension View {
  /// A scroll bar that is always shown narrows the content. This lets it cover the margin instead,
  /// so cards keep their edge from page to page.
  func settingsPageWidth(_ width: CGFloat) -> some View {
    frame(width: width).frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
  }
}

struct SettingsSections<Content: View>: View {
  @ViewBuilder let content: Content

  var body: some View {
    VStack(alignment: .leading, spacing: IbudoTheme.scaled(26)) {
      ForEach(sections: content) { section in
        VStack(alignment: .leading, spacing: 0) {
          section.header.padding(.horizontal, 2).padding(.bottom, IbudoTheme.scaled(9))
          VStack(alignment: .leading, spacing: 0) {
            ForEach(section.content) { row in
              if row.id != section.content.first?.id { SettingsLine() }
              row.padding(.vertical, IbudoTheme.scaled(8))
                .frame(maxWidth: .infinity, minHeight: IbudoTheme.scaled(44), alignment: .leading)
            }
          }
          .padding(.horizontal, SettingsStyle.cardPadding)
          .background(SettingsStyle.cardFill, in: .rect(cornerRadius: SettingsStyle.cardRadius))
          section.footer.padding(.horizontal, 2).padding(.top, IbudoTheme.scaled(8))
        }
      }
    }
    .padding(.top, IbudoTheme.scaled(4))
    .labeledContentStyle(SettingsRowStyle())
    .toggleStyle(SettingsToggleStyle())
    .buttonStyle(SettingsButtonStyle())
  }
}

struct SettingsLine: View {
  var body: some View {
    SettingsStyle.line.frame(height: 1).accessibilityHidden(true)
  }
}

private struct SettingsRowStyle: LabeledContentStyle {
  func makeBody(configuration: Configuration) -> some View {
    HStack(spacing: IbudoTheme.scaled(16)) {
      configuration.label.frame(maxWidth: .infinity, alignment: .leading)
      configuration.content.foregroundStyle(IbudoTheme.secondaryText)
    }
  }
}

private struct SettingsToggleStyle: ToggleStyle {
  func makeBody(configuration: Configuration) -> some View {
    SettingsToggle(configuration: configuration)
  }
}

private struct SettingsToggle: View {
  let configuration: ToggleStyleConfiguration
  @Environment(\.labelsVisibility) private var labels

  var body: some View {
    if labels == .hidden {
      knob
    } else {
      LabeledContent {
        knob
      } label: {
        configuration.label
      }
    }
  }

  private var knob: some View {
    let isOn = configuration.isOn
    return Button {
      configuration.isOn.toggle()
    } label: {
      Capsule().fill(isOn ? IbudoTheme.accent : SettingsStyle.controlFill)
        .overlay(alignment: isOn ? .trailing : .leading) {
          Circle().fill(isOn ? IbudoTheme.background : IbudoTheme.secondaryText)
            .padding(IbudoTheme.scaled(3))
        }
        .frame(width: IbudoTheme.scaled(34), height: IbudoTheme.scaled(19))
        .contentShape(Capsule())
    }
    .buttonStyle(.plain)
    .animation(.easeOut(duration: 0.12), value: isOn)
    .accessibilityRepresentation {
      Toggle(isOn: configuration.$isOn) { configuration.label }.toggleStyle(.switch)
    }
  }
}

struct SettingsButtonStyle: ButtonStyle {
  /// Marks the button that answers the question on screen.
  var tint: Color?

  func makeBody(configuration: Configuration) -> some View {
    SettingsButton(configuration: configuration, tint: tint)
  }
}

private struct SettingsButton: View {
  let configuration: ButtonStyleConfiguration
  let tint: Color?
  @Environment(\.isEnabled) private var isEnabled
  @State private var isHovered = false

  var body: some View {
    configuration.label
      .foregroundStyle(tint ?? IbudoTheme.primaryText)
      .padding(.horizontal, IbudoTheme.scaled(10))
      .frame(minHeight: IbudoTheme.scaled(27))
      .background(
        (tint ?? IbudoTheme.foreground)
          .opacity(configuration.isPressed ? 0.20 : isHovered ? 0.15 : 0.11),
        in: .rect(cornerRadius: 7)
      )
      .overlay {
        if let tint { RoundedRectangle(cornerRadius: 7).strokeBorder(tint.opacity(0.5)) }
      }
      .contentShape(Rectangle())
      .opacity(isEnabled ? 1 : 0.4)
      .onHover { isHovered = $0 }
  }
}

/// A pop-up drawn like the app's own menu buttons.
struct SettingsPopUp<Selection: Hashable>: View {
  let selection: Selection
  let options: [IbudoPopUpOption<Selection>]
  let label: String
  let identifier: String
  let select: (Selection) -> Void

  private var title: String {
    for case .option(let value, let title, _) in options where value == selection { return title }
    return ""
  }

  var body: some View {
    IbudoMenuButton(opensAtSelection: true, items: { items }) {
      HStack(spacing: IbudoTheme.scaled(7)) {
        Text(title).lineLimit(1).truncationMode(.middle).foregroundStyle(IbudoTheme.primaryText)
          .frame(maxWidth: IbudoTheme.scaled(220))
          .fixedSize()
        Image(systemName: "chevron.down")
          .font(IbudoTheme.iconFont(size: 8, weight: .semibold))
          .foregroundStyle(IbudoTheme.secondaryText)
      }
      .padding(.horizontal, IbudoTheme.scaled(9))
      .frame(minHeight: IbudoTheme.scaled(27))
      .background(SettingsStyle.controlFill, in: .rect(cornerRadius: 7))
    }
    .accessibilityLabel(label)
    .accessibilityValue(title)
    .accessibilityIdentifier(identifier)
  }

  private var items: [IbudoMenuItem] {
    options.map { option in
      switch option {
      case .option(let value, let title, let isEnabled):
        .action(title: title, isEnabled: isEnabled, isSelected: value == selection) {
          select(value)
        }
      case .sectionHeader(let title): .label(title)
      case .separator: .separator
      case .action(let title, let perform): .action(title: title, action: perform)
      }
    }
  }
}

/// A slider from the theme's colours. The system's has a white knob whatever the theme.
struct SettingsSlider: View {
  @Binding var value: Double
  let range: ClosedRange<Double>
  let onEditingChanged: (Bool) -> Void
  @State private var isEditing = false
  @FocusState private var isFocused: Bool

  private static var knob: CGFloat { IbudoTheme.scaled(14) }

  var body: some View {
    GeometryReader { geometry in
      let travel = geometry.size.width - Self.knob
      let fraction = (value - range.lowerBound) / (range.upperBound - range.lowerBound)
      ZStack(alignment: .leading) {
        Capsule().fill(SettingsStyle.controlFill).frame(height: 4)
        Capsule().fill(IbudoTheme.accent)
          .frame(width: travel * fraction + Self.knob / 2, height: 4)
        Circle().fill(IbudoTheme.accent).frame(width: Self.knob, height: Self.knob)
          .overlay { if isFocused { Circle().strokeBorder(IbudoTheme.foreground, lineWidth: 2) } }
          .offset(x: travel * fraction)
      }
      .frame(maxHeight: .infinity)
      .contentShape(Rectangle())
      .gesture(
        DragGesture(minimumDistance: 0)
          .onChanged { drag in
            if !isEditing {
              isEditing = true
              onEditingChanged(true)
            }
            let position = min(max((drag.location.x - Self.knob / 2) / travel, 0), 1)
            value = range.lowerBound + position * (range.upperBound - range.lowerBound)
          }
          .onEnded { _ in
            isEditing = false
            onEditingChanged(false)
          })
    }
    .frame(height: IbudoTheme.scaled(20))
    .focusable(interactions: .activate).focused($isFocused).focusEffectDisabled()
    .onMoveCommand { direction in
      switch direction {
      case .left, .down: step(-0.05)
      case .right, .up: step(0.05)
      @unknown default: break
      }
    }
    .accessibilityRepresentation {
      Slider(value: $value, in: range, step: 0.05, onEditingChanged: onEditingChanged)
    }
  }

  private func step(_ amount: Double) {
    onEditingChanged(true)
    value = min(max(value + amount, range.lowerBound), range.upperBound)
    onEditingChanged(false)
  }
}

/// A choice of a few, with the chosen one marked like a selected tab.
struct SettingsSegments<Selection: Hashable>: View {
  let selection: Selection
  let segments: [(value: Selection, title: String)]
  let label: String
  let identifier: String
  let select: (Selection) -> Void

  var body: some View {
    HStack(spacing: IbudoTheme.scaled(2)) {
      ForEach(segments, id: \.value) { segment in
        let isSelected = segment.value == selection
        Button {
          select(segment.value)
        } label: {
          Text(segment.title).font(IbudoTheme.swiftUIFont(size: 12)).lineLimit(1)
            .foregroundStyle(isSelected ? IbudoTheme.selectedText : IbudoTheme.secondaryText)
            .padding(.horizontal, IbudoTheme.scaled(10))
            .frame(maxWidth: .infinity, minHeight: IbudoTheme.scaled(21))
            .background(
              isSelected ? SettingsStyle.selectedFill : .clear, in: .rect(cornerRadius: 5)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
      }
    }
    .padding(2)
    .background(SettingsStyle.controlFill, in: .rect(cornerRadius: 7))
    .accessibilityElement(children: .contain)
    .accessibilityLabel(label)
    .accessibilityIdentifier(identifier)
  }
}

extension View {
  /// A text field on the theme's own background.
  func settingsField() -> some View { modifier(SettingsFieldChrome()) }

  /// A sheet in the theme's colours, over the system's own.
  func settingsSheet() -> some View {
    buttonStyle(SettingsButtonStyle())
      .foregroundStyle(IbudoTheme.foreground).tint(IbudoTheme.accent)
      .presentationBackground(IbudoTheme.background)
  }
}

private struct SettingsFieldChrome: ViewModifier {
  @FocusState private var isFocused: Bool

  func body(content: Content) -> some View {
    content.textFieldStyle(.plain).foregroundStyle(IbudoTheme.primaryText).focused($isFocused)
      .padding(.horizontal, IbudoTheme.scaled(8))
      .frame(minHeight: IbudoTheme.scaled(27))
      .background(SettingsStyle.fieldFill, in: .rect(cornerRadius: 7))
      .overlay {
        RoundedRectangle(cornerRadius: 7)
          .strokeBorder(isFocused ? IbudoTheme.accent : SettingsStyle.line)
      }
  }
}
