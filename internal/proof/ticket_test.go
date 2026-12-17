package proof

import (
	"bytes"
	"image"
	"testing"
)

func TestInvalidTicket(t *testing.T) {
	for _, tc := range []struct {
		lane, run string
		dots      int
	}{
		{"", "012345", 384}, {"AB", "012345", 384}, {"C", "012345", 576},
		{"A", "00000", 576}, {"A", "0123456", 576}, {"A", "000a00", 384},
		{"B", "00Z000", 576}, {"B", "123456", 512}, {"B", "123456", -1},
	} {
		if im, err := Ticket(tc.lane, tc.run, tc.dots); err == nil || im != nil {
			t.Errorf("accepted %+v", tc)
		}
	}
}

func TestTicketPair(t *testing.T) {
	for _, w := range []int{384, 576} {
		makeTicket := func(lane, run string) *image.Gray {
			im, err := Ticket(lane, run, w)
			if err != nil {
				t.Fatal(err)
			}
			if im.Bounds() != image.Rect(0, 0, w, 336) {
				t.Fatalf("size %v", im.Bounds())
			}
			return im
		}
		a, b := makeTicket("A", "0123AB"), makeTicket("B", "0123AB")
		next := makeTicket("A", "FEDC98")
		var letter, id int
		for i, value := range a.Pix {
			x, y := i%w, i/w
			if value != 0 && value != 255 {
				t.Fatalf("unexpected gray at %d,%d", x, y)
			}
			if value != b.Pix[i] {
				if x >= w*2/5 || y < 64 || y >= 211 {
					t.Fatalf("lane changed outside letter field at %d,%d", x, y)
				}
				letter++
			}
			if value != next.Pix[i] {
				if x < w*2/5 || y < 105 || y >= 174 {
					t.Fatalf("ID changed outside code field at %d,%d", x, y)
				}
				id++
			}
		}
		if letter < 1000 || id < 1000 {
			t.Fatal("lane and ID must both be clearly distinct")
		}
		for _, y := range []int{0, 255, 256, 335} {
			if a.GrayAt(0, y).Y != 0 || a.GrayAt(w-1, y).Y != 0 {
				t.Fatalf("missing edge marks at row %d", y)
			}
		}
		// Across the 256-row boundary every diagonal moves one dot left.
		lo, hi := w/3+10, 2*w/3-10
		before := a.Pix[255*w+lo : 255*w+hi]
		after := a.Pix[256*w+lo-1 : 256*w+hi-1]
		if !bytes.Equal(before, after) || !bytes.Contains(before, []byte{255, 0, 0, 0, 255}) {
			t.Fatal("discontinuous or missing seam pattern")
		}
	}
}
