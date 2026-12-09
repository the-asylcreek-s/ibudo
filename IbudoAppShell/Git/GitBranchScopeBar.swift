import IbudoCore
import SwiftUI

/// What the Branch scope's second row shows and changes. Built by the pane or the sidebar from
/// their own reads; the bar itself holds no state beyond its open popover.
@MainActor
public struct GitBranchScopeControl {
  public var refs: GitBranchScopeRefs
  /// The last read's resolution; nil while the first read runs.
  public var resolution: GitBranchDiffResolution?
  /// Total +/− of the loaded diff.
  public var stats: DiffStats?
  /// Read when a picker opens; nil when the branches could not be read.
  public var refList: @MainActor () async -> GitBranchScopeRefList?
  public var select: @MainActor (GitBranchScopeRefs) -> Void
  /// Diffs the two committed snapshots without a merge base (not persisted).
  public var compareDirectly: @MainActor () -> Void
  /// The current diff compares snapshots directly.
  public var isDirect = false

  public init(
    refs: GitBranchScopeRefs, resolution: GitBranchDiffResolution?, stats: DiffStats?,
    refList: @escaping @MainActor () async -> GitBranchScopeRefList?,
    select: @escaping @MainActor (GitBranchScopeRefs) -> Void,
    compareDirectly: @escaping @MainActor () -> Void
  ) {
    self.refs = refs
    self.resolution = resolution
    self.stats = stats
    self.refList = refList
    self.select = select
    self.compareDirectly = compareDirectly
  }

  static func totalStats(of files: [DiffFile]) -> DiffStats {
    files.reduce(DiffStats(additions: 0, deletions: 0)) {
      DiffStats(additions: $0.additions + $1.stats.additions, deletions: $0.deletions + $1.stats.deletions)
    }
  }
}

/// `[base ▾] → [against ▾]` with the diff's total `+N −M` on the right.
struct GitBranchScopeBar: View {
  let control: GitBranchScopeControl
  let isEnabled: Bool

  var body: some View {
    let refs = control.refs
    let current = control.resolution?.currentBranch.map(GitBranchScopeRefs.displayName)
    HStack(spacing: 6) {
      GitBranchRefButton(
        title: refs.baseTitle(currentBranch: control.resolution?.currentBranch),
        accessibilityLabel: "Base", side: .base, selected: refs.base, defaultDetail: current ?? "HEAD",
        refList: control.refList
      ) { control.select(GitBranchScopeRefs(base: $0, against: refs.against)) }
      Image(systemName: "arrow.right").font(IbudoTheme.iconFont(size: 9)).foregroundStyle(AppChromeStyle.secondaryText)
      GitBranchRefButton(
        title: refs.againstTitle(resolvedAutomatic: control.resolution?.against),
        accessibilityLabel: "Compare against", side: .against, selected: refs.against,
        defaultDetail: refs.against == nil ? control.resolution?.against : nil, refList: control.refList
      ) { control.select(GitBranchScopeRefs(base: refs.base, against: $0)) }
      if control.isDirect {
        Text("Snapshots").font(AppChromeStyle.bodyFont(size: 10)).foregroundStyle(AppChromeStyle.secondaryText)
          .help(GitBranchScopeEmptyState.directHelp)
      }
      Spacer(minLength: 0)
      if let stats = control.stats {
        Text("+\(stats.additions)").foregroundStyle(Color(hex: IbudoTheme.paletteHex(at: 14)))
        Text("−\(stats.deletions)").foregroundStyle(Color(hex: IbudoTheme.paletteHex(at: 9)))
      }
    }
    .font(AppChromeStyle.bodyFont(size: 11)).monospacedDigit()
    .disabled(!isEnabled)
    .padding(.horizontal, 10).padding(.bottom, 6)
    .accessibilityElement(children: .contain)
    .accessibilityIdentifier("diff.branch.refs")
  }
}

private struct GitBranchRefButton: View {
  let title: String
  let accessibilityLabel: String
  let side: GitBranchRefPicker.Side
  let selected: String?
  let defaultDetail: String?
  let refList: @MainActor () async -> GitBranchScopeRefList?
  let choose: (String?) -> Void
  @State private var isPresented = false

  var body: some View {
    Button { isPresented = true } label: {
      HStack(spacing: 4) {
        Text(title).lineLimit(1).truncationMode(.middle)
        Image(systemName: "chevron.down").font(IbudoTheme.iconFont(size: 8, weight: .medium))
          .foregroundStyle(AppChromeStyle.secondaryText)
      }
      .padding(.horizontal, 8).frame(height: IbudoTheme.scaled(22))
      .background(AppChromeStyle.selectedTabFill,
        in: RoundedRectangle(cornerRadius: AppChromeStyle.controlCornerRadius))
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain).modifier(GitPanelActionCursor())
    .accessibilityLabel("\(accessibilityLabel): \(title)")
    .popover(isPresented: $isPresented, arrowEdge: .bottom) {
      GitBranchRefPicker(side: side, selected: selected, defaultDetail: defaultDetail, load: refList) {
        isPresented = false
        choose($0)
      }
    }
  }
}

/// Searchable list of branch names. The first row is the side's default (Automatic for against,
/// the current checkout for base). A name on both sides has a switch to use the remote ref; a name
/// that exists only on a remote is marked ✓.
struct GitBranchRefPicker: View {
  enum Side { case base, against }

  let side: Side
  /// Nil selects the default row.
  let selected: String?
  let defaultDetail: String?
  let load: @MainActor () async -> GitBranchScopeRefList?
  let choose: (String?) -> Void
  @State private var list: GitBranchScopeRefList?
  @State private var isLoading = true
  @State private var query = ""
  @State private var usesRemote: [String: Bool] = [:]
  @FocusState private var searchFocused: Bool

  var body: some View {
    VStack(spacing: 0) {
      HStack {
        Text("Branch")
        Spacer()
        Text("Remote")
      }
      .font(AppChromeStyle.bodyFont(size: 10)).foregroundStyle(AppChromeStyle.secondaryText)
      .padding(.horizontal, 12).padding(.top, 10).padding(.bottom, 4)
      ScrollView {
        LazyVStack(alignment: .leading, spacing: 0) {
          if query.isEmpty { defaultRow }
          if let list {
            let rows = list.filtered(by: query)
            if rows.isEmpty { note(query.isEmpty ? "No branches" : "No matching branches") }
            ForEach(rows) { row($0) }
          } else {
            note(isLoading ? "Loading branches…" : "Branches unavailable")
          }
        }
        .padding(.horizontal, 6).padding(.bottom, 6)
      }
      .frame(height: 280)
      // Search sits under the list, as in the branch picker beside Fetch.
      Divider()
      TextField("Search refs", text: $query)
        .textFieldStyle(.plain)
        .font(AppChromeStyle.bodyFont(size: 12))
        .focused($searchFocused)
        .padding(AppChromeStyle.innerPadding)
        .accessibilityLabel("Search refs")
        .accessibilityIdentifier("diff.branch.search")
    }
    .font(AppChromeStyle.bodyFont(size: 11))
    .frame(width: 300)
    .onAppear { searchFocused = true }
    .task {
      list = await load()
      isLoading = false
    }
  }

  private var defaultRow: some View {
    rowButton(isSelected: selected == nil, action: { choose(nil) }) {
      VStack(alignment: .leading, spacing: 1) {
        Text(side == .against ? "Automatic" : "Current checkout")
        if let defaultDetail {
          Text(defaultDetail).font(AppChromeStyle.bodyFont(size: 10))
            .foregroundStyle(AppChromeStyle.secondaryText)
        }
      }
      Spacer()
    }
  }

  private func row(_ row: GitBranchScopeRefRow) -> some View {
    let remote = usesRemote[row.name] ?? (row.localRef == nil || selected == row.remoteRef)
    let ref = remote ? row.remoteRef : row.localRef
    return rowButton(isSelected: row.contains(selected), action: { choose(ref) }) {
      Text(row.name).lineLimit(1).truncationMode(.middle)
      Spacer()
      if row.isRemoteOnly {
        Image(systemName: "checkmark").foregroundStyle(AppChromeStyle.secondaryText)
          .help("Only on the remote")
      }
    } accessory: {
      if row.hasBoth {
        Toggle("", isOn: Binding(
          get: { remote },
          set: { value in
            usesRemote[row.name] = value
            // Flipping the selected row's switch picks the other ref.
            if row.contains(selected) { choose(value ? row.remoteRef : row.localRef) }
          }))
          .labelsHidden().toggleStyle(.switch).controlSize(.mini)
          .help("Use \(GitBranchScopeRefs.displayName(row.remoteRef ?? "")) instead of \(row.name)")
      }
    }
  }

  private func rowButton<RowContent: View>(
    isSelected: Bool, action: @escaping () -> Void, @ViewBuilder label: () -> RowContent
  ) -> some View {
    rowButton(isSelected: isSelected, action: action, label: label, accessory: { EmptyView() })
  }

  /// The accessory sits beside the row's button, not inside its label, so it stays its own control.
  private func rowButton<RowContent: View, Accessory: View>(
    isSelected: Bool, action: @escaping () -> Void, @ViewBuilder label: () -> RowContent,
    @ViewBuilder accessory: () -> Accessory
  ) -> some View {
    HStack(spacing: 6) {
      Button(action: action) {
        HStack(spacing: 6) { label() }
          .frame(maxWidth: .infinity, alignment: .leading)
          .contentShape(Rectangle())
      }
      .buttonStyle(.plain)
      accessory()
    }
    .padding(.horizontal, 6).padding(.vertical, 4)
    .background(isSelected ? IbudoTheme.accent.opacity(0.15) : Color.clear,
      in: RoundedRectangle(cornerRadius: 4))
  }

  private func note(_ text: String) -> some View {
    Text(text).foregroundStyle(AppChromeStyle.secondaryText).padding(6)
  }
}

/// Shown instead of the file list when a branch diff has nothing to compare.
struct GitBranchScopeEmptyState: View {
  let resolution: GitBranchDiffResolution
  let compareDirectly: () -> Void

  static let directHelp =
    "Diffs the two branches' latest commits without a merge base. Uncommitted work isn't included."

  var body: some View {
    VStack(spacing: 8) {
      switch resolution.outcome {
      case .noCommonHistory:
        Text("No common history").font(AppChromeStyle.bodyFont(size: 12))
        Text("These refs share no commits, so there is no merge base.")
          .foregroundStyle(AppChromeStyle.secondaryText)
        Button("Compare snapshots directly", action: compareDirectly)
          .help(Self.directHelp).accessibilityIdentifier("diff.branch.compare_directly")
        Text("Uncommitted work isn't included.").font(AppChromeStyle.bodyFont(size: 10))
          .foregroundStyle(AppChromeStyle.secondaryText)
      case .noAgainstRef:
        Text("No branch to compare against").font(AppChromeStyle.bodyFont(size: 12))
        Text("No default branch was found. Choose one in the picker above.")
          .foregroundStyle(AppChromeStyle.secondaryText)
      case .compared:
        EmptyView()
      }
    }
    .font(AppChromeStyle.bodyFont(size: 11)).multilineTextAlignment(.center)
    .frame(maxWidth: .infinity).padding(24)
  }
}
