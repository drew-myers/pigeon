import Agents

Args :: [].{
	Subcommand : [Spawn, Send, Ls, Log, Mesh, Rename, Register, Recv, Skill, Prune]

	subcommand_to_str : Subcommand -> Str
	subcommand_to_str = |cmd|
		match cmd {
			Spawn => "spawn"
			Send => "send"
			Ls => "ls"
			Log => "log"
			Mesh => "mesh"
			Rename => "rename"
			Register => "register"
			Recv => "recv"
			Skill => "skill"
			Prune => "prune"
		}

	parse_subcommand : Str -> Try(Subcommand, [UnknownCommand(Str)])
	parse_subcommand = |raw|
		match raw {
			"spawn" => Ok(Spawn)
			"send" => Ok(Send)
			"ls" => Ok(Ls)
			"log" => Ok(Log)
			"mesh" => Ok(Mesh)
			"rename" => Ok(Rename)
			"register" => Ok(Register)
			"recv" => Ok(Recv)
			"skill" => Ok(Skill)
			"prune" => Ok(Prune)
			other => Err(UnknownCommand(other))
		}

	MeshAction : [On, Off, Status]

	RegisterOpts : { name : [Given(Str), None], sync_rex : Bool, json : Bool }
	RenameOpts : { name : Str, json : Bool }
	SpawnOpts : { name : Str, focus : Bool, cwd : [Given(Str), None], json : Bool, cmd : List(Str) }
	SendOpts : { target : Str, body : [Inline(Str), Stdin], json : Bool }
	LsOpts : { all : Bool, json : Bool }
	RecvOpts : { mode : [Claim, Peek, Watch], json : Bool }
	LogOpts : { filter : [All, Involving(Str)], limit : I64, json : Bool }
	MeshOpts : { action : MeshAction, json : Bool }
	SkillOpts : { mode : [Guide, Stub] }

	Command : [
		ShowHelp,
		ShowVersion,
		ShowSubHelp(Subcommand),
		Register(RegisterOpts),
		Rename(RenameOpts),
		Spawn(SpawnOpts),
		Send(SendOpts),
		Ls(LsOpts),
		Recv(RecvOpts),
		Log(LogOpts),
		Mesh(MeshOpts),
		Skill(SkillOpts),
		Prune,
	]

	ParseErr : [
		UnknownCommand(Str),
		UnknownOption(Subcommand, Str),
		MissingValue(Str),
		MissingArg(Subcommand),
		UnexpectedArg(Subcommand, Str),
		InvalidLimit(Str),
		InvalidMeshAction(Str),
		IncompatibleOptions(Str, Str),
		EmptyName,
		ReservedName(Str),
	]

	parse : List(Str) -> Try(Command, ParseErr)
	parse = |args|
		match args {
			[] | ["-h"] | ["--help"] | ["help"] => Ok(ShowHelp)
			["-V"] | ["--version"] | ["version"] => Ok(ShowVersion)
			["help", sub, ..] => Ok(ShowSubHelp(parse_subcommand(sub)?))
			[name, .. as rest] =>
				match parse_subcommand(name)? {
					Register => parse_register(rest, { name: None, sync_rex: False, json: False })
					Rename => parse_rename(rest, None, False)
					Spawn => parse_spawn(rest, { name: None, focus: False, cwd: None, json: False })
					Send => parse_send(rest, None, False)
					Ls => parse_ls(rest, { all: False, json: False })
					Recv => parse_recv(rest, { mode: Claim, json: False })
					Log => parse_log(rest, { filter: All, limit: 50, json: False })
					Mesh => parse_mesh(rest, { action: Status, json: False })
					Skill => parse_skill(rest, Guide)
					Prune => parse_prune(rest)
				}
		}

	parse_register : List(Str), RegisterOpts -> Try(Command, ParseErr)
	parse_register = |args, opts|
		match args {
			[] => Ok(Register(opts))
			["-h", ..] | ["--help", ..] => Ok(ShowSubHelp(Register))
			["--json", .. as rest] => parse_register(rest, { ..opts, json: True })
			["--sync-rex", .. as rest] => parse_register(rest, { ..opts, sync_rex: True })
			["--name", value, .. as rest] => {
				name = Agents.validate_name(value)?
				parse_register(rest, { ..opts, name: Given(name) })
			}
			["--name"] => Err(MissingValue("--name"))
			[other, ..] => Err(UnknownOption(Register, other))
		}

	parse_rename : List(Str), [Given(Str), None], Bool -> Try(Command, ParseErr)
	parse_rename = |args, name_opt, json|
		match args {
			[] =>
				match name_opt {
					Given(raw) => Ok(Rename({ name: Agents.validate_name(raw)?, json }))
					None => Err(MissingArg(Rename))
				}
			["-h", ..] | ["--help", ..] => Ok(ShowSubHelp(Rename))
			["--json", .. as rest] => parse_rename(rest, name_opt, True)
			[flag, ..] if flag.starts_with("-") => Err(UnknownOption(Rename, flag))
			[positional, .. as rest] =>
				match name_opt {
					None => parse_rename(rest, Given(positional), json)
					Given(_) => Err(UnexpectedArg(Rename, positional))
				}
		}

	SpawnAcc : { name : [Given(Str), None], focus : Bool, cwd : [Given(Str), None], json : Bool }

	parse_spawn : List(Str), SpawnAcc -> Try(Command, ParseErr)
	parse_spawn = |args, acc|
		match args {
			[] => finish_spawn(acc, [])
			["-h", ..] | ["--help", ..] => Ok(ShowSubHelp(Spawn))
			["--", .. as cmd] => finish_spawn(acc, cmd)
			["--focus", .. as rest] => parse_spawn(rest, { ..acc, focus: True })
			["--json", .. as rest] => parse_spawn(rest, { ..acc, json: True })
			[flag, dir, .. as rest] if flag == "-c" or flag == "--cwd" =>
				parse_spawn(rest, { ..acc, cwd: Given(dir) })
			[flag] if flag == "-c" or flag == "--cwd" => Err(MissingValue(flag))
			[flag, ..] if flag.starts_with("-") => Err(UnknownOption(Spawn, flag))
			[positional, .. as rest] =>
				match acc.name {
					None => parse_spawn(rest, { ..acc, name: Given(positional) })
					Given(_) => Err(UnexpectedArg(Spawn, positional))
				}
		}

	finish_spawn : SpawnAcc, List(Str) -> Try(Command, ParseErr)
	finish_spawn = |acc, cmd|
		match acc.name {
			None => Err(MissingArg(Spawn))
			Given(raw) => {
				name = Agents.validate_name(raw)?
				final_cmd = if cmd.is_empty() { ["pi"] } else { cmd }
				Ok(Spawn({ name, focus: acc.focus, cwd: acc.cwd, json: acc.json, cmd: final_cmd }))
			}
		}

	parse_send : List(Str), [Given(Str), None], Bool -> Try(Command, ParseErr)
	parse_send = |args, target_opt, json|
		match (target_opt, args) {
			(None, []) => Err(MissingArg(Send))
			(_, ["-h", ..]) | (_, ["--help", ..]) => Ok(ShowSubHelp(Send))
			(_, ["--json", .. as rest]) => parse_send(rest, target_opt, True)
			(None, ["--", target, .. as rest]) => finish_send(target, rest, json)
			(None, ["--"]) => Err(MissingArg(Send))
			(None, [target, .. as rest]) => parse_send(rest, Given(target), json)
			(Given(target), ["--", .. as rest]) => finish_send(target, rest, json)
			(Given(target), rest) => finish_send(target, rest, json)
		}

	finish_send : Str, List(Str), Bool -> Try(Command, ParseErr)
	finish_send = |target, msg_parts, json| {
		body = match msg_parts {
			[] | ["-"] => Stdin
			parts => Inline(Str.join_with(parts, " "))
		}
		Ok(Send({ target, body, json }))
	}

	parse_ls : List(Str), LsOpts -> Try(Command, ParseErr)
	parse_ls = |args, opts|
		match args {
			[] => Ok(Ls(opts))
			["-h", ..] | ["--help", ..] => Ok(ShowSubHelp(Ls))
			["--all", .. as rest] | ["-a", .. as rest] => parse_ls(rest, { ..opts, all: True })
			["--json", .. as rest] => parse_ls(rest, { ..opts, json: True })
			[other, ..] => Err(UnknownOption(Ls, other))
		}

	parse_recv : List(Str), RecvOpts -> Try(Command, ParseErr)
	parse_recv = |args, opts|
		match args {
			[] => Ok(Recv(opts))
			["-h", ..] | ["--help", ..] => Ok(ShowSubHelp(Recv))
			["--peek", .. as rest] =>
				if opts.mode == Watch {
					Err(IncompatibleOptions("--peek", "--watch"))
				} else {
					parse_recv(rest, { ..opts, mode: Peek })
				}
			["--watch", .. as rest] | ["-w", .. as rest] =>
				if opts.mode == Peek {
					Err(IncompatibleOptions("--peek", "--watch"))
				} else {
					parse_recv(rest, { ..opts, mode: Watch })
				}
			["--json", .. as rest] => parse_recv(rest, { ..opts, json: True })
			[other, ..] => Err(UnknownOption(Recv, other))
		}

	parse_log : List(Str), LogOpts -> Try(Command, ParseErr)
	parse_log = |args, opts|
		match args {
			[] => Ok(Log(opts))
			["-h", ..] | ["--help", ..] => Ok(ShowSubHelp(Log))
			["--json", .. as rest] => parse_log(rest, { ..opts, json: True })
			[flag, n, .. as rest] if flag == "--limit" or flag == "-n" =>
				match I64.from_str(n) {
					Ok(limit) if limit > 0 => parse_log(rest, { ..opts, limit })
					_ => Err(InvalidLimit(n))
				}
			[flag] if flag == "--limit" or flag == "-n" => Err(MissingValue(flag))
			[flag, ..] if flag.starts_with("-") => Err(UnknownOption(Log, flag))
			[target, .. as rest] =>
				match opts.filter {
					All => parse_log(rest, { ..opts, filter: Involving(target) })
					Involving(_) => Err(UnexpectedArg(Log, target))
				}
		}

	parse_mesh : List(Str), MeshOpts -> Try(Command, ParseErr)
	parse_mesh = |args, opts|
		match args {
			[] => Ok(Mesh(opts))
			["-h", ..] | ["--help", ..] => Ok(ShowSubHelp(Mesh))
			["--json", .. as rest] => parse_mesh(rest, { ..opts, json: True })
			["on", .. as rest] => parse_mesh(rest, { ..opts, action: On })
			["off", .. as rest] => parse_mesh(rest, { ..opts, action: Off })
			["status", .. as rest] => parse_mesh(rest, { ..opts, action: Status })
			[other, ..] => Err(InvalidMeshAction(other))
		}

	parse_skill : List(Str), [Guide, Stub] -> Try(Command, ParseErr)
	parse_skill = |args, mode|
		match args {
			[] => Ok(Skill({ mode: mode }))
			["-h", ..] | ["--help", ..] => Ok(ShowSubHelp(Skill))
			["--stub", .. as rest] => parse_skill(rest, Stub)
			[other, ..] => Err(UnknownOption(Skill, other))
		}

	parse_prune : List(Str) -> Try(Command, ParseErr)
	parse_prune = |args|
		match args {
			[] => Ok(Prune)
			["-h", ..] | ["--help", ..] => Ok(ShowSubHelp(Prune))
			[flag, ..] if flag.starts_with("-") => Err(UnknownOption(Prune, flag))
			[other, ..] => Err(UnexpectedArg(Prune, other))
		}
}

expect Args.parse([]) == Ok(ShowHelp)
expect Args.parse(["help", "send"]) == Ok(ShowSubHelp(Send))
expect Args.parse(["help", "bogus"]) == Err(UnknownCommand("bogus"))
expect Args.parse(["bogus"]) == Err(UnknownCommand("bogus"))
expect Args.parse(["spawn", "w1", "--focus", "--", "custom", "--help"])
	== Ok(Spawn({ name: "w1", focus: True, cwd: None, json: False, cmd: ["custom", "--help"] }))
expect Args.parse(["spawn", "w1", "--help"]) == Ok(ShowSubHelp(Spawn))
expect Args.parse(["spawn", "parent"]) == Err(ReservedName("parent"))
expect Args.parse(["send", "worker-a", "--json", "implement", "auth", "--help"])
	== Ok(Send({ target: "worker-a", body: Inline("implement auth --help"), json: True }))
expect Args.parse(["send", "worker-a", "--", "--help"])
	== Ok(Send({ target: "worker-a", body: Inline("--help"), json: False }))
expect Args.parse(["send", "worker-a"])
	== Ok(Send({ target: "worker-a", body: Stdin, json: False }))
expect Args.parse(["log", "--limit"]) == Err(MissingValue("--limit"))
expect Args.parse(["log", "worker-a", "-n", "10", "--json"])
	== Ok(Log({ filter: Involving("worker-a"), limit: 10, json: True }))
expect Args.parse(["mesh", "on"]) == Ok(Mesh({ action: On, json: False }))
expect Args.parse(["mesh", "maybe"]) == Err(InvalidMeshAction("maybe"))
expect Args.parse(["recv", "--peek", "--json"]) == Ok(Recv({ mode: Peek, json: True }))
expect Args.parse(["recv", "--watch", "--json"]) == Ok(Recv({ mode: Watch, json: True }))
expect Args.parse(["recv", "--peek", "--watch"]) == Err(IncompatibleOptions("--peek", "--watch"))
expect Args.parse(["rename", "orchestrator"]) == Ok(Rename({ name: "orchestrator", json: False }))
expect Args.parse(["skill"]) == Ok(Skill({ mode: Guide }))
expect Args.parse(["skill", "--stub"]) == Ok(Skill({ mode: Stub }))
expect Args.parse(["skill", "--help"]) == Ok(ShowSubHelp(Skill))
expect Args.parse(["prune"]) == Ok(Prune)
expect Args.parse(["prune", "--help"]) == Ok(ShowSubHelp(Prune))
expect Args.parse(["prune", "--foo"]) == Err(UnknownOption(Prune, "--foo"))
expect Args.parse(["--version"]) == Ok(ShowVersion)
expect Args.parse(["-V"]) == Ok(ShowVersion)
expect Args.parse(["version"]) == Ok(ShowVersion)
