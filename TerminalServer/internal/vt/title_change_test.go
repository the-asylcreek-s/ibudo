package vt

import "testing"

func TestTitleClearsWhenACommandEndsInAShellThatSetsNoTitles(t *testing.T) {
	t.Parallel()
	const (
		prompt  = "\x1b]133;A\a$ \x1b]133;B\a"
		run     = "\x1b]133;C\a"
		end     = "\x1b]133;D;0\a"
		program = "\x1b]2;program\a"
		shell   = "\x1b]2;shell\a"
	)
	for _, test := range []struct {
		name, output string
		want         TitleChange
	}{
		{"running program", prompt + run + program, TitleSet},
		{"program quit", prompt + run + program + end, TitleCleared},
		{"same program quit again", prompt + run + program + end + prompt + run + program, TitleSet},
		{"shell titles its first prompt", shell + prompt + run + program + end, TitleSet},
		{"shell titles inside its prompt", "\x1b]133;A\a" + shell + "$ \x1b]133;B\a" + run + program + end, TitleSet},
		{"shell titles before each command", prompt + shell + run + program + end, TitleSet},
		{"shell titles after a command", prompt + run + program + end + shell + prompt, TitleSet},
		{"shell started by the command", prompt + run + shell + prompt, TitleSet},
		{"end mark without a command", prompt + end, TitleUnchanged},
		{"no marks", program, TitleSet},
	} {
		t.Run(test.name, func(t *testing.T) {
			t.Parallel()
			e, err := New(80, 24, -1)
			if err != nil {
				t.Fatal(err)
			}
			defer e.Close()
			e.Write([]byte(test.output))
			if got, _ := e.TakeMetadataChanges(); got != test.want {
				t.Fatalf("title change = %v, want %v", got, test.want)
			}
			if got, _ := e.TakeMetadataChanges(); got != TitleUnchanged {
				t.Fatalf("title change was not taken: %v", got)
			}
		})
	}
}
