package remotetool

import (
	"os"
	"path/filepath"
	"testing"
)

func TestPrivateDirectoryRejectsWritableAndSymlink(t *testing.T) {
	for _, mode := range []string{"writable", "symlink"} {
		t.Run(mode, func(t *testing.T) {
			home := t.TempDir()
			root := filepath.Join(home, ".ibudo")
			if mode == "writable" {
				os.Mkdir(root, 0700)
				os.Chmod(root, 0777)
			} else {
				os.Symlink(t.TempDir(), root)
			}
			if privateDirectory(root) == nil {
				t.Fatal("accepted insecure route directory")
			}
		})
	}
}
