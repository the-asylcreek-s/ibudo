package vt

import (
	"os"
	"strings"
	"syscall"
	"testing"
)

// No viewer is involved: every reply must be written once to the PTY destination.
func TestCanonicalQueries(t *testing.T) {
	read, write, err := os.Pipe()
	if err != nil {
		t.Fatal(err)
	}
	defer read.Close()
	defer write.Close()
	fd := int(read.Fd())
	if err := syscall.SetNonblock(fd, true); err != nil {
		t.Fatal(err)
	}
	terminal, err := New(91, 37, int(write.Fd()))
	if err != nil {
		t.Fatal(err)
	}
	defer terminal.Close()
	query := func(input, expected string) {
		t.Helper()
		// Feed byte by byte to exercise the persistent DCS and OSC parsers.
		for _, b := range []byte(input) {
			terminal.Write([]byte{b})
		}
		var got []byte
		for {
			var buffer [1024]byte
			n, err := syscall.Read(fd, buffer[:])
			if n > 0 {
				got = append(got, buffer[:n]...)
			}
			if err == syscall.EAGAIN {
				break
			}
			if err != nil {
				t.Fatal(err)
			}
			if n == 0 {
				break
			}
		}
		if string(got) != expected {
			t.Errorf("query %q: got %q, want %q", input, got, expected)
		}
	}
	query("\x1b]10;?\a\x1b]11;?\a\x1b]12;?\a", "\x1b]10;rgb:e6e6/e9e9/efef\a\x1b]11;rgb:1414/1818/2020\a\x1b]12;rgb:e6e6/e9e9/efef\a")
	query("\x1bP$qm\x1b\\", "\x1bP1$r0m\x1b\\")
	query("\x1b[1;3;38;2;17;34;51m\x1bP$qm\x1b\\", "\x1bP1$r0;1;3;38:2::17:34:51m\x1b\\")
	query("\x1b[0m\x1bP$qm\x1b\\", "\x1bP1$r0m\x1b\\")
	query("\x1bP$qz\x1b\\", "\x1bP0$r\x1b\\")
	query("\x1b[3;20r\x1bP$qr\x1b\\", "\x1bP1$r3;20r\x1b\\")
	query("\x1b]10;#112233\x1b\\\x1b]10;?\x1b\\", "\x1b]10;rgb:1111/2222/3333\x1b\\")
	query("\x1b]10;#abcdef\a\x1b]10;?\a", "\x1b]10;rgb:abab/cdcd/efef\a")
	query("\x1b]11;#334455\a\x1b]11;?\a", "\x1b]11;rgb:3333/4444/5555\a")
	query("\x1b]4;1;#123456;2;#abcdef\a\x1b]4;1;?;2;?\a", "\x1b]4;1;rgb:1212/3434/5656\a\x1b]4;2;rgb:abab/cdcd/efef\a")
	// Ghostty color.Name.default(.black) is #1d1f21; reset restores that palette entry.
	query("\x1b]4;0;#112233\a\x1b]104;0\a\x1b]4;0;?\a", "\x1b]4;0;rgb:1d1d/1f1f/2121\a")
	query("\x1b]12;#123456\a\x1b]12;?\a", "\x1b]12;rgb:1212/3434/5656\a")
	query("\x1b]110\a\x1b]111\a\x1b]112\a\x1b]10;?\a\x1b]11;?\a\x1b]12;?\a", "\x1b]10;rgb:e6e6/e9e9/efef\a\x1b]11;rgb:1414/1818/2020\a\x1b]12;rgb:e6e6/e9e9/efef\a")
	// v1 answers these without host callbacks; each query gets one server reply.
	query("\x1b[c", "\x1b[?62;22c")
	query("\x1b[>c", "\x1b[>1;0;0c")
	query("\x1b[>q", "\x1bP>|libghostty\x1b\\")
	// Invalid keys must never become shell input in the PTY reply.
	query("\x1bP+q\x15echo pwned\r\x1b\\", "")
	for _, key := range []string{"", "F", "GG", strings.Repeat("41", 33)} {
		query("\x1bP+q"+key+"\x1b\\", "")
	}
	query("\x1bP+q"+strings.Repeat("41", 32)+"\x1b\\", "\x1bP0+r"+strings.Repeat("41", 32)+"\x1b\\")
	query("\x1bP+q436f\x1b\\", "\x1bP1+r436F=323536\x1b\\")
	query("\x1bP+q544e;FFFF\x1b\\", "\x1bP0+r544E\x1b\\\x1bP0+rFFFF\x1b\\")
	if err := terminal.ConfigureTerminfo([]string{"TERM=xterm-256color"}); err != nil {
		t.Fatal(err)
	}
	query("\x1bP+q544e;FFFF\x1b\\", "\x1bP1+r544E=787465726D2D323536636F6C6F72\x1b\\\x1bP0+rFFFF\x1b\\")
	query("\x1b[18t", "\x1b[8;37;91t")
	// Pixel sizes are unknown until a viewer sends its cell size.
	query("\x1b[14t\x1b[16t", "\x1b[4;0;0t\x1b[6;0;0t")
	terminal.Resize(103, 41, 9, 18)
	query("\x1b[18t", "\x1b[8;41;103t")
	query("\x1b[14t\x1b[16t", "\x1b[4;738;927t\x1b[6;18;9t")
	// Clipboard reads are denied with an empty reply, once each, so nvim does not wait for a timeout.
	query("\x1b]52;c;?\a", "\x1b]52;c;\a")
	query("\x1b]52;s;?\x1b\\", "\x1b]52;s;\x1b\\")
	query("\x1b]52;p;?\a", "\x1b]52;p;\a")
	query("\x1b]52;;?\a", "\x1b]52;c;\a")
	query("\x1b]52;c;?\a\x1b]52;c;?\a", "\x1b]52;c;\a\x1b]52;c;\a")
	// Clipboard writes are not queries.
	query("\x1b]52;c;aGVsbG8=\a", "")
	query("\x1b]52;c;aGVsbG8=\x1b\\", "")
	// Kitty paste events would need a granted read, so programs must not see them as supported.
	query("\x1b[?5522$p", "\x1b[?5522;0$y")
	// The title is never reported: output could set one and have it typed into the shell.
	query("\x1b]2;echo injected\a\x1b[21t", "")
}

func TestAsyncReplyWriterDeliversInOrderAndZeroInitializesContext(t *testing.T) {
	// Default context (no SetReplyWriter) must write synchronously even across repeated allocations.
	r, w, err := os.Pipe()
	if err != nil {
		t.Fatal(err)
	}
	defer r.Close()
	defer w.Close()
	emu, err := New(80, 24, int(w.Fd()))
	if err != nil {
		t.Fatal(err)
	}
	defer emu.Close()
	emu.Write([]byte("\x1b[6n"))
	buf := make([]byte, 32)
	n, err := r.Read(buf)
	if err != nil {
		t.Fatal(err)
	}
	if string(buf[:n]) != "\x1b[1;1R" {
		t.Fatalf("sync reply got %q, want \\x1b[1;1R", buf[:n])
	}

	// Async reply writer must deliver ordered replies outside Write.
	ar, aw, err := os.Pipe()
	if err != nil {
		t.Fatal(err)
	}
	defer ar.Close()
	defer aw.Close()
	asyncEmu, err := New(80, 24, -1)
	if err != nil {
		t.Fatal(err)
	}
	defer asyncEmu.Close()
	asyncEmu.SetReplyWriter(aw)
	asyncEmu.Write([]byte("\x1b[6n\x1b[c"))
	want := "\x1b[1;1R\x1b[?62;22c"
	got := make([]byte, len(want))
	for filled := 0; filled < len(want); {
		n, err := ar.Read(got[filled:])
		if err != nil {
			t.Fatal(err)
		}
		filled += n
	}
	if string(got) != want {
		t.Fatalf("async reply got %q, want %q", got, want)
	}
}
