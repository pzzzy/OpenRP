// These tests check source-level invariants. Microsoft GPDCheck handles the
// actual GPD grammar and a FILE: capture verifies what Windows really emits.
package driver_test

import (
	"encoding/binary"
	"encoding/hex"
	"fmt"
	"os"
	"regexp"
	"strings"
	"testing"

	"rongta/escpos"
)

func source(t *testing.T, name string) string {
	t.Helper()
	b, err := os.ReadFile("package/OpenRP." + name)
	if err != nil {
		t.Fatal(err)
	}
	return strings.ReplaceAll(string(b), "\r\n", "\n")
}

// Match a single named block in this project's one-entry-per-line layout.
func block(t *testing.T, text, key string) string {
	t.Helper()
	pattern := regexp.MustCompile(`(?m)^( *)\*` + regexp.QuoteMeta(key) + `\n *\{\n`)
	match := pattern.FindAllStringSubmatch(text, -1)
	if len(match) != 1 {
		t.Fatalf("missing block %s", key)
	}
	_, rest, _ := strings.Cut(text, match[0][0])
	body, _, ok := strings.Cut(rest, "\n"+match[0][1]+"}\n")
	if !ok {
		t.Fatalf("unclosed block %s", key)
	}
	return body + "\n"
}

func need(t *testing.T, text string, lines ...string) {
	t.Helper()
	for _, line := range lines {
		if !regexp.MustCompile(`(?m)^ *` + regexp.QuoteMeta(line) + `$`).MatchString(text) {
			t.Fatalf("missing line %s", line)
		}
	}
}

func TestPackage(t *testing.T) {
	gpd, inf := source(t, "gpd"), source(t, "inf")
	need(t, inf, `CatalogFile=OpenRP.cat`, `DefaultDestDir=66000`, `DriverIsolation=2`, `PnpLockdown=1`,
		`Model="OpenRP Receipt 203"`, `%Model%=OpenRP,OpenRP_Receipt_203`,
		`CopyFiles=@OpenRP.gpd`, `DataFile=OpenRP.gpd`, `OpenRP.gpd=1`,
		`CoreDriverSections="{D20EA372-DD35-4950-9ED8-A6335AFE79F0},UNIDRV.OEM,UNIDRV_DATA"`,
		`CoreDriverDependencies={D20EA372-DD35-4950-9ED8-A6335AFE79F0}`, `[PrinterPackageInstallation.amd64]`, `PackageAware=TRUE`)
	need(t, gpd, `*CodePage: 1252`, `*PrintSchemaPrivateNamespaceURI: "https://github.com/pzzzy/OpenRP/print/1"`,
		`*ModelName: "OpenRP Receipt 203"`, `*GPDFileName: "OpenRP.gpd"`,
		`*MasterUnits: PAIR(203,203)`, `*DPI: PAIR(203,203)`, `*TextDPI: PAIR(203,203)`,
		`*RasterSendAllData?: TRUE`, `*SendMultipleRows?: TRUE`, `*MaxMultipleRowBytes: 1728`,
		`*OutputDataFormat: H_BYTE`, `*MirrorRasterByte?: FALSE`, `*EjectPageWithFF?: FALSE`,
		`*CursorYAfterSendBlockData: AUTO_INCREMENT`, `*CursorXAfterSendBlockData: AT_CURSOR_X_ORIGIN`,
		`*DefaultOption: Roll80x100`, `*DefaultOption: HT_PATSIZE_AUTO`)
	if regexp.MustCompile(`(?i)\.dll|LanguageMonitor|PortMonitor|AddReg|AddPort|USBPRINT|LPTENUM`).MatchString(inf) {
		t.Fatal("package must use the inbox core on existing ports")
	}
}

// Interpret only the escaped literals and the two little-endian variables
// used here. Do not treat a model of the wire stream as a Windows capture.
func command(t *testing.T, text, order string) []byte {
	t.Helper()
	need(t, text, "*Order: "+order)
	m := regexp.MustCompile(`(?m)^ *\*Cmd: "(?:<([0-9A-F ]+)>)?"$`).FindStringSubmatch(text)
	if len(m) != 2 {
		t.Fatal("expected ESC/POS command literal")
	}
	b, err := hex.DecodeString(strings.ReplaceAll(m[1], " ", ""))
	if err != nil {
		t.Fatal(err)
	}
	return b
}

func TestRasterAndFinishing(t *testing.T) {
	gpd := source(t, "gpd")
	start := command(t, block(t, gpd, "Command: CmdStartJob"), "JOB_SETUP.10")
	need(t, gpd, `*Command: CmdSendBlockData: "<1D 76 30 00>" %l{RasterDataWidthInBytes} %l{RasterDataHeightInPixels}`)
	need(t, gpd, `*Command: CmdFF: ""`, `*Command: CmdCR: ""`, `*Command: CmdLF: ""`)
	// Detect unexpected additional command strings such as an implicit form
	// feed, cutter on every page or a persisted device setting.
	if strings.Count(gpd, `*Cmd:`)-strings.Count(gpd, `*Cmd: ""`) != 4 || strings.Count(gpd, `*Command:`) != 5+strings.Count(gpd, `*Option:`) {
		t.Fatal("unexpected command count")
	}
	feedFeature, cutterFeature := block(t, gpd, "Feature: TailFeed"), block(t, gpd, "Feature: Cutter")
	for _, spec := range []string{feedFeature, cutterFeature} {
		need(t, spec, "*FeatureType: JOB_PROPERTY", "*DefaultOption: None")
	}
	for _, form := range []struct {
		name             string
		roll, dots, rows int
	}{
		{"Roll80x50", 640, 576, 400}, {"Roll80x100", 640, 576, 800},
		{"Roll80x200", 640, 576, 1600}, {"Roll58x100", 464, 384, 800},
	} {
		t.Run(form.name, func(t *testing.T) {
			spec := block(t, gpd, "Option: "+form.name)
			margin := (form.roll - form.dots) / 2
			need(t, spec,
				fmt.Sprintf("*PageDimensions: PAIR(%d,%d)", form.roll, form.rows),
				fmt.Sprintf("*PrintableArea: PAIR(%d,%d)", form.dots, form.rows),
				fmt.Sprintf("*PrintableOrigin: PAIR(%d,0)", margin),
				fmt.Sprintf("*CursorOrigin: PAIR(%d,0)", margin))
			data := append([]byte{}, start...)
			stride := form.dots / 8
			for left := form.rows; left > 0; {
				h := min(left, 1728/stride)
				data = append(data, 0x1d, 'v', '0', 0)
				data = binary.LittleEndian.AppendUint16(data, uint16(stride))
				data = binary.LittleEndian.AppendUint16(data, uint16(h))
				pixels := make([]byte, h*stride)
				pixels[0] = 0x80
				pixels[len(pixels)-1] = 1
				data = append(data, pixels...)
				left -= h
			}
			for name, feed := range map[string]int{"None": 0, "Short": 80, "Long": 160} {
				f := block(t, feedFeature, "Option: "+name)
				for name, cut := range map[string]string{"None": "none", "Partial": "partial"} {
					c := block(t, cutterFeature, "Option: "+name)
					job := append(data, command(t, f, "JOB_FINISH.10")...)
					job = append(job, command(t, c, "JOB_FINISH.20")...)
					result, err := escpos.Decode(job)
					if err != nil {
						t.Fatal(err)
					}
					img := result.Image
					if result.Feed != feed || result.Cut != cut || img.Rect.Dx() != form.dots || img.Rect.Dy() != form.rows ||
						img.Pix[0] != 0 || img.Pix[1] != 255 || img.Pix[len(img.Pix)-1] != 0 {
						t.Fatalf("unexpected raster or ending, wanted feed=%d cut=%s", feed, cut)
					}
				}
			}
		})
	}
}
