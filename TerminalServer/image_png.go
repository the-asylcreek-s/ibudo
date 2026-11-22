package main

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
	image, err := png.Decode(bytes.NewReader(encoded))
	if err != nil {
		C.ghostty_free(allocator, pixels, C.size_t(size))
		return false
	}
	raw := unsafe.Slice((*byte)(unsafe.Pointer(pixels)), size)
	for y := 0; y < config.Height; y++ {
		for x := 0; x < config.Width; x++ {
			c := color.NRGBAModel.Convert(image.At(x, y)).(color.NRGBA)
			i := (y*config.Width + x) * 4
			raw[i], raw[i+1], raw[i+2], raw[i+3] = c.R, c.G, c.B, c.A
		}
	}
	out.width = C.uint32_t(config.Width)
	out.height = C.uint32_t(config.Height)
	out.data = pixels
	out.data_len = C.size_t(size)
	return true
}
