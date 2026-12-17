// Package spool submits printer-ready receipts to a named Windows queue.
package spool

import (
	"errors"
	"fmt"
	"io"
	"strings"
	"unicode/utf8"
)

// Windows printer handles are not thread-safe. Each operation owns a fresh
// handle, including when other queues are blocked inside the spooler.
// https://learn.microsoft.com/en-us/windows/win32/printdocs/openprinter
type printer interface {
	port() (string, error)
	startDoc() (uint32, error)
	startPage() error
	write([]byte) (uint32, error)
	endPage() error
	endDoc() error
	abort() error
	close() error
}

type opener func(string) (printer, error)

// Port returns the queue's single configured port. A name identifies a
// spooler port, not necessarily a unique physical device.
func Port(queue string) (string, error) {
	return portOf(openQueue, queue)
}

func portOf(open opener, queue string) (string, error) {
	p, port, err := checkedOpen(open, queue)
	if err != nil {
		return "", err
	}
	if err := p.close(); err != nil {
		return "", fmt.Errorf("ClosePrinter %q: %w", queue, err)
	}
	return port, nil
}

func checkedOpen(open opener, queue string) (printer, string, error) {
	// Commas can select a job or monitor instead of a printer in OpenPrinter.
	if !utf8.ValidString(queue) || strings.TrimSpace(queue) == "" || strings.ContainsAny(queue, ",\x00") {
		return nil, "", fmt.Errorf("expected an explicit Windows printer queue name, got %q", queue)
	}
	p, err := open(queue)
	if err != nil {
		return nil, "", fmt.Errorf("OpenPrinterW %q: %w", queue, err)
	}
	port, err := p.port()
	if err == nil {
		switch {
		case strings.TrimSpace(port) == "":
			err = errors.New("no port is bound")
		case strings.Contains(port, ","):
			err = fmt.Errorf("printer pooling is enabled (%q), select a single port", port)
		}
	}
	if err != nil {
		if closeErr := p.close(); closeErr != nil {
			err = errors.Join(err, fmt.Errorf("ClosePrinter: %w", closeErr))
		}
		return nil, "", fmt.Errorf("GetPrinterW %q: %w", queue, err)
	}
	return p, port, nil
}

// SendToPort checks the port found during preflight again on the handle used
// to submit one RAW job. This detects a changed binding before StartDocPrinter
// but Windows can still be reconfigured while a job is in flight.
// The caller supplies all ESC/POS settings.
// A nonzero ID means Windows created the job, even when a later step failed.
// Successful submission does not confirm physical delivery.
// https://learn.microsoft.com/en-us/windows/win32/printdocs/writeprinter
func SendToPort(queue, expectedPort string, data []byte) (uint32, error) {
	return send(openQueue, queue, expectedPort, data)
}

func send(open opener, queue, expectedPort string, data []byte) (id uint32, err error) {
	if len(data) == 0 {
		return 0, errors.New("empty RAW job")
	}
	if strings.TrimSpace(expectedPort) == "" || strings.ContainsAny(expectedPort, ",\x00") {
		return 0, errors.New("expected a single preflight port")
	}
	p, port, err := checkedOpen(open, queue)
	if err != nil {
		return 0, err
	}
	defer func() {
		if closeErr := p.close(); closeErr != nil {
			err = errors.Join(err, fmt.Errorf("ClosePrinter: %w", closeErr))
		}
		if err != nil {
			if id != 0 {
				err = fmt.Errorf("queue %q job %d (check output before retrying): %w", queue, id, err)
			} else {
				err = fmt.Errorf("queue %q: %w", queue, err)
			}
		}
	}()
	if !strings.EqualFold(port, expectedPort) {
		return 0, fmt.Errorf("port changed from %q to %q after preflight", expectedPort, port)
	}
	id, err = p.startDoc()
	if err != nil {
		return 0, fmt.Errorf("StartDocPrinterW: %w", err)
	}
	// Never finalize a truncated raster. Abort is best-effort and cannot
	// recall bytes already sent to the hardware. Do not retry automatically.
	// https://learn.microsoft.com/en-us/windows/win32/printdocs/abortprinter
	defer func() {
		if err != nil {
			if abortErr := p.abort(); abortErr != nil {
				err = errors.Join(err, fmt.Errorf("AbortPrinter: %w", abortErr))
			}
		}
	}()
	if err := p.startPage(); err != nil {
		return id, fmt.Errorf("StartPagePrinter: %w", err)
	}
	// Keep each count within a DWORD even for very long rolls.
	for off := 0; off < len(data); {
		size := min(len(data)-off, 1<<20)
		chunk := data[off : off+size]
		n, writeErr := p.write(chunk)
		if writeErr == nil && n != uint32(len(chunk)) {
			writeErr = io.ErrShortWrite
		}
		if writeErr != nil {
			return id, fmt.Errorf("WritePrinter at byte %d of %d (reported %d/%d bytes): %w",
				off, len(data), n, len(chunk), writeErr)
		}
		off += len(chunk)
	}
	if err := p.endPage(); err != nil {
		return id, fmt.Errorf("EndPagePrinter: %w", err)
	}
	if err := p.endDoc(); err != nil {
		return id, fmt.Errorf("EndDocPrinter: %w", err)
	}
	return id, nil
}
