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
	// openTimeout is how long a closed app has to open and answer, from the call.
	openTimeout = 10 * time.Second
	// openRetry is the pause between two tries while the app opens.
	openRetry = 100 * time.Millisecond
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
	// Opened: the app was closed, and opening it was tried.
	Opened bool
	Err    error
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
	// Open opens the app, in the background, when it is closed. Nil leaves it closed.
	Open func(context.Context) error

	// opening holds one token: calls made at once open the app once.
	opening chan struct{}
	// timeout is openTimeout, shorter in tests.
	timeout time.Duration
}

// NewClient asks the app a command is inside of, at the socket in dir.
func NewClient(a *App, dir string) *Client {
	return &Client{Socket: filepath.Join(dir, SocketName), Check: a.check, Open: a.open,
		opening: make(chan struct{}, 1), timeout: openTimeout}
}

// Clean asks the app to remove items, and waits for the user for at most wait.
// The request goes on in the app when the wait, or ctx, ends first. A closed app
// is opened: the time that takes counts in wait.
func (c *Client) Clean(ctx context.Context, connection string, ids []string, wait time.Duration) (*Request, error) {
	return c.request(ctx, call{Op: OpClean, Connection: connection, IDs: ids}, wait)
}

// BringBack asks the app to restore (OpRestore) or recreate (OpRecreate) a removed
// item, by its id in the history, and waits like Clean.
func (c *Client) BringBack(ctx context.Context, op, connection, id string, wait time.Duration) (*Request, error) {
	return c.request(ctx, call{Op: op, Connection: connection, ID: id}, wait)
}

func (c *Client) request(ctx context.Context, what call, wait time.Duration) (*Request, error) {
	end := time.Now().Add(wait)
	l, err := c.dialOrOpen(ctx)
	if err != nil {
		return nil, err
	}
	defer l.close()
	r, err := l.ask(what, 0)
	if err != nil || !r.State.Open() {
		return r, err
	}
	if left := time.Until(end); left > 0 {
		later, err := l.ask(call{Op: OpStatus, Connection: what.Connection, RequestID: r.ID}, left)
		if err != nil {
			// Why: the request exists, so its id must get to the agent.
			return r, err
		}
		r = later
	}
	return r, nil
}

// Status waits for a request to end for at most wait, and returns it. It opens
// nothing: an app that quit has forgotten its requests.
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

// dialOrOpen dials the app, and opens it first when nothing listens. The app has
// openTimeout in all to say hello, checked like any other: the program that
// answers must still be the app around this command.
func (c *Client) dialOrOpen(ctx context.Context) (*link, error) {
	l, err := c.dial(ctx)
	if c.Open == nil || !notRunning(err) || len(c.Socket) > maxSocketPath {
		return l, err
	}
	limit, cancel := context.WithTimeout(ctx, c.timeout)
	defer cancel()
	// Why: the call's own end is told apart from the app taking too long.
	tooLate := func() (*link, error) {
		if ctx.Err() != nil {
			return nil, ctx.Err()
		}
		return nil, &Unavailable{Why: NotRunning, Opened: true, Err: fmt.Errorf("the app did not answer %s after it was opened", c.timeout)}
	}
	select {
	case c.opening <- struct{}{}:
		defer func() { <-c.opening }()
	case <-limit.Done():
		return tooLate()
	}
	// Another call may have opened it meanwhile.
	for opened := false; ; opened = true {
		// Why: the link lives as long as ctx, so only its greeting is under limit.
		l, err := c.dialBy(ctx, limit)
		if !notRunning(err) {
			return l, err
		}
		if !opened {
			if err := c.Open(limit); err != nil && limit.Err() == nil {
				return nil, &Unavailable{Why: NotRunning, Opened: true, Err: fmt.Errorf("the app could not be opened: %w", err)}
			}
		}
		select {
		case <-time.After(openRetry):
		case <-limit.Done():
			return tooLate()
		}
	}
}

func notRunning(err error) bool {
	var u *Unavailable
	return errors.As(err, &u) && u.Why == NotRunning
}

func (c *Client) dial(ctx context.Context) (*link, error) { return c.dialBy(ctx, ctx) }

// dialBy is dial with an earlier end for the greeting than answerTimeout, when
// limit has one.
func (c *Client) dialBy(ctx, limit context.Context) (*link, error) {
	if len(c.Socket) > maxSocketPath {
		return nil, &Unavailable{Why: NotRunning, Err: fmt.Errorf("the path of the socket is too long for macOS: %s", c.Socket)}
	}
	by := time.Now().Add(answerTimeout)
	if t, ok := limit.Deadline(); ok && t.Before(by) {
		by = t
	}
	d := net.Dialer{Deadline: by}
	conn, err := d.DialContext(ctx, "unix", c.Socket)
	if err != nil {
		if ctx.Err() != nil {
			return nil, ctx.Err()
		}
		return nil, &Unavailable{Why: NotRunning, Err: err}
	}
	l := &link{ctx: ctx, conn: conn.(*net.UnixConn), r: bufio.NewReader(conn), check: c.Check}
	l.stop = context.AfterFunc(ctx, func() { _ = conn.Close() })
	_ = conn.SetDeadline(by)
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
