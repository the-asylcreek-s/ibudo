package main

import (
	"encoding/json"
	"fmt"
	"os"
	"strconv"
	"strings"
)

// The lab uses one copied appearance resource for the renderer and canonical
// parser. Production will use Ibudo's configuration loader instead.
type appearance struct {
	Colors      map[string]string `json:"colors"`
	Palette     map[string]string `json:"palette"`
	CursorStyle string            `json:"cursorStyle"`
	CursorBlink bool              `json:"cursorBlink"`
}

func loadAppearance(path string) (*appearance, error) {
	if path == "" {
		return nil, nil
	}
	data, err := os.ReadFile(path)
	if err != nil {
		return nil, err
	}
	var value appearance
	if err := json.Unmarshal(data, &value); err != nil {
		return nil, err
	}
	if err := value.validate(); err != nil {
		return nil, err
	}
	return &value, nil
}

func (value *appearance) validate() error {
	for _, key := range []string{"foreground", "background"} {
		if _, err := appearanceRGB(value.Colors[key]); err != nil {
			return fmt.Errorf("%s: %w", key, err)
		}
	}
	if cursor := value.Colors["cursor-color"]; cursor != "" && cursor != "cell-foreground" && cursor != "cell-background" {
		if _, err := appearanceRGB(cursor); err != nil {
			return fmt.Errorf("cursor-color: %w", err)
		}
	}
	for key, color := range value.Palette {
		index, err := strconv.Atoi(key)
		if err != nil || index < 0 || index > 255 {
			return fmt.Errorf("invalid palette index %q", key)
		}
		if _, err := appearanceRGB(color); err != nil {
			return err
		}
	}
	switch value.CursorStyle {
	case "bar", "block", "underline":
	default:
		return fmt.Errorf("invalid cursor style %q", value.CursorStyle)
	}
	return nil
}

func appearanceRGB(value string) ([3]byte, error) {
	var rgb [3]byte
	if len(value) != 7 || !strings.HasPrefix(value, "#") {
		return rgb, fmt.Errorf("invalid RGB color %q", value)
	}
	n, err := strconv.ParseUint(value[1:], 16, 24)
	if err != nil {
		return rgb, err
	}
	return [3]byte{byte(n >> 16), byte(n >> 8), byte(n)}, nil
}
