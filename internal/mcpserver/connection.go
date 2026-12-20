package mcpserver

import (
	"fmt"
	"regexp"

	"github.com/PierreVieira/mobclean/internal/applink"
)

// A Connection is what the settings of one agent start: mobclean mcp --agent NAME.
type Connection struct {
	// Agent is the connection's id, such as claude-code. Empty when the server
	// was started without --agent.
	//
	// It comes only from the command line. The name the client reports over the
	// protocol (clientInfo) can be anything, and must never decide anything.
	Agent string
}

var agentName = regexp.MustCompile(`^[a-z0-9]+(-[a-z0-9]+)*$`)

const maxAgentName = 64

// NewConnection validates the value of --agent.
func NewConnection(agent string) (Connection, error) {
	if agent != "" && (len(agent) > maxAgentName || !agentName.MatchString(agent)) {
		return Connection{}, fmt.Errorf("--agent %q: use lowercase letters, digits and single hyphens, %d characters at most, such as claude-code", agent, maxAgentName)
	}
	return Connection{Agent: agent}, nil
}

// Allowed says whether the connection may use the tools, with the reason when
// it may not. The server asks before every call, so one the user disconnects
// loses access on its next call, in a session already open too.
//
// app is the app's list, read again each time; nil for a command installed
// without the app, where nobody connects agents and the tools only read. A server
// started without --agent is no connection, and reads too: it is the same as
// running mobclean scan.
func (c Connection) Allowed(app func() (applink.Settings, error)) error {
	if app == nil || c.Agent == "" {
		return nil
	}
	s, err := app()
	if err != nil {
		return fmt.Errorf("mobclean's list of connected agents can't be read, so no agent has access: %w", err)
	}
	if !s.Knows(c.Agent) {
		return fmt.Errorf("%s is not connected to mobclean: the user connects agents in the mobclean app, in Settings > Agents", c.Agent)
	}
	return nil
}
