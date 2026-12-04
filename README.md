# pigeon (`pgn`)

Messenger pigeons for agents. Lightweight inter-agent messaging for `pi` sessions running in `rex` terminal tabs.

- **Scoped per `rex` session:** each Rex session gets its own SQLite database under `~/.local/state/pigeon/<session_id>/pigeon.db`.
- **Rex as live source of truth:** `pgn` queries Rex for live tabs, labels, and OSC 7501 `program_status` (`working`, `idle`, `blocked`, `done`, `error`).
- **Parent/child by default:** children address their orchestrator with `parent`; opt into peer-to-peer messaging with `pgn mesh on`.
- **Zero-keystroke push delivery:** `pi-extension/pigeon.ts` watches a per-pane notify file and delivers incoming messages into `pi` via `pi.sendMessage(..., { deliverAs: "followUp", triggerTurn: true })`.

## Build & install

Inside `nix develop` (or with `just` installed):

```sh
just install-pgn    # builds with Nix and installs pgn into ~/.local/bin/pgn
just install-ext    # symlinks pi-extension/pigeon.ts into ~/.pi/agent/extensions/pigeon.ts
just install-skill  # writes SKILL.md stub into ~/.agents/skills/pigeon/SKILL.md
just install        # runs all three
```

Override install locations with `PIGEON_BIN_DIR`, `PI_EXTENSIONS_DIR`, and `PI_SKILLS_DIR`. To remove them, run `just uninstall-pgn`, `just uninstall-ext`, `just uninstall-skill`, or `just uninstall`.

For quick testing without installing:

```sh
nix build
PIGEON_BIN="$PWD/result/bin/pgn" pi -e "$PWD/pi-extension/pigeon.ts"
```

## CLI overview

```sh
pgn spawn <name> [--focus] [-c <dir>] [--json] [-- <cmd...>]  # open a Rex tab (default cmd: pi)
pgn send [--json] <target> [message...]                       # send arg or stdin to parent, name, or block ID
pgn ls [--all] [--json]                                       # list reachable agents + live Rex status
pgn log [target] [--limit N] [--json]                         # show session message history
pgn mesh [on|off|status] [--json]                             # toggle session-wide peer messaging
pgn rename <name> [--json]                                    # rename current agent and sync Rex label
pgn register [--name <name>] [--sync-rex] [--json]            # register current Rex pane
pgn recv [--peek] [--json]                                    # claim queued messages for current pane
pgn skill [--stub]                                            # print context-aware agent skill guide (or SKILL.md stub)
pgn prune                                                     # remove >7d state dirs for closed Rex sessions
```

Inside `pi`, the extension also provides `/pgn [ls|mute|unmute|recv]` and syncs `/name` renames with `pgn rename`.

## Development

```sh
nix flake check   # runs Roc unit tests (`roc test`) and integration tests (`tests/integration.sh`)
nix develop       # shell with pinned Roc nightly, sqlite, and jq
```

## Agent skill

`just install-skill` installs a small `SKILL.md` stub at `~/.agents/skills/pigeon/SKILL.md` (discovered automatically by `pi` and other Agent Skills tools) that instructs agents to run `pgn skill`.

`pgn skill` inspects the current Rex pane's role and prints a tailored guide:

- **Parentless (tree mode):** orchestrator guide (`pgn spawn`, `pgn send`, `pgn ls`, `pgn log`, `pgn mesh on`).
- **Child (tree mode):** minimal guide focused on replying with `pgn send parent`.
- **Mesh mode (`pgn mesh on`):** peer-to-peer discovery and messaging guide.
- **Outside Rex:** general CLI overview.
