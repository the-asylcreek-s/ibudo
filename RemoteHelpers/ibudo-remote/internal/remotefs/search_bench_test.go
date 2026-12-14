package remotefs

import (
	"context"
	"fmt"
	"os"
	"path/filepath"
	"testing"
)

// A tree where most entries are ignored: the ignore check should not pay a stat for them.
func BenchmarkLocalSearch(b *testing.B) {
	root := b.TempDir()
	if err := os.Mkdir(filepath.Join(root, ".git"), 0700); err != nil {
		b.Fatal(err)
	}
	if err := os.WriteFile(filepath.Join(root, ".gitignore"), []byte("*.log\n*.tmp\ngenerated\n"), 0600); err != nil {
		b.Fatal(err)
	}
	for d := 0; d < 40; d++ {
		dir := filepath.Join(root, fmt.Sprintf("pkg%02d", d))
		if err := os.MkdirAll(dir, 0700); err != nil {
			b.Fatal(err)
		}
		for f := 0; f < 100; f++ {
			ext := []string{".go", ".log", ".tmp", ".txt"}[f%4]
			if err := os.WriteFile(filepath.Join(dir, fmt.Sprintf("file%03d%s", f, ext)), nil, 0600); err != nil {
				b.Fatal(err)
			}
		}
	}
	b.ReportAllocs()
	for b.Loop() {
		if _, code := LocalSearch(context.Background(), root, 100000, 4, 10000); code != "" {
			b.Fatal(code)
		}
	}
}
