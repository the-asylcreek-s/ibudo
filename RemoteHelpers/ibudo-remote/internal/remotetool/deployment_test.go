package remotetool

import (
	"os"
	"path/filepath"
	"testing"
)

func TestInstallVerifiesExistingOwnershipModesAndSymlinks(t *testing.T) {
	for _, mode := range []string{"writable", "symlink", "directory"} {
		t.Run(mode, func(t *testing.T) {
			home := t.TempDir()
			root, err := Install(home)
			if err != nil {
				t.Fatal(err)
			}
			file := filepath.Join(root, "ibudo.lua")
			switch mode {
			case "writable":
				os.Chmod(file, 0666)
			case "directory":
				os.Chmod(root, 0777)
			case "symlink":
				data, _ := os.ReadFile(file)
				other := filepath.Join(home, "other")
				os.WriteFile(other, data, 0600)
				os.Remove(file)
				os.Symlink(other, file)
			}
			if _, err := Install(home); err == nil {
				t.Fatal("reused insecure integration")
			}
		})
	}
}
