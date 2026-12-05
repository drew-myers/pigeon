 ```text
   ⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⢀⣀⣀⡀
   ⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⣾⣿⣿⠛⡛⣷⣀
   ⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⣿⣿⣿⣦⣴⣿⠟⠓⢺⠻⣍⠉⠉⠉⠉⣩⠟⡇
   ⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⣼⣿⣿⣿⣿⣿⡇⠀⠀⢸⠀⠀⠙⠦⠴⠋⠁⠀⡇
   ⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⣼⣿⣿⣿⣿⣿⣿⣷⡀⠀⢸⣀⣀⣀⣀⣀⣀⣀⣀⡇
   ⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⢀⣠⡤⠶⣚⣛⣛⢻⣿⣿⣿⣿⣿⣷
   ⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⣠⡶⠛⣡⣶⡇⣿⣿⣿⢸⣿⣿⣿⣿⣿⣿
   ⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⢀⡾⣫⣴⡇⣿⣿⢃⣿⣿⡟⣸⣿⣿⣿⣿⣿⡏
   ⠀⠀⠀⠀⠀⠀⠀⠀⠀⣠⣼⣾⣿⡟⣰⣿⣧⣾⡿⢋⣼⣿⣿⣿⣿⣿⡟
   ⠀⠀⠀⠀⠀⠀⠀⣠⣾⣿⣟⣛⣛⣛⣛⣩⣭⣵⣶⣿⣿⣿⣿⣿⡿⠋
   ⠀⠀⠀⠀⢀⣴⣾⣿⣿⣿⣿⠿⠻⢿⣿⣿⣿⣿⣿⣿⡿⢿⠛⠁
   ⠀⠀⣀⣴⣿⣿⣿⠿⠛⠉⠀⠀⠀⠀⠀⢨⠏⠉⠀⠀⠀⢸
   ⠀⠀⠀⠙⠛⠉⠀⠀⠀⠀⠀⠀⠀⠀⠀⡞⠀⠀⠀⠀⠀⢸
   ⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠐⠚⠉⠉⠓⠂⠀⢀⣠⠼⠤⣄⡀
 ```

# pigeon (`pgn`)

Messenger pigeons for agents on pi+rex.

In my current workflow, I want an agent to correspond to one pi session in a rex block. This allows me to monitor, steer, rewind, yada yada any agent in a network independently. It also gives a nice amount of durability without needing to try very had.
The downside is that communication between agents stinks, out of the box the agents have to send keystrokes to other rex blocks via the rex cli, yuck.

So this exists to try and provide a minimal messaging system for agents. It does this with a cli tool and a pi extension that wires it in to the harness.

## How does it work?

### Agent Registry
In order to message effectively you need some kind of registry. On startup each pi instance registers as a top-level agent.

When `pgn spawn` is called it registers the new instance as a child of the calling rex block (and agent there-in).

`pgn ls` lists all the agents visible from the current rex block. It also provides identifying information about each agent as well as its current status provided via [OSC 7501](https://www.superlogical.com/rex/docs/build/program-status).

By default messaging is only allowed between parent and child, children only see of their own parent (or their own children) on `ls`.

If you want to get crazy and go swarm mode, `pgn mesh on` will allow all agents to find and message one another within the current rex session.

### Messaging
With that identifying information agents can send messages by just bash calling `pgn send <target> <message>`.

Sent messages are queued internally in a per-session sqlite db until `pgn recv` is called.

Agents could manually bash call receive but the pi extension makes this a bit more graceful by listening and injecting incoming messages into the agent session with some relevant metadata.

### Context Management and Agent Instruction
The install command installs a thin skill (via `pgn skill --stub`) that points to `pgn skill`. That sleight of hand allows us to return different information from `pgn skill` based on whether the caller is parent or child, or if mesh mode is on!

### Limitations
Right now it always launches in a new rex tab, which probably will get bloated on large networks and isn't flexible if you want it opened as a pane in the same tab o algo.

Doesn't support dispatching agents to different machines, assumes all in one rex session which inherently is all on one machine.

Probably lots more I'm not thinking of!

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
pgn recv [--peek | --watch] [--json]                          # claim queued messages for current pane (or stream with --watch)
pgn skill [--stub]                                            # print context-aware agent skill guide (or SKILL.md stub)
pgn prune                                                     # remove >7d state dirs for closed Rex sessions
```

Inside `pi`, the extension also provides `/pgn [ls|mute|unmute|recv]` and syncs `/name` renames with `pgn rename`.

## Development

```sh
nix flake check   # runs Roc unit tests (`roc test`) and integration tests (`tests/integration.sh`)
nix develop       # shell with pinned Roc nightly, sqlite, and jq
```

