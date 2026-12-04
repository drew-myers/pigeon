Skill :: [].{
	Role : [Orchestrator, Child, Mesh, General]

	select_role : { has_parent : Bool, mesh : Bool } -> Role
	select_role = |{ has_parent, mesh }|
		if mesh {
			Mesh
		} else if has_parent {
			Child
		} else {
			Orchestrator
		}

	stub : Str
	stub =
		\\---
		\\name: pigeon
		\\description: Spawn, monitor, and message other pi sessions in Rex tabs using pgn. Use when delegating work to child agents, checking worker status, replying to a parent orchestrator, or coordinating peer agents in mesh mode.
		\\---
		\\
		\\Run `pgn skill` and follow the guide it prints. The guide is tailored to your role in the current Rex session (orchestrator, child, or mesh peer).

	guide : Role, { name : [Given(Str), None], has_parent : Bool } -> Str
	guide = |role, ctx| {
		identity = match ctx.name {
			Given(n) => "You are registered as `${n}` in this Rex session."
			None => "Run inside a Rex pane (`$REX_BLOCK` set) so `pgn` can scope messaging to your Rex session."
		}
		match role {
			Child =>
				\\# Pigeon (`pgn`) — Child Agent
				\\
				\\${identity} You are a child agent reporting to `parent`.
				\\
				\\## Replying to your parent
				\\
				\\Short message:
				\\```sh
				\\pgn send parent "Tests pass; implemented the login fix."
				\\```
				\\
				\\Multi-line report (stdin):
				\\```sh
				\\pgn send parent <<'EOF'
				\\Summary of changes, test results, and any caveats...
				\\EOF
				\\```
				\\
				\\## Rules
				\\
				\\- Always report back with `pgn send parent` when you finish a task or hit a blocker/question.
				\\- New messages from `parent` arrive automatically in this conversation — do not poll.
				\\- Do not use `rex send`, `rex capture`, or temp files to pass results back.
				\\- Run `pgn --help` for full command reference.
			Orchestrator =>
				\\# Pigeon (`pgn`) — Orchestrator
				\\
				\\${identity} Messaging is in parent/child mode (scoped to this Rex session).
				\\
				\\## Spawn a child agent
				\\
				\\Opens a new Rex tab without stealing focus, sets `PIGEON_PARENT` and `PIGEON_NAME`, and pre-registers the child so you can send a task immediately without waiting for boot:
				\\
				\\```sh
				\\pgn spawn auth-worker -- pi --model <provider/model-id>
				\\```
				\\
				\\Use `--focus` to switch to the new tab, or `-c <dir>` to pick a working directory.
				\\
				\\## Send tasks
				\\
				\\```sh
				\\pgn send auth-worker "Quick follow-up question"
				\\
				\\pgn send auth-worker <<'EOF'
				\\Full task brief in plain text or Markdown...
				\\EOF
				\\```
				\\
				\\## Wait for replies & monitor status
				\\
				\\- End your turn after dispatching tasks — child replies arrive automatically and wake this session. Do not write sleep/poll loops.
				\\- Check live Rex status (`working`, `idle`, `blocked(...)`, `done`, `error`, `exited(...)`) and unread queue counts:
				\\  ```sh
				\\  pgn ls
				\\  pgn ls --all
				\\  ```
				\\  If a child shows `idle` with no reply, send a nudge or inspect its pane.
				\\- Review session message history: `pgn log [target] [--limit N]`.
				\\- Rename this pane (syncs Rex label): `pgn rename <name>`.
				\\- Opt into peer-to-peer messaging across the session if needed: `pgn mesh on` (`pgn mesh off` restores parent/child only).
				\\- Do not use `rex send`, `rex send-key`, `rex capture`, or temp files for agent-to-agent handoffs.
				\\- Run `pgn <command> --help` for flags.
			Mesh => {
				parent_note =
					if ctx.has_parent {
						" Your parent can also be addressed as `parent`."
					} else {
						""
					}
				\\# Pigeon (`pgn`) — Mesh Mode
				\\
				\\${identity} Mesh mode is **on**: any live registered agent in this Rex session can discover and message any other.${parent_note}
				\\
				\\## Discover peers & live status
				\\
				\\```sh
				\\pgn ls
				\\```
				\\
				\\Shows each live peer's name, relation (`parent`, `child`, `peer`), live Rex status (`working`, `idle`, `blocked(...)`, `exited(...)`), unread queue count, and short block ID.
				\\
				\\## Message peers
				\\
				\\```sh
				\\pgn send <peer-name> "Short update or question"
				\\
				\\pgn send <peer-name> <<'EOF'
				\\Multi-line message or handoff...
				\\EOF
				\\```
				\\
				\\## Other commands
				\\
				\\- Messages arrive automatically and wake idle sessions — do not poll or use `rex send`/`rex capture`/temp files for handoffs.
				\\- `pgn log [peer] [--limit N]` — inspect session message history.
				\\- `pgn spawn <name> -- pi --model <ref>` — open another agent in a new Rex tab.
				\\- `pgn rename <name>` — rename this agent and sync its Rex label.
				\\- `pgn mesh off` — return to strict parent/child messaging.
				\\- `pgn <command> --help` — full flags for any command.
			}
			General =>
				\\# Pigeon (`pgn`)
				\\
				\\${identity}
				\\
				\\`pgn` lets `pi` sessions in separate tabs of the same Rex session exchange messages without terminal keystrokes.
				\\
				\\- `pgn spawn <name> -- pi --model <ref>` — open a child agent in a new Rex tab and pre-register it.
				\\- `pgn send <target> [message...]` — send a message (or pipe stdin) to `parent`, an agent name, or a block ID.
				\\- `pgn ls [--all]` — list reachable agents with live Rex status and unread queue counts.
				\\- `pgn log [target] [--limit N]` — show session message history.
				\\- `pgn mesh [on|off|status]` — toggle peer-to-peer messaging beyond parent/child.
				\\- `pgn rename <name>` — rename the current agent and sync its Rex label.
				\\- Run `pgn --help` or `pgn <command> --help` for full details.
		}
	}
}

expect Skill.select_role({ has_parent: False, mesh: False }) == Orchestrator
expect Skill.select_role({ has_parent: True, mesh: False }) == Child
expect Skill.select_role({ has_parent: True, mesh: True }) == Mesh
expect Skill.select_role({ has_parent: False, mesh: True }) == Mesh
expect Skill.stub.starts_with("---\nname: pigeon\n") == True
expect Skill.guide(Child, { name: Given("w1"), has_parent: True }).contains("pgn send parent") == True
expect Skill.guide(Orchestrator, { name: Given("orch"), has_parent: False }).contains("pgn spawn") == True
expect Skill.guide(Mesh, { name: Given("w1"), has_parent: True }).contains("Mesh mode is **on**") == True
