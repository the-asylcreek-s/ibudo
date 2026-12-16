package foreground

import (
	"os"
	"os/exec"
	"path/filepath"
	"slices"
	"syscall"
	"testing"

	"ibudo-remote/procinfo"
)

type recorder struct {
	name  string
	calls *[]string
	got   []Identity
}

func (r *recorder) Foreground(i Identity) {
	r.got = append(r.got, i)
	if r.calls != nil {
		*r.calls = append(*r.calls, r.name)
	}
}

func job(pgid int, start string) Identity {
	p := Process{PID: pgid, Start: start, Exe: "/bin/sleep"}
	return Identity{TTY: 1, PGID: pgid, Leader: p, Members: []Process{p}}
}

func TestUpdateDedupes(t *testing.T) {
	t.Parallel()
	var tracker Tracker
	r := &recorder{}
	tracker.Add(r)
	tracker.Update(Identity{}) // initial last is zero
	tracker.Update(job(10, "a"))
	tracker.Update(job(10, "a"))
	if len(r.got) != 1 {
		t.Fatalf("calls = %d, want 1", len(r.got))
	}
}

func TestUpdateTreatsReusedPIDAsChange(t *testing.T) {
	t.Parallel()
	var tracker Tracker
	r := &recorder{}
	tracker.Add(r)
	tracker.Update(job(10, "a"))
	tracker.Update(job(10, "b"))
	if len(r.got) != 2 {
		t.Fatalf("calls = %d, want 2", len(r.got))
	}
}

func TestUpdateZeroNonZeroZeroCallsTwice(t *testing.T) {
	t.Parallel()
	var tracker Tracker
	r := &recorder{}
	tracker.Add(r)
	tracker.Update(Identity{})
	tracker.Update(job(10, "a"))
	tracker.Update(Identity{})
	tracker.Update(Identity{})
	if len(r.got) != 2 || r.got[0].IsZero() || !r.got[1].IsZero() {
		t.Fatalf("calls = %+v", r.got)
	}
}

func TestUpdateCallsDiscoverersInOrder(t *testing.T) {
	t.Parallel()
	var tracker Tracker
	var calls []string
	tracker.Add(&recorder{name: "first", calls: &calls})
	tracker.Add(&recorder{name: "second", calls: &calls})
	tracker.Update(job(10, "a"))
	if !slices.Equal(calls, []string{"first", "second"}) {
		t.Fatalf("calls = %v", calls)
	}
}

func TestIdentifyRealChildInOwnGroup(t *testing.T) {
	t.Parallel()
	sleep, err := exec.LookPath("sleep")
	if err != nil {
		t.Skip("no sleep")
	}
	cmd := exec.Command(sleep, "30")
	cmd.SysProcAttr = &syscall.SysProcAttr{Setpgid: true}
	if err := cmd.Start(); err != nil {
		t.Fatal(err)
	}
	defer func() { _ = cmd.Process.Kill(); _ = cmd.Wait() }()
	info, err := procinfo.Read(cmd.Process.Pid)
	if err != nil {
		t.Fatal(err)
	}
	// The child has no controlling terminal, so TTY is 0 for it and its group alike.
	identity, err := Identify(info)
	if err != nil {
		t.Fatal(err)
	}
	if identity.PGID != cmd.Process.Pid || len(identity.Members) != 1 || identity.Leader.PID != cmd.Process.Pid {
		t.Fatalf("identity = %+v", identity)
	}
	want, _ := filepath.EvalSymlinks(sleep)
	got, _ := filepath.EvalSymlinks(identity.Leader.Exe)
	if got == "" {
		t.Fatalf("Exe unreadable for pid %d", cmd.Process.Pid)
	}
	if filepath.Base(got) != filepath.Base(want) && filepath.Base(got) != "coreutils" {
		t.Fatalf("Exe = %q, want sleep", identity.Leader.Exe)
	}
	if identity.Leader.Start != info.Start {
		t.Fatalf("Start = %q, want %q", identity.Leader.Start, info.Start)
	}
}

func TestIdentifyGoneGroupIsError(t *testing.T) {
	t.Parallel()
	if _, err := Identify(procinfo.Info{PID: os.Getpid(), PGID: 1 << 30}); err == nil {
		t.Fatal("want error for a group with no members")
	}
}

func TestAddReplaysTheCurrentJobOnlyWhenThereIsOne(t *testing.T) {
	t.Parallel()
	var tracker Tracker
	early := &recorder{}
	tracker.Add(early)
	if len(early.got) != 0 {
		t.Fatalf("replayed with no job: %v", early.got)
	}
	tracker.Update(job(10, "a"))
	late := &recorder{}
	tracker.Add(late)
	if len(late.got) != 1 || late.got[0].PGID != 10 {
		t.Fatalf("late discoverer got %v, want the running job", late.got)
	}
	tracker.Update(job(10, "a")) // unchanged: nobody is called again
	tracker.Update(job(11, "b"))
	if len(early.got) != 2 || len(late.got) != 2 || late.got[1].PGID != 11 {
		t.Fatalf("early %v late %v", early.got, late.got)
	}
	tracker.Update(Identity{})
	again := &recorder{}
	tracker.Add(again)
	if len(again.got) != 0 {
		t.Fatalf("replayed a cleared job: %v", again.got)
	}
}
