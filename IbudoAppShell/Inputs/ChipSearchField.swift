import SwiftUI

enum ChipSearchFieldTiming {
  @MainActor static var debounceForTesting: Duration?
}

@MainActor
public struct ChipSearchField<Item: Identifiable & Hashable & Sendable>: View
where Item.ID: Sendable {
  @Binding private var selection: [Item]
  @Binding private var isFocused: Bool
  @State private var query = ""
  @State private var suggestions: [Item] = []
  @State private var selectedSuggestionID: Item.ID?
  @State private var searchTask: Task<Void, Never>?
  @State private var isSearching = false
  @State private var searchFailed = false
  @State private var isEditing = false
  @State private var isSuggestionPopoverPresented = false

  private let prompt: String
  private let accessibilityLabel: String
  private let accessibilityIdentifier: String?
  private let displayName: (Item) -> String
  private let search: @MainActor (String) async throws -> [Item]
  private let onSelectionChange: @MainActor ([Item]) -> Void
  private let onMoveFocus: @MainActor (Bool) -> Void

  public init(
    selection: Binding<[Item]>,
    isFocused: Binding<Bool>,
    prompt: String,
    accessibilityLabel: String? = nil,
    accessibilityIdentifier: String? = nil,
    displayName: @escaping (Item) -> String,
    search: @escaping @MainActor (String) async throws -> [Item],
    onSelectionChange: @escaping @MainActor ([Item]) -> Void = { _ in },
    onMoveFocus: @escaping @MainActor (Bool) -> Void = { _ in }
  ) {
    _selection = selection
    _isFocused = isFocused
    self.prompt = prompt
    self.accessibilityLabel = accessibilityLabel ?? prompt
    self.accessibilityIdentifier = accessibilityIdentifier
    self.displayName = displayName
    self.search = search
    self.onSelectionChange = onSelectionChange
    self.onMoveFocus = onMoveFocus
  }

  public var body: some View {
    VStack(alignment: .leading, spacing: 6) {
      GeometryReader { geometry in
        ChipSearchNativeField(
          query: $query,
          isFocused: $isFocused,
          prompt: prompt,
          accessibilityLabel: accessibilityLabel,
          onSubmit: selectActiveSuggestion,
          onEditingChange: editingChanged,
          onMoveFocus: onMoveFocus,
          accessibilityIdentifier: accessibilityIdentifier,
          onMoveSuggestion: moveSuggestion
        )
        .popover(isPresented: $isSuggestionPopoverPresented, arrowEdge: .bottom) {
          suggestionList
            .frame(
              width: geometry.size.width,
              height: suggestionViewportHeight,
              alignment: .topLeading)
        }
      }
      .frame(height: 24)

      if !selection.isEmpty {
        ChipFlowLayout(horizontalSpacing: 5, verticalSpacing: 5) {
          ForEach(selection) { item in
            chip(item)
          }
        }
        .accessibilityElement(children: .contain)
      }
    }
    .onChange(of: query) { _, newQuery in
      scheduleSearch(newQuery)
    }
    .onDisappear {
      searchTask?.cancel()
    }
  }

  private func chip(_ item: Item) -> some View {
    RemovableChip(title: displayName(item)) {
      selection.removeAll { $0.id == item.id }
      isFocused = true
      onSelectionChange(selection)
    }
  }

  @ViewBuilder
  private var suggestionList: some View {
    Group {
      if isSearching, suggestions.isEmpty {
        ProgressView()
          .controlSize(.small)
          .frame(maxWidth: .infinity, alignment: .leading)
          .padding(.horizontal, 8)
          .padding(.vertical, 5)
      } else if !suggestions.isEmpty {
        ScrollViewReader { proxy in
          ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
              ForEach(suggestions) { item in
                Button {
                  select(item)
                } label: {
                  Text(displayName(item))
                    .font(AppChromeStyle.bodyFont(size: 11))
                    .lineLimit(1)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
                    .padding(.horizontal, 8)
                    .padding(.vertical, 5)
                }
                .buttonStyle(.plain)
                .background(
                  selectedSuggestionID == item.id ? AppChromeStyle.selectedFill : Color.clear
                )
                .accessibilityAddTraits(selectedSuggestionID == item.id ? .isSelected : [])
                .id(item.id)
              }
            }
            .padding(.vertical, 3)
          }
          .onChange(of: selectedSuggestionID) { _, id in
            if let id { proxy.scrollTo(id) }
          }
        }
      } else if searchFailed {
        Text("Couldn’t load options.")
          .font(AppChromeStyle.bodyFont(size: 10))
          .foregroundStyle(AppChromeStyle.secondaryText)
          .frame(maxWidth: .infinity, alignment: .leading)
          .padding(.horizontal, 8)
          .padding(.vertical, 5)
      }
    }
  }

  private var presentsSuggestions: Bool {
    isSearching || !suggestions.isEmpty || searchFailed
  }

  private var suggestionViewportHeight: CGFloat {
    let visibleRowCount: CGFloat = 5
    let rowHeight: CGFloat = 25
    let verticalPadding: CGFloat = 6
    return visibleRowCount * rowHeight + verticalPadding
  }

  private func editingChanged(_ editing: Bool) {
    guard isEditing != editing else { return }
    isEditing = editing
    if editing {
      scheduleSearch(query, delay: false)
      isSuggestionPopoverPresented = presentsSuggestions
    } else {
      searchTask?.cancel()
      suggestions = []
      selectedSuggestionID = nil
      isSearching = false
      searchFailed = false
      isSuggestionPopoverPresented = false
    }
  }

  private func scheduleSearch(_ newQuery: String, delay: Bool = true) {
    searchTask?.cancel()
    suggestions = []
    selectedSuggestionID = nil
    searchFailed = false
    let query = newQuery.trimmingCharacters(in: .whitespacesAndNewlines)
    isSearching = true
    if isEditing {
      isSuggestionPopoverPresented = true
    }
    let selectedIDs = Set(selection.map(\.id))

    searchTask = Task { @MainActor in
      if delay {
        try? await Task.sleep(for: ChipSearchFieldTiming.debounceForTesting ?? .milliseconds(250))
      }
      guard !Task.isCancelled else { return }
      do {
        var seen = selectedIDs
        let results = try await search(query).filter { seen.insert($0.id).inserted }
        guard !Task.isCancelled, self.query.trimmingCharacters(in: .whitespacesAndNewlines) == query
        else { return }
        suggestions = results
        selectedSuggestionID = results.first?.id
        isSearching = false
        if !presentsSuggestions {
          isSuggestionPopoverPresented = false
        }
      } catch is CancellationError {
      } catch {
        guard !Task.isCancelled else { return }
        suggestions = []
        selectedSuggestionID = nil
        isSearching = false
        searchFailed = true
      }
    }
  }

  private func moveSuggestion(_ backward: Bool) {
    guard !suggestions.isEmpty else { return }
    let index = suggestions.firstIndex { $0.id == selectedSuggestionID } ?? 0
    let next = min(max(index + (backward ? -1 : 1), 0), suggestions.count - 1)
    selectedSuggestionID = suggestions[next].id
  }

  private func selectActiveSuggestion() {
    guard let item = suggestions.first(where: { $0.id == selectedSuggestionID }) else { return }
    select(item)
  }

  private func select(_ item: Item) {
    guard !selection.contains(where: { $0.id == item.id }) else { return }
    searchTask?.cancel()
    selection.append(item)
    query = ""
    suggestions = []
    selectedSuggestionID = nil
    isSearching = false
    searchFailed = false
    isSuggestionPopoverPresented = false
    isFocused = true
    onSelectionChange(selection)
  }
}

/// A capsule with a name; the whole chip removes it.
public struct RemovableChip: View {
  private let title: String
  private let remove: () -> Void

  public init(title: String, remove: @escaping () -> Void) {
    self.title = title
    self.remove = remove
  }

  public var body: some View {
    Button(action: remove) {
      HStack(spacing: 5) {
        Text(title)
          .lineLimit(1)
        Image(systemName: "xmark")
          .font(IbudoTheme.iconFont(size: 8, weight: .bold))
      }
      .font(AppChromeStyle.bodyFont(size: 10))
      .padding(.leading, 8)
      .padding(.trailing, 6)
      .padding(.vertical, 4)
      .background(AppChromeStyle.chipFill, in: Capsule())
      .contentShape(Capsule())
    }
    .buttonStyle(.plain)
    .accessibilityLabel("Remove \(title)")
  }
}

public struct ChipFlowLayout: Layout {
  let horizontalSpacing: CGFloat
  let verticalSpacing: CGFloat

  public init(horizontalSpacing: CGFloat = 5, verticalSpacing: CGFloat = 5) {
    self.horizontalSpacing = horizontalSpacing
    self.verticalSpacing = verticalSpacing
  }

  public func sizeThatFits(
    proposal: ProposedViewSize,
    subviews: Subviews,
    cache: inout ()
  ) -> CGSize {
    let availableWidth = proposal.width.flatMap { $0.isFinite ? $0 : nil }
    let sizes = sizes(of: subviews, availableWidth: availableWidth)
    let result = arrangement(for: sizes, availableWidth: availableWidth)
    return CGSize(width: availableWidth ?? result.width, height: result.height)
  }

  public func placeSubviews(
    in bounds: CGRect,
    proposal: ProposedViewSize,
    subviews: Subviews,
    cache: inout ()
  ) {
    let sizes = sizes(of: subviews, availableWidth: bounds.width)
    let result = arrangement(for: sizes, availableWidth: bounds.width)
    for (index, point) in result.origins.enumerated() {
      subviews[index].place(
        at: CGPoint(x: bounds.minX + point.x, y: bounds.minY + point.y),
        anchor: .topLeading,
        proposal: ProposedViewSize(sizes[index]))
    }
  }

  /// A chip wider than the row gets the row's width, so its title truncates and its x stays in view.
  private func sizes(of subviews: Subviews, availableWidth: CGFloat?) -> [CGSize] {
    subviews.map {
      let size = $0.sizeThatFits(.unspecified)
      return CGSize(width: min(size.width, availableWidth ?? size.width), height: size.height)
    }
  }

  private func arrangement(
    for sizes: [CGSize],
    availableWidth: CGFloat?
  ) -> (origins: [CGPoint], width: CGFloat, height: CGFloat) {
    let maximumWidth = availableWidth ?? .greatestFiniteMagnitude
    var origins: [CGPoint] = []
    var cursor = CGPoint.zero
    var rowHeight: CGFloat = 0
    var contentWidth: CGFloat = 0

    for size in sizes {
      if cursor.x > 0, cursor.x + size.width > maximumWidth {
        cursor.x = 0
        cursor.y += rowHeight + verticalSpacing
        rowHeight = 0
      }
      origins.append(cursor)
      contentWidth = max(contentWidth, cursor.x + size.width)
      cursor.x += size.width + horizontalSpacing
      rowHeight = max(rowHeight, size.height)
    }

    return (origins, contentWidth, sizes.isEmpty ? 0 : cursor.y + rowHeight)
  }
}
