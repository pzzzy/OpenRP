//go:build !windows

package spool

import (
	"strings"
	"testing"
)

func TestUnsupported(t *testing.T) {
	if port, err := Port("A"); port != "" || err == nil || !strings.Contains(err.Error(), "require Windows") {
		t.Fatalf("got %q, %v", port, err)
	}
	if id, err := SendToPort("A", "USB001", []byte("x")); id != 0 || err == nil || !strings.Contains(err.Error(), "require Windows") {
		t.Fatalf("got %d, %v", id, err)
	}
}
