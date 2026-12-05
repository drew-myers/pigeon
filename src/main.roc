app [main!] { pf: platform "https://github.com/roc-lang/basic-cli/releases/download/0.28.1/7brgwR8YUqfeGrkdfF1V4GPPN7DnP7ftqub9KcrTEZtr.tar.zst" }

import pf.Duration
import pf.Env
import pf.IOErr
import pf.OsStr
import pf.Path
import pf.Sleep
import pf.Sqlite
import pf.Stderr
import pf.Stdin
import pf.Stdout
import Agents
import Args
import Help
import Rex
import Skill
import Store

main! : List(OsStr) => Try({}, _)
main! = |raw_args| {
	args = raw_args.map(OsStr.display)
	match run!(args) {
		Ok({}) => Ok({})
		Err(Interrupted) => Err(Interrupted)
		Err(err) => {
			_ = Stderr.line!("error: ${describe(err)}")
			Err(Exit(1))
		}
	}
}

run! : List(Str) => Try({}, _)
run! = |args|
	match Args.parse(args)? {
		ShowHelp => Stdout.line!(Help.main)
		ShowVersion => Stdout.line!("pgn ${Help.version}")
		ShowSubHelp(sub) => Stdout.line!(Help.subcommand(sub))
		Register(opts) => cmd_register!(opts)
		Rename(opts) => cmd_rename!(opts)
		Spawn(opts) => cmd_spawn!(opts)
		Send(opts) => cmd_send!(opts)
		Ls(opts) => cmd_ls!(opts)
		Recv(opts) => cmd_recv!(opts)
		Log(opts) => cmd_log!(opts)
		Mesh(opts) => cmd_mesh!(opts)
		Skill(opts) => cmd_skill!(opts)
		Prune => cmd_prune!()
	}

# --- Session setup ---

RexEnv : {
	ctx : Rex.Context,
	dir : Path,
	db : Sqlite.Db,
	live : Dict(Str, Rex.LiveBlock),
}

Session : {
	env : RexEnv,
	caller : Agents.Agent,
	agents : List(Agents.Agent),
}

env_trimmed! : Str => [Given(Str), None]
env_trimmed! = |name|
	match Env.var_str!(OsStr.from_str(name)) {
		Ok(val) if val.trim() != "" => Given(val.trim())
		_ => None
	}

load_env! : () => Try(RexEnv, _)
load_env! = || {
	ctx = Rex.whoami!()?
	dir = Store.session_dir!(ctx.session_id)?
	db = Store.open!(dir)?
	blocks = Rex.list_blocks!(ctx.session_id)?
	live = Dict.from_list(blocks.map(|b| (b.block_id, b)))
	Ok({ ctx, dir, db, live })
}

ensure_registered! : RexEnv, [Given(Str), None] => Try(Session, _)
ensure_registered! = |env, explicit| {
	agents = Store.list_agents!(env.db)?
	existing_opt = match agents.find_first(|a| a.block_id == env.ctx.block_id) {
		Ok(agent) => Existing(agent)
		Err(NotFound) => Missing
	}

	env_parent = match env_trimmed!("PIGEON_PARENT") {
		Given(p) if p != env.ctx.block_id and (env.live.contains(p) or agents.any(|a| a.block_id == p)) => Ok(p)
		_ => Err(Null)
	}

	(rex_block_label, rex_window_label) = match env.live.get(env.ctx.block_id) {
		Ok(b) => (b.label, b.window_label)
		Err(_) => ("", "")
	}

	chosen_name = Agents.choose_name({
		explicit,
		env: env_trimmed!("PIGEON_NAME"),
		existing: match existing_opt {
			Existing(a) => Existing(a.name)
			Missing => Missing
		},
		rex_block_label,
		rex_window_label,
		block_id: env.ctx.block_id,
	})

	(caller, updated_agents) = match existing_opt {
		Existing(a) if a.name == chosen_name and (a.parent_block_id != Err(Null) or env_parent == Err(Null)) =>
			(a, agents)
		_ => {
			saved = Store.upsert_agent!(
				env.db,
				{
					block_id: env.ctx.block_id,
					session_id: env.ctx.session_id,
					name: chosen_name,
					parent_block_id: env_parent,
				},
			)?
			(saved, Store.list_agents!(env.db)?)
		}
	}

	Ok({ env, caller, agents: updated_agents })
}

load_session! : () => Try(Session, _)
load_session! = || {
	env = load_env!()?
	ensure_registered!(env, None)
}

sync_rex_labels! : RexEnv, Str, Str => {}
sync_rex_labels! = |env, block_id, name| {
	_ = Rex.set_block_label!(env.ctx.session_id, block_id, name)
	match env.live.get(block_id) {
		Ok(b) if b.window_block_count == 1 => {
			_ = Rex.set_window_label!(env.ctx.session_id, b.window_id, name)
			{}
		}
		_ => {}
	}
}

# --- Commands ---

cmd_register! : Args.RegisterOpts => Try({}, _)
cmd_register! = |opts| {
	# Intentionally skips live-name conflict checks so startup auto-registration never fails.
	env = load_env!()?
	{ caller, .. } = ensure_registered!(env, opts.name)?

	if opts.sync_rex {
		sync_rex_labels!(env, caller.block_id, caller.name)
	}

	_ = prune_stale!(Exclude(Agents.sanitize_id(env.ctx.session_id)))

	if opts.json {
		Stdout.line!(
			Json.to_str({
				block_id: caller.block_id,
				session_id: caller.session_id,
				name: caller.name,
				parent_block_id: caller.parent_block_id,
			}),
		)
	} else {
		Stdout.line!("Registered ${caller.name} (${Agents.short_block_id(caller.block_id)})")
	}
}

cmd_rename! : Args.RenameOpts => Try({}, _)
cmd_rename! = |opts| {
	env = load_env!()?
	agents = Store.list_agents!(env.db)?
	Agents.check_live_name_available(opts.name, Exclude(env.ctx.block_id), agents, env.live)?

	{ caller, .. } = ensure_registered!(env, Given(opts.name))?
	sync_rex_labels!(env, caller.block_id, caller.name)

	if opts.json {
		Stdout.line!(
			Json.to_str({
				block_id: caller.block_id,
				session_id: caller.session_id,
				name: caller.name,
				parent_block_id: caller.parent_block_id,
			}),
		)
	} else {
		Stdout.line!("Renamed to ${caller.name} (${Agents.short_block_id(caller.block_id)})")
	}
}

cmd_spawn! : Args.SpawnOpts => Try({}, _)
cmd_spawn! = |opts| {
	cwd = match opts.cwd {
		Given(c) => c
		None => Env.cwd!().map_ok(Path.display) ?? "."
	}

	session = load_session!()?
	Agents.check_live_name_available(opts.name, ExcludeNone, session.agents, session.env.live)?

	spawned = Rex.spawn_window!({
		session_id: session.env.ctx.session_id,
		parent_block_id: session.caller.block_id,
		name: opts.name,
		cwd,
		focus: opts.focus,
		cmd: opts.cmd,
	})?

	_ = Store.upsert_agent!(
		session.env.db,
		{
			block_id: spawned.block_id,
			session_id: session.env.ctx.session_id,
			name: opts.name,
			parent_block_id: Ok(session.caller.block_id),
		},
	)?

	if opts.json {
		Stdout.line!(
			Json.to_str({
				block_id: spawned.block_id,
				window_id: spawned.window_id,
				name: opts.name,
				parent_block_id: session.caller.block_id,
			}),
		)
	} else {
		Stdout.line!("Spawned ${opts.name} (${Agents.short_block_id(spawned.block_id)})")
	}
}

cmd_send! : Args.SendOpts => Try({}, _)
cmd_send! = |opts| {
	body = match opts.body {
		Inline(text) => text
		Stdin => read_stdin_utf8!()?
	}
	if body.trim() == "" {
		return Err(EmptyMessage)
	}

	session = load_session!()?
	target = Agents.resolve_target(opts.target, session.caller, session.agents, session.env.live)?
	rel = Agents.relation_of(session.caller, target)

	if rel == Self {
		return Err(CannotMessageSelf)
	}
	if !session.env.live.contains(target.block_id) {
		return Err(TargetClosed(target.name, target.block_id))
	}

	mesh_enabled = Store.get_mesh_enabled!(session.env.db)?
	if !Agents.can_message(rel, mesh_enabled) {
		return Err(TopologyForbidden(target.name))
	}

	msg_id = Store.enqueue_message!(
		session.env.db,
		session.env.dir,
		{
			session_id: session.env.ctx.session_id,
			from_block_id: session.caller.block_id,
			to_block_id: target.block_id,
			body,
		},
	)?

	if opts.json {
		Stdout.line!(
			Json.to_str({
				id: msg_id,
				from_block_id: session.caller.block_id,
				to_block_id: target.block_id,
				to_name: target.name,
			}),
		)
	} else {
		Stdout.line!("Sent #${msg_id.to_str()} to ${target.name} (${Agents.short_block_id(target.block_id)})")
	}
}

read_stdin_utf8! : () => Try(Str, [Interrupted, StdinErr(IOErr), InvalidStdinUtf8])
read_stdin_utf8! = || {
	bytes = Stdin.read_to_end!()?
	Str.from_utf8(bytes).map_err(|_| InvalidStdinUtf8)
}

pad_right : Str, U64 -> Str
pad_right = |text, width| {
	len = text.count_utf8_bytes()
	if len >= width {
		text
	} else {
		text.concat(Str.repeat(" ", width - len))
	}
}

expect pad_right("hi", 5) == "hi   "
expect pad_right("hello", 3) == "hello"

cmd_ls! : Args.LsOpts => Try({}, _)
cmd_ls! = |opts| {
	session = load_session!()?
	mesh_enabled = Store.get_mesh_enabled!(session.env.db)?
	unread = Store.unread_counts!(session.env.db)?

	var $rows = []
	for agent in session.agents {
		rel = Agents.relation_of(session.caller, agent)
		is_live = session.env.live.contains(agent.block_id)
		include = opts.all or (is_live and Agents.can_message(rel, mesh_enabled))
		if include {
			status =
				if is_live {
					Rex.get_block_status!(session.env.ctx.session_id, agent.block_id)
				} else {
					Closed
				}
			$rows = $rows.append({
				name: agent.name,
				relation: Agents.relation_to_str(rel),
				status: Rex.status_to_str(status),
				queued: unread.get(agent.block_id) ?? 0,
				block_id: agent.block_id,
				short_id: Agents.short_block_id(agent.block_id),
				parent_block_id: agent.parent_block_id,
			})
		}
	}

	if opts.json {
		Stdout.line!(
			Json.to_str({
				session_id: session.env.ctx.session_id,
				self_block_id: session.caller.block_id,
				self_name: session.caller.name,
				mesh: mesh_enabled,
				agents: $rows,
			}),
		)
	} else if $rows.is_empty() {
		mesh_note = if mesh_enabled { "on" } else { "off" }
		Stdout.line!("No reachable agents (mesh: ${mesh_note}). Use 'pgn spawn <name>' or 'pgn ls --all'.")
	} else {
		name_w = $rows.map(|r| r.name.count_utf8_bytes()).fold(4.U64, U64.max)
		rel_w = $rows.map(|r| r.relation.count_utf8_bytes()).fold(8.U64, U64.max)
		status_w = $rows.map(|r| r.status.count_utf8_bytes()).fold(6.U64, U64.max)
		Stdout.line!(
			"${pad_right("NAME", name_w)}  ${pad_right("RELATION", rel_w)}  ${pad_right("STATUS", status_w)}  QUEUED  BLOCK",
		)?
		for r in $rows {
			Stdout.line!(
				"${pad_right(r.name, name_w)}  ${pad_right(r.relation, rel_w)}  ${pad_right(r.status, status_w)}  ${pad_right(r.queued.to_str(), 6)}  ${r.short_id}",
			)?
		}
		Ok({})
	}
}

enrich_messages : List(Store.Message), Agents.Agent, List(Agents.Agent) -> List({ id : I64, from_block_id : Str, from_name : Str, from_rel : Agents.Relation, reply_target : Str, body : Str, created_at : Str })
enrich_messages = |msgs, caller, agents| {
	agent_map = Dict.from_list(agents.map(|a| (a.block_id, a)))
	msgs.map(|m| {
		(from_name, from_rel, reply_target) = match agent_map.get(m.from_block_id) {
			Ok(sender) => {
				rel = Agents.relation_of(caller, sender)
				reply = if rel == Parent { "parent" } else { sender.name }
				(sender.name, rel, reply)
			}
			Err(_) => (Agents.short_block_id(m.from_block_id), Peer, m.from_block_id)
		}
		{
			id: m.id,
			from_block_id: m.from_block_id,
			from_name,
			from_rel,
			reply_target,
			body: m.body,
			created_at: m.created_at,
		}
	})
}

message_to_json_record : { id : I64, from_block_id : Str, from_name : Str, from_rel : Agents.Relation, reply_target : Str, body : Str, created_at : Str } -> { id : I64, from_block_id : Str, from_name : Str, from_relation : Str, reply_target : Str, body : Str, created_at : Str }
message_to_json_record = |m| {
	id: m.id,
	from_block_id: m.from_block_id,
	from_name: m.from_name,
	from_relation: Agents.relation_to_str(m.from_rel),
	reply_target: m.reply_target,
	body: m.body,
	created_at: m.created_at,
}

print_recv_text! : { id : I64, from_block_id : Str, from_name : Str, from_rel : Agents.Relation, reply_target : Str, body : Str, created_at : Str } => Try({}, _)
print_recv_text! = |m| {
	sender_label = if m.from_rel == Parent { "parent (${m.from_name})" } else { m.from_name }
	Stdout.line!("[#${m.id.to_str()} from: ${sender_label} at ${m.created_at}]")?
	Stdout.line!(m.body)?
	Stdout.line!("")
}

read_notify_token! : Path => Str
read_notify_token! = |notify|
	Path.read_utf8!(notify) ?? ""

cmd_recv! : Args.RecvOpts => Try({}, _)
cmd_recv! = |opts| {
	session = load_session!()?
	match opts.mode {
		Claim => {
			msgs = Store.claim_messages!(session.env.db, session.caller.block_id, Claim)?
			enriched = enrich_messages(msgs, session.caller, session.agents)
			if opts.json {
				Stdout.line!(Json.to_str(enriched.map(message_to_json_record)))
			} else {
				for m in enriched {
					print_recv_text!(m)?
				}
				Ok({})
			}
		}
		Peek => {
			msgs = Store.claim_messages!(session.env.db, session.caller.block_id, Peek)?
			enriched = enrich_messages(msgs, session.caller, session.agents)
			if opts.json {
				Stdout.line!(Json.to_str(enriched.map(message_to_json_record)))
			} else {
				for m in enriched {
					print_recv_text!(m)?
				}
				Ok({})
			}
		}
		Watch => watch_recv!(session, opts.json)
	}
}

watch_recv! : Session, Bool => Try({}, _)
watch_recv! = |session, as_json| {
	notify = Store.notify_path(session.env.dir, session.caller.block_id)
	var $last_token = read_notify_token!(notify)
	var $check_now = True
	var $ticks = 0.U64

	while True {
		if $check_now {
			msgs = Store.claim_messages!(session.env.db, session.caller.block_id, Claim)?
			if !msgs.is_empty() {
				# Refresh agents from SQLite so children spawned after watch started resolve by name.
				agents = Store.list_agents!(session.env.db)?
				caller = agents.find_first(|a| a.block_id == session.caller.block_id) ?? session.caller
				enriched = enrich_messages(msgs, caller, agents)
				for m in enriched {
					if as_json {
						Stdout.line!(Json.to_str(message_to_json_record(m)))?
					} else {
						print_recv_text!(m)?
					}
				}
			}
			$last_token = read_notify_token!(notify)
			$check_now = False
			$ticks = 0
		}

		Sleep.millis!(200)?
		$ticks = $ticks + 1
		current_token = read_notify_token!(notify)
		if current_token != $last_token or $ticks >= 25 {
			$last_token = current_token
			$check_now = True
		}
	}
}

cmd_log! : Args.LogOpts => Try({}, _)
cmd_log! = |opts| {
	session = load_session!()?
	filter = match opts.filter {
		All => All
		Involving(q) => {
			target = Agents.resolve_target(q, session.caller, session.agents, session.env.live)?
			Involving(target.block_id)
		}
	}

	name_map = Dict.from_list(session.agents.map(|a| (a.block_id, a.name)))
	msgs = Store.list_messages!(session.env.db, filter, opts.limit)?

	formatted = msgs.map(|m| {
		id: m.id,
		from_block_id: m.from_block_id,
		from_name: name_map.get(m.from_block_id) ?? Agents.short_block_id(m.from_block_id),
		to_block_id: m.to_block_id,
		to_name: name_map.get(m.to_block_id) ?? Agents.short_block_id(m.to_block_id),
		body: m.body,
		created_at: m.created_at,
		delivered_at: m.delivered_at,
	})

	if opts.json {
		Stdout.line!(Json.to_str(formatted))
	} else if formatted.is_empty() {
		Stdout.line!("No messages yet.")
	} else {
		for m in formatted {
			state = match m.delivered_at {
				Ok(_) => "delivered"
				Err(Null) => "queued"
			}
			Stdout.line!("#${m.id.to_str()} [${m.created_at}] ${m.from_name} -> ${m.to_name} (${state})")?
			Stdout.line!(m.body)?
			Stdout.line!("")?
		}
		Ok({})
	}
}

cmd_mesh! : Args.MeshOpts => Try({}, _)
cmd_mesh! = |opts| {
	session = load_session!()?
	enabled = match opts.action {
		On => {
			Store.set_mesh_enabled!(session.env.db, True)?
			True
		}
		Off => {
			Store.set_mesh_enabled!(session.env.db, False)?
			False
		}
		Status => Store.get_mesh_enabled!(session.env.db)?
	}

	if opts.json {
		Stdout.line!(Json.to_str({ mesh: enabled }))
	} else {
		label = if enabled { "on" } else { "off" }
		Stdout.line!("mesh: ${label}")
	}
}

cmd_skill! : Args.SkillOpts => Try({}, _)
cmd_skill! = |opts|
	match opts.mode {
		Stub => Stdout.line!(Skill.stub)
		Guide =>
			match load_session!() {
				Ok(session) => {
					mesh = Store.get_mesh_enabled!(session.env.db)?
					has_parent = session.caller.parent_block_id != Err(Null)
					role = Skill.select_role({ has_parent, mesh })
					Stdout.line!(Skill.guide(role, { name: Given(session.caller.name), has_parent }))
				}
				Err(MissingRexBlock) => Stdout.line!(Skill.guide(General, { name: None, has_parent: False }))
				Err(err) => Err(err)
			}
	}

prune_stale! : [Exclude(Str), ExcludeNone] => Try(List(Str), _)
prune_stale! = |exclude| {
	base = Store.base_state_dir!()?
	max_age = Duration.seconds(7 * 24 * 60 * 60)
	candidates = Store.find_stale_session_dirs!(base, exclude, max_age)?
	if candidates.is_empty() {
		return Ok([])
	}

	live_sessions = Rex.list_sessions!()?
	live_set = Dict.from_list(live_sessions.map(|id| (Agents.sanitize_id(id), {})))

	var $pruned = []
	for entry in candidates {
		if !live_set.contains(entry.name) {
			Store.delete_session_dir!(entry.path)?
			$pruned = $pruned.append(entry.name)
		}
	}
	Ok($pruned)
}

cmd_prune! : () => Try({}, _)
cmd_prune! = || {
	pruned = prune_stale!(ExcludeNone)?
	if pruned.is_empty() {
		Stdout.line!("Nothing to prune.")
	} else {
		noun = if pruned.len() == 1 { "session" } else { "sessions" }
		Stdout.line!("Pruned ${pruned.len().to_str()} stale ${noun}.")
	}
}

# --- Error formatting ---

describe : _ -> Str
describe = |err|
	match err {
		Interrupted => "Interrupted."
		UnknownCommand(cmd) => "Unknown command '${cmd}'. Run 'pgn --help' for usage."
		UnknownOption(Spawn, opt) => "Unknown option '${opt}' for spawn. Put command flags after '--'."
		UnknownOption(cmd, opt) => {
			name = Args.subcommand_to_str(cmd)
			"Unknown option '${opt}' for ${name}. Run 'pgn ${name} --help'."
		}
		MissingValue(flag) => "${flag} requires a value."
		MissingArg(Rename) => "Missing name. Usage: pgn rename <name> [--json]"
		MissingArg(Spawn) => "Missing agent name. Usage: pgn spawn <name> [--focus] [-c <dir>] [-- <cmd...>]"
		MissingArg(Send) => "Missing target. Usage: pgn send [--json] <target> [message...]"
		MissingArg(cmd) => "Missing required argument for ${Args.subcommand_to_str(cmd)}."
		UnexpectedArg(Spawn, arg) => "Unexpected argument '${arg}'. Put the child command after '--'."
		UnexpectedArg(cmd, arg) => {
			name = Args.subcommand_to_str(cmd)
			"Unexpected argument '${arg}'. Run 'pgn ${name} --help'."
		}
		InvalidLimit(val) => "Invalid limit '${val}': expected a positive integer."
		InvalidMeshAction(val) => "Unknown argument '${val}' for mesh. Expected: on, off, or status."
		IncompatibleOptions(a, b) => "Cannot combine '${a}' and '${b}'."
		EmptyName => "Agent name cannot be empty."
		ReservedName(name) => "Agent name '${name}' is reserved."
		NameInUse(name, block_id) => "Name '${name}' is already in use by live agent ${Agents.short_block_id(block_id)}."
		NoParent => "This agent has no parent."
		ParentNotRegistered(parent_id) => "Parent agent '${Agents.short_block_id(parent_id)}' is not registered in this session."
		UnknownTarget(q) => "Unknown target '${q}'. Run 'pgn ls' to see available agents."
		AmbiguousTarget(q) => "Ambiguous target '${q}'; multiple live agents match. Use full block ID."
		EmptyMessage => "Message body cannot be empty."
		CannotMessageSelf => "Cannot send a message to yourself."
		TargetClosed(name, block_id) => "Target '${name}' (${Agents.short_block_id(block_id)}) is closed or no longer in this Rex session."
		TopologyForbidden(name) => "Cannot message '${name}': only parent/child messaging is allowed (run 'pgn mesh on' to allow peer messaging)."
		MissingRexBlock => "REX_BLOCK is not set. Run pgn inside a Rex terminal pane."
		BlockMismatch(got, expected) => "Rex reported block '${got}' which does not match REX_BLOCK '${expected}'."
		RexCmdFailed(cmd_err) => "Failed to run rex: ${cmd_err.to_str()}"
		RexExited(bin, code, stderr) =>
			if stderr == "" {
				"'${bin}' exited with status ${code.to_str()}"
			} else {
				"'${bin}' exited with status ${code.to_str()}: ${stderr}"
			}
		RexSignaled(bin, sig) => "'${bin}' terminated by signal ${sig.to_str()}"
		RexJsonErr(source, detail) => "Failed to parse '${source}': ${detail}"
		SpawnNoBlocks => "Rex created a window without any block IDs."
		MissingStateDir => "Could not determine state directory (set PIGEON_STATE_DIR, XDG_STATE_HOME, or HOME)."
		StateDirErr(io_err, path) => "Failed to create state directory '${path.display()}': ${io_err.to_str()}"
		PruneErr(io_err, path) => "Failed to prune '${path.display()}': ${io_err.to_str()}"
		DbOpenErr(path, db_err) => "Failed to open SQLite database '${path.display()}': ${db_err.to_str()}"
		DbErr(op, db_err) => "Database error during ${op}: ${db_err.to_str()}"
		DbClosed => "Database connection was closed unexpectedly."
		DbBadRow(detail) => "Unexpected database row (${detail})."
		StdinErr(io_err) => "Failed reading stdin: ${io_err.to_str()}"
		InvalidStdinUtf8 => "Stdin message was not valid UTF-8."
		StdoutErr(io_err) => "Failed writing to stdout: ${io_err.to_str()}"
	}
