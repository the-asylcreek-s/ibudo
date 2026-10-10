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
        Text("Upload files").font(IbudoTheme.swiftUIFont(size: 18, weight: .semibold))
        Spacer()
        Text("Local → SSH").foregroundStyle(.secondary)
      }
      HStack(alignment: .top, spacing: 0) {
        localPane.frame(maxWidth: .infinity)
        Divider().padding(.horizontal, 12)
        remotePane.frame(maxWidth: .infinity)
      }.frame(maxHeight: .infinity)
      Divider()
      if model.running {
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
      if !model.results.isEmpty {
        results
      }
      HStack {
        Text(model.destination.isEmpty ? "Choose a destination" : "To: \(model.destination)")
          .lineLimit(2).textSelection(.enabled).foregroundStyle(.secondary)
        Spacer()
        if model.running {
          Button("Cancel", action: model.cancel).disabled(model.cancelling)
        } else if model.results.isEmpty {
          Button("Cancel", action: model.close).keyboardShortcut(.cancelAction)
          Button("Upload", action: model.upload).disabled(!model.canUpload).keyboardShortcut(
            .defaultAction)
        } else {
          if !model.retryable.isEmpty {
            Button("Retry failed", action: model.retryFailed)
          }
          Button("Upload more") {
            showSelection = false
            Task { await model.uploadMore() }
          }
          Button("Done", action: model.close).keyboardShortcut(.defaultAction)
        }
      }
    }
    .disabled(model.resetting)
    .padding(18).frame(minWidth: 860, minHeight: 560)
    .font(IbudoTheme.swiftUIFont(size: 12))
    .foregroundStyle(IbudoTheme.foreground).tint(IbudoTheme.accent)
    .background(IbudoTheme.background).preferredColorScheme(.dark)
    .task { model.loadLocal(model.localRoot) }
  }

  private var localPane: some View {
    VStack(alignment: .leading, spacing: 8) {
      Text("LOCAL FILES").foregroundStyle(.secondary).frame(height: 28)
      HStack {
        Button {
          model.navigateLocal(FileManager.default.homeDirectoryForCurrentUser.path)
        } label: {
          Image(systemName: "house")
        }
        .help("Home")
        Button {
          model.navigateLocal(parent(model.localRoot))
        } label: {
          Image(systemName: "arrow.up")
        }
        .help("Parent folder")
        TextField("Local folder", text: $model.localRoot).onSubmit {
          model.navigateLocal(model.localRoot)
        }
      }
      filterButtons($model.localFilters)
      ScrollView {
        VStack(alignment: .leading, spacing: 1) {
          localRows(model.localRoot, depth: 0)
        }
      }.frame(maxHeight: .infinity).background(IbudoTheme.foreground.opacity(0.025))
      selectionSummary.frame(height: 28)
    }.disabled(model.running || !model.results.isEmpty)
  }

  private var remotePane: some View {
    VStack(alignment: .leading, spacing: 8) {
      HStack {
        Text("REMOTE DESTINATION:").foregroundStyle(.secondary).fixedSize()
        Picker(
          "Session",
          selection: Binding(
            get: { model.sessionID }, set: { if let id = $0 { model.chooseSession(id) } })
        ) {
          Text("Choose SSH session").tag(Optional<PaneContentID>.none)
          ForEach(model.sessions) { session in Text(session.label).tag(Optional(session.id)) }
        }.labelsHidden()
      }.frame(height: 28)
      HStack {
        Button {
          if let id = model.sessionID { model.chooseSession(id) }
        } label: {
          Image(systemName: "house")
        }
        .help("Remote home")
        Button {
          model.navigateRemote(parent(model.remoteRoot))
        } label: {
          Image(systemName: "arrow.up")
        }
        .help("Parent folder")
        TextField("Remote folder", text: $model.remoteRoot).onSubmit {
          model.navigateRemote(model.remoteRoot)
        }
      }.disabled(model.sessionID == nil || model.sessionError != nil)
      filterButtons($model.remoteFilters)
      ScrollView {
        VStack(alignment: .leading, spacing: 1) {
          if let error = model.sessionError {
            Text(error).foregroundStyle(.orange)
            Button("Retry") { if let id = model.sessionID { model.chooseSession(id) } }
          } else if model.sessions.isEmpty {
            Text(
              "No active managed SSH sessions. Open an SSH connection, then reopen Upload files."
            )
            .foregroundStyle(.secondary)
          } else {
            remoteRows(model.remoteRoot, depth: 0)
          }
        }
      }.frame(maxHeight: .infinity).background(IbudoTheme.foreground.opacity(0.025))
      Picker("If file exists", selection: $model.collisionPolicy) {
        Text("Keep both").tag(SSHFileUploadCollisionPolicy.keepBoth)
        Text("Replace").tag(SSHFileUploadCollisionPolicy.replace)
        Text("Skip").tag(SSHFileUploadCollisionPolicy.skip)
      }.frame(height: 28)
    }.disabled(model.running || !model.results.isEmpty)
  }

  private var selectionSummary: some View {
    HStack {
      Button("\(model.selected.count) selected · \(size(model.selectedBytes))") {
        showSelection.toggle()
      }
      .popover(isPresented: $showSelection) {
        ScrollView {
          VStack(alignment: .leading) {
            ForEach(model.selected.values.sorted { $0.path < $1.path }) { file in
              HStack {
                Text(file.path).textSelection(.enabled)
                Button("Remove") { model.selected[file.path] = nil }
              }
            }
          }.padding()
        }.frame(width: 550, height: 240)
      }
      Spacer()

    }
  }

  private func localRows(_ path: String, depth: Int) -> AnyView {
    AnyView(
      VStack(alignment: .leading, spacing: 1) {
        if let error = model.localErrors[path] {
          Text(error).foregroundStyle(.orange)
          Button("Retry folder") { model.loadLocal(path) }
        } else if let children = model.localChildren[path] {
          let entries = model.visibleLocalEntries(path)
          ForEach(entries) { entry in
            Button {
              if entry.isDirectory {
                model.expandLocal(entry.path)
              } else {
                model.select(
                  entry, visible: model.flattenedLocal(model.localRoot), event: NSApp.currentEvent)
              }
            } label: {
              HStack(spacing: 6) {
                Image(
                  systemName: entry.isDirectory
                    ? (model.localExpanded.contains(entry.path) ? "chevron.down" : "chevron.right")
                    : "doc"
                )
                .frame(width: 14)
                Text(entry.name).lineLimit(1)
                Spacer(minLength: 4)
                if !entry.isDirectory { Text(size(entry.size)).foregroundStyle(.secondary) }
              }
              .padding(.leading, CGFloat(depth * 14 + 6)).padding(.trailing, 6).frame(height: 26)
              .background(
                model.selected[entry.path] == nil ? Color.clear : IbudoTheme.accent.opacity(0.3)
              )
              .contentShape(Rectangle())
            }.buttonStyle(.plain)
              .accessibilityAddTraits(model.selected[entry.path] == nil ? [] : .isSelected)
            if entry.isDirectory && model.localExpanded.contains(entry.path) {
              localRows(entry.path, depth: depth + 1)
            }
          }
          if entries.isEmpty {
            Text(children.isEmpty ? "Empty folder" : "No files match these filters")
              .foregroundStyle(.secondary).padding(6)
          }
        } else {
          ProgressView().controlSize(.small)
        }
      })
  }

  private func remoteRows(_ path: String, depth: Int) -> AnyView {
    AnyView(
      VStack(alignment: .leading, spacing: 1) {
        if let error = model.remoteErrors[path] {
          Text(error).foregroundStyle(.orange)
          Button("Retry folder") { model.navigateRemote(path) }
        } else if let children = model.remoteChildren[path] {
          let entries = model.visibleRemoteEntries(path)
          ForEach(entries) { entry in
            if entry.isDirectory {
              Button {
                model.expandRemote(entry.path)
              } label: {
                HStack(spacing: 6) {
                  Image(
                    systemName: model.remoteExpanded.contains(entry.path)
                      ? "chevron.down" : "chevron.right"
                  ).frame(width: 14)
                  Image(systemName: "folder")
                  Text(entry.name).lineLimit(1)
                  Spacer()
                }.padding(.leading, CGFloat(depth * 14 + 6)).frame(height: 26)
                  .background(
                    model.destination == entry.path ? IbudoTheme.accent.opacity(0.3) : .clear)
              }.buttonStyle(.plain)
              if model.remoteExpanded.contains(entry.path) {
                remoteRows(entry.path, depth: depth + 1)
              }
            } else {
              HStack(spacing: 6) {
                Image(systemName: "doc").frame(width: 14)
                Text(entry.name).lineLimit(1)
                Spacer(minLength: 4)
                Text(size(entry.size)).foregroundStyle(.secondary)
              }.padding(.leading, CGFloat(depth * 14 + 6)).padding(.trailing, 6)
                .frame(height: 26).foregroundStyle(.secondary)
            }
          }
          if entries.isEmpty {
            Text(children.isEmpty ? "Empty folder" : "No files match these filters")
              .foregroundStyle(.secondary).padding(6)
          }
        } else if !path.isEmpty {
          ProgressView().controlSize(.small)
        }
      })
  }

  private var results: some View {
    let uploaded = model.results.filter { $0.result?.outcome == .uploaded }.count
    let skipped = model.results.filter { $0.result?.outcome == .skipped }.count
    let failures = model.results.filter { $0.error != nil }
    let cancelled = failures.filter { $0.error == .cancelled }.count
    return VStack(alignment: .leading, spacing: 6) {
      Text(
        "\(uploaded) uploaded · \(skipped) skipped · \(failures.count - cancelled) failed · \(cancelled) cancelled"
      )
      .foregroundStyle(.secondary)
      if !failures.isEmpty {
        ScrollViewReader { proxy in
          ScrollView {
            LazyVStack(alignment: .leading, spacing: 5) {
              ForEach(failures) { result in
                HStack(alignment: .top) {
                  Text(result.source.name).lineLimit(1).frame(maxWidth: 220, alignment: .leading)
                  Text(result.error?.uploadPickerMessage ?? "Upload failed")
                    .foregroundStyle(.orange).textSelection(.enabled)
                  Spacer(minLength: 0)
                }.id(result.attemptID).padding(3)
                  .background(
                    model.revealedAttemptID == result.attemptID
                      ? IbudoTheme.accent.opacity(0.25) : .clear)
              }
            }
          }.frame(maxHeight: 110)
            .onChange(of: model.revealedAttemptID, initial: true) { _, id in
              if let id { proxy.scrollTo(id, anchor: .center) }
            }
        }
      }
    }
  }
  private func filterButtons(_ filters: Binding<FileTreeFilters>) -> some View {
    HStack(spacing: 6) {
      FileTreePanelFilterButton(
        title: "Dot", isActive: filters.wrappedValue.showHiddenDotfiles
      ) { filters.wrappedValue.showHiddenDotfiles.toggle() }
      FileTreePanelFilterButton(
        title: "Noise", isActive: filters.wrappedValue.showStaticNoise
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

extension UploadPickerModel {
  func select(_ entry: UploadPickerEntry, visible: [UploadPickerEntry], event: NSEvent?) {
    let flags = event?.modifierFlags ?? []
    select(
      entry, visible: visible, command: flags.contains(.command), shift: flags.contains(.shift))
  }
}
