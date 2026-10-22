package remotegithub

import (
	"context"
	"strconv"
	"strings"
	"time"

	"ibudo-remote/internal/remotegit"
)

func (s *Service) inspect(ctx context.Context, w *workflow, request remotegit.Request) remotegit.Result {
	if !validHost(request.Host) {
		return failure("invalidRequest")
	}
	host := request.Host
	if request.ResolveSSH {
		if request.SSHPort < 0 || request.SSHPort > 65535 || strings.ContainsAny(request.SSHUser, "\x00\r\n@ ") || strings.HasPrefix(request.SSHUser, "-") {
			return failure("invalidRequest")
		}
		path := executable("ssh", w.environment, w.root)
		if path == "" {
			return failure("environmentUnavailable")
		}
		args := []string{"-G"}
		if request.SSHPort > 0 {
			args = append(args, "-p", strconv.Itoa(request.SSHPort))
		}
		if request.SSHUser != "" {
			args = append(args, "-l", request.SSHUser)
		}
		args = append(args, "--", request.Host)
		data, err := privateProcess(ctx, path, args, w.environment, w.root, false, 256*1024)
		if err != nil {
			return failure("environmentUnavailable")
		}
		host = ""
		for _, line := range strings.Split(string(data), "\n") {
			fields := strings.Fields(line)
			if len(fields) == 2 && fields[0] == "hostname" && validHost(strings.ToLower(fields[1])) {
				host = strings.ToLower(fields[1])
				break
			}
		}
		if host == "" {
			return failure("environmentUnavailable")
		}
	}
	configured := strings.ToLower(w.environment["GH_HOST"])
	if !validHost(configured) {
		configured = ""
	}
	present := false
	// Known hosts and explicitly configured enterprise hosts do not require a
	// keyring probe to establish GitHub identity. Token-only sessions stay usable
	// even when a credential store is locked or unavailable.
	if !cloudHost(host) && host != configured {
		probe, cancel := context.WithTimeout(ctx, time.Second)
		_, code := storedToken(probe, w.environment, w.root, host)
		cancel()
		present = code == ""
	}

	return remotegit.Result{Hostname: host, HasStoredLogin: &present, ConfiguredHost: configured}
}
