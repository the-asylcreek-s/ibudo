import AppKit
import IbudoCore
import SwiftUI

public struct UploadPickerView: View {
  @Bindable private var model: UploadPickerModel
  @State private var showSelection = false
  public init(model: UploadPickerModel) { self.model = model }

  public var body: some View {
    VStack(alignment: .leading, spacing: 12) {
      HStack {
        Text("Copy Files").font(IbudoTheme.swiftUIFont(size: 18, weight: .semibold))
        Spacer()
        Text(model.direction).foregroundStyle(IbudoTheme.secondaryText)
      }
      HStack(alignment: .top, spacing: 0) {
        sourcePane.frame(maxWidth: .infinity)
        Divider().padding(.horizontal, 12)
        destinationPane.frame(maxWidth: .infinity)
      }.frame(maxHeight: .infinity)
      Divider()
      if model.running {
        Group {
          HStack {
            ProgressView().controlSize(.small)
            Text(
              model.cancelling
                ? "Cancelling…"
                : (model.finalizing ? "Finalizing \(model.currentName)…" : model.currentName))
            Spacer()
            Text(
              "\(model.completedCount)/\(model.batchCount) · \(size(model.transferred)) / \(size(model.batchBytes))"
            )
          }
          ProgressView(value: Double(model.transferred), total: Double(max(1, model.batchBytes)))
        }
        .transition(ChromeMotion.fade)
      }
      if !model.results.isEmpty {
        results.transition(ChromeMotion.fade)
      }
      HStack {
        Text(destinationSummary)
          .lineLimit(2).textSelection(.enabled).foregroundStyle(IbudoTheme.secondaryText)
        Spacer()
        if model.running {
          Button(action: model.cancel) { Text("Cancel").font(IbudoTheme.swiftUIFont(size: 12)) }
            .disabled(model.cancelling)
        } else if model.results.isEmpty {
          Button(action: model.close) { Text("Cancel").font(IbudoTheme.swiftUIFont(size: 12)) }
            // A cancel shortcut takes Escape before the folder name field does.
            .keyboardShortcut(model.target.newFolder == nil ? .cancelAction : nil)
          Button(action: model.upload) { Text("Copy").font(IbudoTheme.swiftUIFont(size: 12)) }
            .disabled(!model.canUpload).keyboardShortcut(.defaultAction)
        } else {
          if !model.retryable.isEmpty {
            Button(action: model.retryFailed) { Text("Retry failed").font(IbudoTheme.swiftUIFont(size: 12)) }
          }
          Button {
            showSelection = false
            Task { await model.uploadMore() }
          } label: {
            Text("Copy more").font(IbudoTheme.swiftUIFont(size: 12))
          }
          Button(action: model.close) { Text("Done").font(IbudoTheme.swiftUIFont(size: 12)) }
            .keyboardShortcut(.defaultAction)
        }
      }
    }
    .disabled(model.resetting)
    .padding(18).frame(minWidth: 860, minHeight: 560)
    .font(IbudoTheme.swiftUIFont(size: 12))
    .foregroundStyle(IbudoTheme.foreground).tint(IbudoTheme.accent)
    .background(IbudoTheme.background)
    .task {
      model.source.load(model.source.root)
      if model.target.endpoint == .local, !model.target.root.isEmpty {
        model.target.load(model.target.root)
      }
    }
  }

  private var destinationSummary: String {
    if let reason = model.pairDisabledReason ?? model.foldersDisabledReason { return reason }
    let folder = model.target.folder
    if folder.isEmpty { return "Choose a destination" }
    if folder == model.launchDestinationFolder { return "To: \(folder) (launch directory)" }
    return "To: \(folder)"
  }

  private var sourcePane: some View {
    @Bindable var source = model.source
    return VStack(alignment: .leading, spacing: 8) {
      browserControls(model.source, isSource: true)
      filterButtons($source.filters)
      ScrollView {
        VStack(alignment: .leading, spacing: 1) {
          if let error = model.source.error {
            Text(error).foregroundStyle(IbudoTheme.warning)
            if !model.source.isLoadingHome {
              Button { model.chooseSource(model.source.endpoint) } label: {
                Text("Retry").font(IbudoTheme.swiftUIFont(size: 12))
              }
            }
          } else {
            sourceRows(model.source.root, depth: 0)
          }
        }
      }.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(IbudoTheme.foreground.opacity(0.025))
      UploadPickerSelectionSummary(model: model, isListShown: $showSelection)
        .frame(height: bottomRowHeight, alignment: .top)
    }.disabled(model.running || !model.results.isEmpty)
  }

  private var destinationPane: some View {
    @Bindable var target = model.target
    return VStack(alignment: .leading, spacing: 8) {
      browserControls(model.target, isSource: false)
      filterButtons($target.filters)
      ScrollViewReader { proxy in
        ScrollView {
          VStack(alignment: .leading, spacing: 1) {
            if let error = model.target.error {
              Text(error).foregroundStyle(IbudoTheme.warning)
              if !model.target.isLoadingHome {
                Button { model.chooseDestination(model.target.endpoint) } label: {
                  Text("Retry").font(IbudoTheme.swiftUIFont(size: 12))
                }
              }
            } else {
              destinationRows(model.target.root, depth: 0)
            }
          }
        }
        .onChange(of: model.target.newFolder?.id) { _, id in
          if let id { proxy.scrollTo(id) }
        }
        // The message is added below the row, which may already sit at the bottom edge.
        .onChange(of: model.target.newFolder?.error) { _, error in
          if error != nil, let id = model.target.newFolder?.id { proxy.scrollTo(id) }
        }
        // A folder that was just created may be sorted out of view.
        .onChange(of: model.target.showsFolder ? model.target.folder : nil) { _, folder in
          if let folder { proxy.scrollTo(folder) }
        }
      }.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(IbudoTheme.foreground.opacity(0.025))
      HStack(spacing: 8) {
        Text("If it already exists")
        IbudoPopUpButton(
          selection: $model.collisionPolicy,
          options: [
            (.keepBoth, "Keep both"),
            (.replace, "Replace"),
            (.skip, "Skip"),
          ],
          fontSize: 12,
          accessibilityLabel: "If it already exists"
        )
      }.frame(height: bottomRowHeight, alignment: .top)
    }.disabled(model.running || !model.results.isEmpty)
  }

  /// Both panes reserve the selection's two lines, so that the trees do not jump.
  private var bottomRowHeight: CGFloat { IbudoTheme.scaled(36) }

  private func browserControls(_ browser: UploadPickerBrowser, isSource: Bool) -> some View {
    @Bindable var browser = browser
    return VStack(alignment: .leading, spacing: 8) {
      HStack {
        Text(isSource ? "SOURCE:" : "DESTINATION:").foregroundStyle(IbudoTheme.secondaryText).fixedSize()
        IbudoPopUpButton(
          selection: browser.endpoint,
          options: model.endpoints.groups.flatMap { group in
            (model.endpoints.hasRemoteServers ? [.sectionHeader(group.label)] : [])
              + group.options.map { option in
                let reason = model.endpoints.disabledReason(for: option.id, asSource: isSource)
                return IbudoPopUpOption.option(
                  option.id,
                  title: reason.map { "\(option.label) (\($0))" } ?? option.label,
                  isEnabled: reason == nil
                )
              }
          },
          fontSize: 12,
          accessibilityLabel: isSource ? "Source" : "Destination"
        ) { endpoint in
          if isSource {
            model.chooseSource(endpoint)
          } else {
            model.chooseDestination(endpoint)
          }
        }
      }.frame(height: 28)
      HStack {
        Button {
          browser.choose(browser.endpoint)
        } label: {
          Image(systemName: "house")
        }
        .help("Home")
        Button {
          browser.navigate(parent(browser.root))
        } label: {
          Image(systemName: "arrow.up")
        }
        .help("Parent folder")
        if !isSource { UploadPickerNewFolderButton(model: model) }
        TextField(isSource ? "Source folder" : "Destination folder", text: $browser.root)
          .onSubmit { browser.navigate(browser.root) }
      }.disabled(browser.error != nil)
    }
  }

  private func tick(_ entry: UploadPickerEntry) {
    model.toggle(
      entry, visible: model.source.flattened(model.source.root),
      shift: NSApp.currentEvent?.modifierFlags.contains(.shift) == true)
  }

  private func sourceRow(_ entry: UploadPickerEntry, depth: Int) -> some View {
    let state = model.ticks.selection.state(of: entry.path)
    let expanded = model.source.expanded.contains(entry.path)
    let inside = entry.isDirectory && !expanded && state == .off
      ? model.ticks.selection.count(inside: entry.path) : 0
    return HStack(spacing: 6) {
      UploadPickerCheckbox(name: entry.name, state: state) { tick(entry) }
      Button {
        if entry.isDirectory {
          ChromeMotion.animate { model.source.expand(entry.path) }
        } else {
          tick(entry)
        }
      } label: {
        HStack(spacing: 6) {
          Group {
            if entry.isDirectory {
              Image(systemName: "chevron.right").disclosureRotation(expanded)
            } else {
              Color.clear.frame(height: 1)
            }
          }.frame(width: 14)
          Image(systemName: entry.isDirectory ? "folder" : "doc")
          Text(entry.name).lineLimit(1)
          if inside > 0 {
            Text("\(inside) selected").lineLimit(1).foregroundStyle(IbudoTheme.secondaryText)
          }
          Spacer(minLength: 4)
          if !entry.isDirectory { Text(size(entry.size)).foregroundStyle(IbudoTheme.secondaryText) }
        }
        .frame(height: 26).contentShape(Rectangle())
      }.buttonStyle(.plain)
        .accessibilityAddTraits(!entry.isDirectory && state == .on ? .isSelected : [])
    }.padding(.leading, CGFloat(depth * 14 + 6)).padding(.trailing, 6)
  }

  private func sourceRows(_ path: String, depth: Int) -> AnyView {
    AnyView(
      VStack(alignment: .leading, spacing: 1) {
        if let error = model.source.errors[path] {
          Text(error).foregroundStyle(IbudoTheme.warning)
          Button { model.source.load(path) } label: {
            Text("Retry folder").font(IbudoTheme.swiftUIFont(size: 12))
          }
        } else if let children = model.source.children[path] {
          let entries = model.source.visible(path)
          ForEach(entries) { entry in
            sourceRow(entry, depth: depth)
            if entry.isDirectory && model.source.expanded.contains(entry.path) {
              sourceRows(entry.path, depth: depth + 1).transition(ChromeMotion.fade)
            }
          }
          if entries.isEmpty {
            Text(children.isEmpty ? "Empty folder" : "No files match these filters")
              .foregroundStyle(IbudoTheme.secondaryText).padding(6)
          }
          limitRow(model.source.limited[path], depth: depth)
        } else {
          ProgressView().controlSize(.small)
        }
      })
  }

  private func destinationRows(_ path: String, depth: Int) -> AnyView {
    AnyView(
      VStack(alignment: .leading, spacing: 1) {
        // Outside the listing states, so a failed reload cannot remove the field being typed in.
        if let folder = model.target.newFolder, folder.parent == path {
          UploadPickerNewFolderRow(browser: model.target, folder: folder, depth: depth)
            .id(folder.id)
        }
        if let error = model.target.errors[path] {
          Text(error).foregroundStyle(IbudoTheme.warning)
          Button { model.target.navigate(path) } label: {
            Text("Retry folder").font(IbudoTheme.swiftUIFont(size: 12))
          }
        } else if let children = model.target.children[path] {
          let entries = model.target.visibleDestinations(path)
          ForEach(entries) { entry in
            if entry.isDirectory {
              Button {
                ChromeMotion.animate { model.target.expand(entry.path) }
              } label: {
                HStack(spacing: 6) {
                  Image(systemName: "chevron.right")
                    .disclosureRotation(model.target.expanded.contains(entry.path))
                    .frame(width: 14)
                  Image(systemName: "folder")
                  Text(entry.name).lineLimit(1)
                  Spacer()
                }.padding(.leading, CGFloat(depth * 14 + 6)).frame(height: 26)
                  .contentShape(Rectangle())
                  .background(
                    model.target.folder == entry.path ? IbudoTheme.accent.opacity(0.3) : .clear)
              }.buttonStyle(.plain).id(entry.path)
              if model.target.expanded.contains(entry.path) {
                destinationRows(entry.path, depth: depth + 1).transition(ChromeMotion.fade)
              }
            } else {
              HStack(spacing: 6) {
                Image(systemName: "doc").frame(width: 14)
                Text(entry.name).lineLimit(1)
                Spacer(minLength: 4)
                Text(size(entry.size)).foregroundStyle(IbudoTheme.secondaryText)
              }.padding(.leading, CGFloat(depth * 14 + 6)).padding(.trailing, 6)
                .frame(height: 26).foregroundStyle(IbudoTheme.secondaryText)
            }
          }
          if entries.isEmpty, model.target.newFolder?.parent != path {
            Text(children.isEmpty ? "Empty folder" : "No files match these filters")
              .foregroundStyle(IbudoTheme.secondaryText).padding(6)
          }
          limitRow(model.target.limited[path], depth: depth)
        } else if !path.isEmpty {
          ProgressView().controlSize(.small)
        }
      })
  }

  @ViewBuilder private func limitRow(_ total: Int?, depth: Int) -> some View {
    if let total {
      Text("\(total) entries limited")
        .foregroundStyle(IbudoTheme.secondaryText).padding(6).padding(.leading, CGFloat(depth * 14))
    }
  }

  private var countLine: String {
    let counts = UploadPickerCounts(model.results, links: model.skippedLinks).summary
    guard !model.createdFolders.isEmpty else { return counts }
    return counts + " · created " + model.createdFolders.joined(separator: ", ")
  }

  private var results: some View {
    let failures = model.results.filter { $0.error != nil }
    return VStack(alignment: .leading, spacing: 6) {
      Text(countLine).foregroundStyle(IbudoTheme.secondaryText)
      if !failures.isEmpty {
        ScrollViewReader { proxy in
          ScrollView {
            LazyVStack(alignment: .leading, spacing: 5) {
              ForEach(failures) { result in
                HStack(alignment: .top) {
                  Text(result.name).lineLimit(1).frame(maxWidth: 220, alignment: .leading)
                  Text(result.error?.uploadPickerMessage ?? "Copy failed")
                    .foregroundStyle(IbudoTheme.warning).textSelection(.enabled)
                  Spacer(minLength: 0)
                }.id(result.id).padding(3)
                  .background(
                    model.revealedAttemptID == result.attemptID
                      ? IbudoTheme.accent.opacity(0.25) : .clear)
              }
            }
          }.frame(maxHeight: 110)
            .onChange(of: model.revealedAttemptID, initial: true) { _, id in
              guard let row = failures.first(where: { $0.attemptID == id }) else { return }
              ChromeMotion.animate(.easeOut(duration: 0.2)) {
                proxy.scrollTo(row.id, anchor: .center)
              }
            }
        }
      }
    }
  }
  private func filterButtons(_ filters: Binding<FileTreeFilters>) -> some View {
    HStack(spacing: 6) {
      FileTreePanelFilterButton(
        title: "Dot", tooltip: FileTreePanelFilterButton.dotfilesTooltip,
        isActive: filters.wrappedValue.showHiddenDotfiles
      ) { filters.wrappedValue.showHiddenDotfiles.toggle() }
      FileTreePanelFilterButton(
        title: "Noise", tooltip: FileTreePanelFilterButton.noiseTooltip,
        isActive: filters.wrappedValue.showStaticNoise
      ) { filters.wrappedValue.showStaticNoise.toggle() }
      Spacer(minLength: 0)
    }
  }
  private func parent(_ path: String) -> String {
    (path as NSString).deletingLastPathComponent.isEmpty
      ? "/" : (path as NSString).deletingLastPathComponent
  }
  private func size(_ bytes: Int64) -> String {
    ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
  }
}

private struct UploadPickerNewFolderButton: View {
  let model: UploadPickerModel

  var body: some View {
    let reason = model.endpoints[model.target.endpoint]?.foldersDisabledReason
    Button {
      ChromeMotion.animate { model.target.beginFolder() }
    } label: {
      Image(systemName: "folder.badge.plus")
    }
    .accessibilityLabel("New folder")
    .keyboardShortcut("n", modifiers: [.command, .shift])
    .disabled(reason != nil || !model.target.canBeginFolder)
    .help(reason ?? "New folder (⇧⌘n)")
  }
}

private struct UploadPickerNewFolderRow: View {
  let browser: UploadPickerBrowser
  let folder: UploadPickerNewFolder
  let depth: Int
  @FocusState private var focused: Bool

  var body: some View {
    VStack(alignment: .leading, spacing: 1) {
      HStack(spacing: 6) {
        Color.clear.frame(width: 14, height: 1)
        Image(systemName: "folder")
        TextField(
          "Folder name",
          text: Binding(get: { folder.name }, set: { browser.newFolder?.name = $0 })
        )
        .focused($focused)
        .onSubmit { browser.createFolder() }
        .disabled(folder.creating)
      }.frame(height: 26)
      if let error = folder.error {
        Text(error).foregroundStyle(IbudoTheme.warning).padding(.leading, 20)
      }
    }
    .padding(.leading, CGFloat(depth * 14 + 6)).padding(.trailing, 6)
    // Asked for at once, the focus goes to the sheet's first field if another field had it.
    .onAppear { DispatchQueue.main.async { focused = true } }
    // Cancels wherever the focus is; the sheet's Cancel button gives up Escape while naming.
    .background {
      Button("Cancel new folder") { browser.cancelFolder() }
        .keyboardShortcut(.cancelAction).disabled(folder.creating)
        .opacity(0).accessibilityHidden(true)
    }
    // Disabling the field while the request runs takes its focus away.
    .onChange(of: folder.creating) { _, creating in
      if !creating { focused = true }
    }
  }
}

private struct UploadPickerCheckbox: View {
  let name: String
  let state: CopySelection.State
  let action: () -> Void

  var body: some View {
    Button(action: action) {
      ZStack {
        RoundedRectangle(cornerRadius: 3).fill(state == .off ? .clear : IbudoTheme.accent)
        RoundedRectangle(cornerRadius: 3)
          .strokeBorder(state == .off ? IbudoTheme.secondaryText : IbudoTheme.accent)
        if state != .off {
          Image(systemName: state == .on ? "checkmark" : "minus")
            .font(IbudoTheme.swiftUIFont(size: 9, weight: .bold))
        }
      }
      .frame(width: IbudoTheme.scaled(14), height: IbudoTheme.scaled(14))
      .frame(width: IbudoTheme.scaled(22), height: IbudoTheme.scaled(22))
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .accessibilityLabel("Copy \(name)")
    .accessibilityAddTraits(.isToggle)
    .accessibilityValue(state == .on ? "on" : state == .mixed ? "mixed" : "off")
  }
}

/// The ticked total under the source tree, which opens the list of ticked paths.
private struct UploadPickerSelectionSummary: View {
  let model: UploadPickerModel
  @Binding var isListShown: Bool

  var body: some View {
    let ticks = model.ticks
    let ticked = ticks.selection.ticked.values.sorted { $0.path < $1.path }
    VStack(alignment: .leading, spacing: 2) {
      Button {
        isListShown.toggle()
      } label: {
        Text(ticks.summary).lineLimit(2).multilineTextAlignment(.leading)
          .foregroundStyle(ticks.isBlocked ? IbudoTheme.warning : IbudoTheme.foreground)
      }
      .buttonStyle(.plain).help(ticks.summary)
      .disabled(ticked.isEmpty)
      .popover(isPresented: $isListShown) {
        ScrollView {
          VStack(alignment: .leading) {
            if ticked.isEmpty {
              Text("Nothing selected").foregroundStyle(IbudoTheme.secondaryText)
            }
            ForEach(ticked) { entry in
              HStack {
                Text(entry.path).textSelection(.enabled)
                Button { model.untick(entry.path) } label: {
                  Text("Remove").font(IbudoTheme.swiftUIFont(size: 12))
                }
              }
            }
          }.padding()
        }.font(IbudoTheme.swiftUIFont(size: 12)).frame(width: 550, height: 240)
      }
      if let omissions = ticks.omissions(names: 3) {
        Text(omissions).lineLimit(1).foregroundStyle(IbudoTheme.secondaryText)
          .help(ticks.omissions() ?? "")
      }
    }.frame(maxWidth: .infinity, alignment: .leading)
  }
}
