import IbudoCore
import SwiftUI

@MainActor
final class GitStashCreatePickerState: ObservableObject {
  @Published private(set) var selectedTarget: GitStashCreateTarget?
  @Published var message = ""
  @Published private(set) var hasSubmitted = false
  private var ownerID: String?

  func prepare(options: [GitPanelStashCreateOption]) {
    prepare(ownerID: ownerID, options: options)
  }

  func prepare(ownerID: String?, options: [GitPanelStashCreateOption]) {
    guard self.ownerID != ownerID || selectedTarget == nil else { return }
    self.ownerID = ownerID
    selectedTarget = options.first(where: \.isAvailable)?.target
    message = ""
    hasSubmitted = false
  }

  @discardableResult
  func select(
    _ target: GitStashCreateTarget,
    options: [GitPanelStashCreateOption]
  ) -> Bool {
    guard options.first(where: { $0.target == target })?.isAvailable == true else {
      return false
    }
    selectedTarget = target
    return true
  }

  func submit(
    options: [GitPanelStashCreateOption],
    using submit: (GitStashCreateTarget, String?) -> Void
  ) {
    guard let selectedTarget, !hasSubmitted,
      options.first(where: { $0.target == selectedTarget })?.isAvailable == true
    else {
      return
    }
    hasSubmitted = true
    submit(selectedTarget, message)
  }
}

struct GitStashCreatePicker: View {
  let ownerID: String?
  let options: [GitPanelStashCreateOption]
  let isPending: Bool
  let submit: (GitStashCreateTarget, String?) -> Void
  let cancel: () -> Void
  @StateObject private var state: GitStashCreatePickerState

  init(
    ownerID: String? = nil,
    options: [GitPanelStashCreateOption],
    isPending: Bool,
    state: GitStashCreatePickerState = GitStashCreatePickerState(),
    submit: @escaping (GitStashCreateTarget, String?) -> Void,
    cancel: @escaping () -> Void
  ) {
    self.ownerID = ownerID
    self.options = options
    self.isPending = isPending
    self.submit = submit
    self.cancel = cancel
    _state = StateObject(wrappedValue: state)
  }

  var renderedOptionTitles: [String] {
    options.map(optionTitle)
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 14) {
      Text("Create Stash")
        .font(AppChromeStyle.titleFont(size: 15, weight: .semibold))

      Picker(
        "Changes to stash",
        selection: Binding(
          get: { state.selectedTarget },
          set: { target in
            if let target {
              _ = state.select(target, options: options)
            }
          }
        )
      ) {
        ForEach(options) { option in
          Text(optionTitle(option))
            .tag(Optional(option.target))
            .disabled(!option.isAvailable)
            .accessibilityIdentifier("git-stash-target-\(option.target.rawValue)")
        }
      }
      .pickerStyle(.radioGroup)

      TextField("Optional message", text: $state.message)
        .textFieldStyle(.roundedBorder)

      HStack {
        Spacer()
        Button(role: .cancel, action: cancel) { Text("Cancel").font(AppChromeStyle.bodyFont(size: 12)) }
          .accessibilityIdentifier("git-stash-create-cancel")
        Button {
          state.submit(options: options, using: submit)
        } label: {
          Text("Create Stash").font(AppChromeStyle.bodyFont(size: 12))
        }
        .keyboardShortcut(.defaultAction)
        .disabled(
          isPending || state.hasSubmitted
            || state.selectedTarget.flatMap { target in
              options.first(where: { $0.target == target })?.isAvailable
            } != true
        )
        .accessibilityIdentifier("git-stash-create-submit")
      }
    }
    .font(AppChromeStyle.bodyFont(size: 12))
    .padding(20)
    .frame(width: 380)
    .onAppear {
      state.prepare(ownerID: ownerID, options: options)
    }
    .onChange(of: ownerID) { _, ownerID in
      state.prepare(ownerID: ownerID, options: options)
    }
  }

  private func optionTitle(_ option: GitPanelStashCreateOption) -> String {
    option.isAvailable ? option.title : "\(option.title) — Unavailable"
  }
}
