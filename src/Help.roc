import Args

Help :: [].{
	version : Str
	version = "0.1.0"

	main : Str
	main =
		\\pgn - lightweight inter-agent messaging for pi + rex
		\\
		\\Usage:
		\\  pgn <command> [options]
		\\  pgn --version | -V
		\\
		\\Commands:
		\\  spawn <name> [--focus] [-c <dir>] [-- <cmd...>]
		\\      Open a new Rex tab for a child agent (default cmd: pi) and register it.
		\\  send <target> [message...]
		\\      Send a message to 'parent', an agent name, or a block ID. Reads stdin if no message is given.
		\\  ls [--all] [--json]
		\\      List reachable agents with live Rex status and unread queue counts.
		\\  log [target] [--limit N] [--json]
		\\      Show message history for this Rex session.
		\\  mesh [on|off|status] [--json]
		\\      Allow or restrict peer-to-peer messaging beyond parent/child.
		\\  rename <name> [--json]
		\\      Rename the current agent and update its Rex label.
		\\  register [--name <name>] [--sync-rex] [--json]
		\\      Register the current Rex pane (called automatically by the pi extension).
		\\  recv [--peek | --watch] [--json]
		\\      Claim and print queued messages for the current pane (or stream with --watch).
		\\  skill [--stub]
		\\      Print agent usage instructions tailored to this pane's role.
		\\  prune
		\\      Remove state directories older than 7 days for closed Rex sessions.
		\\
		\\Run 'pgn <command> --help' for details on a specific command.

	subcommand : Args.Subcommand -> Str
	subcommand = |sub|
		match sub {
			Spawn =>
				\\Usage: pgn spawn <name> [--focus] [-c <dir>] [--json] [-- <cmd...>]
				\\
				\\Open a new Rex tab in the current session, set PIGEON_PARENT and PIGEON_NAME,
				\\label the tab and block, and pre-register the child so 'pgn send <name>' works
				\\immediately without waiting for startup.
				\\
				\\Options:
				\\  --focus         Switch focus to the new tab (default: false)
				\\  -c, --cwd DIR   Working directory for the new tab (default: current directory)
				\\  --json          Output JSON
				\\  -- <cmd...>     Command to run (default: pi)
			Send =>
				\\Usage: pgn send [--json] <target> [message...]
				\\
				\\Send a plain-text message to <target>, which may be:
				\\  - 'parent' (resolves to your parent agent)
				\\  - an agent name (e.g. 'auth-worker')
				\\  - a full or short Rex block ID
				\\
				\\If no message arguments are given (or '-'), the message body is read from stdin.
				\\Only parent/child messaging is allowed unless 'pgn mesh on' is enabled.
			Ls =>
				\\Usage: pgn ls [--all] [--json]
				\\
				\\List agents in the current Rex session with live status from Rex.
				\\By default shows reachable live agents (parent/children, or all live peers in mesh mode).
				\\
				\\Options:
				\\  --all   Include self, unreachable peers, and closed agents
				\\  --json  Output JSON
			Log =>
				\\Usage: pgn log [target] [--limit N] [--json]
				\\
				\\Show recent messages in the current Rex session (oldest first).
				\\
				\\Options:
				\\  --limit N  Maximum number of messages to show (default: 50)
				\\  --json     Output JSON
			Mesh =>
				\\Usage: pgn mesh [on|off|status] [--json]
				\\
				\\View or toggle session-wide mesh messaging.
				\\When off (default), agents can only message their parent and direct children.
				\\When on, any registered agent in the Rex session can message any other.
			Rename =>
				\\Usage: pgn rename <name> [--json]
				\\
				\\Rename the current agent in this Rex session and update its Rex label.
				\\If this pane is the only pane in its tab, the Rex tab title is updated as well.
				\\
				\\Options:
				\\  --json  Output JSON
			Register =>
				\\Usage: pgn register [--name <name>] [--sync-rex] [--json]
				\\
				\\Idempotently register the current Rex pane in this session's pigeon store.
				\\
				\\Options:
				\\  --name NAME  Set or update this agent's name
				\\  --sync-rex   Also update the Rex block label to match the agent name
				\\  --json       Output JSON
			Recv =>
				\\Usage: pgn recv [--peek | --watch] [--json]
				\\
				\\Atomically claim queued undelivered messages for the current Rex pane.
				\\With --watch, stay running and emit messages as they arrive (NDJSON with --json).
				\\
				\\Options:
				\\  --peek       Inspect queued messages without marking them delivered
				\\  -w, --watch  Keep running and stream incoming messages as they arrive
				\\  --json       Output JSON (array normally, one JSON object per line with --watch)
			Skill =>
				\\Usage: pgn skill [--stub]
				\\
				\\Print agent instructions tailored to the current Rex pane's role
				\\(orchestrator, child, mesh peer, or general when outside Rex).
				\\
				\\Options:
				\\  --stub  Print the SKILL.md stub with YAML frontmatter for installation
			Prune =>
				\\Usage: pgn prune
				\\
				\\Remove state directories under ~/.local/state/pigeon/ that are older than
				\\7 days and no longer correspond to a live Rex session.
		}
}
