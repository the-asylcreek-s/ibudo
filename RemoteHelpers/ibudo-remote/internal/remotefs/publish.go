package remotefs

import (
	"errors"
	"os"
)

// PublishFree gives the finished file partial the name name, or fails with os.ErrExist when it is taken.
// The caller removes partial afterwards.
func PublishFree(root *os.Root, partial, name string) error {
	err := root.Link(partial, name)
	if err == nil || errors.Is(err, os.ErrExist) {
		return err
	}
	// exFAT has no hard links: an empty file claims the name, and the partial replaces it.
	claim, err := root.OpenFile(name, os.O_WRONLY|os.O_CREATE|os.O_EXCL, 0600)
	if err != nil {
		return err
	}
	_ = claim.Close()
	if err := root.Rename(partial, name); err != nil {
		_ = root.Remove(name)
		return err
	}
	return nil
}
