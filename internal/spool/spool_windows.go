package spool

import (
	"errors"
	"fmt"
	"sync"
	"syscall"
	"unsafe"
)

type api struct {
	open, get, close, abort *syscall.Proc
	startDoc, endDoc, write *syscall.Proc
	startPage, endPage      *syscall.Proc
}

// Resolve all procedures before starting a job. Restrict the system driver
// lookup to System32, even when launched from a writable download folder.
// https://learn.microsoft.com/en-us/windows/win32/api/libloaderapi/nf-libloaderapi-loadlibraryexw
var loadSpooler = sync.OnceValues(func() (*api, error) {
	load := syscall.NewLazyDLL("kernel32.dll").NewProc("LoadLibraryExW")
	if err := load.Find(); err != nil {
		return nil, err
	}
	const searchSystem32 = 0x800
	name, _ := syscall.UTF16PtrFromString("winspool.drv")
	h, _, lastErr := load.Call(uintptr(unsafe.Pointer(name)), 0, searchSystem32)
	if h == 0 {
		return nil, fmt.Errorf("load winspool.drv: %w", lastErr)
	}
	dll := &syscall.DLL{Name: "winspool.drv", Handle: syscall.Handle(h)}
	a := &api{}
	for name, dst := range map[string]**syscall.Proc{
		"OpenPrinterW": &a.open, "GetPrinterW": &a.get, "ClosePrinter": &a.close,
		"StartDocPrinterW": &a.startDoc, "EndDocPrinter": &a.endDoc,
		"StartPagePrinter": &a.startPage, "EndPagePrinter": &a.endPage,
		"WritePrinter": &a.write, "AbortPrinter": &a.abort,
	} {
		proc, err := dll.FindProc(name)
		if err != nil {
			dll.Release()
			return nil, err
		}
		*dst = proc
	}
	return a, nil
})

type winPrinter struct {
	h   uintptr
	api *api
}

// BOOL and StartDocPrinter's DWORD are both 32 bits. LastError can be
// stale on success and some providers leave it unset on failure.
func result(r uintptr, lastErr error) error {
	if uint32(r) != 0 {
		return nil
	}
	if lastErr == syscall.Errno(0) {
		return errors.New("print provider failed without an error code")
	}
	return lastErr
}

func openQueue(queue string) (printer, error) {
	a, err := loadSpooler()
	if err != nil {
		return nil, err
	}
	name, err := syscall.UTF16PtrFromString(queue)
	if err != nil {
		return nil, err
	}
	p := &winPrinter{api: a}
	r, _, lastErr := a.open.Call(uintptr(unsafe.Pointer(name)), uintptr(unsafe.Pointer(&p.h)), 0)
	if err := result(r, lastErr); err != nil {
		return nil, err
	}
	return p, nil
}

// https://learn.microsoft.com/en-us/windows/win32/printdocs/getprinter
func (p *winPrinter) port() (string, error) {
	// Size first, so a provider packing strings from the end of the buffer
	// has no spare bytes. Allow one resize if a name grows between calls.
	var buf []uint16
	for attempt := 0; attempt < 3; attempt++ {
		var used uint32
		size := uint32(2 * len(buf))
		r, _, lastErr := p.api.get.Call(p.h, 5,
			uintptr(unsafe.Pointer(unsafe.SliceData(buf))), uintptr(size), uintptr(unsafe.Pointer(&used)))
		err := result(r, lastErr)
		if err == nil {
			return parsePort(buf, used)
		}
		if err != syscall.ERROR_INSUFFICIENT_BUFFER || used <= size || used > 1<<20 {
			return "", err
		}
		buf = make([]uint16, (used+1)/2)
	}
	return "", errors.New("printer configuration kept changing")
}

// https://learn.microsoft.com/en-us/windows/win32/printdocs/doc-info-1
// https://learn.microsoft.com/en-us/windows/win32/printdocs/startdocprinter
func (p *winPrinter) startDoc() (uint32, error) {
	title, _ := syscall.UTF16PtrFromString("Rongta receipt")
	raw, _ := syscall.UTF16PtrFromString("RAW")
	doc := struct{ name, output, datatype *uint16 }{title, nil, raw}
	id, _, lastErr := p.api.startDoc.Call(p.h, 1, uintptr(unsafe.Pointer(&doc)))
	return uint32(id), result(id, lastErr)
}

func (p *winPrinter) write(data []byte) (uint32, error) {
	var n uint32
	r, _, lastErr := p.api.write.Call(p.h, uintptr(unsafe.Pointer(&data[0])),
		uintptr(len(data)), uintptr(unsafe.Pointer(&n)))
	return n, result(r, lastErr)
}

func (p *winPrinter) call(proc *syscall.Proc) error {
	r, _, lastErr := proc.Call(p.h)
	return result(r, lastErr)
}

func (p *winPrinter) startPage() error { return p.call(p.api.startPage) }
func (p *winPrinter) endPage() error   { return p.call(p.api.endPage) }
func (p *winPrinter) endDoc() error    { return p.call(p.api.endDoc) }
func (p *winPrinter) abort() error     { return p.call(p.api.abort) }
func (p *winPrinter) close() error     { return p.call(p.api.close) }
