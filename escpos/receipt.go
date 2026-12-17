// Package escpos renders monochrome raster receipts. Each job is self-contained.
// No printer configuration, cash drawer or firmware commands are generated.
package escpos

import (
	"bytes"
	"encoding/binary"
	"errors"
	"fmt"
	"image"
)

const (
	MaxRows  = 16000 // about 2 m at 203 dpi
	bandRows = 256
)

type Options struct {
	Dots      int    // 576 (80 mm), 384 (58 mm)
	Feed      int    // extra ESC J feed, 0..400 units
	Cut       string // none, partial, full
	Threshold int    // gray values below this become black
}

func (o Options) Validate() error {
	switch {
	case o.Dots != 576 && o.Dots != 384:
		return errors.New("width must be 576 or 384 dots")
	case o.Feed < 0 || o.Feed > 400:
		return errors.New("feed must be 0..400")
	case o.Cut != "none" && o.Cut != "partial" && o.Cut != "full":
		return errors.New("cut must be none, partial or full")
	case o.Threshold < 1 || o.Threshold > 255:
		return errors.New("threshold must be 1..255")
	}
	return nil
}

// Encode keeps input pixels at 1:1. Narrow images are centered on white,
// including any transparent pixels. Oversized input is never silently clipped.
func Encode(src image.Image, o Options) ([]byte, error) {
	if err := o.Validate(); err != nil {
		return nil, err
	}
	if src == nil {
		return nil, errors.New("missing image")
	}
	b := src.Bounds()
	if b.Empty() || b.Dx() > o.Dots || b.Dy() > MaxRows {
		return nil, fmt.Errorf("image must fit within %d x %d dots", o.Dots, MaxRows)
	}
	stride := o.Dots / 8
	job := make([]byte, 0, 2+(stride+8)*b.Dy()+10)
	job = append(job, 0x1b, '@')
	left := (o.Dots - b.Dx()) / 2
	for top := 0; top < b.Dy(); top += bandRows {
		h := min(b.Dy()-top, bandRows)
		job = append(job, 0x1d, 'v', '0', 0, byte(stride), 0, byte(h), byte(h>>8))
		off := len(job)
		job = append(job, make([]byte, h*stride)...)
		for y := 0; y < h; y++ {
			for x := 0; x < b.Dx(); x++ {
				// RGBA returns 16-bit premultiplied channels.
				r, g, bl, a := src.At(b.Min.X+x, b.Min.Y+top+y).RGBA()
				gray := (299*r+587*g+114*bl+500)/1000 + (65535 - a)
				if gray>>8 < uint32(o.Threshold) {
					dot := left + x
					job[off+y*stride+dot/8] |= 0x80 >> uint(dot%8)
				}
			}
		}
	}
	for n := o.Feed; n > 0; n -= 255 {
		job = append(job, 0x1b, 'J', byte(min(n, 255)))
	}
	switch o.Cut {
	case "partial":
		job = append(job, 0x1d, 'V', 'B', 0)
	case "full":
		job = append(job, 0x1d, 'V', 'A', 0)
	}
	return job, nil
}

// Receipt is reconstructed from the bytes on the wire. Image excludes feed.
type Receipt struct {
	Image *image.Gray
	Bands int
	Feed  int
	Cut   string
}

// Decode accepts only the single-receipt GS v 0 dialect used by Encode.
// Binary raster data is consumed by declared length, never as commands.
func Decode(job []byte) (*Receipt, error) {
	if !bytes.HasPrefix(job, []byte{0x1b, '@'}) {
		return nil, errors.New("missing ESC @")
	}
	p := job[2:]
	r := &Receipt{Cut: "none"}
	var data []byte
	var stride, rows int
	for bytes.HasPrefix(p, []byte{0x1d, 'v', '0', 0}) {
		if len(p) < 8 {
			return nil, errors.New("truncated raster header")
		}
		w, h := int(binary.LittleEndian.Uint16(p[4:])), int(binary.LittleEndian.Uint16(p[6:]))
		if (w != 48 && w != 72) || (stride != 0 && w != stride) || h == 0 || h > MaxRows-rows {
			return nil, fmt.Errorf("invalid raster at byte %d (%d bytes x %d rows)", len(job)-len(p), w, h)
		}
		if len(p)-8 < w*h {
			return nil, errors.New("truncated raster pixels")
		}
		stride = w
		rows += h
		r.Bands++
		data = append(data, p[8:8+w*h]...)
		p = p[8+w*h:]
	}
	if rows == 0 {
		return nil, errors.New("no normal GS v 0 raster")
	}
	for len(p) >= 3 && p[0] == 0x1b && p[1] == 'J' {
		r.Feed += int(p[2])
		if r.Feed > 400 || p[2] == 0 {
			return nil, errors.New("invalid extra feed")
		}
		p = p[3:]
	}
	switch string(p) {
	case "":
	case "\x1dVA\x00":
		r.Cut = "full"
	case "\x1dVB\x00":
		r.Cut = "partial"
	default:
		return nil, fmt.Errorf("unknown or truncated command at byte %d", len(job)-len(p))
	}
	r.Image = image.NewGray(image.Rect(0, 0, stride*8, rows))
	for i, b := range data {
		for bit := 0; bit < 8; bit++ {
			if b&(0x80>>bit) == 0 {
				r.Image.Pix[8*i+bit] = 255
			}
		}
	}
	return r, nil
}
