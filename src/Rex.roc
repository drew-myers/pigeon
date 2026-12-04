import pf.Cmd
import pf.Env
import pf.OsStr

Rex :: [].{
	Context : { session_id : Str, block_id : Str }
	LiveBlock : { block_id : Str, label : Str, window_id : Str, window_label : Str, window_block_count : U64 }
	SpawnResult : { block_id : Str, window_id : Str }
	Status : [Program(Str), Blocked(Str), Running, Exited(I64), Closed, Unknown]

	RunErr : [Interrupted, RexCmdFailed(Cmd.Err), RexExited(Str, I32, Str), RexSignaled(Str, I32)]

	status_to_str : Status -> Str
	status_to_str = |status|
		match status {
			Program(s) => s
			Blocked(kind) => if kind == "" { "blocked" } else { "blocked(${kind})" }
			Running => "running"
			Exited(code) => "exited(${code.to_str()})"
			Closed => "closed"
			Unknown => "unknown"
		}

	rex_bin! : () => Str
	rex_bin! = ||
		match Env.var_str!("PIGEON_REX_BIN") {
			Ok(bin) if bin.trim() != "" => bin.trim()
			_ => "rex"
		}

	run_rex! : List(Str) => Try(Str, RunErr)
	run_rex! = |args| {
		bin = rex_bin!()
		output = match Cmd.new(OsStr.from_str(bin)).args(args.map(OsStr.from_str)).run!() {
			Ok(out) => out
			Err(CmdErr(err)) => {
				return Err(RexCmdFailed(err))
			}
			Err(Interrupted) => {
				return Err(Interrupted)
			}
		}
		match output.status {
			Exited(0) => Ok(output.stdout_utf8_lossy())
			Exited(code) => Err(RexExited(bin, code, output.stderr_utf8_lossy().trim()))
			Signaled(sig) => Err(RexSignaled(bin, sig))
		}
	}

	decode_whoami : Str, Str -> Try(Context, [BlockMismatch(Str, Str), RexJsonErr(Str, Str)])
	decode_whoami = |json, expected_block| {
		parsed : Try({ session_id : Str, block_id : Str }, _)
		parsed = Json.parse(json)
		match parsed {
			Ok(info) =>
				if info.block_id != expected_block {
					Err(BlockMismatch(info.block_id, expected_block))
				} else {
					Ok({ session_id: info.session_id, block_id: expected_block })
				}
			Err(err) => Err(RexJsonErr("rex whoami --json", Str.inspect(err)))
		}
	}

	whoami! : () => Try(Context, _)
	whoami! = || {
		rex_block = match Env.var_str!("REX_BLOCK") {
			Ok(b) if b.trim() != "" => b.trim()
			_ => {
				return Err(MissingRexBlock)
			}
		}
		out = run_rex!(["whoami", "--json"])?
		decode_whoami(out, rex_block)
	}

	decode_windows : Str -> Try(List(LiveBlock), [RexJsonErr(Str, Str)])
	decode_windows = |json| {
		parsed : Try(
			{
				windows : List({
					window_id : Str,
					label : Str,
					layers : List({
						blocks : List({ block_id : Str, label : Str }),
					}),
				}),
			},
			_,
		)
		parsed = Json.parse(json)
		match parsed {
			Ok(res) =>
				Ok(
					res.windows.join_map(|win| {
						blocks = win.layers.join_map(|layer| layer.blocks)
						blocks.map(|b| {
							block_id: b.block_id,
							label: b.label,
							window_id: win.window_id,
							window_label: win.label,
							window_block_count: blocks.len(),
						})
					}),
				)
			Err(err) => Err(RexJsonErr("rex window ls --json", Str.inspect(err)))
		}
	}

	list_blocks! : Str => Try(List(LiveBlock), _)
	list_blocks! = |session_id| {
		out = run_rex!(["window", "ls", "-s", session_id, "--json"])?
		decode_windows(out)
	}

	decode_sessions : Str -> Try(List(Str), [RexJsonErr(Str, Str)])
	decode_sessions = |json| {
		parsed : Try({ sessions : List({ session_id : Str }) }, _)
		parsed = Json.parse(json)
		match parsed {
			Ok(res) => Ok(res.sessions.map(|s| s.session_id))
			Err(err) => Err(RexJsonErr("rex ls --json", Str.inspect(err)))
		}
	}

	list_sessions! : () => Try(List(Str), _)
	list_sessions! = || {
		out = run_rex!(["ls", "--json"])?
		decode_sessions(out)
	}

	decode_program_status : Str -> Try(Status, [NoRecords])
	decode_program_status = |json| {
		parsed : Try({ records : List({ state : Str }) }, _)
		parsed = Json.parse(json)
		match parsed {
			Ok({ records: [first, ..] }) =>
				if first.state == "blocked" {
					# Rex omits `kind` unless blocked; Json.parse requires listed fields to be present.
					with_kind : Try({ records : List({ state : Str, kind : Str }) }, _)
					with_kind = Json.parse(json)
					match with_kind {
						Ok({ records: [detailed, ..] }) => Ok(Blocked(detailed.kind))
						_ => Ok(Blocked(""))
					}
				} else {
					Ok(Program(first.state))
				}
			_ => Err(NoRecords)
		}
	}

	decode_process_status : Str -> Status
	decode_process_status = |json| {
		parsed : Try({ last_exit : Try(I64, [Null]) }, _)
		parsed = Json.parse(json)
		match parsed {
			Ok({ last_exit: Ok(code) }) => Exited(code)
			Ok({ last_exit: Err(Null) }) => Running
			Err(_) => Unknown
		}
	}

	get_block_status! : Str, Str => Status
	get_block_status! = |session_id, block_id|
		match run_rex!(["block", "call", "-s", session_id, "-b", block_id, "program_status"]) {
			Ok(out) =>
				match decode_program_status(out) {
					Ok(status) => status
					Err(NoRecords) => get_process_status!(session_id, block_id)
				}
			Err(_) => get_process_status!(session_id, block_id)
		}

	get_process_status! : Str, Str => Status
	get_process_status! = |session_id, block_id|
		match run_rex!(["block", "call", "-s", session_id, "-b", block_id, "process"]) {
			Ok(out) => decode_process_status(out)
			Err(_) => Unknown
		}

	set_block_label! : Str, Str, Str => Try({}, RunErr)
	set_block_label! = |session_id, block_id, label| {
		_ = run_rex!(["api", "call", "-s", session_id, "session.set_block_label", Json.to_str({ block_id, label })])?
		Ok({})
	}

	set_window_label! : Str, Str, Str => Try({}, RunErr)
	set_window_label! = |session_id, window_id, label| {
		_ = run_rex!(["api", "call", "-s", session_id, "session.set_window_label", Json.to_str({ window_id, label })])?
		Ok({})
	}

	decode_spawn : Str -> Try(SpawnResult, [SpawnNoBlocks, RexJsonErr(Str, Str)])
	decode_spawn = |json| {
		parsed : Try({ block_ids : List(Str), window_id : Str }, _)
		parsed = Json.parse(json)
		match parsed {
			Ok({ block_ids: [first_block, ..], window_id }) => Ok({ block_id: first_block, window_id })
			Ok({ block_ids: [], .. }) => Err(SpawnNoBlocks)
			Err(err) => Err(RexJsonErr("rex window new --json", Str.inspect(err)))
		}
	}

	spawn_window! :
		{ session_id : Str, parent_block_id : Str, name : Str, cwd : Str, focus : Bool, cmd : List(Str) }
		=> Try(SpawnResult, _)
	spawn_window! = |opts| {
		focus_flag = if opts.focus { "--focus=true" } else { "--focus=false" }
		args = [
			"window",
			"new",
			opts.name,
			"-s",
			opts.session_id,
			"-c",
			opts.cwd,
			focus_flag,
			"--env",
			"PIGEON_PARENT=${opts.parent_block_id}",
			"--env",
			"PIGEON_NAME=${opts.name}",
			"--json",
			"--",
		].concat(opts.cmd)
		out = run_rex!(args)?
		result = decode_spawn(out)?
		_ = set_block_label!(opts.session_id, result.block_id, opts.name)
		Ok(result)
	}
}

expect Rex.status_to_str(Program("working")) == "working"
expect Rex.status_to_str(Blocked("permission")) == "blocked(permission)"
expect Rex.status_to_str(Blocked("")) == "blocked"
expect Rex.status_to_str(Exited(0)) == "exited(0)"
expect Rex.status_to_str(Closed) == "closed"

expect Rex.decode_whoami("{\"session_id\":\"session:1\",\"block_id\":\"block:a\",\"extra\":true}", "block:a")
	== Ok({ session_id: "session:1", block_id: "block:a" })
expect Rex.decode_whoami("{\"session_id\":\"session:1\",\"block_id\":\"block:b\"}", "block:a")
	== Err(BlockMismatch("block:b", "block:a"))

expect Rex.decode_windows(
	"{\"windows\":[{\"window_id\":\"w1\",\"label\":\"Tab1\",\"layers\":[{\"blocks\":[{\"block_id\":\"b1\",\"label\":\"shell\"},{\"block_id\":\"b2\",\"label\":\"worker\"}]}]}]}",
) == Ok([
	{ block_id: "b1", label: "shell", window_id: "w1", window_label: "Tab1", window_block_count: 2 },
	{ block_id: "b2", label: "worker", window_id: "w1", window_label: "Tab1", window_block_count: 2 },
])

expect Rex.decode_program_status("{\"records\":[{\"state\":\"working\",\"app\":\"pi\"}]}") == Ok(Program("working"))
expect Rex.decode_program_status("{\"records\":[{\"state\":\"blocked\",\"kind\":\"permission\"}]}") == Ok(Blocked("permission"))
expect Rex.decode_program_status("{\"records\":[{\"state\":\"blocked\"}]}") == Ok(Blocked(""))
expect Rex.decode_program_status("{\"records\":[]}") == Err(NoRecords)

expect Rex.decode_process_status("{\"last_exit\":null}") == Running
expect Rex.decode_process_status("{\"last_exit\":0}") == Exited(0)
expect Rex.decode_spawn("{\"window_id\":\"w1\",\"block_ids\":[\"b1\"]}") == Ok({ block_id: "b1", window_id: "w1" })
expect Rex.decode_spawn("{\"window_id\":\"w1\",\"block_ids\":[]}") == Err(SpawnNoBlocks)
expect Rex.decode_sessions("{\"sessions\":[{\"session_id\":\"session:1\",\"label\":\"a\"},{\"session_id\":\"session:2\",\"label\":\"b\"}]}")
	== Ok(["session:1", "session:2"])
