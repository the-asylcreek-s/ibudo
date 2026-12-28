package remotegithub

import (
	"context"
	"crypto/rand"
	"encoding/hex"
	"errors"
	"net/http"
	"os"
	"strings"
	"sync"
	"time"

	"ibudo-remote/internal/remotegit"
)

const contextIdle = 5 * time.Minute
const maximumContexts = 32

type workflow struct {
	timer            *time.Timer
	repository, root string
	environment      map[string]string
	tokens           map[string]string
	transport        *http.Transport
	closes           int // idle-connection closes, for tests
	mu               sync.Mutex
	touched          time.Time
	context          context.Context
	cancel           context.CancelFunc
}
type Service struct {
	transport        func(map[string]string, string) (*http.Transport, error)
	git              *remotegit.Service
	baseline         map[string]string
	baselineProvider func(context.Context) (map[string]string, error)
	mu               sync.Mutex
	contexts         map[string]*workflow
	resolve          func(context.Context, string, map[string]string) (map[string]string, error)
	network          *environmentCache
	reads            *readCache
	// names maps each repository GitHub was asked about to the one it answered with.
	names sync.Map
	// storedLoginProbeWait bounds the optional keyring probe in inspect.
	storedLoginProbeWait time.Duration
}

func New(git *remotegit.Service) *Service {
	s := &Service{git: git, baseline: sessionBaseline(), contexts: map[string]*workflow{}, resolve: resolveEnvironment, transport: networkTransport, reads: newReadCache(), storedLoginProbeWait: time.Second}
	s.network = newEnvironmentCache(s.captureNetworkEnvironment, networkEnvironmentTTL)
	return s
}

// NewWithBaseline resolves session inputs anew for each workflow. The SSH helper
// keeps New's authenticated-session snapshot.
func NewWithBaseline(git *remotegit.Service, provider func(context.Context) (map[string]string, error)) *Service {
	s := New(git)
	s.baselineProvider = provider
	return s
}

// NewWithOwnerRuntime uses the same GitHub service with a supplied owner
// environment and HTTPS transport.
func NewWithOwnerRuntime(git *remotegit.Service, environment func(context.Context, string) (map[string]string, error), transport func(map[string]string, string) (*http.Transport, error)) *Service {
	s := New(git)
	s.resolve = func(ctx context.Context, root string, _ map[string]string) (map[string]string, error) {
		return environment(ctx, root)
	}
	s.transport = transport
	return s
}

func (s *Service) Close() {
	s.reads.closeAll()
	s.network.clear()
	s.mu.Lock()
	defer s.mu.Unlock()
	for id, w := range s.contexts {
		w.cancel()
		if w.timer != nil {
			w.timer.Stop()
		}
		delete(s.contexts, id)
	}
}
func (s *Service) expire() {
	for id, w := range s.contexts {
		if time.Since(w.touched) > contextIdle {
			w.cancel()
			delete(s.contexts, id)
		}
	}
}
func failure(name string) remotegit.Result {
	return remotegit.Result{Outcome: "notDispatched", Failure: name}
}
func (s *Service) get(request remotegit.Request) (*workflow, bool) {
	s.mu.Lock()
	defer s.mu.Unlock()
	s.expire()
	w, ok := s.contexts[request.Context]
	if !ok || w.repository != request.Repository || w.root != request.Root || !s.git.ValidateBinding(request.Repository, request.Root) {
		return nil, false
	}
	w.touched = time.Now()
	if w.timer != nil {
		w.timer.Reset(contextIdle)
	}
	return w, true
}
func (s *Service) Execute(ctx context.Context, request remotegit.Request, input *os.File, emit func(remotegit.Event) error) remotegit.Result {
	if !s.git.ValidateBinding(request.Repository, request.Root) {
		return failure("invalidRequest")
	}
	if request.Method == "github.begin" {
		return s.begin(ctx, request)
	}
	w, ok := s.get(request)
	if !ok {
		return failure("environmentUnavailable")
	}
	if request.Method == "github.end" {
		s.mu.Lock()
		delete(s.contexts, request.Context)
		if w.timer != nil {
			w.timer.Stop()
		}
		w.cancel()
		s.mu.Unlock()
		return remotegit.Result{}
	}
	if request.TimeoutMS < 1 || request.TimeoutMS > 300000 {
		return failure("invalidRequest")
	}
	ctx, cancel := context.WithTimeout(ctx, time.Duration(request.TimeoutMS)*time.Millisecond)
	defer cancel()
	defer func() {
		if ctx.Err() != nil {
			s.mu.Lock()
			w.cancel()
			if w.timer != nil {
				w.timer.Stop()
			}
			delete(s.contexts, request.Context)
			s.mu.Unlock()
		}
	}()
	stop := context.AfterFunc(w.context, cancel)
	defer stop()
	switch request.Method {
	case "github.http", "github.avatar":
		return s.http(ctx, w, request, input, emit)
	case "github.inspect":
		return s.inspect(ctx, w, request)
	default:
		return failure("invalidRequest")
	}
}
func (s *Service) begin(ctx context.Context, request remotegit.Request) remotegit.Result {
	if request.TimeoutMS < 1 || request.TimeoutMS > 300000 {
		return failure("invalidRequest")
	}
	s.mu.Lock()
	s.expire()
	full := len(s.contexts) >= maximumContexts
	s.mu.Unlock()
	if full {
		return failure("environmentUnavailable")
	}
	ctx, cancel := context.WithTimeout(ctx, time.Duration(request.TimeoutMS)*time.Millisecond)
	defer cancel()
	env, err := s.ownerEnvironment(ctx, request.Root)
	if err != nil {
		if ctx.Err() != nil {
			return failure(contextFailure(ctx))
		}
		return failure("environmentUnavailable")
	}
	var random [32]byte
	if _, err = rand.Read(random[:]); err != nil {
		return failure("environmentUnavailable")
	}
	id := hex.EncodeToString(random[:])
	life, closeContext := context.WithCancel(context.Background())
	s.mu.Lock()
	defer s.mu.Unlock()
	s.expire()
	if len(s.contexts) >= maximumContexts {
		closeContext()
		return failure("environmentUnavailable")
	}
	if ctx.Err() != nil {
		closeContext()
		return failure(contextFailure(ctx))
	}
	w := &workflow{repository: request.Repository, root: request.Root, environment: env, tokens: map[string]string{}, touched: time.Now(), context: life, cancel: closeContext}
	context.AfterFunc(life, w.closeConnections)
	w.timer = time.AfterFunc(contextIdle, func() {
		s.mu.Lock()
		defer s.mu.Unlock()
		if s.contexts[id] == w {
			w.cancel()
			delete(s.contexts, id)
		}
	})
	s.contexts[id] = w
	return remotegit.Result{Context: id}
}

// ownerEnvironment returns the owner's repository environment for root. Begin, reads,
// mutation checkouts and network git commands share one capture per root for
// networkEnvironmentTTL, because each capture spawns an account lookup and an interactive
// login shell. Every caller gets its own copy, and tokens stay per workflow. A rejected
// credential or an unresolved repository drops the entry (see invalidate).
func (s *Service) ownerEnvironment(ctx context.Context, root string) (map[string]string, error) {
	return s.network.get(ctx, root)
}

// invalidate forgets what the workflow's checkout shared with later callers, so the next
// call starts from a fresh environment, remotes and tokens.
func (s *Service) invalidate(w *workflow) {
	s.network.invalidate(w.root)
	s.reads.dropWorkflow(w)
}

func (s *Service) captureOwnerEnvironment(ctx context.Context, root string) (map[string]string, error) {
	baseline := s.baseline
	if s.baselineProvider != nil {
		var err error
		baseline, err = s.baselineProvider(ctx)
		if err != nil {
			return nil, err
		}
	}
	return s.resolve(ctx, root, baseline)
}
func contextFailure(ctx context.Context) string {
	if errors.Is(ctx.Err(), context.DeadlineExceeded) {
		return "timeout"
	}
	return "cancelled"
}
func cloudHost(host string) bool {
	return host == "github.com" || host == "github.localhost" || strings.HasSuffix(host, ".ghe.com")
}
func (w *workflow) token(ctx context.Context, host string) (string, string) {
	w.mu.Lock()
	defer w.mu.Unlock()
	if token := w.tokens[host]; token != "" {
		return token, ""
	}
	keys := []string{"GH_ENTERPRISE_TOKEN", "GITHUB_ENTERPRISE_TOKEN"}
	if cloudHost(host) {
		keys = []string{"GH_TOKEN", "GITHUB_TOKEN"}
	}
	for _, key := range keys {
		if token := w.environment[key]; token != "" {
			if !validToken(token) {
				return "", "authenticationRequired"
			}
			w.tokens[host] = token
			return token, ""
		}
	}
	token, code := storedToken(ctx, w.environment, w.root, host)
	if code == "" {
		w.tokens[host] = token
	}
	return token, code
}
func validToken(token string) bool {
	return token != "" && len(token) <= 128*1024 && !strings.ContainsAny(token, "\r\n\x00")
}
func storedToken(ctx context.Context, environment map[string]string, root, host string) (string, string) {
	path := executable("gh", environment)
	if path == "" {
		return "", "credentialExecutableMissing"
	}
	env := copyEnvironment(environment)
	// Explicitly query stored authentication, never a different host's environment token.
	for _, key := range []string{"GH_TOKEN", "GITHUB_TOKEN", "GH_ENTERPRISE_TOKEN", "GITHUB_ENTERPRISE_TOKEN", "GH_DEBUG", "DEBUG", "GH_FORCE_TTY", "GH_PAGER", "PAGER", "GH_BROWSER", "BROWSER", "GH_HOST", "GH_REPO"} {
		delete(env, key)
	}
	env["GH_PROMPT_DISABLED"] = "1"
	env["GH_PAGER"] = "cat"
	env["NO_COLOR"] = "1"
	credentialCtx, cancel := context.WithTimeout(ctx, 10*time.Second)
	defer cancel()
	data, err := privateProcess(credentialCtx, path, []string{"auth", "token", "--hostname", host}, env, root, false, 128*1024)
	if err != nil {
		if credentialCtx.Err() != nil {
			return "", contextFailure(credentialCtx)
		}
		return "", "authenticationRequired"
	}
	token := strings.TrimSpace(string(data))
	if !validToken(token) {
		return "", "authenticationRequired"
	}
	return token, ""
}
