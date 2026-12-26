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
        Text("Copy files").font(IbudoTheme.swiftUIFont(size: 18, weight: .semibold))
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
    if let reason = model.pairDisabledReason { return reason }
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
      selectionSummary.frame(height: 28)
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
        Text("If file exists")
        IbudoPopUpButton(
          selection: $model.collisionPolicy,
          options: [
            (.keepBoth, "Keep both"),
            (.replace, "Replace"),
            (.skip, "Skip"),
          ],
          fontSize: 12,
          accessibilityLabel: "If file exists"
        )
      }.frame(height: 28)
    }.disabled(model.running || !model.results.isEmpty)
  }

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

  private var selectionSummary: some View {
    HStack {
      Button {
        showSelection.toggle()
      } label: {
        Text("\(model.selected.count) selected · \(size(model.selectedBytes))")
          .font(IbudoTheme.swiftUIFont(size: 12))
      }
      .disabled(model.selected.isEmpty)
      .popover(isPresented: $showSelection) {
        ScrollView {
          VStack(alignment: .leading) {
            if model.selected.isEmpty {
              Text("No files selected").foregroundStyle(IbudoTheme.secondaryText)
            }
            ForEach(model.selected.values.sorted { $0.path < $1.path }) { file in
              HStack {
                Text(file.path).textSelection(.enabled)
                Button { model.selected[file.path] = nil } label: {
                  Text("Remove").font(IbudoTheme.swiftUIFont(size: 12))
                }
              }
            }
          }.padding()
        }.font(IbudoTheme.swiftUIFont(size: 12)).frame(width: 550, height: 240)
      }
      Spacer()

    }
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
            Button {
              if entry.isDirectory {
                ChromeMotion.animate { model.source.expand(entry.path) }
              } else {
                model.select(
                  entry, visible: model.source.flattened(model.source.root),
                  event: NSApp.currentEvent)
              }
            } label: {
              HStack(spacing: 6) {
                Group {
                  if entry.isDirectory {
                    Image(systemName: "chevron.right")
                      .disclosureRotation(model.source.expanded.contains(entry.path))
                  } else {
                    Image(systemName: "doc")
                  }
                }
                .frame(width: 14)
                Text(entry.name).lineLimit(1)
                Spacer(minLength: 4)
                if !entry.isDirectory { Text(size(entry.size)).foregroundStyle(IbudoTheme.secondaryText) }
              }
              .padding(.leading, CGFloat(depth * 14 + 6)).padding(.trailing, 6).frame(height: 26)
              .background(
                model.selected[entry.path] == nil ? Color.clear : IbudoTheme.accent.opacity(0.3)
              )
              .contentShape(Rectangle())
            }.buttonStyle(.plain)
              .accessibilityAddTraits(model.selected[entry.path] == nil ? [] : .isSelected)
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
    let files = model.results.filter { !$0.source.isDirectory }
    let uploaded = files.filter { $0.result?.outcome == .uploaded }.count
    let skipped = files.filter { $0.result?.outcome == .skipped }.count
    let cancelled = files.filter { $0.error == .cancelled }.count
    let notStarted = files.filter { $0.error == .notStarted }.count
    let failed = files.filter { $0.error != nil }.count - cancelled - notStarted
    var line = "\(uploaded) copied · \(skipped) skipped · \(failed) failed · \(cancelled) cancelled"
    if notStarted > 0 { line += " · \(notStarted) not copied" }
    if !model.createdFolders.isEmpty {
      line += " · created " + model.createdFolders.joined(separator: ", ")
    }
    if model.skippedLinks > 0 {
      line += " · " + UploadPickerFolderCounts.skippedLinks(model.skippedLinks)
    }
    return line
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
    .help(reason ?? "New folder (⇧⌘N)")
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
    // A field shown for the second time does not take focus in `onAppear`.
    .task { focused = true }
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

extension UploadPickerModel {
  func select(_ entry: UploadPickerEntry, visible: [UploadPickerEntry], event: NSEvent?) {
    let flags = event?.modifierFlags ?? []
    select(
      entry, visible: visible, command: flags.contains(.command), shift: flags.contains(.shift))
  }
}
