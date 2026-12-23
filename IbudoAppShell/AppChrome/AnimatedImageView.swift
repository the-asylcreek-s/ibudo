import AppKit
import ImageIO
import SwiftUI
import UniformTypeIdentifiers

/// Plays a GIF, animated PNG or animated WebP. `NSImageView` can't play WebP and keeps decoding
/// frames while it is hidden or scrolled away.
struct AnimatedImageView: NSViewRepresentable {
  let data: Data
  let firstFrame: CGImage
  var isActive = true
  @Environment(\.accessibilityPlayAnimatedImages) private var playsAnimatedImages
  /// Unselected tabs stay mounted at zero opacity, which AppKit does not report as hidden.
  @Environment(\.paneContentIsVisible) private var paneContentIsVisible

  /// Icons and multi-page TIFFs also hold several images, so the frame count alone isn't enough.
  nonisolated static func animates(_ source: CGImageSource) -> Bool {
    guard CGImageSourceGetCount(source) > 1, let type = CGImageSourceGetType(source) else { return false }
    return [UTType.gif, .png, .webP].contains { $0.identifier == type as String }
  }

  func makeNSView(context: Context) -> AnimatedImageNSView { AnimatedImageNSView() }

  func updateNSView(_ view: AnimatedImageNSView, context: Context) {
    view.show(data, firstFrame: firstFrame, wantsPlayback: isActive && paneContentIsVisible && playsAnimatedImages)
  }

  static func dismantleNSView(_ view: AnimatedImageNSView, coordinator: ()) { view.stop() }
}

final class AnimatedImageNSView: NSView {
  /// Each run compares itself with the current one, so a superseded run ends at its next frame.
  private final class Playback {}

  private var data = Data()
  private var firstFrame: CGImage?
  private var wantsPlayback = false
  private var playback: Playback?

  init() {
    super.init(frame: .zero)
    wantsLayer = true
    layerContentsRedrawPolicy = .never
    layer?.contentsGravity = .resize
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

  func show(_ data: Data, firstFrame: CGImage, wantsPlayback: Bool) {
    if self.firstFrame !== firstFrame {
      stop()
      self.data = data
      self.firstFrame = firstFrame
      layer?.contents = firstFrame
    }
    self.wantsPlayback = wantsPlayback
    updatePlayback()
  }

  func stop() { playback = nil }

  override func viewDidMoveToWindow() {
    super.viewDidMoveToWindow()
    let center = NotificationCenter.default
    center.removeObserver(self, name: NSWindow.didChangeOcclusionStateNotification, object: nil)
    if let window {
      center.addObserver(
        self, selector: #selector(updatePlayback), name: NSWindow.didChangeOcclusionStateNotification, object: window)
    }
    updatePlayback()
  }

  override func viewDidHide() {
    super.viewDidHide()
    updatePlayback()
  }

  override func viewDidUnhide() {
    super.viewDidUnhide()
    updatePlayback()
  }

  @objc private func updatePlayback() {
    guard wantsPlayback, !isHiddenOrHasHiddenAncestor, window?.occlusionState.contains(.visible) == true
    else { return stop() }
    guard playback == nil else { return }
    let current = Playback()
    playback = current
    // Frames arrive on the main thread.
    let status = CGAnimateImageDataWithBlock(data as CFData, nil) { [weak self] _, frame, stop in
      let isCurrent = MainActor.assumeIsolated {
        guard let self, self.playback === current else { return false }
        self.layer?.contents = frame
        return true
      }
      if !isCurrent { stop.pointee = true }
    }
    if status != noErr { stop() }
  }
}
