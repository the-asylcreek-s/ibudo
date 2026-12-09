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
    "paintbrush", "terminal", "globe", "keyboard", "externaldrive", "server.rack",
    "doc.text.magnifyingglass",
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

  private func configure(_ cell: NSTableCellView, row: Int) {
    let title = SettingsNavigationModel.categories[row]
    cell.textField?.font = IbudoTheme.uiFont(size: 13)
    for constraint in cell.imageView?.constraints ?? [] {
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

final class SettingsSearchField: NSSearchField, ThemeRefreshing {
  private lazy var minimumHeight = heightAnchor.constraint(greaterThanOrEqualToConstant: 0)

  /// The field keeps its native height at the default size and grows with larger text.
  func refreshTheme() {
    font = IbudoTheme.uiFont(size: 12)
    minimumHeight.constant = IbudoTheme.scaled(28)
    minimumHeight.isActive = IbudoTheme.scaledExtra(28) > 0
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
  }
}
