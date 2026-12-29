import AppKit
import IbudoAppShell
import IbudoStorage

/// The search field and the categories, on the window's own background.
@MainActor
final class SettingsSidebarController: NSViewController, NSTableViewDataSource,
  NSTableViewDelegate, NSSearchFieldDelegate
{
  let searchField = SettingsSearchField()
  let tableView = SettingsSidebarTableView()
  private let navigation: SettingsNavigationModel
  private var insetConstraints: [(NSLayoutConstraint, CGFloat)] = []
  /// Nil is the line between the settings and what they run on.
  static let rows: [String?] = SettingsNavigationModel.categories.flatMap {
    $0 == SettingsNavigationModel.serversCategory ? [nil, $0] : [$0]
  }
  private static let symbols = [
    ConfigurationSettingCategory.general.rawValue: "gearshape",
    ConfigurationSettingCategory.appearance.rawValue: "paintpalette",
    ConfigurationSettingCategory.terminal.rawValue: "terminal",
    SettingsNavigationModel.programsCategory: "square.grid.2x2",
    ConfigurationSettingCategory.filesAndGit.rawValue: "folder",
    ConfigurationSettingCategory.keybindings.rawValue: "command",
    SettingsNavigationModel.serversCategory: "server.rack",
    SettingsNavigationModel.filesCategory: "stethoscope",
  ]

  init(navigation: SettingsNavigationModel) {
    self.navigation = navigation
    super.init(nibName: nil, bundle: nil)
  }

  required init?(coder: NSCoder) { nil }

  override func loadView() {
    view = NSView()

    searchField.refreshTheme()
    searchField.sendsSearchStringImmediately = true
    searchField.focusRingType = .none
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
    tableView.style = .fullWidth
    tableView.backgroundColor = .clear
    tableView.intercellSpacing = .zero
    tableView.rowSizeStyle = .custom
    tableView.allowsEmptySelection = false
    tableView.allowsMultipleSelection = false
    tableView.dataSource = self
    tableView.delegate = self
    tableView.setAccessibilityLabel("Settings categories")
    scrollView.documentView = tableView
    view.addSubview(scrollView)

    let leading = searchField.leadingAnchor.constraint(equalTo: view.leadingAnchor)
    let trailing = searchField.trailingAnchor.constraint(equalTo: view.trailingAnchor)
    let top = searchField.topAnchor.constraint(
      equalTo: view.topAnchor, constant: SettingsStyle.titleHeight)
    let gap = scrollView.topAnchor.constraint(equalTo: searchField.bottomAnchor)
    insetConstraints = [(leading, 12), (trailing, -12), (gap, 10)]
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
    // Animated, cells made during it keep a frame from the middle of it.
    NSAnimationContext.runAnimationGroup { context in
      context.duration = 0
      tableView.noteHeightOfRows(
        withIndexesChanged: IndexSet(integersIn: 0..<tableView.numberOfRows))
    }
    searchField.refreshTheme()
  }

  func synchronize() {
    guard isViewLoaded else { return }
    if searchField.stringValue != navigation.search { searchField.stringValue = navigation.search }
    if let index = Self.rows.firstIndex(of: navigation.category),
      tableView.selectedRow != index
    {
      tableView.selectRowIndexes(IndexSet(integer: index), byExtendingSelection: false)
    }
  }

  func numberOfRows(in tableView: NSTableView) -> Int { Self.rows.count }

  func tableView(_ tableView: NSTableView, heightOfRow row: Int) -> CGFloat {
    IbudoTheme.scaled(Self.rows[row] == nil ? 19 : 31)
  }

  func tableView(_ tableView: NSTableView, shouldSelectRow row: Int) -> Bool {
    Self.rows[row] != nil
  }

  func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView?
  {
    guard let title = Self.rows[row] else { return nil }
    let identifier = NSUserInterfaceItemIdentifier("settings.category")
    if let cell = tableView.makeView(withIdentifier: identifier, owner: self) as? NSTableCellView {
      configure(cell, title: title, row: row)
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
      image.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 20),
      image.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
      image.widthAnchor.constraint(equalToConstant: IbudoTheme.scaled(20)),
      image.heightAnchor.constraint(equalToConstant: IbudoTheme.scaled(20)),
      label.leadingAnchor.constraint(equalTo: image.trailingAnchor, constant: 9),
      label.trailingAnchor.constraint(equalTo: cell.trailingAnchor, constant: -14),
      label.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
    ])
    configure(cell, title: title, row: row)
    return cell
  }

  func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? {
    let identifier = NSUserInterfaceItemIdentifier("settings.categoryRow")
    if let rowView = tableView.makeView(withIdentifier: identifier, owner: self)
      as? SettingsSidebarRowView
    {
      rowView.isLine = Self.rows[row] == nil
      return rowView
    }
    let rowView = SettingsSidebarRowView()
    rowView.identifier = identifier
    rowView.isLine = Self.rows[row] == nil
    return rowView
  }

  private func configure(_ cell: NSTableCellView, title: String, row: Int) {
    cell.textField?.font = IbudoTheme.uiFont(size: 13)
    // Only the size constraints set up in `viewFor`; AppKit adds its own to the image view.
    for constraint in cell.imageView?.constraints ?? []
    where type(of: constraint) == NSLayoutConstraint.self && constraint.firstItem === cell.imageView
      && [.width, .height].contains(constraint.firstAttribute)
    {
      constraint.constant = IbudoTheme.scaled(20)
    }
    cell.textField?.stringValue = title
    cell.imageView?.symbolConfiguration = NSImage.SymbolConfiguration(
      pointSize: IbudoTheme.scaled(13), weight: .regular)
    cell.imageView?.image = Self.symbols[title].flatMap {
      NSImage(systemSymbolName: $0, accessibilityDescription: title)
    }
    tint(cell, isSelected: row == tableView.selectedRow)
  }

  private func tint(_ cell: NSTableCellView, isSelected: Bool) {
    let color =
      isSelected
      ? NSColor(IbudoTheme.selectedText) : IbudoTheme.nsForeground.withAlphaComponent(0.85)
    cell.textField?.textColor = color
    cell.imageView?.contentTintColor = color
  }

  func tableViewSelectionDidChange(_ notification: Notification) {
    tableView.enumerateAvailableRowViews { rowView, row in
      guard let cell = rowView.view(atColumn: 0) as? NSTableCellView else { return }
      tint(cell, isSelected: row == tableView.selectedRow)
    }
    let row = tableView.selectedRow
    guard Self.rows.indices.contains(row), let title = Self.rows[row],
      title != navigation.category
    else { return }
    navigation.select(title)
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

  override func becomeFirstResponder() -> Bool {
    let became = super.becomeFirstResponder()
    colorCaret()
    return became
  }

  private func colorCaret() {
    (currentEditor() as? NSTextView)?.insertionPointColor = IbudoTheme.nsAccent
  }

  func refreshTheme() {
    colorCaret()
    let font = IbudoTheme.uiFont(size: 12)
    self.font = font
    textColor = IbudoTheme.nsForeground
    placeholderAttributedString = NSAttributedString(
      string: "Search",
      attributes: [
        .font: font, .foregroundColor: IbudoTheme.nsForeground.withAlphaComponent(0.55),
        .baselineOffset: -ScalableSearchFieldCell.baselineDrop(of: font),
      ])
    height.constant = IbudoTheme.scaled(29)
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
  private var baselineDrop: CGFloat = 0

  /// AppKit draws a query and the placeholder with the baseline a 12 pt font has, whatever the font.
  /// This is what the font has grown by. A query being typed is already right.
  static func baselineDrop(of font: NSFont?) -> CGFloat {
    font.map { max(0, $0.ascender * (1 - 12 / $0.pointSize)) } ?? 0
  }

  override func searchTextRect(forBounds rect: NSRect) -> NSRect {
    let text = super.searchTextRect(forBounds: native(rect))
    let leading = searchButtonRect(forBounds: rect).maxX - nativeSearchButton(rect).maxX
    let trailing = nativeCancelButton(rect).minX - cancelButtonRect(forBounds: rect).minX
    let lineHeight = font.map { ceil(NSLayoutManager().defaultLineHeight(for: $0)) } ?? 0
    let height = min(rect.height, max(text.height, lineHeight))
    return NSRect(
      x: text.minX + leading, y: rect.midY - height / 2 + baselineDrop,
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
    let bezel = bezelPath(cellFrame.insetBy(dx: 0.5, dy: 0.5))
    NSColor(SettingsStyle.fieldFill).setFill()
    bezel.fill()
    let isFocused = (controlView as? NSControl)?.currentEditor() != nil
    (isFocused ? IbudoTheme.nsAccent : NSColor(SettingsStyle.line)).setStroke()
    bezel.stroke()
    // The placeholder carries its own, because the field editor draws it too.
    baselineDrop = stringValue.isEmpty ? 0 : Self.baselineDrop(of: font)
    drawInterior(withFrame: cellFrame, in: controlView)
    baselineDrop = 0
  }

  private func bezelPath(_ rect: NSRect) -> NSBezierPath {
    NSBezierPath(roundedRect: rect, xRadius: 8, yRadius: 8)
  }
}

/// Marks the selected row like a selected tab instead of with the macOS selection.
final class SettingsSidebarRowView: NSTableRowView {
  var isLine = false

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

  override func drawBackground(in dirtyRect: NSRect) {
    super.drawBackground(in: dirtyRect)
    if isLine {
      NSColor(SettingsStyle.line).setFill()
      NSRect(
        x: bounds.minX + IbudoTheme.scaled(16), y: bounds.midY.rounded(),
        width: bounds.width - IbudoTheme.scaled(32), height: 1
      ).fill()
    }
    guard isSelected else { return }
    let rect = bounds.insetBy(dx: IbudoTheme.scaled(12), dy: IbudoTheme.scaled(1))
    let radius = IbudoTheme.scaled(8)
    NSColor(SettingsStyle.selectedFill).setFill()
    NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius).fill()
  }
}

/// Cells bake theme colours into their text and icons, so a theme change rebuilds them.
/// `reloadData()` would reset the selection to the first row and navigate away from the open category.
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
