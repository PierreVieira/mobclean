//go:build !darwin

package applink

import (
	"errors"
	"net"
)

// check always fails: the app is a Mac app.
func (a *App) check(*net.UnixConn) (string, error) {
	return "", errors.New("the app only runs on macOS")
}
