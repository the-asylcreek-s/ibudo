import Darwin

enum DuplicateAppLaunch {
  static func isOtherRunningInstance(
    processIdentifier: pid_t, isTerminated: Bool, currentProcessIdentifier: pid_t
  ) -> Bool {
    processIdentifier != currentProcessIdentifier && !isTerminated
  }
}
