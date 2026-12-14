package vt

/*
#include <ghostty/vt.h>
extern bool decodePNG(void *, GhosttyAllocator *, uint8_t *, size_t, GhosttySysImage *);
static bool decode_png(void *ctx, const GhosttyAllocator *a, const uint8_t *data, size_t len, GhosttySysImage *out) {
    return decodePNG(ctx, (GhosttyAllocator *)a, (uint8_t *)data, len, out);
}
static void install_png(void) { ghostty_sys_set(GHOSTTY_SYS_OPT_DECODE_PNG, decode_png); }
*/
import "C"
import (
	"bytes"
	"image"
	"image/color"
	"image/png"
	"unsafe"
)

func init() { C.install_png() }

//export decodePNG
func decodePNG(_ unsafe.Pointer, allocator *C.GhosttyAllocator, data *C.uint8_t, length C.size_t, out *C.GhosttySysImage) C.bool {
	encoded := unsafe.Slice((*byte)(unsafe.Pointer(data)), int(length))
	config, err := png.DecodeConfig(bytes.NewReader(encoded))
	if err != nil || config.Width <= 0 || config.Height <= 0 || config.Width > 10000 || config.Height > 10000 {
		return false
	}
	size := config.Width * config.Height * 4
	// Reserve against the terminal library's image budget before decoding.
	pixels := C.ghostty_alloc(allocator, C.size_t(size))
	if pixels == nil {
		return false
	}
	decoded, err := png.Decode(bytes.NewReader(encoded))
	if err != nil {
		C.ghostty_free(allocator, pixels, C.size_t(size))
		return false
	}
	raw := unsafe.Slice((*byte)(unsafe.Pointer(pixels)), size)
	fillNRGBA(raw, decoded, config.Width, config.Height)
	out.width = C.uint32_t(config.Width)
	out.height = C.uint32_t(config.Height)
	out.data = pixels
	out.data_len = C.size_t(size)
	return true
}

// fillNRGBA writes the image as non-premultiplied RGBA bytes. The concrete types PNG decoding
// produces for 8-bit images are copied directly; anything else goes through the color model.
func fillNRGBA(raw []byte, img image.Image, width, height int) {
	min := img.Bounds().Min
	switch src := img.(type) {
	case *image.NRGBA:
		for y := 0; y < height; y++ {
			o := src.PixOffset(min.X, min.Y+y)
			copy(raw[y*width*4:(y+1)*width*4], src.Pix[o:o+width*4])
		}
	case *image.RGBA:
		for y := 0; y < height; y++ {
			row := src.Pix[src.PixOffset(min.X, min.Y+y):]
			out := raw[y*width*4 : (y+1)*width*4]
			for x := 0; x < width*4; x += 4 {
				// Same arithmetic as color.NRGBAModel for premultiplied input.
				a := uint32(row[x+3]) * 0x101
				if a == 0 {
					out[x], out[x+1], out[x+2], out[x+3] = 0, 0, 0, 0
					continue
				}
				for c := 0; c < 3; c++ {
					out[x+c] = uint8((uint32(row[x+c]) * 0x101 * 0xffff / a) >> 8)
				}
				out[x+3] = row[x+3]
			}
		}
	case *image.Paletted:
		var table [256]color.NRGBA
		for i, c := range src.Palette {
			if i < len(table) {
				table[i] = color.NRGBAModel.Convert(c).(color.NRGBA)
			}
		}
		for y := 0; y < height; y++ {
			row := src.Pix[src.PixOffset(min.X, min.Y+y):]
			out := raw[y*width*4 : (y+1)*width*4]
			for x := 0; x < width; x++ {
				c := table[row[x]]
				out[x*4], out[x*4+1], out[x*4+2], out[x*4+3] = c.R, c.G, c.B, c.A
			}
		}
	case *image.Gray:
		for y := 0; y < height; y++ {
			row := src.Pix[src.PixOffset(min.X, min.Y+y):]
			out := raw[y*width*4 : (y+1)*width*4]
			for x := 0; x < width; x++ {
				v := row[x]
				out[x*4], out[x*4+1], out[x*4+2], out[x*4+3] = v, v, v, 0xff
			}
		}
	default:
		fillNRGBAGeneric(raw, img, width, height)
	}
}

func fillNRGBAGeneric(raw []byte, img image.Image, width, height int) {
	min := img.Bounds().Min
	for y := 0; y < height; y++ {
		for x := 0; x < width; x++ {
			c := color.NRGBAModel.Convert(img.At(min.X+x, min.Y+y)).(color.NRGBA)
			i := (y*width + x) * 4
			raw[i], raw[i+1], raw[i+2], raw[i+3] = c.R, c.G, c.B, c.A
		}
	}
}
