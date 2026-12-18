package driver_test

import (
	"bytes"
	"fmt"
	"image"
	"os"
	"path/filepath"
	"testing"

	"rongta/escpos"
)

// Verify every solid pixel, not just the outer bounds of the raster. The
// halftone is renderer-dependent, so measure its eight steps by ink coverage.
func checkPage(t *testing.T, img *image.Gray, page, height int) {
	t.Helper()
	var wedge [8]int
	left := 272 - 64*page
	for y := 0; y < height; y++ {
		for x := 0; x < img.Rect.Dx(); x++ {
			ink := img.GrayAt(x, page*height+y).Y == 0
			if y >= 128 && y < 224 && x >= 32 && x < 352 {
				if ink {
					wedge[(x-32)/40]++
				}
				continue
			}
			want := (x >= 32 && x < 34 && y >= 32 && y < 96) ||
				(x >= 128 && x < 132 && y >= 32 && y < 72) ||
				(x >= left && x < left+48 && y >= 288 && y < 320)
			if ink != want {
				t.Fatalf("incorrect dot at page %d, x=%d y=%d", page+1, x, y)
			}
		}
	}
	levels := 1
	for i := 1; i < len(wedge); i++ {
		if wedge[i] > wedge[i-1] {
			t.Fatalf("unordered gray steps %v", wedge)
		}
		if wedge[i] < wedge[i-1] {
			levels++
		}
	}
	if levels < 6 {
		t.Fatalf("only %d distinguishable levels in %v", levels, wedge)
	}
}

// TestWindowsCaptures consumes actual .prn output on Windows CI. It can also
// replay the extracted OpenRP-captures artifact without Windows or a printer.
func TestWindowsCaptures(t *testing.T) {
	dir := os.Getenv("OPENRP_CAPTURE_DIR")
	if dir == "" {
		t.Skip("set OPENRP_CAPTURE_DIR to the Windows capture artifact")
	}
	check := func(path string, width, height, pages, feed int, cut bool) []byte {
		t.Helper()
		job, err := os.ReadFile(filepath.Join(dir, filepath.FromSlash(path+".prn")))
		if err != nil {
			t.Fatal(err)
		}
		r, err := escpos.Decode(job)
		if err != nil {
			t.Fatalf("%s: %v", path, err)
		}
		ending := []byte{}
		if feed != 0 {
			ending = append(ending, 0x1b, 'J', byte(feed))
		}
		cutter := "none"
		if cut {
			cutter = "partial"
			ending = append(ending, 0x1d, 'V', 'B', 0)
		}
		if r.Image.Rect != image.Rect(0, 0, width, height*pages) || r.Feed != feed || r.Cut != cutter ||
			!bytes.HasSuffix(job, ending) || len(job) != 2+width/8*height*pages+8*r.Bands+len(ending) {
			t.Fatalf("%s: unexpected dimensions or ending (%v, feed %d, cut %s)", path, r.Image.Rect, r.Feed, r.Cut)
		}
		for page := 0; page < pages; page++ {
			checkPage(t, r.Image, page, height)
		}
		return r.Image.Pix
	}
	dotnet := check("probe", 576, 800, 1, 0, false)
	win32 := check("gdi/default", 576, 800, 1, 0, false)
	if !bytes.Equal(dotnet, win32) {
		t.Fatal("PrintDocument and direct GDI produced different default images")
	}
	check("gdi/two-pages", 576, 800, 2, 0, false)
	check("gdi/user-A-two-pages", 576, 400, 2, 80, true)
	check("gdi/user-B", 384, 800, 1, 160, false)
	check("gdi/app-A", 576, 400, 1, 80, true)
	check("gdi/app-B", 384, 800, 1, 160, false)
	for form, dim := range map[string][2]int{"Roll80x50": {576, 400}, "Roll80x100": {576, 800}, "Roll80x200": {576, 1600}, "Roll58x100": {384, 800}} {
		for _, ht := range []string{"AUTO", "4x4", "8x8"} {
			for feed, n := range map[string]int{"None": 0, "Short": 80, "Long": 160} {
				for _, cut := range []string{"None", "Partial"} {
					name := fmt.Sprintf("gdi/%s-HT_PATSIZE_%s-%s-%s", form, ht, feed, cut)
					check(name, dim[0], dim[1], 1, n, cut == "Partial")
				}
			}
		}
	}
	t.Log("Verified all 79 captured jobs including both pages of the two-page jobs")
}
