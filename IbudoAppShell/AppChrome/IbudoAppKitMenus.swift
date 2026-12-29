import AppKit
import ObjectiveC
import SwiftUI

// MARK: - Pop-up Dropdown Button (NSPopUpButton)

public enum IbudoPopUpOption<Selection: Hashable> {
  case option(Selection, title: String, isEnabled: Bool = true)
  case sectionHeader(String)
  case separator
  /// Runs `perform` when chosen; the pop-up keeps showing the current selection.
  case action(title: String, perform: () -> Void)
}

public struct IbudoPopUpButton<Selection: Hashable>: NSViewRepresentable {
  private let selection: Selection
  private let options: [IbudoPopUpOption<Selection>]
  private let fontSize: CGFloat
  private let sizesToSelection: Bool
  private let accessibilityLabel: String
  private let accessibilityIdentifier: String?
  private let onSelect: (Selection) -> Void

  /// `sizesToSelection` makes the button as wide as the selected title instead of the widest item,
  /// for long lists such as font families.
  public init(
    selection: Selection,
    options: [IbudoPopUpOption<Selection>],
    fontSize: CGFloat = 13,
    sizesToSelection: Bool = false,
    accessibilityLabel: String,
    accessibilityIdentifier: String? = nil,
    onSelect: @escaping (Selection) -> Void
  ) {
    self.selection = selection
    self.options = options
    self.fontSize = fontSize
    self.sizesToSelection = sizesToSelection
    self.accessibilityLabel = accessibilityLabel
    self.accessibilityIdentifier = accessibilityIdentifier
    self.onSelect = onSelect
  }

  public init(
    selection: Binding<Selection>,
    options: [(value: Selection, title: String)],
    fontSize: CGFloat = 13,
    accessibilityLabel: String,
    accessibilityIdentifier: String? = nil
  ) {
    self.init(
      selection: selection.wrappedValue,
      options: options.map { .option($0.value, title: $0.title) },
      fontSize: fontSize,
      accessibilityLabel: accessibilityLabel,
      accessibilityIdentifier: accessibilityIdentifier,
      onSelect: { selection.wrappedValue = $0 }
    )
  }

  public init(
    selection: Selection,
    options: [(value: Selection, title: String)],
    fontSize: CGFloat = 13,
    accessibilityLabel: String,
    accessibilityIdentifier: String? = nil,
    onSelect: @escaping (Selection) -> Void
  ) {
    self.init(
      selection: selection,
      options: options.map { .option($0.value, title: $0.title) },
      fontSize: fontSize,
      accessibilityLabel: accessibilityLabel,
      accessibilityIdentifier: accessibilityIdentifier,
      onSelect: onSelect
    )
  }

  public func makeCoordinator() -> Coordinator {
    Coordinator(onSelect: onSelect)
  }

  public func makeNSView(context: Context) -> NSPopUpButton {
    let button = SelectionSizedPopUpButton(frame: .zero, pullsDown: false)
    button.sizesToSelection = sizesToSelection
    let font = IbudoTheme.uiFont(size: fontSize)
    button.font = font
    button.menu?.font = font
    button.menu?.autoenablesItems = false
    button.lineBreakMode = .byTruncatingMiddle
    button.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
    button.target = context.coordinator
    button.action = #selector(Coordinator.selectionChanged(_:))
    synchronize(button, coordinator: context.coordinator, isEnabled: context.environment.isEnabled)
    return button
  }

  public func updateNSView(_ button: NSPopUpButton, context: Context) {
    synchronize(button, coordinator: context.coordinator, isEnabled: context.environment.isEnabled)
  }

  private func synchronize(
    _ button: NSPopUpButton, coordinator: Coordinator, isEnabled: Bool
  ) {
    coordinator.onSelect = onSelect
    let signature = options.map(OptionSignature.init)
    let font = IbudoTheme.uiFont(size: fontSize)
    if coordinator.signature != signature || button.font != font {
      coordinator.signature = signature
      coordinator.valuesByIndex = [:]
      button.removeAllItems()
      button.menu?.autoenablesItems = false
      for (index, entry) in options.enumerated() {
        switch entry {
        case .option(let value, let title, let itemEnabled):
          let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
          item.isEnabled = itemEnabled
          button.menu?.addItem(item)
          coordinator.valuesByIndex[index] = value
        case .sectionHeader(let title):
          let item = NSMenuItem.sectionHeader(title: title)
          button.menu?.addItem(item)
        case .separator:
          button.menu?.addItem(.separator())
        case .action(let title, _):
          button.menu?.addItem(NSMenuItem(title: title, action: nil, keyEquivalent: ""))
        }
      }
      button.font = font
      button.menu?.font = font
    }
    coordinator.actionsByIndex = [:]
    for (index, entry) in options.enumerated() {
      if case .action(_, let perform) = entry { coordinator.actionsByIndex[index] = perform }
    }

    let selectedIndex = coordinator.valuesByIndex.first(where: { $0.value == selection })?.key ?? -1
    coordinator.selectedIndex = selectedIndex
    if button.indexOfSelectedItem != selectedIndex {
      button.selectItem(at: selectedIndex)
      button.invalidateIntrinsicContentSize()
    }

    button.isEnabled = isEnabled
    button.setAccessibilityLabel(accessibilityLabel)
    if let accessibilityIdentifier {
      button.identifier = NSUserInterfaceItemIdentifier(accessibilityIdentifier)
      button.setAccessibilityIdentifier(accessibilityIdentifier)
    }
  }

  fileprivate enum OptionSignature: Equatable {
    case option(Selection, String, Bool)
    case sectionHeader(String)
    case separator
    case action(String)

    init(_ option: IbudoPopUpOption<Selection>) {
      switch option {
      case .option(let value, let title, let isEnabled): self = .option(value, title, isEnabled)
      case .sectionHeader(let title): self = .sectionHeader(title)
      case .separator: self = .separator
      case .action(let title, _): self = .action(title)
      }
    }
  }

  @MainActor
  public final class Coordinator: NSObject {
    var onSelect: (Selection) -> Void
    fileprivate var signature: [OptionSignature] = []
    var valuesByIndex: [Int: Selection] = [:]
    var actionsByIndex: [Int: () -> Void] = [:]
    var selectedIndex = -1

    init(onSelect: @escaping (Selection) -> Void) {
      self.onSelect = onSelect
    }

    @objc func selectionChanged(_ sender: NSPopUpButton) {
      if let action = actionsByIndex[sender.indexOfSelectedItem] {
        sender.selectItem(at: selectedIndex)
        action()
        return
      }
      guard let value = valuesByIndex[sender.indexOfSelectedItem] else { return }
      onSelect(value)
    }
  }
}

/// AppKit sizes a pop-up to its widest item; this one can size to the selected title instead, up
/// to a cap past which a long title (a font family, a folder name) is truncated in the middle.
final class SelectionSizedPopUpButton: NSPopUpButton {
  var sizesToSelection = false

  override var intrinsicContentSize: NSSize {
    let size = super.intrinsicContentSize
    guard sizesToSelection, let font else { return size }
    func width(_ title: String) -> CGFloat {
      ceil((title as NSString).size(withAttributes: [.font: font]).width)
    }
    let widest = itemArray.map { width($0.title) }.max() ?? 0
    let fitted = size.width - widest + width(titleOfSelectedItem ?? "")
    return NSSize(width: min(fitted, IbudoTheme.scaled(220)), height: size.height)
  }
}

// MARK: - Segmented Control (NSSegmentedControl)

public struct IbudoSegmentedControl<Selection: Hashable>: NSViewRepresentable {
  private let selection: Selection
  private let segments: [(value: Selection, title: String)]
  private let fontSize: CGFloat
  private let accessibilityLabel: String
  private let accessibilityIdentifier: String?
  private let onSelect: (Selection) -> Void

  public init(
    selection: Selection,
    segments: [(value: Selection, title: String)],
    fontSize: CGFloat = 12,
    accessibilityLabel: String,
    accessibilityIdentifier: String? = nil,
    onSelect: @escaping (Selection) -> Void
  ) {
    self.selection = selection
    self.segments = segments
    self.fontSize = fontSize
    self.accessibilityLabel = accessibilityLabel
    self.accessibilityIdentifier = accessibilityIdentifier
    self.onSelect = onSelect
  }

  public func makeCoordinator() -> Coordinator {
    Coordinator(segments: segments, onSelect: onSelect)
  }

  public func makeNSView(context: Context) -> NSSegmentedControl {
    let control = NSSegmentedControl(
      labels: segments.map(\.title),
      trackingMode: .selectOne,
      target: context.coordinator,
      action: #selector(Coordinator.selectionChanged(_:))
    )
    control.font = IbudoTheme.uiFont(size: fontSize)
    control.segmentDistribution = .fillEqually
    synchronize(control, coordinator: context.coordinator, isEnabled: context.environment.isEnabled)
    return control
  }

  public func updateNSView(_ control: NSSegmentedControl, context: Context) {
    synchronize(control, coordinator: context.coordinator, isEnabled: context.environment.isEnabled)
  }

  private func synchronize(
    _ control: NSSegmentedControl, coordinator: Coordinator, isEnabled: Bool
  ) {
    coordinator.segments = segments
    coordinator.onSelect = onSelect
    control.font = IbudoTheme.uiFont(size: fontSize)
    if control.segmentCount != segments.count {
      control.segmentCount = segments.count
    }
    for (index, segment) in segments.enumerated() where control.label(forSegment: index) != segment.title {
      control.setLabel(segment.title, forSegment: index)
    }
    if let index = segments.firstIndex(where: { $0.value == selection }),
      control.selectedSegment != index
    {
      control.selectedSegment = index
    }
    control.selectedSegmentBezelColor = IbudoTheme.nsAccent
    control.isEnabled = isEnabled
    control.setAccessibilityLabel(accessibilityLabel)
    if let accessibilityIdentifier {
      control.identifier = NSUserInterfaceItemIdentifier(accessibilityIdentifier)
      control.setAccessibilityIdentifier(accessibilityIdentifier)
    }
  }

  @MainActor
  public final class Coordinator: NSObject {
    var segments: [(value: Selection, title: String)]
    var onSelect: (Selection) -> Void

    init(segments: [(value: Selection, title: String)], onSelect: @escaping (Selection) -> Void) {
      self.segments = segments
      self.onSelect = onSelect
    }

    @objc func selectionChanged(_ sender: NSSegmentedControl) {
      let index = sender.selectedSegment
      guard segments.indices.contains(index) else { return }
      onSelect(segments[index].value)
    }
  }
}

// MARK: - AppKit Menu Builder (NSMenu)

public enum IbudoMenuItem {
  case action(
    title: String,
    isEnabled: Bool = true,
    isSelected: Bool = false,
    accessibilityIdentifier: String? = nil,
    /// Secondary text right-aligned at the menu's trailing edge, lined up across the menu's items.
    trailingDetail: String? = nil,
    action: () -> Void
  )
  case label(String)
  case separator
  case submenu(title: String, items: [IbudoMenuItem])
}

@MainActor
public enum IbudoAppKitMenu {
  private static var targetKey: UInt8 = 0

  public static func makeMenu(items: [IbudoMenuItem], fontSize: CGFloat = 13) -> NSMenu {
    let menu = NSMenu()
    menu.autoenablesItems = false
    let font = IbudoTheme.uiFont(size: fontSize)
    menu.font = font
    let target = ActionTarget()
    objc_setAssociatedObject(menu, &targetKey, target, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
    populate(menu, items: items, target: target, fontSize: fontSize)
    return menu
  }

  private static func populate(
    _ menu: NSMenu, items: [IbudoMenuItem], target: ActionTarget, fontSize: CGFloat
  ) {
    var pendingSeparator = false
    let detailTab = trailingDetailTab(items, fontSize: fontSize)
    for entry in items {
      switch entry {
      case .separator:
        if !menu.items.isEmpty { pendingSeparator = true }
      case .label(let title):
        if pendingSeparator {
          menu.addItem(.separator())
          pendingSeparator = false
        }
        let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        item.isEnabled = false
        menu.addItem(item)
      case .action(let title, let isEnabled, let isSelected, let identifier, let detail, let handler):
        if pendingSeparator {
          menu.addItem(.separator())
          pendingSeparator = false
        }
        let item = NSMenuItem(
          title: title,
          action: #selector(ActionTarget.invoke(_:)),
          keyEquivalent: ""
        )
        item.target = target
        item.representedObject = target.register(handler)
        item.isEnabled = isEnabled
        item.state = isSelected ? .on : .off
        if let detail, let detailTab {
          item.attributedTitle = titleWithTrailingDetail(title, detail: detail, tab: detailTab, fontSize: fontSize)
        }
        if let identifier {
          item.setAccessibilityIdentifier(identifier)
        }
        menu.addItem(item)
      case .submenu(let title, let subitems):
        if pendingSeparator {
          menu.addItem(.separator())
          pendingSeparator = false
        }
        let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        item.submenu = makeMenu(items: subitems, fontSize: fontSize)
        menu.addItem(item)
      }
    }
  }

  /// One right-aligned tab stop past the widest title, so every item's detail ends at the same edge.
  private static func trailingDetailTab(_ items: [IbudoMenuItem], fontSize: CGFloat) -> NSTextTab? {
    let font = IbudoTheme.uiFont(size: fontSize)
    let detailFont = IbudoTheme.uiFont(size: fontSize - 1)
    var titleWidth: CGFloat = 0
    var detailWidth: CGFloat = 0
    var labelWidth: CGFloat = 0
    for item in items {
      switch item {
      case .action(let title, _, _, _, let detail, _):
        titleWidth = max(titleWidth, (title as NSString).size(withAttributes: [.font: font]).width)
        if let detail {
          detailWidth = max(detailWidth, (detail as NSString).size(withAttributes: [.font: detailFont]).width)
        }
      case .label(let title):
        labelWidth = max(labelWidth, (title as NSString).size(withAttributes: [.font: font]).width)
      case .separator, .submenu: break
      }
    }
    guard detailWidth > 0 else { return nil }
    return NSTextTab(textAlignment: .right, location: ceil(max(titleWidth + 24 + detailWidth, labelWidth)))
  }

  private static func titleWithTrailingDetail(
    _ title: String, detail: String, tab: NSTextTab, fontSize: CGFloat
  ) -> NSAttributedString {
    let paragraph = NSMutableParagraphStyle()
    paragraph.tabStops = [tab]
    paragraph.lineBreakMode = .byClipping
    let text = NSMutableAttributedString(
      string: title, attributes: [.font: IbudoTheme.uiFont(size: fontSize), .paragraphStyle: paragraph])
    text.append(NSAttributedString(string: "\t" + detail, attributes: [
      .font: IbudoTheme.uiFont(size: fontSize - 1), .foregroundColor: NSColor.secondaryLabelColor,
      .paragraphStyle: paragraph,
    ]))
    return text
  }

  @MainActor
  private final class ActionTarget: NSObject {
    private var handlers: [UUID: () -> Void] = [:]

    func register(_ handler: @escaping () -> Void) -> UUID {
      let id = UUID()
      handlers[id] = handler
      return id
    }

    @objc func invoke(_ sender: NSMenuItem) {
      guard let id = sender.representedObject as? UUID else { return }
      handlers[id]?()
    }
  }
}

// MARK: - Menu Trigger Button

public struct IbudoMenuButton<Label: View>: View {
  private let fontSize: CGFloat
  private let makeItems: () -> [IbudoMenuItem]
  private let label: () -> Label
  private let sharedAnchor: IbudoMenuAnchor?
  @State private var ownAnchor = IbudoMenuAnchor()

  /// Pass an `anchor` to open the same menu from elsewhere, such as a keybinding.
  public init(
    anchor: IbudoMenuAnchor? = nil,
    fontSize: CGFloat = 13,
    items: @escaping () -> [IbudoMenuItem],
    @ViewBuilder label: @escaping () -> Label
  ) {
    sharedAnchor = anchor
    self.fontSize = fontSize
    self.makeItems = items
    self.label = label
  }

  public var body: some View {
    let anchor = sharedAnchor ?? ownAnchor
    Button {
      anchor.open(makeItems(), fontSize: fontSize)
    } label: {
      label()
        .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .background(MenuAnchorRepresentable(anchor: anchor))
  }
}

/// Where a menu button's menu opens.
@MainActor
public final class IbudoMenuAnchor {
  fileprivate weak var view: NSView?

  public init() {}

  public func open(_ items: [IbudoMenuItem], fontSize: CGFloat = 13) {
    guard let view, !items.isEmpty else { return }
    let menu = IbudoAppKitMenu.makeMenu(items: items, fontSize: fontSize)
    let origin = NSPoint(x: 0, y: view.isFlipped ? view.bounds.maxY + 2 : -2)
    menu.popUp(positioning: nil, at: origin, in: view)
  }
}

private struct MenuAnchorRepresentable: NSViewRepresentable {
  let anchor: IbudoMenuAnchor

  func makeNSView(context: Context) -> NSView {
    let view = NSView()
    anchor.view = view
    return view
  }

  func updateNSView(_ nsView: NSView, context: Context) {
    anchor.view = nsView
  }
}

// MARK: - Right-Click Context Menu

extension View {
  public func ibudoContextMenu(
    isEnabled: Bool = true,
    fontSize: CGFloat = 13,
    items: @escaping () -> [IbudoMenuItem]
  ) -> some View {
    overlay {
      if isEnabled {
        IbudoContextMenuOverlay(fontSize: fontSize, makeItems: items)
      }
    }
  }
}

private struct IbudoContextMenuOverlay: NSViewRepresentable {
  let fontSize: CGFloat
  let makeItems: () -> [IbudoMenuItem]

  func makeNSView(context: Context) -> ContextMenuHitView {
    let view = ContextMenuHitView()
    view.fontSize = fontSize
    view.makeItems = makeItems
    return view
  }

  func updateNSView(_ nsView: ContextMenuHitView, context: Context) {
    nsView.fontSize = fontSize
    nsView.makeItems = makeItems
  }

  final class ContextMenuHitView: NSView {
    var fontSize: CGFloat = 13
    var makeItems: (() -> [IbudoMenuItem])?

    override func hitTest(_ point: NSPoint) -> NSView? {
      guard !isHidden, alphaValue > 0 else { return nil }
      let local = convert(point, from: superview)
      guard bounds.contains(local), let event = NSApp.currentEvent else { return nil }
      let isContextClick =
        event.type == .rightMouseDown
        || (event.type == .leftMouseDown
          && event.modifierFlags.intersection(.deviceIndependentFlagsMask) == .control)
      guard isContextClick, let items = makeItems?(), !items.isEmpty else { return nil }
      return self
    }

    override func menu(for event: NSEvent) -> NSMenu? {
      guard let items = makeItems?(), !items.isEmpty else { return nil }
      return IbudoAppKitMenu.makeMenu(items: items, fontSize: fontSize)
    }

    override func isAccessibilityElement() -> Bool { false }
    override func accessibilityChildren() -> [Any]? { nil }
  }
}
