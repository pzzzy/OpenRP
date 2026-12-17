package spool

import (
	"bytes"
	"errors"
	"io"
	"strings"
	"testing"
	"unicode/utf16"
	"unsafe"
)

type fakePrinter struct {
	queue, binding string
	ops            []string
	fail           map[string]error
	short          bool
	data           bytes.Buffer
}

func (p *fakePrinter) record(op string) error {
	p.ops = append(p.ops, op)
	return p.fail[op]
}
func (p *fakePrinter) open(queue string) (printer, error) {
	p.queue = queue
	return p, p.record("open")
}
func (p *fakePrinter) port() (string, error) { return p.binding, p.record("port") }
func (p *fakePrinter) startDoc() (uint32, error) {
	if err := p.record("start"); err != nil {
		return 0, err
	}
	return 42, nil
}
func (p *fakePrinter) write(data []byte) (uint32, error) {
	if p.short {
		data = data[:len(data)/2]
	}
	n, _ := p.data.Write(data)
	return uint32(n), p.record("write")
}
func (p *fakePrinter) startPage() error { return p.record("page") }
func (p *fakePrinter) endPage() error   { return p.record("endpage") }
func (p *fakePrinter) endDoc() error    { return p.record("end") }
func (p *fakePrinter) abort() error     { return p.record("abort") }
func (p *fakePrinter) close() error     { return p.record("close") }

func TestIndependentQueues(t *testing.T) {
	for queue, port := range map[string]string{"RP332 USB": "USB001", "RP332 網路": "IP_192.0.2.1"} {
		t.Run(queue, func(t *testing.T) {
			t.Parallel()
			p := &fakePrinter{binding: port}
			raw := append(bytes.Repeat([]byte{0x1d, 0, 0xff}, 400000), queue...)
			id, err := send(p.open, queue, port, raw)
			if err != nil || id != 42 || p.queue != queue || !bytes.Equal(p.data.Bytes(), raw) {
				t.Fatalf("job %d, err %v, queue %q, bytes %d", id, err, p.queue, p.data.Len())
			}
			if got := strings.Join(p.ops, " "); got != "open port start page write write endpage end close" {
				t.Fatal(got)
			}
		})
	}
}

func TestChangedBinding(t *testing.T) {
	p := &fakePrinter{binding: "USB001"}
	want, err := portOf(p.open, "RP332")
	if err != nil || want != p.binding || strings.Join(p.ops, " ") != "open port close" {
		t.Fatalf("preflight got %q, %v, %v", want, err, p.ops)
	}
	p.ops = nil
	p.binding = "USB002"
	id, err := send(p.open, "RP332", want, []byte("x"))
	if id != 0 || err == nil || !strings.Contains(err.Error(), "port changed") || strings.Join(p.ops, " ") != "open port close" {
		t.Fatalf("job %d, err %v, ops %v", id, err, p.ops)
	}
}

func TestPortCleanup(t *testing.T) {
	fault := errors.New("failed to close")
	p := &fakePrinter{binding: "USB001", fail: map[string]error{"close": fault}}
	if port, err := portOf(p.open, "A"); port != "" || !errors.Is(err, fault) {
		t.Fatalf("got %q, %v", port, err)
	}
	p.binding = "USB001,USB002"
	if _, err := portOf(p.open, "A"); !errors.Is(err, fault) || !strings.Contains(err.Error(), "pooling") {
		t.Fatal(err)
	}
}

func TestNoDefaultFallback(t *testing.T) {
	p := &fakePrinter{}
	for _, q := range []string{"", " ", "A\x00B", "A, Job 1", ", XcvPort USB001", "\xff"} {
		if _, err := send(p.open, q, "USB001", []byte("x")); err == nil {
			t.Errorf("accepted %q", q)
		}
	}
	for _, expected := range []string{"", " ", "USB001,USB002", "USB001\x00"} {
		if _, err := send(p.open, "A", expected, []byte("x")); err == nil {
			t.Errorf("accepted %q", expected)
		}
	}
	if _, err := send(p.open, "A", "USB001", nil); err == nil || len(p.ops) > 0 {
		t.Fatalf("invalid request opened a queue: %v, %v", err, p.ops)
	}
	for _, port := range []string{"", "USB001,USB002"} {
		p := &fakePrinter{binding: port}
		if _, err := send(p.open, "A", "USB001", []byte("x")); err == nil || strings.Join(p.ops, " ") != "open port close" {
			t.Errorf("binding %q: %v, %v", port, err, p.ops)
		}
	}
}

func TestFailureCleanup(t *testing.T) {
	for _, tc := range []struct {
		fail string
		id   uint32
		ops  string
	}{
		{"open", 0, "open"},
		{"port", 0, "open port close"},
		{"start", 0, "open port start close"},
		{"page", 42, "open port start page abort close"},
		{"write", 42, "open port start page write abort close"},
		{"endpage", 42, "open port start page write endpage abort close"},
		{"end", 42, "open port start page write endpage end abort close"},
		{"close", 42, "open port start page write endpage end close"},
	} {
		t.Run(tc.fail, func(t *testing.T) {
			fault := errors.New("provider error")
			p := &fakePrinter{binding: "USB001", fail: map[string]error{tc.fail: fault}}
			id, err := send(p.open, "A", "USB001", []byte("x"))
			if id != tc.id || !errors.Is(err, fault) || strings.Join(p.ops, " ") != tc.ops {
				t.Fatalf("job %d, err %v, ops %v", id, err, p.ops)
			}
		})
	}
}

func TestShortWritePreservesCleanupErrors(t *testing.T) {
	a, c := errors.New("abort failed"), errors.New("close failed")
	p := &fakePrinter{binding: "USB001", short: true, fail: map[string]error{"abort": a, "close": c}}
	id, err := send(p.open, "A", "USB001", []byte("abcd"))
	if id != 42 || !errors.Is(err, io.ErrShortWrite) || !errors.Is(err, a) || !errors.Is(err, c) ||
		!strings.Contains(err.Error(), "2/4") || strings.Join(p.ops, " ") != "open port start page write abort close" {
		t.Fatalf("job %d, err %v, ops %v", id, err, p.ops)
	}
}

func TestPortBuffer(t *testing.T) {
	const port = "列印機 1"
	const header = unsafe.Sizeof(printerInfo5{})
	buf := append(make([]uint16, header/2), utf16.Encode([]rune(port+"\x00"))...)
	used := uint32(2 * len(buf))
	info := (*printerInfo5)(unsafe.Pointer(&buf[0]))
	addr := uintptr(unsafe.Pointer(&buf[header/2]))
	info.port = addr
	if got, err := parsePort(buf, used); err != nil || got != port {
		t.Fatalf("got %q, %v", got, err)
	}
	for _, n := range []uint32{0, used - 2, used - 1, used + 2} {
		if _, err := parsePort(buf, n); err == nil {
			t.Errorf("accepted invalid returned size %d", n)
		}
	}
	for _, ptr := range []uintptr{0, addr - 2, addr + 1, addr + uintptr(used)} {
		info.port = ptr
		if _, err := parsePort(buf, used); err == nil {
			t.Errorf("accepted invalid port address %x", ptr)
		}
	}
}
