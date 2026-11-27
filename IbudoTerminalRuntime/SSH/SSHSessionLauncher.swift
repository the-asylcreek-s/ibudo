import Foundation
import IbudoCore

enum SSHSessionLauncher {
  /// The remote launcher runs an `ibudo.session` for one of `helperDigests` at
  /// once, so a session started during a helper update does not race the
  /// install and run the previous launcher. It waits for one only while an
  /// install is visible (the bootstrap lock or an upload candidate changed in
  /// the last 2 minutes, so one a killed install left behind is ignored): an older
  /// compatible launcher runs 3 seconds after the install was last seen, and
  /// 20 seconds after start at the latest, so a failed or absent install
  /// keeps the old integration. No digests means any compatible launcher is
  /// current. sshclient/scripts/session.sh must stay byte-identical.
  static func invocation(
    _ base: SSHInvocation, locator: String, helperDigests: [String] = []
  ) -> SSHInvocation {
    var invocation = base
    invocation.arguments.insert("-tt", at: 0)
    let arguments = ([locator] + helperDigests).map(quote).joined(separator: " ")
    invocation.arguments.append("exec /bin/sh -c \(quote(script)) sh \(arguments)")
    return invocation
  }

  private static func quote(_ value: String) -> String {
    "'" + value.replacingOccurrences(of: "'", with: "'\"'\"'") + "'"
  }

  private static let script = """
    unset IBUDO_REMOTE_CWD_CHANNEL
    locator=$1
    shift
    launcher="$HOME/.ibudo/shell-integration/ibudo.session"
    uid=$(id -u)
    started=$(date +%s)
    deadline=$((started + 30))
    installing=$started
    while [ "$(date +%s)" -lt "$deadline" ]; do
      now=$(date +%s)
      if [ -n "$(find "$HOME/.ibudo/.shell-integration-bootstrap.lock" "$HOME"/.ibudo/bin/ibudo-remote/*/*/ibudo-upload-* -prune -mmin -2 2>/dev/null | head -n 1)" ]; then
        installing=$now
      fi
      if [ -f "$launcher" ] && [ ! -L "$launcher" ] && \
    grep -q '^IBUDO_SESSION_BOOTSTRAP_VERSION=3$' "$launcher" && \
    [ "$(find "$HOME/.ibudo/shell-integration" -prune -type d -user "$uid" -perm 0700 -exec printf x \\; 2>/dev/null)" = x ] && \
    [ "$(find "$launcher" -prune -type f -user "$uid" -perm 0600 -exec printf x \\; 2>/dev/null)" = x ]; then
        current=
        [ "$#" -gt 0 ] || current=1
        for digest do
          if grep -qF "/ibudo-remote-$digest'" "$launcher"; then current=1; break; fi
        done
        if [ -n "$current" ] || [ "$now" -ge $((installing + 3)) ] || [ "$now" -ge $((started + 20)) ]; then
          exec /bin/sh "$launcher" "$locator" "$deadline"
        fi
      fi
      sleep 0.1
    done
    exec "${SHELL:-/bin/sh}" -l
    """
}
