//go:build !windows

package spool

import "errors"

func openQueue(string) (printer, error) {
	return nil, errors.New("Windows printer queues require Windows")
}
