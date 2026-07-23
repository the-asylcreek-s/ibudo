package remotecwd

import (
	"encoding/base64"
	"fmt"
	"strings"
	"testing"
)

const fixedChannel = "v1.AAECAwQFBgcICQoLDA0ODxAREhMUFRYXGBkaGxwdHh8.ICEiIyQlJicoKSorLC0uLw"

func TestChannelMatchesSwiftFixtureAndRejectsMalformedValues(t *testing.T) {
	channel, err := ParseChannel(fixedChannel)
	if err != nil {
		t.Fatal(err)
	}
	if channel.LocatorHex() != "202122232425262728292a2b2c2d2e2f" {
		t.Fatalf("locator=%s", channel.LocatorHex())
	}
	for _, value := range []string{
		"v2.AAECAwQFBgcICQoLDA0ODxAREhMUFRYXGBkaGxwdHh8.ICEiIyQlJicoKSorLC0uLw",
		fixedChannel + ".extra", fixedChannel + "\n", fixedChannel + "\x00",
		"v1.bad!.ICEiIyQlJicoKSorLC0uLw", strings.Repeat("a", 129),
	} {
		if _, err := ParseChannel(value); err == nil {
			t.Fatalf("accepted %q", value)
		}
	}
}

func TestAdmissionTracksCurrentReporterAndOnlyReceiptsExactReplay(t *testing.T) {
	admission := NewAdmission()
	first := Report{ReporterInstanceID: "first", ReportSequence: 0, Shell: Bash, Path: "/one"}
	if result := admission.Accept(first); result.Kind != AdmittedValid {
		t.Fatalf("first=%+v", result)
	}
	if result := admission.Accept(first); result.Kind != CurrentReceipt {
		t.Fatalf("receipt=%+v", result)
	}
	if result := admission.Accept(Report{ReporterInstanceID: "first", ReportSequence: 0, Shell: Bash, Path: "/other"}); result.Kind != Rejected {
		t.Fatalf("mismatched replay=%+v", result)
	}
	second := Report{ReporterInstanceID: "second", ReportSequence: 0, Shell: Zsh, Path: "/two"}
	if result := admission.Accept(second); result.Kind != AdmittedValid {
		t.Fatalf("replacement=%+v", result)
	}
	if result := admission.Accept(first); result.Kind != Rejected {
		t.Fatalf("retired=%+v", result)
	}
}

func TestAdmissionRequiresReporterReplacementAfterResetWithAdvancedSequence(t *testing.T) {
	admission := NewAdmission()
	result := admission.Accept(
		Report{ReporterInstanceID: "old", ReportSequence: 4, Shell: Bash, Path: "/same"},
	)
	if result.Kind != Rejected || !result.ReporterReplacementRequired {
		t.Fatalf("result=%+v", result)
	}
}

func TestAdmissionBoundsReporterHistoryAndEmitsOnePathFreeInvalidation(t *testing.T) {
	admission := NewAdmission()
	if result := admission.Accept(Report{ReporterInstanceID: "reporter-0", ReportSequence: 0, Shell: Bash, Path: "/0"}); !result.Receipt {
		t.Fatalf("initial=%+v", result)
	}
	for index := 1; index <= MaximumRetiredReporters; index++ {
		report := Report{ReporterInstanceID: fmt.Sprintf("reporter-%d", index), ReportSequence: 0, Shell: Bash, Path: fmt.Sprintf("/%d", index)}
		if result := admission.Accept(report); !result.Receipt || result.Kind != AdmittedValid {
			t.Fatalf("rotation %d=%+v", index, result)
		}
	}
	overflow := Report{ReporterInstanceID: "reporter-overflow", ReportSequence: 0, Shell: Bash, Path: "/private/overflow"}
	result := admission.Accept(overflow)
	if result.Kind != AdmittedInvalidCurrent || result.Receipt || !result.Event.InvalidCurrent || result.Event.Path != "" {
		t.Fatalf("overflow=%+v", result)
	}
	if len(admission.retired) != MaximumRetiredReporters {
		t.Fatalf("retired=%d", len(admission.retired))
	}
	if retry := admission.Accept(Report{ReporterInstanceID: "reporter-retry", ReportSequence: 0, Shell: Bash, Path: "/private/retry"}); retry.Kind != Rejected {
		t.Fatalf("retry=%+v", retry)
	}
	if replay := admission.Accept(Report{ReporterInstanceID: "reporter-0", ReportSequence: 0, Shell: Bash, Path: "/old"}); replay.Kind != Rejected {
		t.Fatalf("retired replay=%+v", replay)
	}
	admission.Reset()
	if recovered := admission.Accept(overflow); !recovered.Receipt || recovered.Kind != AdmittedValid {
		t.Fatalf("recovered=%+v", recovered)
	}
}

func TestAdmissionProducesPathFreeInvalidCurrentOnlyForNewerCurrentSequence(t *testing.T) {
	admission := NewAdmission()
	_ = admission.Accept(Report{ReporterInstanceID: "active", ReportSequence: 0, Shell: Bash, Path: "/one"})
	invalid := admission.Accept(Report{ReporterInstanceID: "active", ReportSequence: 1, Shell: Bash, Path: "relative"})
	if invalid.Kind != AdmittedInvalidCurrent || invalid.Event.Path != "" || invalid.Receipt {
		t.Fatalf("invalid=%+v", invalid)
	}
	stale := admission.Accept(Report{ReporterInstanceID: "active", ReportSequence: 1, Shell: Bash, Path: "relative"})
	if stale.Kind != Rejected {
		t.Fatalf("stale=%+v", stale)
	}
}

func TestRenderScriptsCaptureExactReporterAndComposeHooks(t *testing.T) {
	reporter := "/home/me/.ibudo/bin/ibudo-remote/1/darwin-arm64/ibudo-remote-" + strings.Repeat("a", 64)
	for _, shell := range []Shell{Bash, Zsh} {
		script, err := RenderScript(shell, reporter)
		if err != nil {
			t.Fatal(err)
		}
		text := string(script)
		if !strings.Contains(text, reporter) || !strings.Contains(text, "unset IBUDO_REMOTE_CWD_CHANNEL") || !strings.Contains(text, "__ibudo_remote_cwd_report") {
			t.Fatalf("script missing guard for %s", shell)
		}
		if strings.Contains(text, "bashrc") || strings.Contains(text, "zshrc") {
			t.Fatalf("script mutates startup config: %s", shell)
		}
	}
}

func TestChallengeProofUsesDomainSeparation(t *testing.T) {
	channel, _ := ParseChannel(fixedChannel)
	challenge := make([]byte, 32)
	proof := channel.ServerProof(challenge, challenge)
	if len(proof) != 32 || base64.StdEncoding.EncodeToString(proof) == base64.StdEncoding.EncodeToString(challenge) {
		t.Fatalf("proof=%x", proof)
	}
}
