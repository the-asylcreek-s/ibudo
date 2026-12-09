import IbudoCommands
import IbudoCore
import SwiftUI

struct GitPanelRepositoryPickerModel: Sendable, Equatable {
  let identity: GitBranchPickerIdentity?
  let candidates: [GitRepositoryID]
  let isRetargeting: Bool
  var statuses: [GitRepositoryID: GitPanelRepositoryStatus] = [:]

  var isEnabled: Bool { identity != nil && !candidates.isEmpty && !isRetargeting }

  func title(for repository: GitRepositoryID) -> String {
    repository.root.split(separator: "/").last.map(String.init) ?? repository.root
  }

  func filteredRepositories(query: String) -> [GitRepositoryID] {
    guard !query.isEmpty else { return candidates }
    return candidates.filter { title(for: $0).localizedCaseInsensitiveContains(query) }
  }

  func accepts(_ repository: GitRepositoryID, context: ActionContextSnapshot) -> Bool {
    isEnabled && candidates.contains(repository)
      && identity?.matches(context) == true
      && identity?.repositoryID == context.repo?.repositoryID
  }
}

struct GitPanelRepositoryControl: View {
  let model: GitPanelRepositoryPickerModel
  let title: String
  let currentActionContext: () -> ActionContextSnapshot
  let select: (GitRepositoryID, ActionContextSnapshot) -> Void
  @State private var capturedContext: ActionContextSnapshot?

  var body: some View {
    Button {
      let context = currentActionContext()
      guard let repository = model.identity?.repositoryID,
        model.accepts(repository, context: context) else { return }
      capturedContext = context
    } label: {
      Text(model.identity.map { model.title(for: $0.repositoryID) } ?? title)
        .lineLimit(1)
        .truncationMode(.middle)
        .frame(minWidth: 24, alignment: .leading)
        .contentShape(Rectangle())
    }
    .buttonStyle(GitPanelButtonStyle())
    .font(AppChromeStyle.labelFont(size: 11, weight: .semibold))
    .foregroundStyle(AppChromeStyle.primaryText)
    .disabled(!model.isEnabled)
    .help("Choose repository")
    .accessibilityLabel("Choose Git repository")
    .accessibilityValue(model.identity.map { model.title(for: $0.repositoryID) } ?? title)
    .accessibilityIdentifier("git.repository.choose")
    .popover(isPresented: Binding(
      get: { capturedContext != nil },
      set: { if !$0 { capturedContext = nil } }
    ), arrowEdge: .bottom) {
      if let capturedContext {
        GitPanelRepositoryPicker(
          model: model, context: capturedContext,
          select: { repository in
            guard model.accepts(repository, context: currentActionContext()),
              model.accepts(repository, context: capturedContext) else {
              self.capturedContext = nil
              return
            }
            self.capturedContext = nil
            select(repository, capturedContext)
          },
          close: { self.capturedContext = nil })
      }
    }
    .onChange(of: model.identity) { _, _ in capturedContext = nil }
    .onChange(of: model.isEnabled) { _, enabled in
      if !enabled { capturedContext = nil }
    }
  }
}

struct GitPanelRepositoryPicker: View {
  let model: GitPanelRepositoryPickerModel
  let context: ActionContextSnapshot
  let select: (GitRepositoryID) -> Void
  let close: () -> Void
  @State private var query = ""
  @State private var selectedID: GitRepositoryID?
  @FocusState private var searchFocused: Bool

  private var repositories: [GitRepositoryID] { model.filteredRepositories(query: query) }

  var body: some View {
    VStack(spacing: 0) {
      Text("Repositories")
        .font(AppChromeStyle.titleFont(size: 12))
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(AppChromeStyle.innerPadding)
      ScrollViewReader { proxy in
        ScrollView {
          LazyVStack(spacing: 2) {
            if repositories.isEmpty {
              Text("No matching repositories")
                .font(AppChromeStyle.bodyFont(size: 11))
                .foregroundStyle(AppChromeStyle.secondaryText)
                .padding(8)
            }
            ForEach(repositories, id: \.self) { repository in
              Button { activate(repository) } label: {
                HStack(spacing: 8) {
                  Image(systemName: repository == model.identity?.repositoryID ? "checkmark" : "folder")
                    .frame(width: 14)
                  Text(model.title(for: repository))
                    .lineLimit(1)
                    .truncationMode(.middle)
                  Spacer(minLength: 0)
                  let status = model.statuses[repository] ?? .unknown
                  if let symbol = status.symbol {
                    Image(systemName: symbol)
                      .font(IbudoTheme.iconFont(size: 9, weight: .semibold))
                      .foregroundStyle(status.color)
                      .frame(width: 14)
                      .help(status.title)
                      .accessibilityLabel(status.title)
                  }
                }
                .font(AppChromeStyle.bodyFont(size: 12))
                .foregroundStyle(AppChromeStyle.primaryText)
                .padding(8)
                .background(selectedID == repository ? AppChromeStyle.selectedTabFill : Color.clear)
                .clipShape(RoundedRectangle(cornerRadius: AppChromeStyle.controlCornerRadius))
                .contentShape(Rectangle())
              }
              .buttonStyle(GitPanelButtonStyle())
              .disabled(!model.accepts(repository, context: context))
              .accessibilityLabel(model.title(for: repository))
              .accessibilityValue((model.statuses[repository] ?? .unknown).title)
              .accessibilityAddTraits(repository == model.identity?.repositoryID ? .isSelected : [])
              .id(repository)
            }
          }
          .padding(6)
        }
        .frame(maxHeight: 300)
        .onChange(of: selectedID) { _, selection in
          if let selection { proxy.scrollTo(selection) }
        }
      }
      Divider()
      TextField("Search repositories", text: $query)
        .textFieldStyle(.plain)
        .font(AppChromeStyle.bodyFont(size: 12))
        .focused($searchFocused)
        .padding(AppChromeStyle.innerPadding)
        .accessibilityLabel("Search repositories")
        .onSubmit { if let selectedID { activate(selectedID) } }
        .onKeyPress(.escape) { close(); return .handled }
        .onKeyPress(.upArrow) { moveSelection(by: -1); return .handled }
        .onKeyPress(.downArrow) { moveSelection(by: 1); return .handled }
    }
    .frame(width: 300)
    .onAppear {
      selectedID = model.identity?.repositoryID
      reconcileSelection()
      searchFocused = true
    }
    .onChange(of: query) { _, _ in reconcileSelection() }
    .onChange(of: model.candidates) { _, _ in reconcileSelection() }
  }

  private func activate(_ repository: GitRepositoryID) {
    guard model.accepts(repository, context: context) else { close(); return }
    select(repository)
  }

  private func reconcileSelection() {
    if selectedID.map({ repositories.contains($0) }) != true {
      selectedID = repositories.first
    }
  }

  private func moveSelection(by offset: Int) {
    guard !repositories.isEmpty else { selectedID = nil; return }
    let index = selectedID.flatMap { repositories.firstIndex(of: $0) } ?? 0
    selectedID = repositories[min(max(index + offset, 0), repositories.count - 1)]
  }
}
