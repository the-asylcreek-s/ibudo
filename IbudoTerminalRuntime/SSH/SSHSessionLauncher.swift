import Foundation
import IbudoCore

enum SSHSessionLauncher {
  static func invocation(_ base: SSHInvocation, locator: String) -> SSHInvocation {
    var invocation = base
    invocation.arguments.insert("-tt", at: 0)
    invocation.arguments.append(
      "exec /bin/sh -c \(quote(script)) sh \(quote(locator))"
    )
    return invocation
  }

  private static func quote(_ value: String) -> String {
    "'" + value.replacingOccurrences(of: "'", with: "'\"'\"'") + "'"
  }

  private static let script = """
    unset IBUDO_REMOTE_CWD_CHANNEL
    launcher="$HOME/.ibudo/shell-integration/ibudo.session"
    uid=$(id -u)
    deadline=$(($(date +%s) + 30))
    while [ "$(date +%s)" -lt "$deadline" ]; do
      if [ -f "$launcher" ] && [ ! -L "$launcher" ] && \
    grep -q '^IBUDO_SESSION_BOOTSTRAP_VERSION=3$' "$launcher" && \
    [ "$(find "$HOME/.ibudo/shell-integration" -prune -type d -user "$uid" -perm 0700 -exec printf x \\; 2>/dev/null)" = x ] && \
    [ "$(find "$launcher" -prune -type f -user "$uid" -perm 0600 -exec printf x \\; 2>/dev/null)" = x ]; then
        exec /bin/sh "$launcher" "$1" "$deadline"
      fi
      sleep 0.1
    done
    exec "${SHELL:-/bin/sh}" -l
    """
}
