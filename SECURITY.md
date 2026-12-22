# Security policy

## Supported versions

Security fixes are applied to the latest release built from `main`.

## Reporting a vulnerability

Please do not report security vulnerabilities through public GitHub issues.

Instead, report them privately using [GitHub Private Vulnerability Reporting](https://github.com/the-asylcreek-s/ibudo/security/advisories/new).

Include as much of the following as you can:

- Version details (click the version line in **About ibùdó** to copy app, server, and macOS versions)
- A clear description of the issue and potential impact
- Steps to reproduce or a minimal proof of concept

You will receive an acknowledgement as soon as possible, and we will coordinate on a fix before any public disclosure.

## Scope

Security reports are especially relevant for:

- SSH session handling, host trust, and Keychain-backed credential storage
- Local and remote terminal server sockets, peer authentication, and remote helper deployment
- Sandboxed local Git reads and external command execution
- Auto-update verification via Sparkle
- Local control sockets and tool integrations (`nvim`, `tmux`)
