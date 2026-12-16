package server

import (
	"errors"
	"log"
	"os"
	"os/exec"
	"path/filepath"
	"slices"
	"strings"
	"sync"
	"syscall"

	"github.com/creack/pty"
	"ibudo-remote/hosttools"
)

type hostToolInstallation struct {
	mu     sync.Mutex
	helper string
}

func (s *server) ownerResources() string {
	if s.resourcesRoot != "" {
		return s.resourcesRoot
	}
	if gui := containingOwnerGUI(); gui != "" {
		return filepath.Join(gui, "Contents", "Resources")
	}
	return s.serverBundleResources()
}

func (s *server) serverBundleResources() string {
	executable, err := os.Executable()
	if err != nil {
		return ""
	}
	return bundleResources(executable)
}

func bundleResources(executable string) string {
	if filepath.Base(filepath.Dir(executable)) != "MacOS" {
		return ""
	}
	return filepath.Join(filepath.Dir(filepath.Dir(executable)), "Resources")
}

func (s *server) prepareHostTools(r request, cmd *exec.Cmd) *hosttools.Session {
	dual := !r.HostDefaults && r.Environment["IBUDO_SOCKET_PATH"] != ""
	cmd.Env = slices.DeleteFunc(cmd.Env, func(entry string) bool {
		return strings.HasPrefix(entry, "IBUDO_REMOTE_TOOL_")
	})
	if !r.HostDefaults && !dual {
		return nil
	}
	resources := s.ownerResources()
	if resources == "" {
		return nil
	}
	home, err := s.userHomeDir()
	if err != nil {
		return nil
	}
	bundle := s.serverBundleResources()
	if s.resourcesRoot != "" {
		bundle = s.resourcesRoot
	}
	if bundle == "" {
		return nil
	}
	executable, _ := os.Executable()
	debug := s.debugTools || filepath.Base(executable) == "IbudoDebugServer"
	installation := &s.hostToolInstallation
	installation.mu.Lock()
	if installation.helper == "" {
		installation.helper, err = hosttools.Install(resources, filepath.Join(bundle, "host-tool-helper"), home, debug)
	}
	helper := installation.helper
	installation.mu.Unlock()
	if err != nil {
		log.Printf("owner tool integration installation unavailable: %v", err)
		return nil
	}
	var forwardEditorRequest hosttools.EditorRequestForwarder
	if s.host != nil {
		forwardEditorRequest = func(session *hosttools.Session, request hosttools.Request) (any, error) {
			var code string
			if request.Method == hosttools.OpenInIbudoMethod {
				code = s.openHostToolFile(r.TerminalID, session, request)
			} else {
				code = s.appendHostToolComment(r.TerminalID, session, cmd.Dir, request)
			}
			if code != "" {
				return nil, errors.New(code)
			}
			return map[string]string{"status": "ok"}, nil
		}
	}
	tools, err := hosttools.Start(home, helper, debug, dual, s.toolDiscoveryEnabled(), r.TerminalID, s.id, forwardEditorRequest)
	if err != nil {
		log.Printf("owner tool ingress unavailable: %v", err)
		return nil
	}
	if s.host != nil {
		tools.SetOnChange(s.host.notifyToolsChanged)
	}
	cmd.Env = append(cmd.Env, tools.Environment()...)
	if debug {
		cmd.Env = append(cmd.Env, hosttools.DebugEnvironmentKey+"=1")
	}
	return tools
}

func startOwnerToolPTY(cmd *exec.Cmd, size *pty.Winsize) (master, slave *os.File, err error) {
	master, slave, err = pty.Open()
	if err != nil {
		return nil, nil, err
	}
	if err = pty.Setsize(master, size); err == nil {
		cmd.Stdin, cmd.Stdout, cmd.Stderr = slave, slave, slave
		cmd.SysProcAttr = &syscall.SysProcAttr{Setsid: true, Setctty: true}
		err = cmd.Start()
	}
	if err != nil {
		master.Close()
		slave.Close()
		return nil, nil, err
	}
	return master, slave, nil
}
