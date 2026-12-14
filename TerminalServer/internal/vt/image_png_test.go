package vt

import (
	"bytes"
	"image"
	"image/color"
	"image/png"
	"testing"
)

// The concrete-type fast paths must match the color-model conversion byte for byte.
func TestFillNRGBAMatchesGeneric(t *testing.T) {
	const width, height = 7, 5
	nrgba := image.NewNRGBA(image.Rect(0, 0, width, height))
	rgba := image.NewRGBA(image.Rect(0, 0, width, height))
	gray := image.NewGray(image.Rect(0, 0, width, height))
	palette := color.Palette{color.NRGBA{10, 20, 30, 255}, color.NRGBA{200, 100, 50, 128}, color.NRGBA{0, 0, 0, 0}, color.NRGBA{255, 255, 255, 1}}
	paletted := image.NewPaletted(image.Rect(0, 0, width, height), palette)
	for y := 0; y < height; y++ {
		for x := 0; x < width; x++ {
			v := uint8(x*37 + y*91)
			nrgba.SetNRGBA(x, y, color.NRGBA{v, v ^ 0x55, v + 3, uint8(y * 60)})
			rgba.Pix[rgba.PixOffset(x, y)+0] = v / 2
			rgba.Pix[rgba.PixOffset(x, y)+1] = v / 3
			rgba.Pix[rgba.PixOffset(x, y)+2] = v / 4
			rgba.Pix[rgba.PixOffset(x, y)+3] = uint8(y * 60)
			gray.SetGray(x, y, color.Gray{v})
			paletted.SetColorIndex(x, y, uint8((x+y)%len(palette)))
		}
	}
	for name, source := range map[string]image.Image{"nrgba": nrgba, "rgba": rgba, "gray": gray, "paletted": paletted} {
		var encoded bytes.Buffer
		if err := png.Encode(&encoded, source); err != nil {
			t.Fatal(err)
		}
		decoded, err := png.Decode(&encoded)
		if err != nil {
			t.Fatal(err)
		}
		fast, generic := make([]byte, width*height*4), make([]byte, width*height*4)
		fillNRGBA(fast, decoded, width, height)
		fillNRGBAGeneric(generic, decoded, width, height)
		if !bytes.Equal(fast, generic) {
			t.Errorf("%s (%T): fast path differs from the color model", name, decoded)
		}
		// Premultiplied input is exercised directly too: PNG never decodes to *image.RGBA with alpha.
		if name == "rgba" {
			fillNRGBA(fast, rgba, width, height)
			fillNRGBAGeneric(generic, rgba, width, height)
			if !bytes.Equal(fast, generic) {
				t.Error("premultiplied RGBA differs from the color model")
			}
		}
	}
}
