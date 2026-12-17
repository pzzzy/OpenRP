package spool

import "testing"

// No installed printers, running spooler, or physical output required.
func TestWinspoolImports(t *testing.T) {
	if _, err := loadSpooler(); err != nil {
		t.Fatal(err)
	}
}
