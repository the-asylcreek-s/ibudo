import Foundation
import IbudoCore

enum SSHRemoteShellIntegrationBootstrap {
  static func request(
    selection: SSHRemoteHelperSelection,
    canonicalSelfCheck: String,
    nonce: String
  ) throws -> SSHRemoteHelperProcessRequest {
    let command = try SSHRemoteHelperShellCommand(
      script: script,
      arguments: [
        selection.appVersion,
        selection.platform.rawValue,
        selection.sha256,
        canonicalSelfCheck,
        nonce,
      ]
    )
    return SSHRemoteHelperProcessRequest(role: .bootstrap, shellCommand: command)
  }

  static let readinessFunction = """
    integration_ready() {
      uid=$(id -u) || return 1
      integration="$home/.ibudo/shell-integration"
      lock="$home/.ibudo/.shell-integration-bootstrap.lock"
      [ ! -e "$lock" ] && [ ! -L "$lock" ] || return 1
      for checked in "$home/.ibudo" "$home/.ibudo/bin" "$home/.ibudo/bin/ibudo-remote" "$home/.ibudo/bin/ibudo-remote/$version" "$directory" "$integration"; do
        [ -d "$checked" ] && [ ! -L "$checked" ] || return 1
        mode=$(find "$checked" -prune -type d -user "$uid" -perm 0700 -exec printf x \\;) || return 1
        [ "$mode" = x ] || return 1
      done
      reporter="$directory/ibudo-remote-$digest"
      for checked in "$installed" "$reporter"; do
        [ -f "$checked" ] && [ ! -L "$checked" ] && [ -x "$checked" ] || return 1
        mode=$(find "$checked" -prune -type f -user "$uid" -perm 0755 -exec printf x \\;) || return 1
        [ "$mode" = x ] || return 1
      done
      actual=$("$reporter" self-check --format json 2>/dev/null; status=$?; printf '__ibudo_status_%s' "$status")
      expected="$expected_self_check
    __ibudo_status_0"
      [ "$actual" = "$expected" ] || return 1
      for shell in bash zsh session; do
        target="$integration/ibudo.$shell"
        [ -f "$target" ] && [ ! -L "$target" ] || return 1
        mode=$(find "$target" -prune -type f -user "$uid" -perm 0600 -exec printf x \\;) || return 1
        [ "$mode" = x ] || return 1
        size=$(wc -c < "$target") || return 1
        [ "$size" -le 65536 ] || return 1
        rendered=$(printf '%s\\0%s\\0' "$shell" "$reporter" | "$reporter" internal-render-shell-integration 2>/dev/null; status=$?; printf '__ibudo_status_%s' "$status")
        case "$rendered" in *__ibudo_status_0) ;; *) return 1 ;; esac
        printf '%s' "${rendered%__ibudo_status_0}" | cmp - "$target" >/dev/null 2>&1 || return 1
      done
      [ ! -e "$lock" ] && [ ! -L "$lock" ]
    }
    """

  private static let script = """
    set -f
    directory="$HOME/.ibudo/bin/ibudo-remote/$1/$2"
    installed="$directory/ibudo-remote"
    reporter="$directory/ibudo-remote-$3"
    reporter_temp="$directory/.ibudo-remote-$3-$5.tmp"
    integration="$HOME/.ibudo/shell-integration"
    bash_target="$integration/ibudo.bash"
    zsh_target="$integration/ibudo.zsh"
    session_target="$integration/ibudo.session"
    bash_temp="$integration/.ibudo.bash-$5.tmp"
    zsh_temp="$integration/.ibudo.zsh-$5.tmp"
    session_temp="$integration/.ibudo.session-$5.tmp"
    bash_backup="$integration/.ibudo.bash-$5.old"
    zsh_backup="$integration/.ibudo.zsh-$5.old"
    session_backup="$integration/.ibudo.session-$5.old"
    lock="$HOME/.ibudo/.shell-integration-bootstrap.lock"
    lock_nonce=$5
    lock_identity="$lock_nonce:$$"
    marker_temp="$lock/.owner-$lock_nonce.tmp"
    release_path="$HOME/.ibudo/.shell-integration-bootstrap.release-$lock_nonce"
    expected_self_check=$4
    had_bash=0
    had_zsh=0
    had_session=0
    installed_bash=0
    installed_zsh=0
    installed_session=0
    created_reporter=0
    created_integration=0
    commit_started=0
    transaction_committed=0
    lock_owned=0
    lock_phase=none
    owned_lock_path=
    marker_temp_started=0
    marker_rename_started=0
    arm_signal_traps() {
      trap 'cleanup; exit 1' 1 2 3 15
    }
    validate_owned_marker() {
      owned_marker="$owned_lock_path/owner"
      [ -f "$owned_marker" ] && [ ! -L "$owned_marker" ] || return 1
      marker_mode=$(find "$owned_marker" -prune -type f -user "$uid" -perm 0600 -exec printf x \\;) || return 1
      [ "$marker_mode" = x ] || return 1
      marker=$(cat "$owned_marker") || return 1
      [ "$marker" = "$lock_identity" ]
    }
    cleanup_acquiring_lock() {
      trap '' 1 2 3 15
      acquisition_failed=0
      if [ "$marker_temp_started" -eq 1 ] && { [ -e "$marker_temp" ] || [ -L "$marker_temp" ]; }; then
        if [ -f "$marker_temp" ] && [ ! -L "$marker_temp" ]; then rm -f "$marker_temp" || acquisition_failed=1; else acquisition_failed=1; fi
      fi
      lock_marker="$lock/owner"
      if [ "$marker_rename_started" -eq 1 ] && { [ -e "$lock_marker" ] || [ -L "$lock_marker" ]; }; then
        if [ -f "$lock_marker" ] && [ ! -L "$lock_marker" ]; then
          marker=$(cat "$lock_marker") || acquisition_failed=1
          if [ "$marker" = "$lock_identity" ]; then rm -f "$lock_marker" || acquisition_failed=1; else acquisition_failed=1; fi
        else
          acquisition_failed=1
        fi
      fi
      if [ "$acquisition_failed" -eq 0 ] && rmdir "$lock"; then
        lock_owned=0
        lock_phase=none
        owned_lock_path=
        return 0
      fi
      return 1
    }
    release_lock() {
      [ "$lock_owned" -eq 1 ] || return 0
      trap '' 1 2 3 15
      if [ "$owned_lock_path" = "$lock" ]; then
        if ! validate_owned_marker; then arm_signal_traps; return 1; fi
        if [ -e "$release_path" ] || [ -L "$release_path" ]; then arm_signal_traps; return 1; fi
        if ! mv "$lock" "$release_path"; then arm_signal_traps; return 1; fi
        owned_lock_path=$release_path
        lock_phase=releasing
      fi
      owned_marker="$owned_lock_path/owner"
      if [ -e "$owned_marker" ] || [ -L "$owned_marker" ]; then
        if ! validate_owned_marker; then arm_signal_traps; return 1; fi
        if ! rm -f "$owned_marker"; then arm_signal_traps; return 1; fi
      elif [ "$owned_lock_path" != "$release_path" ]; then
        arm_signal_traps
        return 1
      fi
      if ! rmdir "$owned_lock_path"; then arm_signal_traps; return 1; fi
      owned_lock_path=
      lock_owned=0
      lock_phase=none
      arm_signal_traps
      return 0
    }
    cleanup() {
      trap - 0 1 2 3 15
      if [ "$lock_phase" = acquiring ]; then
        cleanup_acquiring_lock
      elif [ "$lock_owned" -eq 1 ]; then
        if [ "$transaction_committed" -eq 0 ]; then
          rm -f "$reporter_temp" "$bash_temp" "$zsh_temp" "$session_temp"
          if [ "$commit_started" -eq 1 ]; then
            if [ "$had_bash" -eq 1 ]; then rm -f "$bash_target"; mv -f "$bash_backup" "$bash_target"; elif [ "$installed_bash" -eq 1 ]; then rm -f "$bash_target"; fi
            if [ "$had_zsh" -eq 1 ]; then rm -f "$zsh_target"; mv -f "$zsh_backup" "$zsh_target"; elif [ "$installed_zsh" -eq 1 ]; then rm -f "$zsh_target"; fi
            if [ "$had_session" -eq 1 ]; then rm -f "$session_target"; mv -f "$session_backup" "$session_target"; elif [ "$installed_session" -eq 1 ]; then rm -f "$session_target"; fi
          fi
          rm -f "$bash_backup" "$zsh_backup" "$session_backup"
          if [ "$created_reporter" -eq 1 ] && [ -f "$reporter" ] && [ ! -L "$reporter" ]; then
            actual=$("$reporter" self-check --format json; status=$?; printf '__ibudo_status_%s' "$status")
            expected="$expected_self_check
    __ibudo_status_0"
            [ "$actual" != "$expected" ] || rm -f "$reporter"
          fi
          [ "$created_integration" -eq 0 ] || rmdir "$integration" 2>/dev/null || true
        fi
        release_lock
      fi
    }
    trap 'cleanup' 0
    arm_signal_traps
    for checked in "$HOME/.ibudo" "$HOME/.ibudo/bin" "$HOME/.ibudo/bin/ibudo-remote" "$HOME/.ibudo/bin/ibudo-remote/$1" "$directory"; do
      [ -d "$checked" ] && [ ! -L "$checked" ] || exit 1
    done
    [ -f "$installed" ] && [ ! -L "$installed" ] && [ -x "$installed" ] || exit 1
    umask 077
    uid=$(id -u) || exit 1
    for checked in "$HOME/.ibudo" "$HOME/.ibudo/bin" "$HOME/.ibudo/bin/ibudo-remote" "$HOME/.ibudo/bin/ibudo-remote/$1" "$directory"; do
      owned=$(find "$checked" -prune -type d -user "$uid" -exec printf x \\;) || exit 1
      [ "$owned" = x ] || exit 1
      chmod 700 "$checked" || exit 1
      mode=$(find "$checked" -prune -type d -user "$uid" -perm 0700 -exec printf x \\;) || exit 1
      [ "$mode" = x ] || exit 1
    done
    [ ! -e "$release_path" ] && [ ! -L "$release_path" ] || exit 1
    # A SIGKILL, reboot or OOM kill leaves the lock behind. It is abandoned when it
    # is older than any install and its owner pid is gone; a lock without an owner
    # was killed while being acquired.
    lock_is_abandoned() {
      old=$(find "$1" -prune -type d -user "$uid" -mmin +2 -exec printf x \\;) || return 1
      [ "$old" = x ] || return 1
      if [ -e "$1/owner" ] || [ -L "$1/owner" ]; then
        [ -f "$1/owner" ] && [ ! -L "$1/owner" ] || return 1
        owner=$(cat "$1/owner") || return 1
        owner_pid=${owner##*:}
        case "$owner_pid" in ''|*[!0-9]*) return 1 ;; esac
        ! kill -0 "$owner_pid" 2>/dev/null || return 1
      fi
    }
    recover_abandoned_lock() {
      # Recoverers serialize on this short-lived mutex. Only a recoverer removes a
      # dead owner's lock and acquirers cannot replace a lock that still exists,
      # so the checked lock is the one moved aside. Reclaiming a killed recoverer's
      # mutex is not atomic: two recoverers racing on it can both get in.
      recovering="$HOME/.ibudo/.shell-integration-bootstrap.recover"
      if ! mkdir "$recovering" 2>/dev/null; then
        # A recoverer killed mid-recovery leaves the mutex behind.
        stale=$(find "$recovering" -prune -type d -user "$uid" -mmin +2 -exec printf x \\;) || return 1
        [ "$stale" = x ] && rmdir "$recovering" && mkdir "$recovering" || return 1
      fi
      recovered=0
      abandoned="$HOME/.ibudo/.shell-integration-bootstrap.abandoned-$lock_nonce"
      if [ -d "$lock" ] && [ ! -L "$lock" ] && lock_is_abandoned "$lock" && \\
        [ ! -e "$abandoned" ] && [ ! -L "$abandoned" ] && mv "$lock" "$abandoned"; then
        rm -rf "$abandoned"
        recovered=1
      fi
      rmdir "$recovering"
      [ "$recovered" -eq 1 ]
    }
    trap '' 1 2 3 15
    if ! mkdir "$lock"; then
      if ! recover_abandoned_lock || ! mkdir "$lock"; then arm_signal_traps; exit 1; fi
    fi
    lock_owned=1
    lock_phase=acquiring
    owned_lock_path=$lock
    chmod 700 "$lock" || exit 1
    lock_mode=$(find "$lock" -prune -type d -user "$uid" -perm 0700 -exec printf x \\;) || exit 1
    [ "$lock_mode" = x ] || exit 1
    [ ! -e "$marker_temp" ] && [ ! -L "$marker_temp" ] || exit 1
    marker_temp_started=1
    printf '%s\n' "$lock_identity" | dd of="$marker_temp" 2>/dev/null || exit 1
    chmod 600 "$marker_temp" || exit 1
    marker_mode=$(find "$marker_temp" -prune -type f -user "$uid" -perm 0600 -exec printf x \\;) || exit 1
    [ "$marker_mode" = x ] || exit 1
    marker=$(cat "$marker_temp") || exit 1
    [ "$marker" = "$lock_identity" ] || exit 1
    lock_marker="$owned_lock_path/owner"
    marker_rename_started=1
    mv "$marker_temp" "$lock_marker" || exit 1
    validate_owned_marker || exit 1
    lock_phase=validated
    arm_signal_traps
    if [ -e "$reporter" ] || [ -L "$reporter" ]; then
      [ -f "$reporter" ] && [ ! -L "$reporter" ] && [ -x "$reporter" ] || exit 1
    else
      [ ! -e "$reporter_temp" ] && [ ! -L "$reporter_temp" ] || exit 1
      cp "$installed" "$reporter_temp" || exit 1
      chmod 700 "$reporter_temp" || exit 1
      actual=$("$reporter_temp" self-check --format json; status=$?; printf '__ibudo_status_%s' "$status")
      expected="$expected_self_check
    __ibudo_status_0"
      [ "$actual" = "$expected" ] || exit 1
      chmod 755 "$reporter_temp" || exit 1
      mv "$reporter_temp" "$reporter" || exit 1
      created_reporter=1
    fi
    actual=$("$reporter" self-check --format json; status=$?; printf '__ibudo_status_%s' "$status")
    expected="$expected_self_check
    __ibudo_status_0"
    [ "$actual" = "$expected" ] || exit 1
    if [ -e "$integration" ] || [ -L "$integration" ]; then
      [ -d "$integration" ] && [ ! -L "$integration" ] || exit 1
    else
      mkdir "$integration" || exit 1
      chmod 700 "$integration" || exit 1
      created_integration=1
    fi
    mode=$(find "$integration" -prune -type d -user "$uid" -perm 0700 -exec printf x \\;) || exit 1
    [ "$mode" = x ] || exit 1
    for target in "$bash_target" "$zsh_target" "$session_target"; do
      if [ -e "$target" ] || [ -L "$target" ]; then
        [ -f "$target" ] && [ ! -L "$target" ] || exit 1
        mode=$(find "$target" -prune -type f -user "$uid" -perm 0600 -exec printf x \\;) || exit 1
        [ "$mode" = x ] || exit 1
      fi
    done
    printf 'bash\\0%s\\0' "$reporter" | "$reporter" internal-render-shell-integration > "$bash_temp" || exit 1
    chmod 600 "$bash_temp" || exit 1
    printf 'zsh\\0%s\\0' "$reporter" | "$reporter" internal-render-shell-integration > "$zsh_temp" || exit 1
    chmod 600 "$zsh_temp" || exit 1
    printf 'session\\0%s\\0' "$reporter" | "$reporter" internal-render-shell-integration > "$session_temp" || exit 1
    chmod 600 "$session_temp" || exit 1
    commit_started=1
    if [ -e "$bash_target" ]; then mv "$bash_target" "$bash_backup" || exit 1; had_bash=1; fi
    if [ -e "$zsh_target" ]; then mv "$zsh_target" "$zsh_backup" || exit 1; had_zsh=1; fi
    if [ -e "$session_target" ]; then mv "$session_target" "$session_backup" || exit 1; had_session=1; fi
    mv "$bash_temp" "$bash_target" || exit 1
    installed_bash=1
    mv "$zsh_temp" "$zsh_target" || exit 1
    installed_zsh=1
    mv "$session_temp" "$session_target" || exit 1
    installed_session=1
    commit_started=0
    rm -f "$bash_backup" "$zsh_backup" "$session_backup"
    transaction_committed=1
    release_lock || exit 1
    trap - 0 1 2 3 15
    exit 0
    """
}

extension SSHRemoteHelperBootstrapCoordinator {
  func installShellIntegrationBestEffort(
    selection: SSHRemoteHelperSelection,
    expected: SSHRemoteHelperExpectation,
    nonce: String
  ) async {
    let start = ContinuousClock.now
    diagnosticHandler(
      SSHRemoteCapabilityDiagnosticEvent(
        operation: .installShellIntegration, role: .bootstrap, state: .bootstrapping,
        result: .started))
    do {
      try Task.checkCancellation()
      let request = try SSHRemoteShellIntegrationBootstrap.request(
        selection: selection, canonicalSelfCheck: expected.canonicalSelfCheck, nonce: nonce)
      let output = try await executor.run(request)
      try Task.checkCancellation()
      guard output.stdout.isEmpty else {
        throw SSHRemoteHelperBootstrapError.preHandshakeUnavailable
      }
      diagnosticHandler(
        SSHRemoteCapabilityDiagnosticEvent(
          operation: .installShellIntegration, role: .bootstrap, state: .bootstrapping,
          result: .succeeded, durationMilliseconds: SSHRemoteCapabilityDiagnosticEvent.elapsedMilliseconds(since: start)))
    } catch {
      let cancelled = error is CancellationError || Task.isCancelled
      diagnosticHandler(
        SSHRemoteCapabilityDiagnosticEvent(
          operation: .installShellIntegration, role: .bootstrap, state: .bootstrapping,
          result: cancelled ? .cancelled : .failed,
          diagnostic: cancelled ? nil : Self.diagnostic(for: Self.bootstrapError(for: error)),
          durationMilliseconds: SSHRemoteCapabilityDiagnosticEvent.elapsedMilliseconds(since: start)))
    }
  }
}
