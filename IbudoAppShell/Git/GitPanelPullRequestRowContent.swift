import AppKit
import IbudoCore
import SwiftUI

struct GitPanelPullRequestRowContent: View {
  let row: GitPanelPullRequestRow

  var body: some View {
    VStack(alignment: .leading, spacing: 2) {
      HStack(spacing: 6) {
        Text(row.numberTitle)
          .font(AppChromeStyle.bodyFont(size: 10))
          .foregroundStyle(AppChromeStyle.tertiaryText)
          .fixedSize()
        Text(row.title)
          .font(AppChromeStyle.bodyFont(size: 11))
          .foregroundStyle(AppChromeStyle.primaryText)
          .lineLimit(1)
        Spacer(minLength: 0)
        Text(row.age)
          .font(AppChromeStyle.bodyFont(size: 10))
          .foregroundStyle(AppChromeStyle.tertiaryText)
          .fixedSize()
      }
      HStack(spacing: 9) {
        progress
        if row.summary.state == .closed {
          Text("closed")
            .foregroundStyle(AppChromeStyle.tertiaryText)
            .fixedSize()
        }
        branch
        Spacer(minLength: 0)
        if let author = row.summary.author {
          GitPanelCappedWidth(maximum: IbudoTheme.scaled(92)) {
            HStack(spacing: 5) {
              GitAuthorAvatar(
                name: author.login,
                source: author.avatarURL.map {
                  .image(host: row.summary.id.repositoryID.host, url: $0)
                },
                size: IbudoTheme.scaled(14))
              Text(author.login).lineLimit(1)
            }
          }
          // Sized first, so the branch gives way before the author does.
          .layoutPriority(1)
        }
      }
      .font(AppChromeStyle.bodyFont(size: 10))
      .foregroundStyle(AppChromeStyle.secondaryText)
    }
    .frame(maxWidth: .infinity, alignment: .leading)
  }

  /// Two texts, so a long branch name cannot push the base off the row.
  private var branch: some View {
    HStack(spacing: 4) {
      Text(row.branchTitle).lineLimit(1)
      if let base = row.baseTitle {
        Text("→ \(base)")
          .foregroundStyle(AppChromeStyle.tertiaryText)
          .lineLimit(1)
      }
    }
  }

  @ViewBuilder
  private var progress: some View {
    switch row.summary.state {
    case .open:
      // The row is one button and cannot hold the bars' own buttons, so they are laid over this.
      Color.clear
        .frame(width: 3 * IbudoTheme.scaled(23), height: IbudoTheme.scaled(18))
        .anchorPreference(key: GitPanelPullRequestBarsAnchor.self, value: .bounds) { $0 }
        // The slots are wider than their bars; the outer bar lines up with the number above.
        .padding(.horizontal, -IbudoTheme.scaled(1.5))
    case .merged, .closed:
      GitPanelPullRequestBarShape(tone: row.summary.state == .merged ? .ok : .draft)
        .frame(width: IbudoTheme.scaled(66), height: IbudoTheme.scaled(4))
        .frame(height: IbudoTheme.scaled(18))
    }
  }
}

struct GitPanelPullRequestBarSlot: View {
  let tone: GitPanelPullRequestBar.Tone
  let isRinged: Bool

  var body: some View {
    ZStack {
      GitPanelPullRequestBarShape(tone: tone)
        .id(tone)
        .transition(.opacity)
    }
    .frame(width: IbudoTheme.scaled(20), height: IbudoTheme.scaled(4))
    .overlay {
      if isRinged {
        RoundedRectangle(cornerRadius: 5)
          .strokeBorder(IbudoTheme.foreground.opacity(0.13), lineWidth: 3)
          .padding(-3)
      }
    }
    .frame(width: IbudoTheme.scaled(23), height: IbudoTheme.scaled(18))
    .chromeAnimation(value: tone)
  }
}

struct GitPanelPullRequestBarShape: View {
  let tone: GitPanelPullRequestBar.Tone
  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  var body: some View {
    let bar = RoundedRectangle(cornerRadius: 2)
    switch tone {
    case .idle: bar.fill(IbudoTheme.foreground.opacity(0.14))
    case .ok: bar.fill(IbudoTheme.foreground.opacity(0.5))
    case .go: bar.fill(IbudoTheme.success)
    case .bad: bar.fill(IbudoTheme.error)
    case .draft: bar.strokeBorder(IbudoTheme.foreground.opacity(0.25), lineWidth: 1)
    case .running:
      GitPanelRunningBar(
        track: IbudoTheme.nsForeground.withAlphaComponent(0.14),
        fill: IbudoTheme.nsForeground.withAlphaComponent(0.5),
        moves: !reduceMotion)
    }
  }
}

/// A Core Animation layer, so the movement costs the app nothing while it runs.
private struct GitPanelRunningBar: NSViewRepresentable {
  let track: NSColor
  let fill: NSColor
  let moves: Bool

  func makeNSView(context: Context) -> GitPanelRunningBarView {
    GitPanelRunningBarView()
  }

  func updateNSView(_ view: GitPanelRunningBarView, context: Context) {
    view.layer?.backgroundColor = track.cgColor
    view.bar.backgroundColor = fill.cgColor
    view.moves = moves
  }
}

private final class GitPanelRunningBarView: NSView {
  let bar = CALayer()
  var moves = false {
    didSet { animate() }
  }

  init() {
    super.init(frame: .zero)
    wantsLayer = true
    layer?.cornerRadius = 2
    layer?.masksToBounds = true
    bar.anchorPoint = .zero
    layer?.addSublayer(bar)
  }

  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  // Clicks belong to the row behind it.
  override func hitTest(_ point: NSPoint) -> NSView? { nil }

  override func layout() {
    super.layout()
    bar.frame = CGRect(x: 0, y: 0, width: bounds.width * 0.6, height: bounds.height)
    animate()
  }

  // Core Animation drops a layer's animations when it leaves the window.
  override func viewDidMoveToWindow() {
    super.viewDidMoveToWindow()
    animate()
  }

  private func animate() {
    guard moves, window != nil, bounds.width > 0 else {
      bar.removeAllAnimations()
      return
    }
    guard bar.animation(forKey: "running") == nil else { return }
    let sweep = CABasicAnimation(keyPath: "bounds.size.width")
    sweep.fromValue = bounds.width * 0.6
    sweep.toValue = bounds.width * 0.15
    sweep.duration = 1.2
    sweep.autoreverses = true
    sweep.repeatCount = .infinity
    sweep.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
    bar.add(sweep, forKey: "running")
  }
}

/// The content's own width up to `maximum`; `frame(maxWidth:)` would take all of it.
private struct GitPanelCappedWidth: Layout {
  let maximum: CGFloat

  func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
    guard let content = subviews.first else { return .zero }
    let width = min(content.sizeThatFits(.unspecified).width, maximum)
    return content.sizeThatFits(ProposedViewSize(width: width, height: proposal.height))
  }

  func placeSubviews(
    in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()
  ) {
    subviews.first?.place(at: bounds.origin, proposal: ProposedViewSize(bounds.size))
  }
}
