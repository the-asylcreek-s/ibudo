package remotecwd

import (
	"strings"
	"sync"
	"unicode/utf8"
)

type Shell string

const maximumPathBytes = 4096

const MaximumRetiredReporters = 64

const (
	Bash Shell = "bash"
	Zsh  Shell = "zsh"
)

type Report struct {
	ReporterInstanceID string `json:"reporterInstanceID"`
	ReportSequence     uint64 `json:"reportSequence"`
	Shell              Shell  `json:"shell"`
	Path               string `json:"path"`
}

type Event struct {
	Method                  string `json:"method"`
	ConfigurationGeneration uint64 `json:"configurationGeneration"`
	ReporterInstanceID      string `json:"reporterInstanceID"`
	ReportSequence          uint64 `json:"reportSequence"`
	Shell                   Shell  `json:"shell"`
	Path                    string `json:"path,omitempty"`
	InvalidCurrent          bool   `json:"invalidCurrent,omitempty"`
}

type ResultKind uint8

const (
	Rejected ResultKind = iota
	AdmittedValid
	AdmittedInvalidCurrent
	CurrentReceipt
)

type Result struct {
	Kind                        ResultKind
	Event                       Event
	Receipt                     bool
	ReporterReplacementRequired bool
}

type Admission struct {
	mu               sync.Mutex
	active           string
	sequence         uint64
	path             string
	shell            Shell
	retired          map[string]struct{}
	historyExhausted bool
}

func NewAdmission() *Admission { return &Admission{retired: map[string]struct{}{}} }

func (admission *Admission) Reset() {
	admission.mu.Lock()
	defer admission.mu.Unlock()
	admission.active = ""
	admission.sequence = 0
	admission.path = ""
	admission.shell = ""
	admission.retired = map[string]struct{}{}
	admission.historyExhausted = false
}

func (admission *Admission) Accept(report Report) Result {
	return admission.AcceptWithCommit(report, func(Event) bool { return true })
}

func (admission *Admission) AcceptWithCommit(report Report, admit func(Event) bool) Result {
	admission.mu.Lock()
	defer admission.mu.Unlock()
	if !validReporterID(report.ReporterInstanceID) || (report.Shell != Bash && report.Shell != Zsh) {
		return Result{Kind: Rejected}
	}
	if _, retired := admission.retired[report.ReporterInstanceID]; retired {
		return Result{Kind: Rejected}
	}
	if admission.active == "" && report.ReportSequence != 0 {
		return Result{Kind: Rejected, ReporterReplacementRequired: true}
	}
	if admission.active == "" || report.ReporterInstanceID != admission.active {
		if report.ReportSequence != 0 || !validPath(report.Path) {
			return Result{Kind: Rejected}
		}
		if admission.historyExhausted {
			return Result{Kind: Rejected}
		}
		if admission.active != "" && len(admission.retired) >= MaximumRetiredReporters {
			result := Result{
				Kind: AdmittedInvalidCurrent,
				Event: Event{
					Method: "shell.cwd.report", ReporterInstanceID: report.ReporterInstanceID,
					ReportSequence: report.ReportSequence, Shell: report.Shell, InvalidCurrent: true,
				},
			}
			if !admit(result.Event) {
				return Result{Kind: Rejected}
			}
			admission.historyExhausted = true
			return result
		}
		result := validResult(report)
		if !admit(result.Event) {
			return Result{Kind: Rejected}
		}
		if admission.active != "" {
			admission.retired[admission.active] = struct{}{}
		}
		admission.activate(report)
		return result
	}
	if report.ReportSequence == admission.sequence && report.Path == admission.path && report.Shell == admission.shell {
		return Result{Kind: CurrentReceipt, Receipt: true}
	}
	if report.ReportSequence != admission.sequence+1 {
		return Result{Kind: Rejected}
	}
	if !validPath(report.Path) {
		result := Result{Kind: AdmittedInvalidCurrent, Event: Event{Method: "shell.cwd.report", ReporterInstanceID: report.ReporterInstanceID, ReportSequence: report.ReportSequence, Shell: report.Shell, InvalidCurrent: true}}
		if !admit(result.Event) {
			return Result{Kind: Rejected}
		}
		admission.sequence = report.ReportSequence
		admission.shell = report.Shell
		admission.path = ""
		return result
	}
	result := validResult(report)
	if !admit(result.Event) {
		return Result{Kind: Rejected}
	}
	admission.sequence = report.ReportSequence
	admission.shell = report.Shell
	admission.path = report.Path
	return result
}

func (admission *Admission) activate(report Report) {
	admission.active = report.ReporterInstanceID
	admission.sequence = report.ReportSequence
	admission.path = report.Path
	admission.shell = report.Shell
}

func validResult(report Report) Result {
	return Result{Kind: AdmittedValid, Receipt: true, Event: Event{Method: "shell.cwd.report", ReporterInstanceID: report.ReporterInstanceID, ReportSequence: report.ReportSequence, Shell: report.Shell, Path: report.Path}}
}

func validReporterID(value string) bool {
	if len(value) == 0 || len(value) > 256 {
		return false
	}
	for _, character := range value {
		if !((character >= '0' && character <= '9') || (character >= 'A' && character <= 'Z') || (character >= 'a' && character <= 'z') || strings.ContainsRune("-._", character)) {
			return false
		}
	}
	return true
}

func validPath(path string) bool {
	return len(path) > 0 && len(path) <= maximumPathBytes && path[0] == '/' && utf8.ValidString(path) && !strings.ContainsRune(path, 0)
}
