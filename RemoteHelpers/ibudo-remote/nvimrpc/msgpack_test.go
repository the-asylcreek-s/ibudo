package nvimrpc

import (
	"bufio"
	"bytes"
	"math"
	"reflect"
	"strings"
	"testing"
)

func decodeOne(t *testing.T, data []byte) (any, error) {
	t.Helper()
	return (&decoder{r: bufio.NewReader(bytes.NewReader(data))}).next()
}

func TestMsgpackRoundTrip(t *testing.T) {
	t.Parallel()
	cases := []struct {
		name string
		in   any
		want any
	}{
		{"nil", nil, nil},
		{"true", true, true},
		{"false", false, false},
		{"positive fixint", 7, int64(7)},
		{"negative fixint", -3, int64(-3)},
		{"int8", -100, int64(-100)},
		{"int16", -30000, int64(-30000)},
		{"int32", int32(-2000000000), int64(-2000000000)},
		{"int64", int64(math.MinInt64), int64(math.MinInt64)},
		{"uint8", uint8(200), int64(200)},
		{"uint16", uint16(60000), int64(60000)},
		{"uint32", uint32(4000000000), int64(4000000000)},
		{"uint64 above MaxInt64", uint64(math.MaxUint64), uint64(math.MaxUint64)},
		{"fixstr", "hi", "hi"},
		{"str8", strings.Repeat("a", 100), strings.Repeat("a", 100)},
		{"str16", strings.Repeat("b", 300), strings.Repeat("b", 300)},
		{"str32", strings.Repeat("c", 70000), strings.Repeat("c", 70000)},
		{"bin", []byte{1, 2, 3}, []byte{1, 2, 3}},
		{"strings", []string{"a", "b"}, []any{"a", "b"}},
		{"nested", map[string]any{"k": []any{1, map[string]any{"z": nil}}}, map[string]any{"k": []any{int64(1), map[string]any{"z": nil}}}},
	}
	for _, c := range cases {
		data, err := encode(nil, c.in, 0)
		if err != nil {
			t.Fatalf("%s: encode: %v", c.name, err)
		}
		got, err := decodeOne(t, data)
		if err != nil || !reflect.DeepEqual(got, c.want) {
			t.Fatalf("%s: got %#v (%v), want %#v", c.name, got, err, c.want)
		}
	}
}

func TestMsgpackStrHeaders(t *testing.T) {
	t.Parallel()
	for size, marker := range map[int]byte{31: 0xbf, 32: 0xd9, 256: 0xda, 65536: 0xdb} {
		data, err := encode(nil, strings.Repeat("x", size), 0)
		if err != nil || data[0] != marker {
			t.Fatalf("len %d: marker %#x (%v), want %#x", size, data[0], err, marker)
		}
	}
}

func TestMsgpackDecodesExtAndFloats(t *testing.T) {
	t.Parallel()
	got, err := decodeOne(t, []byte{0xd4, 0x00, 0x05}) // fixext1: Buffer handle 5
	if err != nil || !reflect.DeepEqual(got, Ext{Type: 0, Data: []byte{5}}) {
		t.Fatalf("ext: %#v %v", got, err)
	}
	got, err = decodeOne(t, []byte{0xcb, 0x3f, 0xf8, 0, 0, 0, 0, 0, 0})
	if err != nil || got != 1.5 {
		t.Fatalf("float64: %#v %v", got, err)
	}
}

func TestMsgpackBounds(t *testing.T) {
	t.Parallel()
	deep := bytes.Repeat([]byte{0x91}, maxDepth+2)
	if _, err := decodeOne(t, append(deep, 0xc0)); err == nil {
		t.Fatal("accepted deep nesting")
	}
	if _, err := decodeOne(t, []byte{0xdd, 0xff, 0xff, 0xff, 0xff}); err == nil {
		t.Fatal("accepted a huge array")
	}
	if _, err := decodeOne(t, []byte{0xdb, 0xff, 0xff, 0xff, 0xff}); err == nil {
		t.Fatal("accepted a huge string")
	}
	if _, err := decodeOne(t, []byte{0xdb, 0, 0, 0, 5, 'a'}); err == nil {
		t.Fatal("accepted a truncated string")
	}
	if _, err := decodeOne(t, []byte{0xc1}); err == nil {
		t.Fatal("accepted the reserved byte")
	}
	if _, err := encode(nil, make([]byte, maxMessageBytes+1), 0); err == nil {
		t.Fatal("encoded an oversize message")
	}
	if _, err := encode(nil, struct{}{}, 0); err == nil {
		t.Fatal("encoded an unsupported type")
	}
}
