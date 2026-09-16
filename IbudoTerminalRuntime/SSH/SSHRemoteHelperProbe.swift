import Foundation
import IbudoCore

struct SSHRemoteHelperProbe {
  let platform: SSHRemoteHelperPlatform
  let selfCheck: SSHRemoteHelperSelfCheck?
  let selfCheckOutput: Data
  let integrationReady: Bool

  static func decode(_ data: Data) throws -> Self {
    guard data.count <= 64 * 1_024 else {
      throw SSHRemoteHelperBootstrapError.preHandshakeUnavailable
    }
    let fields = data.split(separator: 0, omittingEmptySubsequences: false)
    guard fields.count == 5 || fields.count == 6, fields.last?.isEmpty == true,
      let os = String(data: fields[0], encoding: .utf8),
      let arch = String(data: fields[1], encoding: .utf8),
      let home = String(data: fields[2], encoding: .utf8),
      home.hasPrefix("/"), home.utf8.count <= 4_096
    else {
      throw SSHRemoteHelperBootstrapError.preHandshakeUnavailable
    }
    let platform: SSHRemoteHelperPlatform
    switch (os, arch) {
    case ("Linux", "x86_64"), ("Linux", "amd64"):
      platform = .linuxAMD64
    case ("Linux", "aarch64"), ("Linux", "arm64"):
      platform = .linuxARM64
    case ("Darwin", "arm64"):
      platform = .darwinARM64
    default:
      throw SSHRemoteHelperBootstrapError.unsupportedPlatform
    }
    let readiness = fields.count == 6 ? String(data: fields[4], encoding: .utf8) : "0"
    guard readiness == "0" || readiness == "1" else {
      throw SSHRemoteHelperBootstrapError.preHandshakeUnavailable
    }
    let rawCheck = Data(fields[3])
    let check = rawCheck.isEmpty ? nil : try? decodeSelfCheck(rawCheck)
    return Self(
      platform: platform, selfCheck: check, selfCheckOutput: rawCheck,
      integrationReady: readiness == "1")
  }

  private static func decodeSelfCheck(_ data: Data) throws -> SSHRemoteHelperSelfCheck {
    guard let object = try JSONSerialization.jsonObject(with: data) as? [String: Any],
      Set(object.keys) == [
        "helperName", "helperVersion", "protocolVersion", "platform", "buildDigest",
        "capabilities",
      ]
    else {
      throw SSHRemoteHelperBootstrapError.preHandshakeUnavailable
    }
    do {
      return try JSONDecoder().decode(SSHRemoteHelperSelfCheck.self, from: data)
    } catch {
      throw SSHRemoteHelperBootstrapError.preHandshakeUnavailable
    }
  }
}

extension SSHRemoteHelperProbe {
  static func command(
    catalog: SSHRemoteHelperVerifiedCatalog, checkIntegration: Bool
  ) throws -> SSHRemoteHelperShellCommand {
    var arguments = [catalog.manifest.appVersion]
    if checkIntegration {
      for platform in SSHRemoteHelperPlatform.allCases {
        guard let artifact = try? catalog.select(platform: platform) else { continue }
        let expected = SSHRemoteHelperExpectation(selection: artifact.selection)
        arguments += [platform.rawValue, artifact.selection.sha256, expected.canonicalSelfCheck]
      }
    }
    return try SSHRemoteHelperShellCommand(script: script, arguments: arguments)
  }

  static let script = """
    set -f
    \(SSHRemoteShellIntegrationBootstrap.readinessFunction)
    os=$(uname -s) || exit 1
    arch=$(uname -m) || exit 1
    case "$os:$arch" in
      Linux:x86_64|Linux:amd64) platform=linux-amd64 ;;
      Linux:aarch64|Linux:arm64) platform=linux-arm64 ;;
      Darwin:arm64) platform=darwin-arm64 ;;
      *) platform=unsupported ;;
    esac
    home=${HOME-}
    case "$home" in /*) ;; *) exit 1 ;; esac
    for directory in "$home/.ibudo" "$home/.ibudo/bin" "$home/.ibudo/bin/ibudo-remote" "$home/.ibudo/bin/ibudo-remote/$1" "$home/.ibudo/bin/ibudo-remote/$1/$platform"; do
      if [ -e "$directory" ]; then
        [ -d "$directory" ] && [ ! -L "$directory" ] || exit 1
      fi
    done
    printf '%s\\0%s\\0%s\\0' "$os" "$arch" "$home"
    version=$1
    directory="$home/.ibudo/bin/ibudo-remote/$version/$platform"
    installed="$directory/ibudo-remote"
    captured=
    if [ -f "$installed" ] && [ ! -L "$installed" ] && [ -x "$installed" ]; then
      captured=$("$installed" self-check --format json 2>/dev/null; status=$?; printf '__ibudo_probe_status_%s' "$status")
      marker=__ibudo_probe_status_0
      case "$captured" in
        *"$marker") printf '%s' "${captured%"$marker"}" ;;
      esac
    fi
    ready=0
    shift
    while [ "$#" -ge 3 ]; do
      if [ "$1" = "$platform" ]; then
        digest=$2
        expected_self_check=$3
        expected_probe="$expected_self_check
    __ibudo_probe_status_0"
        if [ "$captured" = "$expected_probe" ] && integration_ready; then ready=1; fi
        break
      fi
      shift 3
    done
    printf '\\0%s\\0' "$ready"
    """

}
