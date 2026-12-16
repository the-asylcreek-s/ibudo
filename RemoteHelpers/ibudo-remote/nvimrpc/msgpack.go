// Package nvimrpc is a small msgpack-RPC client for Neovim's own --listen socket.
package nvimrpc

import (
	"bufio"
	"encoding/binary"
	"errors"
	"fmt"
	"io"
	"math"
)

const (
	maxDepth        = 32
	maxMessageBytes = 8 << 20 // bound on one encoded or decoded message
)

var (
	errTooDeep  = errors.New("nvimrpc: msgpack nesting too deep")
	errTooLarge = errors.New("nvimrpc: msgpack message too large")
)

// Ext is a msgpack extension value. Neovim sends Buffer, Window and Tabpage handles this way.
type Ext struct {
	Type int8
	Data []byte
}

// encode appends v as msgpack. Supported: nil, bool, every int and uint width, string, []byte,
// []string, []any and map[string]any.
func encode(buf []byte, v any, depth int) ([]byte, error) {
	if depth > maxDepth {
		return nil, errTooDeep
	}
	switch v := v.(type) {
	case nil:
		buf = append(buf, 0xc0)
	case bool:
		buf = append(buf, map[bool]byte{false: 0xc2, true: 0xc3}[v])
	case int:
		buf = appendInt(buf, int64(v))
	case int8:
		buf = appendInt(buf, int64(v))
	case int16:
		buf = appendInt(buf, int64(v))
	case int32:
		buf = appendInt(buf, int64(v))
	case int64:
		buf = appendInt(buf, v)
	case uint:
		buf = appendUint(buf, uint64(v))
	case uint8:
		buf = appendUint(buf, uint64(v))
	case uint16:
		buf = appendUint(buf, uint64(v))
	case uint32:
		buf = appendUint(buf, uint64(v))
	case uint64:
		buf = appendUint(buf, v)
	case string:
		buf = appendHeader(buf, len(v), 0xa0, 31, 0xd9, 0xda, 0xdb)
		buf = append(buf, v...)
	case []byte:
		buf = appendHeader(buf, len(v), 0, -1, 0xc4, 0xc5, 0xc6)
		buf = append(buf, v...)
	case []string:
		buf = appendHeader(buf, len(v), 0x90, 15, 0, 0xdc, 0xdd)
		for _, s := range v {
			buf, _ = encode(buf, s, depth+1)
		}
	case []any:
		buf = appendHeader(buf, len(v), 0x90, 15, 0, 0xdc, 0xdd)
		for _, item := range v {
			var err error
			if buf, err = encode(buf, item, depth+1); err != nil {
				return nil, err
			}
		}
	case map[string]any:
		buf = appendHeader(buf, len(v), 0x80, 15, 0, 0xde, 0xdf)
		for key, item := range v {
			var err error
			buf, _ = encode(buf, key, depth+1)
			if buf, err = encode(buf, item, depth+1); err != nil {
				return nil, err
			}
		}
	default:
		return nil, fmt.Errorf("nvimrpc: cannot encode %T", v)
	}
	if len(buf) > maxMessageBytes {
		return nil, errTooLarge
	}
	return buf, nil
}

// appendHeader writes a length prefix: the fix form (base|n) when n <= fixMax, else the 8/16/32-bit
// form with the given markers (a zero marker means that width does not exist).
func appendHeader(buf []byte, n int, base byte, fixMax int, m8, m16, m32 byte) []byte {
	switch {
	case n <= fixMax:
		return append(buf, base|byte(n))
	case m8 != 0 && n <= math.MaxUint8:
		return append(buf, m8, byte(n))
	case n <= math.MaxUint16:
		return binary.BigEndian.AppendUint16(append(buf, m16), uint16(n))
	default:
		return binary.BigEndian.AppendUint32(append(buf, m32), uint32(n))
	}
}

func appendUint(buf []byte, v uint64) []byte {
	switch {
	case v <= 0x7f:
		return append(buf, byte(v))
	case v <= math.MaxUint8:
		return append(buf, 0xcc, byte(v))
	case v <= math.MaxUint16:
		return binary.BigEndian.AppendUint16(append(buf, 0xcd), uint16(v))
	case v <= math.MaxUint32:
		return binary.BigEndian.AppendUint32(append(buf, 0xce), uint32(v))
	default:
		return binary.BigEndian.AppendUint64(append(buf, 0xcf), v)
	}
}

func appendInt(buf []byte, v int64) []byte {
	switch {
	case v >= 0:
		return appendUint(buf, uint64(v))
	case v >= -32:
		return append(buf, byte(v))
	case v >= math.MinInt8:
		return append(buf, 0xd0, byte(v))
	case v >= math.MinInt16:
		return binary.BigEndian.AppendUint16(append(buf, 0xd1), uint16(v))
	case v >= math.MinInt32:
		return binary.BigEndian.AppendUint32(append(buf, 0xd2), uint32(v))
	default:
		return binary.BigEndian.AppendUint64(append(buf, 0xd3), uint64(v))
	}
}

// decoder reads one message at a time from a stream, charging every byte against a budget.
type decoder struct {
	r         *bufio.Reader
	remaining int
}

// next decodes one value and resets the budget first. Values decode to: nil, bool, int64 (uint64
// only above MaxInt64), float64, string, []byte (bin), []any, map[string]any (keys must be str or
// bin) and Ext.
func (d *decoder) next() (any, error) {
	d.remaining = maxMessageBytes
	return d.value(0)
}

func (d *decoder) take(n int) ([]byte, error) {
	if n < 0 || n > d.remaining {
		return nil, errTooLarge
	}
	d.remaining -= n
	data := make([]byte, n)
	_, err := io.ReadFull(d.r, data)
	return data, unexpected(err)
}

func (d *decoder) uint(n int) (uint64, error) {
	var raw [8]byte
	if n > d.remaining {
		return 0, errTooLarge
	}
	d.remaining -= n
	if _, err := io.ReadFull(d.r, raw[8-n:]); err != nil {
		return 0, unexpected(err)
	}
	return binary.BigEndian.Uint64(raw[:]), nil
}

// unexpected turns an EOF in the middle of a value into io.ErrUnexpectedEOF.
func unexpected(err error) error {
	if err == io.EOF {
		return io.ErrUnexpectedEOF
	}
	return err
}

func (d *decoder) value(depth int) (any, error) {
	if depth > maxDepth {
		return nil, errTooDeep
	}
	if d.remaining < 1 {
		return nil, errTooLarge
	}
	d.remaining--
	b, err := d.r.ReadByte()
	if err != nil {
		return nil, err
	}
	switch {
	case b <= 0x7f:
		return int64(b), nil
	case b >= 0xe0:
		return int64(int8(b)), nil
	case b&0xe0 == 0xa0:
		return d.str(int(b & 0x1f))
	case b&0xf0 == 0x90:
		return d.array(int(b&0x0f), depth)
	case b&0xf0 == 0x80:
		return d.mapping(int(b&0x0f), depth)
	}
	switch b {
	case 0xc0:
		return nil, nil
	case 0xc2:
		return false, nil
	case 0xc3:
		return true, nil
	case 0xcc, 0xcd, 0xce, 0xcf:
		v, err := d.uint(1 << (b - 0xcc))
		if err != nil {
			return nil, err
		}
		if v > math.MaxInt64 {
			return v, nil
		}
		return int64(v), nil
	case 0xd0, 0xd1, 0xd2, 0xd3:
		width := 1 << (b - 0xd0)
		v, err := d.uint(width)
		if err != nil {
			return nil, err
		}
		shift := 64 - 8*uint(width)
		return int64(v<<shift) >> shift, nil
	case 0xca:
		v, err := d.uint(4)
		return float64(math.Float32frombits(uint32(v))), err
	case 0xcb:
		v, err := d.uint(8)
		return math.Float64frombits(v), err
	case 0xd9, 0xda, 0xdb:
		n, err := d.length(1 << (b - 0xd9))
		if err != nil {
			return nil, err
		}
		return d.str(n)
	case 0xc4, 0xc5, 0xc6:
		n, err := d.length(1 << (b - 0xc4))
		if err != nil {
			return nil, err
		}
		return d.take(n)
	case 0xdc, 0xdd:
		n, err := d.length(2 << (b - 0xdc))
		if err != nil {
			return nil, err
		}
		return d.array(n, depth)
	case 0xde, 0xdf:
		n, err := d.length(2 << (b - 0xde))
		if err != nil {
			return nil, err
		}
		return d.mapping(n, depth)
	case 0xd4, 0xd5, 0xd6, 0xd7, 0xd8:
		return d.ext(1 << (b - 0xd4))
	case 0xc7, 0xc8, 0xc9:
		n, err := d.length(1 << (b - 0xc7))
		if err != nil {
			return nil, err
		}
		return d.ext(n)
	}
	return nil, fmt.Errorf("nvimrpc: invalid msgpack byte 0x%02x", b)
}

func (d *decoder) length(width int) (int, error) {
	n, err := d.uint(width)
	if err != nil {
		return 0, err
	}
	if n > maxMessageBytes {
		return 0, errTooLarge
	}
	return int(n), nil
}

func (d *decoder) str(n int) (any, error) {
	data, err := d.take(n)
	return string(data), err
}

func (d *decoder) ext(n int) (any, error) {
	data, err := d.take(n + 1)
	if err != nil {
		return nil, err
	}
	return Ext{Type: int8(data[0]), Data: data[1:]}, nil
}

func (d *decoder) array(n, depth int) (any, error) {
	if n > d.remaining { // every element takes at least one byte
		return nil, errTooLarge
	}
	items := make([]any, 0, min(n, 64)) // n is the peer's claim; grow as elements arrive
	for range n {
		item, err := d.value(depth + 1)
		if err != nil {
			return nil, unexpected(err)
		}
		items = append(items, item)
	}
	return items, nil
}

func (d *decoder) mapping(n, depth int) (any, error) {
	if n > d.remaining/2 { // every pair takes at least two bytes
		return nil, errTooLarge
	}
	items := make(map[string]any, min(n, 64))
	for range n {
		key, err := d.value(depth + 1)
		if err != nil {
			return nil, unexpected(err)
		}
		item, err := d.value(depth + 1)
		if err != nil {
			return nil, unexpected(err)
		}
		switch key := key.(type) {
		case string:
			items[key] = item
		case []byte:
			items[string(key)] = item
		default:
			return nil, fmt.Errorf("nvimrpc: unsupported map key %T", key)
		}
	}
	return items, nil
}
