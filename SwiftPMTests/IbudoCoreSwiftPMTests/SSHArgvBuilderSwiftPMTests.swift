import IbudoCore
import Testing

@Suite("SSHArgvBuilderSwiftPMTests")
struct SSHArgvBuilderSwiftPMTests {
  @Test
  func buildsStructuredSystemSSHInvocationForConfigAlias() throws {
    let channel = SSHRemoteCWDChannel()
    let invocation = try SSHArgvBuilder(executablePath: "/usr/bin/ssh")
      .buildInvocation(for: SSHHostIntent(rawHost: "prod-web"))
    let encodedSecret = channel.environmentValue.split(separator: ".")[1]

    #expect(invocation.executable == "/usr/bin/ssh")
    #expect(
      invocation.arguments == [
        "-o", "SendEnv=IBUDO_REMOTE_CWD_CHANNEL",
        "prod-web",
      ])
    #expect(!invocation.arguments.contains(channel.environmentValue))
    #expect(!invocation.arguments.contains(where: { $0.contains(encodedSecret) }))
  }

  @Test
  func buildsSeparateArgumentsForUserPortAndOptions() throws {
    let intent = SSHHostIntent(
      rawHost: "prod-web",
      requestedUser: "deploy",
      requestedPort: 2222,
      requestedOptions: [
        SSHOption(key: "BatchMode", value: "yes"),
        SSHOption(key: "StrictHostKeyChecking", value: "accept-new"),
      ]
    )

    let invocation = try SSHArgvBuilder(executablePath: "/usr/bin/ssh")
      .buildInvocation(for: intent)

    #expect(invocation.executable == "/usr/bin/ssh")
    #expect(
      invocation.arguments == [
        "-l", "deploy",
        "-p", "2222",
        "-o", "BatchMode=yes",
        "-o", "StrictHostKeyChecking=accept-new",
        "-o", "SendEnv=IBUDO_REMOTE_CWD_CHANNEL",
        "prod-web",
      ])
  }

  @Test
  func rejectsEmptyAndOptionLikeHosts() {
    #expect(throws: SSHArgvBuilderError.emptyHost) {
      try SSHArgvBuilder().buildInvocation(for: SSHHostIntent(rawHost: "  "))
    }

    #expect(throws: SSHArgvBuilderError.optionLikeHost("-Jbastion")) {
      try SSHArgvBuilder().buildInvocation(for: SSHHostIntent(rawHost: "-Jbastion"))
    }
  }

  @Test
  func rejectsHostsWithBoundaryWhitespace() {
    #expect(throws: SSHArgvBuilderError.hostHasBoundaryWhitespace(" prod-web ")) {
      try SSHArgvBuilder().buildInvocation(for: SSHHostIntent(rawHost: " prod-web "))
    }
  }

  @Test
  func validatesRequestedPortRange() {
    #expect(throws: SSHArgvBuilderError.invalidPort(0)) {
      try SSHArgvBuilder().buildInvocation(
        for: SSHHostIntent(rawHost: "prod-web", requestedPort: 0)
      )
    }

    #expect(throws: SSHArgvBuilderError.invalidPort(65_536)) {
      try SSHArgvBuilder().buildInvocation(
        for: SSHHostIntent(rawHost: "prod-web", requestedPort: 65_536)
      )
    }
  }

  @Test
  func acceptsBoundaryPortRange() throws {
    let minimumPort = try SSHArgvBuilder().buildInvocation(
      for: SSHHostIntent(rawHost: "prod-web", requestedPort: 1)
    )
    let maximumPort = try SSHArgvBuilder().buildInvocation(
      for: SSHHostIntent(rawHost: "prod-web", requestedPort: 65_535)
    )

    #expect(
      minimumPort.arguments == [
        "-p", "1", "-o", "SendEnv=IBUDO_REMOTE_CWD_CHANNEL", "prod-web",
      ])
    #expect(
      maximumPort.arguments == [
        "-p", "65535", "-o", "SendEnv=IBUDO_REMOTE_CWD_CHANNEL", "prod-web",
      ])
  }
}
