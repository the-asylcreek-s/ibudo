import Foundation

/// An sRGB colour with 8-bit channels, written as a hex string (`#rrggbb` or `#rrggbbaa`).
public struct ThemeColor: Hashable, Sendable, Codable {
  public var red: UInt8
  public var green: UInt8
  public var blue: UInt8
  public var alpha: UInt8

  public init(red: UInt8, green: UInt8, blue: UInt8, alpha: UInt8 = 255) {
    self.red = red
    self.green = green
    self.blue = blue
    self.alpha = alpha
  }

  /// Accepts `#RGB`, `#RGBA`, `#RRGGBB` and `#RRGGBBAA`; the `#` is optional and case is ignored.
  public init?(hex: String) {
    var digits = Substring(hex)
    if digits.hasPrefix("#") { digits = digits.dropFirst() }
    guard digits.allSatisfy(\.isHexDigit) else { return nil }
    let nibbles = digits.compactMap(\.hexDigitValue).map { UInt8($0) }
    switch nibbles.count {
    case 3, 4:
      self.init(
        red: nibbles[0] * 17, green: nibbles[1] * 17, blue: nibbles[2] * 17,
        alpha: nibbles.count == 4 ? nibbles[3] * 17 : 255)
    case 6, 8:
      self.init(
        red: nibbles[0] << 4 | nibbles[1], green: nibbles[2] << 4 | nibbles[3],
        blue: nibbles[4] << 4 | nibbles[5],
        alpha: nibbles.count == 8 ? nibbles[6] << 4 | nibbles[7] : 255)
    default:
      return nil
    }
  }

  /// `#rrggbb`, or `#rrggbbaa` when the colour is not fully opaque.
  public var hex: String {
    let base = String(format: "#%02x%02x%02x", red, green, blue)
    return alpha == 255 ? base : base + String(format: "%02x", alpha)
  }

  public init(from decoder: Decoder) throws {
    let container = try decoder.singleValueContainer()
    let string = try container.decode(String.self)
    guard let color = ThemeColor(hex: string) else {
      throw DecodingError.dataCorruptedError(
        in: container, debugDescription: "Invalid colour string: \(string)")
    }
    self = color
  }

  public func encode(to encoder: Encoder) throws {
    var container = encoder.singleValueContainer()
    try container.encode(hex)
  }
}
