package main

import (
	"bytes"
	"errors"
	"io"
	"os"
	"path/filepath"
	"strings"
	"testing"
	"time"

	"rongta/escpos"
)

func TestNoSideEffects(t *testing.T) {
	dir := filepath.Join(t.TempDir(), "proof")
	// Nil backend deliberately panics if a dry run opens any printer.
	var log bytes.Buffer
	if err := run([]string{"proof", "-out", dir}, &log, backend{}); err != nil {
		t.Fatal(err)
	}
	if !strings.Contains(log.String(), "Dry run") {
		t.Fatal(log.String())
	}
	for _, lane := range []string{"A", "B"} {
		raw := filepath.Join(dir, lane+".prn")
		png := filepath.Join(dir, lane+".png")
		if err := run([]string{"inspect", "-file", raw}, io.Discard, backend{}); err != nil {
			t.Fatal(err)
		}
		if err := run([]string{"print", "-image", png, "-out", png + ".test"}, io.Discard, backend{}); err != nil {
			t.Fatal(err)
		}
		want, err := os.ReadFile(raw)
		if err != nil {
			t.Fatal(err)
		}
		got, err := os.ReadFile(filepath.Join(png+".test", "A.prn"))
		if err != nil || !bytes.Equal(want, got) {
			t.Fatalf("preview round trip failed %v", err)
		}
	}
	if run([]string{"proof", "-out", dir, "-send", "-a", "Example"}, io.Discard, backend{}) == nil {
		t.Fatal("overwrote existing evidence")
	}
}

func TestBlockedPreflight(t *testing.T) {
	b := backend{port: func(queue string) (string, error) {
		switch queue {
		case "missing":
			return "", errors.New("missing")
		case "stock":
			return "RongtaUSB PORT:", nil
		case "file":
			return "FILE:", nil
		default:
			return "usb001", nil
		}
	}}
	for _, args := range [][]string{{}, {"-b", "two"}, {"-a", "one", "-b", "ONE"}, {"-a", "one", "-b", "two"}, {"-a", "one", "-b", "missing"}, {"-a", "one", "-b", "stock"}, {"-a", "file"}, {"-a", "\\\\host\\printer"}, {"-a", "one", "-cut", "invalid"}, {"-a", "one", "-dots", "123"}, {"-a", "one", "extra"}} {
		if err := run(append([]string{"proof", "-send"}, args...), io.Discard, b); err == nil {
			t.Errorf("accepted: %v", args)
		}
	}
}

func TestIndependentSubmission(t *testing.T) {
	dir := filepath.Join(t.TempDir(), "run")
	entered := make(chan struct{})
	ready := make(chan struct{})
	b := backend{
		port: func(q string) (string, error) { return "port-" + q, nil },
		send: func(q, p string, job []byte) (uint32, error) {
			if p != "port-"+q {
				t.Errorf("misrouted %q via %q", q, p)
			}
			if q == "USB" {
				close(entered)
				select {
				case <-ready:
				case <-time.After(5 * time.Second):
					t.Error("blocked LAN behind USB")
				}
				return 0, errors.New("paper out")
			}
			select {
			case <-entered:
			case <-time.After(5 * time.Second):
				t.Error("serialized jobs")
			}
			close(ready)
			got, err := os.ReadFile(filepath.Join(dir, "B.prn"))
			if err != nil || !bytes.Equal(got, job) {
				t.Error("wrong job on LAN")
			}
			r, err := escpos.Decode(job)
			if err != nil || r.Image.Bounds().Dx() != 384 || r.Cut != "partial" || r.Feed != 340 {
				t.Error("wrong options")
			}
			return 51, nil
		},
	}
	var log bytes.Buffer
	err := run([]string{"proof", "-a", "USB", "-b", "LAN", "-send", "-out", dir, "-cut", "partial", "-feed", "340", "-dots", "384"}, &log, b)
	if err == nil || !strings.Contains(err.Error(), "paper out") || !strings.Contains(log.String(), "B accepted by Windows as job 51") {
		t.Fatalf("%v %s", err, &log)
	}
}

func TestSettingsComparison(t *testing.T) {
	dir := t.TempDir()
	a, b := filepath.Join(dir, "a"), filepath.Join(dir, "b")
	p := []byte{31, 's', 0, 0, 0, 0, 0, 0, 0, 0, 0, 31, 'r', 1, 31, 't', 0}
	if err := os.WriteFile(a, p, 0600); err != nil {
		t.Fatal(err)
	}
	p[7] = 1
	if err := os.WriteFile(b, p, 0600); err != nil {
		t.Fatal(err)
	}
	var log bytes.Buffer
	if err := run([]string{"settings", "-file", a, "-compare", b}, &log, backend{}); err != nil {
		t.Fatal(err)
	}
	if !strings.Contains(log.String(), `"before": "Light"`) || !strings.Contains(log.String(), `"after": "Dark"`) || strings.Contains(log.String(), "baud") {
		t.Fatal(log.String())
	}
}
