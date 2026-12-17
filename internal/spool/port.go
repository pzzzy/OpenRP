package spool

import (
	"errors"
	"unicode/utf16"
	"unsafe"
)

// PRINTER_INFO_5W contains pointers into the caller's own GetPrinterW buffer.
// Convert the port address to an offset and read only within returned data.
// https://learn.microsoft.com/en-us/windows/win32/printdocs/printer-info-5
type printerInfo5 struct {
	name, port                              uintptr
	attributes, deviceTimeout, retryTimeout uint32
}

func parsePort(buf []uint16, used uint32) (string, error) {
	const header = unsafe.Sizeof(printerInfo5{})
	if uintptr(used) < header || used%2 != 0 || used/2 > uint32(len(buf)) {
		return "", errors.New("invalid PRINTER_INFO_5 size")
	}
	base := unsafe.Pointer(&buf[0])
	offset := (*printerInfo5)(base).port - uintptr(base)
	if offset < header || offset%2 != 0 || offset >= uintptr(used) {
		return "", errors.New("invalid PRINTER_INFO_5 port location")
	}
	port := buf[offset/2 : used/2]
	for i, unit := range port {
		if unit == 0 {
			return string(utf16.Decode(port[:i])), nil
		}
	}
	return "", errors.New("unterminated PRINTER_INFO_5 port")
}
