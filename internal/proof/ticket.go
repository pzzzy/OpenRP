// Package proof draws a pair of printable routing and raster checks.
package proof

import (
	"errors"
	"image"
	"image/draw"
	"strings"
)

const height = 336

// Ticket creates one monochrome receipt. Print A and B with the same run ID.
// At eight dots per millimetre the raster is 42 mm long, before any feed.
func Ticket(lane, run string, dots int) (*image.Gray, error) {
	if lane != "A" && lane != "B" {
		return nil, errors.New("lane must be A or B")
	}
	if len(run) != 6 || strings.Trim(run, "0123456789ABCDEF") != "" {
		return nil, errors.New("run ID must be six uppercase hexadecimal digits")
	}
	if dots != 384 && dots != 576 {
		return nil, errors.New("ticket width must be 384 or 576 dots")
	}
	t := ticket{image.NewGray(image.Rect(0, 0, dots, height))}
	draw.Draw(t, t.Bounds(), image.White, image.Point{}, draw.Src)
	t.edges(dots)

	scale := dots / 192
	margin := 8 * scale
	titleScale := scale + 1
	titleY := (74 - 7*titleScale) / 2
	t.text("ROUTE TEST", margin, titleY, titleScale)
	width := "384 DOTS"
	if dots == 576 {
		width = "576 DOTS"
	}
	t.text(width, dots-margin-span(width, titleScale), titleY, titleScale)
	for x := margin; x < dots-margin; x += 8 {
		t.ink(x, 62, 4, 2)
		t.ink(x, 211, 4, 2)
	}

	// Use a large shape for lane identification even from across a room.
	// The smaller type stays on an integer grid at both roll widths.
	center := dots / 5
	t.letter(lane, center, 137)
	right := (dots+2*center)/2 - 6
	t.center("RUN ID", right, 80, 3)
	t.center(run, right, 137-7*(scale+4)/2, scale+4)
	t.center("SAME ON A + B", right, 174, scale)
	t.patterns(dots, scale)
	return t.Gray, nil
}

type ticket struct{ *image.Gray }

func (t ticket) ink(x, y, w, h int) {
	draw.Draw(t, image.Rect(x, y, x+w, y+h), image.Black, image.Point{}, draw.Src)
}

func (t ticket) edges(w int) {
	// Mirrored end marks flag clipping or reversed bit order. The ruler
	// marks every 8 dots, with longer ticks every 40.
	for x := 0; x < w; x += 8 {
		h := 4
		if x%40 == 0 {
			h = 9
		}
		t.ink(x, 0, 1, h)
		t.ink(x, height-h, 1, h)
	}
	for _, x := range []int{0, w - 2} {
		t.ink(x, 0, 2, 15)
		t.ink(x, height-15, 2, 15)
	}
}

func (t ticket) letter(lane string, cx, cy int) {
	const w, h = 100, 110
	for y := 0; y < h; y++ {
		for x := 0; x < w; x++ {
			v := y * 100 / h
			var on bool
			if lane == "A" {
				edge := 24 + v*76/99
				d := max(99-2*x, 2*x-99)
				on = d < edge && (d >= edge-40 || (v >= 60 && v < 76))
			} else {
				// Two bowls with a longer lower arc. Each counter is
				// knocked out after both outer curves are drawn.
				on = (bowl(x, v, 59, 26, 34, 27) || bowl(x, v, 62, 72, 36, 28)) &&
					(x < 22 || !(bowl(x, v, 57, 29, 14, 12) || bowl(x, v, 60, 70, 15, 13)))
			}
			if on {
				t.Pix[(cy-h/2+y)*t.Stride+cx-w/2+x] = 0
			}
		}
	}
}

// A straight left section and an elliptical right end.
func bowl(x, y, cx, cy, rx, ry int) bool {
	dx, dy := max(0, x-cx), y-cy
	return dx*dx*ry*ry+dy*dy*rx*rx <= rx*rx*ry*ry
}

func (t ticket) patterns(w, scale int) {
	// The side arrows point between rows 255 and 256, where adjacent
	// 256-row GS v 0 bands should meet. The diagonal strokes should join.
	for i := 0; i < 8; i++ {
		t.ink(i, 248+i, 1, 16-2*i)
		t.ink(w-1-i, 248+i, 1, 16-2*i)
	}
	const top, bottom = 228, 284
	column := w / 6
	for y := top; y < bottom; y++ {
		for x := 12; x < w-12; x++ {
			var black bool
			switch {
			case x < column-4:
				black = x%4 == 0
			case x >= column+4 && x < column*2-8:
				black = x%8 < 2
			case x >= column*2+8 && x < column*4-8:
				black = (x+y)%12 < 3
			case x >= column*4+8 && x < column*5-4:
				black = x%8 < 4 && (y+2)%8 < 4
			case x >= column*5+8:
				black = (x-8)%16 < 8 && (y-top)%16 < 8
			}
			if black {
				t.Pix[y*t.Stride+x] = 0
			}
		}
	}
	t.center("1+2 DOTS", column, 297, scale)
	t.center("ROW 256", w/2, 297, scale)
	t.center("4+8 DOTS", w-column, 297, scale)
}
