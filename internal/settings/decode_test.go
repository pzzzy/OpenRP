package settings

import (
	"reflect"
	"testing"
)

func TestBase(t *testing.T) {
	// Synthetic only. UI checkbox polarity changes in the trailing groups.
	p := []byte{31, 's', 2, 0, 1, 1, 0, 1, 7, 1, 2, 31, 'r', 1, 31, 't', 0}
	want := map[string]any{"baud": "19200", "cutter_checked": true, "buzzer_checked": false, "drawer_checked": false, "columns": "48", "density": "Dark", "code_page_id": byte(7), "parity": "Odd", "font": "C", "auto_reprint_checked": true, "buzzer_after_print_checked": false}
	got, err := Decode(p)
	if err != nil || !reflect.DeepEqual(got, want) {
		t.Fatalf("%v, %v", got, err)
	}
	for _, i := range []int{0, 1, 3, 4, 5, 11, 12, 13, 14, 15, 16} {
		bad := append([]byte(nil), p...)
		bad[i] = 0xff
		if _, err := Decode(bad); err == nil {
			t.Errorf("accepted invalid byte %d", i)
		}
	}
	if _, err := Decode(p[:16]); err == nil {
		t.Fatal("accepted truncated capture")
	}
	p[7] = 42
	if got, err := Decode(p); err != nil || got["density"] != "unknown (42)" {
		t.Fatalf("unknown density: %v, %v", got, err)
	}
}
