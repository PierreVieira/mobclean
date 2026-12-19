package mcpserver

import (
	"fmt"
	"regexp"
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
// This is the one place to check the agent against the connections set up in
// the app (issue #41). That list does not exist yet, so every valid name may read.
func (c Connection) Allowed() error { return nil }
