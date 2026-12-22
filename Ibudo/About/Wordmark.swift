import Foundation
import IbudoAppShell
import SwiftUI

/// The word ibùdó, its short mark ió_, and the animation between them. A port of `design/letters.js`,
/// using the outlines that `design/export-wordmark.mjs` writes.
struct Wordmark {
  typealias Points = [SIMD2<Double>]

  struct Drawing {
    var letters: [Path] = []
    var strokes: [(path: Path, width: Double)] = []
    var marks: [Path] = []
  }

  static let size = CGSize(width: 360, height: 130)
  /// Seconds from the blinking mark to the finished word.
  static let duration = opensAt + openingTime
  private static let opensAt = 0.95
  private static let openingTime = 1.35
  private static let strokeWidth = 90 * wordScale
  private static let wordScale = 0.098
  private static let baseline = 104.0

  /// The strokes that shrink to a dot and join a neighbour, with their start time.
  private static let looseStrokes: [(name: String, start: Double, joinsI: Bool)] = [
    ("bS", 0, true), ("bB", 0.05, false), ("uL", 0.08, true), ("uB", 0.11, false),
    ("uS", 0.14, true), ("dS", 0.17, true), ("dB", 0.20, false),
  ]

  private let word: [String: Points]
  private let mark: [String: Points]

  init?(contentsOf url: URL?) {
    guard let url, let data = try? Data(contentsOf: url),
      let pieces = try? JSONDecoder().decode([String: Points].self, from: data)
    else { return nil }
    word = Self.place(
      pieces,
      at: [
        (["i", "dot", "im"], 0), (["b", "bh", "bS", "bB"], 600),
        (["u", "grave", "uL", "uB", "uS"], 1200), (["d", "dh", "dS", "dB"], 1800),
        (["o", "oh", "acute", "oc"], 2400),
      ], scale: Self.wordScale)
    // In the short mark, the grave accent has become the cursor.
    var short = pieces
    short["grave"] = pieces["cursor"]
    mark = Self.place(
      short, at: [(["i", "dot", "im"], 0), (["o", "oh", "acute", "oc"], 535), (["grave"], 1040)],
      scale: 0.105)
  }

  func drawing(at seconds: Double) -> Drawing {
    let progress = 1 - min(1, max(0, (seconds - Self.opensAt) / Self.openingTime))
    if progress <= 0 { return Self.outlines(of: word) }
    if progress >= 1 {
      let cursorIsOff = seconds > 0.5 && seconds < 0.9
      return Self.outlines(of: cursorIsOff ? mark.filter { $0.key != "grave" } : mark)
    }

    var pieces: [String: Points] = [:]
    let move = Self.ease((progress - 0.34) / 0.6)
    for name in ["i", "dot", "o", "oh", "acute"] {
      pieces[name] = Self.mix(word[name], mark[name], move)
    }
    let turn = Self.ease((progress - 0.42) / 0.58)
    let hop = SIMD2(0, sin(turn * .pi) * -46)
    pieces["grave"] = Self.turn(word["grave"] ?? [], into: mark["grave"] ?? [], turn).map { $0 + hop }

    var drawing = Self.outlines(of: pieces)
    let ring = Self.mix(word["oc"], mark["oc"], move)
    guard let iHome = Self.mix(word["im"], mark["im"], move).first, !ring.isEmpty else { return drawing }
    let oHome = ring[Int((Double(ring.count) * 0.875).rounded())]
    for stroke in Self.looseStrokes {
      let flight = Self.ease((progress - stroke.start - 0.16) / 0.36)
      guard flight < 1, let points = word[stroke.name] else { continue }
      let shrink = Self.ease((progress - stroke.start) / 0.24)
      let last = Double(points.count - 1)
      let shrinksToMiddle = stroke.name.hasSuffix("S") || stroke.name == "uL"
      let kept: ArraySlice<SIMD2<Double>>
      if shrinksToMiddle {
        let half = last / 2 * (1 - shrink)
        kept = points[Int((last / 2 - half).rounded(.down))...Int((last / 2 + half).rounded(.up))]
      } else {
        kept = points[...max(1, Int((last * (1 - shrink)).rounded()))]
      }
      let from = shrinksToMiddle ? points[Int((last / 2).rounded())] : points[0]
      let offset = ((stroke.joinsI ? iHome : oHome) - from) * flight
      var moved = kept.map { $0 + offset }
      // A lone point would draw nothing.
      if moved.count == 1 { moved.append(moved[0] + SIMD2(0.1, 0)) }
      drawing.strokes.append((Self.path(moved), Self.strokeWidth * (1 - 0.22 * shrink)))
    }
    return drawing
  }

  private static func outlines(of pieces: [String: Points]) -> Drawing {
    var drawing = Drawing()
    for names in [["i"], ["b", "bh"], ["u"], ["d", "dh"], ["o", "oh"]] {
      var letter = Path()
      for name in names { if let points = pieces[name] { letter.addPath(path(points, closed: true)) } }
      drawing.letters.append(letter)
    }
    drawing.marks = ["dot", "grave", "acute"].compactMap { pieces[$0].map { path($0, closed: true) } }
    return drawing
  }

  private static func place(
    _ pieces: [String: Points], at letters: [(names: [String], x: Double)], scale: Double
  ) -> [String: Points] {
    var placed: [String: Points] = [:]
    for letter in letters {
      for name in letter.names {
        placed[name] = pieces[name]?.map { ($0 + SIMD2(letter.x, 0)) * scale }
      }
    }
    let inked = placed.filter { ["i", "dot", "b", "o", "grave", "acute"].contains($0.key) }
    let xs = inked.values.joined().map(\.x)
    let center = ((xs.min() ?? 0) + (xs.max() ?? 0)) / 2
    let shift = SIMD2(size.width / 2 - center, baseline)
    return placed.mapValues { $0.map { $0 + shift } }
  }

  private static func path(_ points: Points, closed: Bool = false) -> Path {
    var path = Path()
    path.addLines(points.map { CGPoint(x: $0.x, y: $0.y) })
    if closed { path.closeSubpath() }
    return path
  }

  private static func ease(_ value: Double) -> Double {
    let value = min(1, max(0, value))
    return value < 0.5 ? 4 * value * value * value : 1 - pow(-2 * value + 2, 3) / 2
  }

  private static func mix(_ from: Points?, _ to: Points?, _ amount: Double) -> Points {
    zip(from ?? [], to ?? []).map { $0 + ($1 - $0) * amount }
  }

  /// Turns and stretches one bar into another.
  private static func turn(_ from: Points, into to: Points, _ amount: Double) -> Points {
    guard amount > 0, !from.isEmpty, !to.isEmpty else { return from }
    guard amount < 1 else { return to }
    let (fromCenter, toCenter) = (center(from), center(to))
    let (fromTilt, toTilt) = (tilt(from), tilt(to))
    let level = mix(
      alignedStart(rotate(from.map { $0 - fromCenter }, -fromTilt)),
      alignedStart(rotate(to.map { $0 - toCenter }, -toTilt)), amount)
    let middle = fromCenter + (toCenter - fromCenter) * amount
    return rotate(level, fromTilt + (toTilt - fromTilt) * amount).map { $0 + middle }
  }

  private static func center(_ points: Points) -> SIMD2<Double> {
    points.reduce(.zero, +) / Double(points.count)
  }

  private static func tilt(_ points: Points) -> Double {
    let center = center(points)
    var (xx, yy, xy) = (0.0, 0.0, 0.0)
    for point in points {
      let offset = point - center
      xx += offset.x * offset.x
      yy += offset.y * offset.y
      xy += offset.x * offset.y
    }
    return atan2(2 * xy, xx - yy) / 2
  }

  private static func rotate(_ points: Points, _ angle: Double) -> Points {
    let (sine, cosine) = (sin(angle), cos(angle))
    return points.map { SIMD2($0.x * cosine - $0.y * sine, $0.x * sine + $0.y * cosine) }
  }

  private static func alignedStart(_ points: Points) -> Points {
    let start = points.indices.min { points[$0].x - points[$0].y * 0.2 < points[$1].x - points[$1].y * 0.2 }
    return Points(points[(start ?? 0)...] + points[..<(start ?? 0)])
  }
}

/// Plays the wordmark once, and again when clicked.
struct WordmarkView: View {
  private static let wordmark = Wordmark(
    contentsOf: Bundle.main.url(forResource: "wordmark", withExtension: "json"))

  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @State private var start = Date()
  @State private var isFinished = false

  var body: some View {
    TimelineView(.animation(paused: isFinished || reduceMotion)) { timeline in
      let seconds =
        isFinished || reduceMotion ? .infinity : timeline.date.timeIntervalSince(start)
      Canvas { context, size in
        guard let drawing = Self.wordmark?.drawing(at: seconds) else { return }
        context.scaleBy(x: size.width / Wordmark.size.width, y: size.height / Wordmark.size.height)
        raise(in: context, color: IbudoTheme.foreground) { layer, color in
          for letter in drawing.letters {
            layer.fill(letter, with: .color(color), style: FillStyle(eoFill: true))
          }
          for stroke in drawing.strokes {
            layer.stroke(
              stroke.path, with: .color(color),
              style: StrokeStyle(lineWidth: stroke.width, lineCap: .round, lineJoin: .round))
          }
        }
        raise(in: context, color: IbudoTheme.accent) { layer, color in
          for mark in drawing.marks { layer.fill(mark, with: .color(color)) }
        }
      }
    }
    .aspectRatio(Wordmark.size, contentMode: .fit)
    .contentShape(Rectangle())
    .onTapGesture { play() }
    .onAppear { play() }
    .task(id: start) {
      try? await Task.sleep(for: .seconds(Wordmark.duration))
      if !Task.isCancelled { isFinished = true }
    }
    .accessibilityElement()
    .accessibilityLabel(AppDetails.name)
    .accessibilityAddTraits(.isImage)
  }

  private func play() {
    isFinished = false
    start = Date()
  }

  /// Fills the shapes, then lights their top edges and shades their bottom ones.
  private func raise(
    in context: GraphicsContext, color: Color,
    shapes: @escaping (inout GraphicsContext, Color) -> Void
  ) {
    var context = context
    context.drawLayer { shapes(&$0, color) }
    context.clipToLayer { shapes(&$0, .black) }
    for (light, y) in [(Color.white, 2.0), (Color(red: 0.27, green: 0.09, blue: 0.02), -2.0)] {
      var edge = context
      edge.addFilter(
        .shadow(
          color: light.opacity(0.34), radius: 1.2, y: y, options: [.shadowOnly, .invertsAlpha]))
      edge.drawLayer { shapes(&$0, .black) }
    }
  }
}
