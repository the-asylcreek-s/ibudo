import IbudoCore

extension TerminalConfigOverride {
  /// Family, size and weight in that order; only what the plan sets.
  public static func fontOverrides(_ plan: TerminalFontPlan) -> [TerminalConfigOverride] {
    var overrides: [TerminalConfigOverride] = []
    if let family = plan.family { overrides.append(.fontFamily(family)) }
    if let size = plan.size { overrides.append(.fontSize(size)) }
    if let weight = plan.weight { overrides.append(.fontWeight(weight)) }
    return overrides
  }
}
