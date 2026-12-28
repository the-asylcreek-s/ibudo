import AppKit
import IbudoAppShell

/// AppKit owns the sidebar material, native search field, and source-list selection.
@MainActor
final class SettingsSidebarController: NSViewController, NSTableViewDataSource,
  NSTableViewDelegate, NSSearchFieldDelegate
{
  let searchField = SettingsSearchField()
  let tableView = SettingsSidebarTableView()
  private let navigation: SettingsNavigationModel
  private var insetConstraints: [(NSLayoutConstraint, CGFloat)] = []
  private let symbols = [
    "paintbrush", "terminal", "play.square", "globe", "folder", "bell", "keyboard",
    "externaldrive", "server.rack", "doc.text.magnifyingglass",
  ]

  init(navigation: SettingsNavigationModel) {
    self.navigation = navigation
    super.init(nibName: nil, bundle: nil)
  }

  required init?(coder: NSCoder) { nil }

  override func loadView() {
    let background = NSVisualEffectView()
    background.material = .sidebar
    background.blendingMode = .behindWindow
    background.state = .followsWindowActiveState
    view = background

    searchField.placeholderString = "Search Settings"
    searchField.refreshTheme()
    searchField.sendsSearchStringImmediately = true
    searchField.delegate = self
    searchField.setAccessibilityIdentifier("settings.search")
    searchField.translatesAutoresizingMaskIntoConstraints = false
    view.addSubview(searchField)

    let scrollView = NSScrollView()
    scrollView.drawsBackground = false
    scrollView.hasVerticalScroller = true
    scrollView.autohidesScrollers = true
    scrollView.translatesAutoresizingMaskIntoConstraints = false
    tableView.addTableColumn(NSTableColumn(identifier: NSUserInterfaceItemIdentifier("category")))
    tableView.headerView = nil
    tableView.style = .sourceList
    tableView.rowSizeStyle = .custom
    tableView.rowHeight = IbudoTheme.scaled(28)
    tableView.allowsEmptySelection = false
    tableView.allowsMultipleSelection = false
    tableView.dataSource = self
    tableView.delegate = self
    tableView.setAccessibilityLabel("Settings categories")
    scrollView.documentView = tableView
    view.addSubview(scrollView)

    let leading = searchField.leadingAnchor.constraint(equalTo: view.leadingAnchor)
    let trailing = searchField.trailingAnchor.constraint(equalTo: view.trailingAnchor)
    let top = searchField.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor)
    let gap = scrollView.topAnchor.constraint(equalTo: searchField.bottomAnchor)
    insetConstraints = [(leading, 12), (trailing, -12), (top, 8), (gap, 10)]
    tableView.onRefresh = { [weak self] in self?.applyMetrics() }
    applyMetrics()
    NSLayoutConstraint.activate([
      leading, trailing, top, gap,
      scrollView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
      scrollView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
      scrollView.bottomAnchor.constraint(equalTo: view.bottomAnchor),
    ])
    synchronize()
  }

  /// Margins, row height and icon size follow the interface font size.
  private func applyMetrics() {
    for (constraint, base) in insetConstraints { constraint.constant = IbudoTheme.scaled(base) }
    tableView.rowHeight = IbudoTheme.scaled(28)
    searchField.refreshTheme()
  }

  func synchronize() {
    guard isViewLoaded else { return }
    if searchField.stringValue != navigation.search { searchField.stringValue = navigation.search }
    if let index = SettingsNavigationModel.categories.firstIndex(of: navigation.category),
      tableView.selectedRow != index
    {
      tableView.selectRowIndexes(IndexSet(integer: index), byExtendingSelection: false)
    }
  }

  func numberOfRows(in tableView: NSTableView) -> Int { SettingsNavigationModel.categories.count }

  func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView?
  {
    let identifier = NSUserInterfaceItemIdentifier("settings.category")
    if let cell = tableView.makeView(withIdentifier: identifier, owner: self) as? NSTableCellView {
      configure(cell, row: row)
      return cell
    }
    let cell = NSTableCellView()
    cell.identifier = identifier
    let image = NSImageView()
    let label = NSTextField(labelWithString: "")
    label.font = IbudoTheme.uiFont(size: 13)
    image.translatesAutoresizingMaskIntoConstraints = false
    label.translatesAutoresizingMaskIntoConstraints = false
    cell.addSubview(image)
    cell.addSubview(label)
    cell.imageView = image
    cell.textField = label
    NSLayoutConstraint.activate([
      image.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 4),
      image.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
      image.widthAnchor.constraint(equalToConstant: IbudoTheme.scaled(20)),
      image.heightAnchor.constraint(equalToConstant: IbudoTheme.scaled(20)),
      label.leadingAnchor.constraint(equalTo: image.trailingAnchor, constant: 8),
      label.trailingAnchor.constraint(equalTo: cell.trailingAnchor, constant: -4),
      label.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
    ])
    configure(cell, row: row)
    return cell
  }

  func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? {
    let identifier = NSUserInterfaceItemIdentifier("settings.categoryRow")
    if let rowView = tableView.makeView(withIdentifier: identifier, owner: self)
      as? SettingsSidebarRowView
    {
      return rowView
    }
    let rowView = SettingsSidebarRowView()
    rowView.identifier = identifier
    return rowView
  }

  private func configure(_ cell: NSTableCellView, row: Int) {
    let title = SettingsNavigationModel.categories[row]
    cell.textField?.font = IbudoTheme.uiFont(size: 13)
    // Only the size constraints set up in `viewFor`; AppKit adds its own to the image view.
    for constraint in cell.imageView?.constraints ?? []
    where type(of: constraint) == NSLayoutConstraint.self && constraint.firstItem === cell.imageView
      && [.width, .height].contains(constraint.firstAttribute)
    {
      constraint.constant = IbudoTheme.scaled(20)
    }
    cell.textField?.stringValue = title
    cell.imageView?.image = NSImage(systemSymbolName: symbols[row], accessibilityDescription: title)
    cell.imageView?.contentTintColor = IbudoTheme.nsAccent
  }

  func tableViewSelectionDidChange(_ notification: Notification) {
    let row = tableView.selectedRow
    guard SettingsNavigationModel.categories.indices.contains(row),
      SettingsNavigationModel.categories[row] != navigation.category
    else { return }
    navigation.select(SettingsNavigationModel.categories[row])
  }

  func controlTextDidChange(_ notification: Notification) {
    navigation.search = searchField.stringValue
  }
}

/// The native search bezel is drawn at a fixed height whatever the frame, so the cell draws its own
/// to grow with the interface size. The field stays bezeled: unbezeled, AppKit puts the field editor
/// over the whole frame instead of the text rect.
final class SettingsSearchField: NSSearchField, ThemeRefreshing {
  override class var cellClass: AnyClass? {
    get { ScalableSearchFieldCell.self }
    set {}
  }

  private lazy var height = heightAnchor.constraint(equalToConstant: 0)

  func refreshTheme() {
    font = IbudoTheme.uiFont(size: 12)
    height.constant = IbudoTheme.scaled(24)
    height.isActive = true
    // The native icons keep their size; symbols at the scaled size grow with the text.
    let icon = NSImage.SymbolConfiguration(pointSize: IbudoTheme.scaled(13), weight: .regular)
    let cell = cell as? NSSearchFieldCell
    // Unscrollable, the editor stops at the native text width and cuts off a long query.
    cell?.isScrollable = true
    cell?.searchButtonCell?.image = NSImage(
      systemSymbolName: "magnifyingglass", accessibilityDescription: "Search"
    )?.withSymbolConfiguration(icon)
    cell?.cancelButtonCell?.image = NSImage(
      systemSymbolName: "xmark.circle.fill", accessibilityDescription: "Clear"
    )?.withSymbolConfiguration(icon)
    needsLayout = true
    needsDisplay = true
  }
}

/// Draws a rounded bezel at any height and centres the icon, text and clear button in it. AppKit
/// lays the buttons out natively in a control-height band; they then grow with the font from their
/// size at 12 pt, and the text rect grows with the line height.
final class ScalableSearchFieldCell: NSSearchFieldCell {
  /// AppKit shifts the button and text when given a band shorter than the regular control height.
  private static let nativeHeight: CGFloat = 22

  override func searchTextRect(forBounds rect: NSRect) -> NSRect {
    let text = super.searchTextRect(forBounds: native(rect))
    let leading = searchButtonRect(forBounds: rect).maxX - nativeSearchButton(rect).maxX
    let trailing = nativeCancelButton(rect).minX - cancelButtonRect(forBounds: rect).minX
    let lineHeight = font.map { ceil(NSLayoutManager().defaultLineHeight(for: $0)) } ?? 0
    let height = min(rect.height, max(text.height, lineHeight))
    return NSRect(
      x: text.minX + leading, y: rect.midY - height / 2,
      width: text.width - leading - trailing, height: height)
  }

  override func searchButtonRect(forBounds rect: NSRect) -> NSRect {
    let native = nativeSearchButton(rect)
    let size = scaled(native.size)
    return NSRect(
      x: native.minX, y: rect.midY - size.height / 2, width: size.width, height: size.height)
  }

  override func cancelButtonRect(forBounds rect: NSRect) -> NSRect {
    let native = nativeCancelButton(rect)
    let size = scaled(native.size)
    return NSRect(
      x: native.maxX - size.width, y: rect.midY - size.height / 2,
      width: size.width, height: size.height)
  }

  private func native(_ rect: NSRect) -> NSRect {
    let height = min(rect.height, Self.nativeHeight)
    return NSRect(x: rect.minX, y: rect.midY - height / 2, width: rect.width, height: height)
  }

  private func nativeSearchButton(_ rect: NSRect) -> NSRect {
    super.searchButtonRect(forBounds: native(rect))
  }

  private func nativeCancelButton(_ rect: NSRect) -> NSRect {
    super.cancelButtonRect(forBounds: native(rect))
  }

  private func scaled(_ size: NSSize) -> NSSize {
    let scale = max(1, (font?.pointSize ?? 12) / 12)
    return NSSize(width: (size.width * scale).rounded(), height: (size.height * scale).rounded())
  }

  override func draw(withFrame cellFrame: NSRect, in controlView: NSView) {
    let bezel = capsule(cellFrame.insetBy(dx: 0.5, dy: 0.5))
    NSColor.quaternaryLabelColor.setFill()
    bezel.fill()
    NSColor.separatorColor.setStroke()
    bezel.stroke()
    drawInterior(withFrame: cellFrame, in: controlView)
  }

  override func drawFocusRingMask(withFrame cellFrame: NSRect, in controlView: NSView) {
    capsule(cellFrame).fill()
  }

  private func capsule(_ rect: NSRect) -> NSBezierPath {
    NSBezierPath(roundedRect: rect, xRadius: rect.height / 2, yRadius: rect.height / 2)
  }
}

/// Draws the source-list selection pill in the theme accent. It is never emphasized, so the label
/// keeps its normal text colour instead of the white AppKit uses on the macOS accent. A source-list
/// row draws its own neutral selection and never calls `drawSelection`, so the row opts out of
/// selection drawing, hides the system selection view and paints the pill as its background.
final class SettingsSidebarRowView: NSTableRowView {
  override var isEmphasized: Bool {
    get { false }
    set {}
  }

  override var selectionHighlightStyle: NSTableView.SelectionHighlightStyle {
    get { .none }
    set {}
  }

  override var isSelected: Bool {
    didSet { needsDisplay = true }
  }

  /// Whatever the highlight style, AppKit adds a `.selection` material view to a selected
  /// source-list row. It would draw a second, system-grey pill behind ours.
  override func didAddSubview(_ subview: NSView) {
    super.didAddSubview(subview)
    if subview is NSVisualEffectView { subview.isHidden = true }
  }

  override func drawBackground(in dirtyRect: NSRect) {
    super.drawBackground(in: dirtyRect)
    guard isSelected else { return }
    let rect = bounds.insetBy(dx: IbudoTheme.scaled(10), dy: IbudoTheme.scaled(1))
    let radius = IbudoTheme.scaled(6)
    IbudoTheme.nsAccent.withAlphaComponent(0.25).setFill()
    NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius).fill()
  }
}

/// Cells bake the accent into their icons, so a theme change rebuilds them. `reloadData()` would
/// reset the selection to the first row and navigate away from the open category.
final class SettingsSidebarTableView: NSTableView, ThemeRefreshing {
  var onRefresh: (() -> Void)?

  func refreshTheme() {
    onRefresh?()
    reloadData(
      forRowIndexes: IndexSet(integersIn: 0..<numberOfRows),
      columnIndexes: IndexSet(integersIn: 0..<numberOfColumns))
    // The selection pill reads the accent when drawn; reloading cells does not redraw row views.
    for row in 0..<numberOfRows { rowView(atRow: row, makeIfNecessary: false)?.needsDisplay = true }
  }
}
