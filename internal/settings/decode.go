// Package settings interprets one captured base-settings packet from
// the bundled PrinterTool 2.59 and standalone RongtaPrinterTool 2.63. It deliberately provides no upload function.
package settings

import (
	"errors"
	"fmt"
)

// Decode maps the sending controls, not actual firmware state. Reserved or
// newer values must remain visible, never substituted with a guessed default.
func Decode(p []byte) (map[string]any, error) {
	if len(p) != 17 || p[0] != 0x1f || p[1] != 's' || p[11] != 0x1f || p[12] != 'r' || p[14] != 0x1f || p[15] != 't' {
		return nil, errors.New("expected one 17-byte 2.59/2.63 base-settings capture")
	}
	for _, off := range []int{3, 4, 5, 13, 16} {
		if p[off] > 1 {
			return nil, fmt.Errorf("invalid checkbox value at byte %d", off)
		}
	}
	choice := func(n byte, options ...string) string {
		if int(n) < len(options) {
			return options[n]
		}
		return fmt.Sprintf("unknown (%d)", n)
	}
	return map[string]any{
		"baud":                       choice(p[2], "4800", "9600", "19200", "38400", "57600", "115200", "230400", "460800", "921600"),
		"cutter_checked":             p[3] == 0,
		"buzzer_checked":             p[4] == 0,
		"drawer_checked":             p[5] == 0,
		"columns":                    choice(p[6], "48", "42"),
		"density":                    choice(p[7], "Light", "Dark"),
		"code_page_id":               p[8],
		"parity":                     choice(p[9], "None", "Odd", "Even"),
		"font":                       choice(p[10], "A", "B", "C"),
		"auto_reprint_checked":       p[13] == 1,
		"buzzer_after_print_checked": p[16] == 1,
	}, nil
}
