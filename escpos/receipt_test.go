package escpos

import (
	"bytes"
	"image"
	"image/color"
	"image/draw"
	"testing"
)

func TestWireBytes(t *testing.T) {
	// Deliberately use a non-zero origin, transparent white background and
	// a 2-byte-wide pattern spanning a byte boundary.
	src := image.NewNRGBA(image.Rect(30, 10, 46, 11))
	for _, x := range []int{0, 2, 7, 8, 15} {
		src.Set(30+x, 10, color.Black)
	}
	src.Set(31, 10, color.NRGBA{A: 127}) // white composite = 128
	src.Set(39, 10, color.NRGBA{A: 128}) // white composite = 127
	o := Options{Dots: 576, Threshold: 128, Cut: "partial", Feed: 400}
	got, err := Encode(src, o)
	if err != nil {
		t.Fatal(err)
	}
	want := append([]byte{0x1b, 0x40, 0x1d, 0x76, 0x30, 0, 72, 0, 1, 0}, make([]byte, 72)...)
	want[10+35] = 0xa1
	want[10+36] = 0xc1
	want = append(want, 0x1b, 0x4a, 255, 0x1b, 0x4a, 145, 0x1d, 0x56, 0x42, 0)
	if !bytes.Equal(got, want) {
		t.Fatalf("job: %x\nwant: %x", got, want)
	}
}

func TestBands(t *testing.T) {
	for _, dots := range []int{384, 576} {
		for _, h := range []int{1, 255, 256, 257, 519} {
			src := image.NewGray(image.Rect(0, 0, dots, h))
			draw.Draw(src, src.Bounds(), image.White, image.Point{}, draw.Src)
			for y := 0; y < h; y++ {
				src.SetGray(y%dots, y, color.Gray{})
			}
			for _, cut := range []string{"none", "partial", "full"} {
				job, err := Encode(src, Options{Dots: dots, Threshold: 128, Cut: cut, Feed: h % 401})
				if err != nil {
					t.Fatal(err)
				}
				if h >= 256 && (job[8] != 0 || job[9] != 1) {
					t.Fatal("height is not little-endian")
				}
				r, err := Decode(job)
				if err != nil {
					t.Fatal(err)
				}
				if r.Bands != (h+255)/256 || r.Feed != h%401 || r.Cut != cut || !bytes.Equal(src.Pix, r.Image.Pix) {
					t.Fatalf("round trip failed at %dx%d %s", dots, h, cut)
				}
			}
		}
	}
}

func TestCommandBytesInsideRaster(t *testing.T) {
	p := append([]byte{27, 64, 29, 118, 48, 0, 48, 0, 1, 0}, make([]byte, 48)...)
	copy(p[10:], []byte{29, 86, 66, 0, 27, 74, 200, 29, 118, 48, 0})
	r, err := Decode(p)
	if err != nil || r.Feed != 0 || r.Cut != "none" {
		t.Fatalf("raster treated as commands: %+v %v", r, err)
	}
	for i := 0; i < len(p); i++ {
		if _, err := Decode(p[:i]); err == nil {
			t.Fatalf("accepted prefix %d", i)
		}
	}
	for _, bad := range [][]byte{{27, 74, 0}, {29, 86, 66}, {29, 86, 65, 0, 0}, {27, 74, 255, 27, 74, 200}, {27, 112, 0, 10, 10}, {29, 118, 48, 0, 72, 0, 1, 0}, {29, 118, 48, 0, 48, 0, 255, 255}} {
		if _, err := Decode(append(p, bad...)); err == nil {
			t.Fatalf("accepted suffix %x", bad)
		}
	}
}

func TestInputLimits(t *testing.T) {
	o := Options{Dots: 576, Threshold: 128, Cut: "none"}
	for _, src := range []image.Image{nil, image.NewGray(image.Rect(0, 0, 0, 1)), image.NewGray(image.Rect(0, 0, 577, 1)), image.NewGray(image.Rect(0, 0, 1, MaxRows+1))} {
		if _, err := Encode(src, o); err == nil {
			t.Fatal("accepted invalid dimensions")
		}
	}
	for _, opt := range []Options{{575, 0, "none", 128}, {576, 401, "none", 128}, {576, -1, "none", 128}, {576, 0, "", 128}, {576, 0, "full", 256}, {576, 0, "none", 0}} {
		if opt.Validate() == nil {
			t.Fatalf("accepted %+v", opt)
		}
	}
}

func FuzzDecode(f *testing.F) {
	p, _ := Encode(image.NewGray(image.Rect(0, 0, 1, 1)), Options{384, 80, "partial", 100})
	f.Add(p)
	f.Add([]byte{})
	f.Fuzz(func(t *testing.T, data []byte) {
		r, err := Decode(data)
		if err == nil && (r.Image.Bounds().Dy() > MaxRows || r.Bands < 1 || r.Feed > 400) {
			t.Fatal("invalid decoded receipt")
		}
	})
}
