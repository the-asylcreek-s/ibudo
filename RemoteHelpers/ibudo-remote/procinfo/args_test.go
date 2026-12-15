package procinfo

import (
	"errors"
	"os"
	"os/exec"
	"slices"
	"testing"
	"time"
)

func TestArgsOwnProcess(t *testing.T) {
	t.Parallel()
	argv, env, err := Args(os.Getpid(), 1<<20)
	if err != nil {
		t.Fatal(err)
	}
	if !slices.Equal(argv, os.Args) {
		t.Fatalf("argv %q, want %q", argv, os.Args)
	}
	if len(env) == 0 {
		t.Fatal("no environment")
	}
}

// TestArgsHelperProcess is the child of TestArgsChildSeesArgvAndEnvironment. macOS hides the
// environment of system binaries such as sleep, so the child is this test binary.
func TestArgsHelperProcess(t *testing.T) {
	if os.Getenv("IBUDO_ARGS_HELPER") == "" {
		t.Skip("helper process")
	}
	time.Sleep(30 * time.Second)
}

func TestArgsChildSeesArgvAndEnvironment(t *testing.T) {
	t.Parallel()
	cmd := exec.Command(os.Args[0], "-test.run=^TestArgsHelperProcess$", "marker arg")
	cmd.Env = append(os.Environ(), "IBUDO_ARGS_HELPER=marker value")
	if err := cmd.Start(); err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { cmd.Process.Kill(); cmd.Wait() })
	var argv, env []string
	eventually(t, "child arguments", func() bool {
		var err error
		argv, env, err = Args(cmd.Process.Pid, 1<<20)
		return err == nil && len(argv) == 3 && len(env) > 0
	})
	if argv[2] != "marker arg" || !slices.Contains(env, "IBUDO_ARGS_HELPER=marker value") {
		t.Fatalf("argv %q, env %q", argv, env)
	}
}

func TestArgsDeadProcessErrors(t *testing.T) {
	t.Parallel()
	cmd := exec.Command("true")
	if err := cmd.Run(); err != nil {
		t.Skip("true unavailable")
	}
	if _, _, err := Args(cmd.Process.Pid, 1<<20); err == nil {
		t.Fatal("dead process returned arguments")
	}
	if _, _, err := Args(0, 1<<20); err == nil {
		t.Fatal("pid 0 returned arguments")
	}
}

func TestArgsRespectsCap(t *testing.T) {
	t.Parallel()
	// The area is read whole or refused; a cap of one byte over the strings is enough, a smaller one is not.
	argv, env, err := Args(os.Getpid(), 1<<20)
	if err != nil {
		t.Fatal(err)
	}
	total := 0
	for _, value := range append(slices.Clone(argv), env...) {
		total += len(value) + 1
	}
	if _, _, err := Args(os.Getpid(), total/2); !errors.Is(err, ErrArgsTooLarge) {
		t.Fatalf("cap %d under %d bytes of strings: %v", total/2, total, err)
	}
	if _, _, err := Args(os.Getpid(), 0); err == nil {
		t.Fatal("zero cap accepted")
	}
}
