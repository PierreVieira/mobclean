package applink

import (
	"bufio"
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"net"
	"path/filepath"
	"time"
)

const (
	// answerTimeout is how long the app has to answer, waits aside.
	answerTimeout = 10 * time.Second
	// maxSocketPath is what fits in a sockaddr_un on macOS, without its last 0.
	maxSocketPath = 103
)

// Why says why the app could not be asked.
type Why string

const (
	// NotRunning: nothing listens on the socket.
	NotRunning Why = "not_running"
	// NotTrusted: something does, and it is not this command's app, or doesn't take
	// this command for its own.
	NotTrusted Why = "not_trusted"
	// NotReady: the app is there, with its setup unfinished.
	NotReady Why = "not_ready"
	// NoAnswer: it did not answer in time, hung up, or said something unreadable.
	NoAnswer Why = "no_answer"
)

// Unavailable is the app out of reach. Sent tells whether a request had already
// reached it: before that, nothing can have been removed.
type Unavailable struct {
	Why  Why
	Sent bool
	Err  error
}

func (u *Unavailable) Error() string {
	return fmt.Sprintf("mobclean is unavailable (%s): %v", u.Why, u.Err)
}
func (u *Unavailable) Unwrap() error { return u.Err }

// Client asks the app. Each call uses a connection of its own.
type Client struct {
	// Socket is the app's socket.
	Socket string
	// Check fails unless the program at the other end is the app. It returns a
	// mark of that process, which must not change during the connection.
	Check func(*net.UnixConn) (process string, err error)
}

// NewClient asks the app a command is inside of, at the socket in dir.
func NewClient(a *App, dir string) *Client {
	return &Client{Socket: filepath.Join(dir, SocketName), Check: a.check}
}

// Clean asks the app to remove items, and waits for the user for at most wait.
// The request goes on in the app when the wait, or ctx, ends first.
func (c *Client) Clean(ctx context.Context, connection string, ids []string, wait time.Duration) (*Request, error) {
	end := time.Now().Add(wait)
	l, err := c.dial(ctx)
	if err != nil {
		return nil, err
	}
	defer l.close()
	r, err := l.ask(call{Op: OpClean, Connection: connection, IDs: ids}, 0)
	if err != nil || !r.State.Open() {
		return r, err
	}
	if left := time.Until(end); left > 0 {
		later, err := l.ask(call{Op: OpStatus, Connection: connection, RequestID: r.ID}, left)
		if err != nil {
			// Why: the request exists, so its id must get to the agent.
			return r, err
		}
		r = later
	}
	return r, nil
}

// Status waits for a request to end for at most wait, and returns it.
func (c *Client) Status(ctx context.Context, connection, id string, wait time.Duration) (*Request, error) {
	l, err := c.dial(ctx)
	if err != nil {
		return nil, err
	}
	defer l.close()
	return l.ask(call{Op: OpStatus, Connection: connection, RequestID: id}, wait)
}

// link is one connection to the app, checked.
type link struct {
	ctx     context.Context
	conn    *net.UnixConn
	r       *bufio.Reader
	check   func(*net.UnixConn) (string, error)
	process string
	nonce   string
	stop    func() bool
	sent    bool
}

func (c *Client) dial(ctx context.Context) (*link, error) {
	if len(c.Socket) > maxSocketPath {
		return nil, &Unavailable{Why: NotRunning, Err: fmt.Errorf("the path of the socket is too long for macOS: %s", c.Socket)}
	}
	d := net.Dialer{Timeout: answerTimeout}
	conn, err := d.DialContext(ctx, "unix", c.Socket)
	if err != nil {
		if ctx.Err() != nil {
			return nil, ctx.Err()
		}
		return nil, &Unavailable{Why: NotRunning, Err: err}
	}
	l := &link{ctx: ctx, conn: conn.(*net.UnixConn), r: bufio.NewReader(conn), check: c.Check}
	l.stop = context.AfterFunc(ctx, func() { _ = conn.Close() })
	_ = conn.SetDeadline(time.Now().Add(answerTimeout))
	var h hello
	if err := readLine(l.r, MaxCall, &h); err != nil {
		l.close()
		if errors.Is(err, io.EOF) && ctx.Err() == nil {
			// The app hangs up without a word on a program it doesn't trust.
			return nil, &Unavailable{Why: NotTrusted, Err: errors.New("the app refused this program")}
		}
		return nil, l.lost(err)
	}
	// Why: after the first line, as before it the other end may still be the
	// listening socket, with nobody on it yet.
	if l.process, err = l.check(l.conn); err != nil {
		l.close()
		return nil, &Unavailable{Why: NotTrusted, Err: err}
	}
	if h.V != Version || h.Type != "hello" || h.Nonce == "" {
		l.close()
		return nil, &Unavailable{Why: NoAnswer, Err: fmt.Errorf("the app speaks version %d, and this server %d", h.V, Version)}
	}
	l.nonce = h.Nonce
	return l, nil
}

func (l *link) close() {
	l.stop()
	_ = l.conn.Close()
}

// lost is the error of a connection that broke.
func (l *link) lost(err error) error {
	if l.ctx.Err() != nil {
		return l.ctx.Err()
	}
	return &Unavailable{Why: NoAnswer, Sent: l.sent, Err: err}
}

// ask sends one call and reads its reply, which may take wait longer than usual.
func (l *link) ask(c call, wait time.Duration) (*Request, error) {
	wait = min(max(wait, 0), MaxWait)
	c.V, c.Nonce, c.WaitMS = Version, l.nonce, wait.Milliseconds()
	b, err := json.Marshal(c)
	if err != nil {
		return nil, err
	}
	_ = l.conn.SetDeadline(time.Now().Add(wait + answerTimeout))
	l.sent = true
	if _, err := l.conn.Write(append(b, '\n')); err != nil {
		return nil, l.lost(err)
	}
	var r reply
	if err := readLine(l.r, MaxReply, &r); err != nil {
		return nil, l.lost(err)
	}
	if now, err := l.check(l.conn); err != nil || now != l.process {
		return nil, &Unavailable{Why: NotTrusted, Sent: true, Err: errors.Join(errors.New("another process answered"), err)}
	}
	switch {
	case r.Error != nil && r.Error.Code == ErrNotReady:
		return nil, &Unavailable{Why: NotReady, Err: r.Error}
	case r.Error != nil:
		return nil, r.Error
	case r.V != Version || r.Type != "reply" || r.Request == nil || CheckRequestID(r.Request.ID) != nil:
		return nil, l.lost(errors.New("the app's answer makes no sense"))
	}
	return r.Request, nil
}
