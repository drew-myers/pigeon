import pf.Duration
import pf.Env
import pf.IOErr
import pf.OsStr
import pf.Path
import pf.Sqlite
import pf.Sqlite.Decoder
import pf.Utc
import Agents

Store :: [].{
	Message : {
		id : I64,
		session_id : Str,
		from_block_id : Str,
		to_block_id : Str,
		body : Str,
		created_at : Str,
		delivered_at : Try(Str, [Null]),
	}

	DbErr : [Interrupted, DbErr(Str, Sqlite.Err), DbClosed, DbBadRow(Str)]

	base_state_dir! : () => Try(Path, [MissingStateDir])
	base_state_dir! = || {
		candidates = [
			("PIGEON_STATE_DIR", []),
			("XDG_STATE_HOME", ["pigeon"]),
			("HOME", [".local", "state", "pigeon"]),
		]
		for (var_name, suffix) in candidates {
			match Env.var!(OsStr.from_str(var_name)) {
				Ok(raw) if raw.display().trim() != "" => {
					path = suffix.fold(Path.from_os_str(raw), |acc, seg| acc.join(seg))
					return Ok(path)
				}
				_ => {}
			}
		}
		Err(MissingStateDir)
	}

	session_dir! : Str => Try(Path, [MissingStateDir, StateDirErr(IOErr, Path)])
	session_dir! = |session_id| {
		base = base_state_dir!()?
		dir = base.join(Agents.sanitize_id(session_id))
		Path.create_all!(dir.join("notify")) ? |PathErr(err, path)| StateDirErr(err, path)
		Ok(dir)
	}

	notify_path : Path, Str -> Path
	notify_path = |dir, block_id|
		dir.join("notify").join(Agents.sanitize_id(block_id))

	open! : Path => Try(Sqlite.Db, _)
	open! = |dir| {
		db_path = dir.join("pigeon.db")
		db = match Sqlite.open!(db_path, {}) {
			Ok(conn) => conn
			Err(Interrupted) => {
				return Err(Interrupted)
			}
			Err(SqliteErr(err)) => {
				return Err(DbOpenErr(db_path, err))
			}
		}
		schema =
			\\PRAGMA journal_mode = WAL;
			\\CREATE TABLE IF NOT EXISTS agents (
			\\    block_id TEXT PRIMARY KEY,
			\\    session_id TEXT NOT NULL,
			\\    name TEXT NOT NULL,
			\\    parent_block_id TEXT,
			\\    created_at TEXT NOT NULL
			\\);
			\\CREATE TABLE IF NOT EXISTS messages (
			\\    id INTEGER PRIMARY KEY AUTOINCREMENT,
			\\    session_id TEXT NOT NULL,
			\\    from_block_id TEXT NOT NULL,
			\\    to_block_id TEXT NOT NULL,
			\\    body TEXT NOT NULL,
			\\    created_at TEXT NOT NULL,
			\\    delivered_at TEXT
			\\);
			\\CREATE INDEX IF NOT EXISTS idx_messages_to_undelivered
			\\    ON messages (to_block_id, delivered_at, id);
			\\CREATE TABLE IF NOT EXISTS config (
			\\    key TEXT PRIMARY KEY,
			\\    value TEXT NOT NULL
			\\);
		map_exec_err(db.execute_script!(schema), "initialize schema")?
		Ok(db)
	}

	decode_agent : Decoder(Agents.Agent, _)
	decode_agent = {
		block_id: Decoder.str("block_id"),
		session_id: Decoder.str("session_id"),
		name: Decoder.str("name"),
		parent_block_id: Decoder.str("parent_block_id").nullable(),
		created_at: Decoder.str("created_at"),
	}.Decoder

	decode_message : Decoder(Message, _)
	decode_message = {
		id: Decoder.i64("id"),
		session_id: Decoder.str("session_id"),
		from_block_id: Decoder.str("from_block_id"),
		to_block_id: Decoder.str("to_block_id"),
		body: Decoder.str("body"),
		created_at: Decoder.str("created_at"),
		delivered_at: Decoder.str("delivered_at").nullable(),
	}.Decoder

	opt_str_value : Try(Str, [Null]) -> Sqlite.Value
	opt_str_value = |opt|
		match opt {
			Ok(s) => String(s)
			Err(Null) => Null
		}

	map_exec_err : Try(a, [Interrupted, SqliteErr(Sqlite.Err), Closed]), Str -> Try(a, DbErr)
	map_exec_err = |res, op|
		match res {
			Ok(v) => Ok(v)
			Err(Interrupted) => Err(Interrupted)
			Err(SqliteErr(err)) => Err(DbErr(op, err))
			Err(Closed) => Err(DbClosed)
		}

	map_query_err : Try(a, [Interrupted, SqliteErr(Sqlite.Err), Closed, BadRow(_)]), Str -> Try(a, DbErr)
	map_query_err = |res, op|
		match res {
			Ok(v) => Ok(v)
			Err(Interrupted) => Err(Interrupted)
			Err(SqliteErr(err)) => Err(DbErr(op, err))
			Err(Closed) => Err(DbClosed)
			Err(BadRow(err)) => Err(DbBadRow("${op}: ${Str.inspect(err)}"))
		}

	map_one_err : Try(a, [Interrupted, SqliteErr(Sqlite.Err), Closed, NoRows, TooManyRows, BadRow(_)]), Str -> Try(a, DbErr)
	map_one_err = |res, op|
		match res {
			Ok(v) => Ok(v)
			Err(NoRows) | Err(TooManyRows) => Err(DbBadRow("${op}: expected single row"))
			Err(Interrupted) => Err(Interrupted)
			Err(SqliteErr(err)) => Err(DbErr(op, err))
			Err(Closed) => Err(DbClosed)
			Err(BadRow(err)) => Err(DbBadRow("${op}: ${Str.inspect(err)}"))
		}

	list_agents! : Sqlite.Db => Try(List(Agents.Agent), DbErr)
	list_agents! = |db|
		map_query_err(
			db.query_all!("SELECT * FROM agents ORDER BY created_at ASC, block_id ASC", decode_agent),
			"list agents",
		)

	upsert_agent! :
		Sqlite.Db,
		{ block_id : Str, session_id : Str, name : Str, parent_block_id : Try(Str, [Null]) }
		=> Try(Agents.Agent, DbErr)
	upsert_agent! = |db, agent| {
		now = Utc.now!().to_iso_8601()
		map_one_err(
			db.query_one!(
				"INSERT INTO agents (block_id, session_id, name, parent_block_id, created_at) VALUES (${String(agent.block_id)}, ${String(agent.session_id)}, ${String(agent.name)}, ${opt_str_value(agent.parent_block_id)}, ${String(now)}) ON CONFLICT(block_id) DO UPDATE SET session_id = excluded.session_id, name = excluded.name, parent_block_id = COALESCE(agents.parent_block_id, excluded.parent_block_id) RETURNING *",
				decode_agent,
			),
			"register agent",
		)
	}

	get_mesh_enabled! : Sqlite.Db => Try(Bool, DbErr)
	get_mesh_enabled! = |db| {
		rows = map_query_err(
			db.query_all!("SELECT value FROM config WHERE key = 'mesh_enabled'", Decoder.str("value")),
			"read mesh config",
		)?
		Ok(rows == ["1"])
	}

	set_mesh_enabled! : Sqlite.Db, Bool => Try({}, DbErr)
	set_mesh_enabled! = |db, enabled| {
		val = if enabled { "1" } else { "0" }
		map_exec_err(
			db.execute!("INSERT INTO config (key, value) VALUES ('mesh_enabled', ${String(val)}) ON CONFLICT(key) DO UPDATE SET value = excluded.value"),
			"update mesh config",
		)
	}

	enqueue_message! :
		Sqlite.Db,
		Path,
		{ session_id : Str, from_block_id : Str, to_block_id : Str, body : Str }
		=> Try(I64, DbErr)
	enqueue_message! = |db, dir, msg| {
		now = Utc.now!().to_iso_8601()
		msg_id = map_one_err(
			db.query_one!(
				"INSERT INTO messages (session_id, from_block_id, to_block_id, body, created_at, delivered_at) VALUES (${String(msg.session_id)}, ${String(msg.from_block_id)}, ${String(msg.to_block_id)}, ${String(msg.body)}, ${String(now)}, NULL) RETURNING id",
				Decoder.i64("id"),
			),
			"enqueue message",
		)?
		_ = Path.write_utf8!(notify_path(dir, msg.to_block_id), "${msg_id.to_str()}\n")
		Ok(msg_id)
	}

	claim_messages! : Sqlite.Db, Str, [Claim, Peek] => Try(List(Message), DbErr)
	claim_messages! = |db, to_block_id, mode|
		match mode {
			Peek =>
				map_query_err(
					db.query_all!(
						"SELECT * FROM messages WHERE to_block_id = ${String(to_block_id)} AND delivered_at IS NULL ORDER BY id ASC",
						decode_message,
					),
					"peek messages",
				)
			Claim => {
				now = Utc.now!().to_iso_8601()
				# Single write statement avoids WAL read-then-write snapshot conflicts.
				msgs = map_query_err(
					db.query_all!(
						"UPDATE messages SET delivered_at = ${String(now)} WHERE to_block_id = ${String(to_block_id)} AND delivered_at IS NULL RETURNING *",
						decode_message,
					),
					"claim messages",
				)?
				Ok(msgs.sort_with(|a, b| if a.id < b.id { Before } else if a.id > b.id { After } else { Same }))
			}
		}

	unread_counts! : Sqlite.Db => Try(Dict(Str, I64), DbErr)
	unread_counts! = |db| {
		decoder : Decoder({ to_block_id : Str, cnt : I64 }, _)
		decoder = { to_block_id: Decoder.str("to_block_id"), cnt: Decoder.i64("cnt") }.Decoder
		rows = map_query_err(
			db.query_all!(
				"SELECT to_block_id, COUNT(*) AS cnt FROM messages WHERE delivered_at IS NULL GROUP BY to_block_id",
				decoder,
			),
			"query unread counts",
		)?
		Ok(Dict.from_list(rows.map(|r| (r.to_block_id, r.cnt))))
	}

	list_messages! : Sqlite.Db, [All, Involving(Str)], I64 => Try(List(Message), DbErr)
	list_messages! = |db, filter, limit| {
		peer = match filter {
			All => Null
			Involving(block_id) => String(block_id)
		}
		map_query_err(
			db.query_all!(
				"SELECT * FROM (SELECT * FROM messages WHERE ${peer} IS NULL OR from_block_id = ${peer} OR to_block_id = ${peer} ORDER BY id DESC LIMIT ${Integer(limit)}) ORDER BY id ASC",
				decode_message,
			),
			"query message log",
		)
	}

	find_stale_session_dirs! : Path, [Exclude(Str), ExcludeNone], Duration => Try(List({ name : Str, path : Path }), [PruneErr(IOErr, Path)])
	find_stale_session_dirs! = |base_dir, exclude, max_age| {
		entries = match Path.list!(base_dir) {
			Ok(paths) => paths
			Err(PathErr(NotFound, _)) => {
				return Ok([])
			}
			Err(PathErr(err, path)) => {
				return Err(PruneErr(err, path))
			}
		}
		now = Utc.now!()
		var $stale = []
		for entry in entries {
			is_dir = Path.is_dir!(entry) ?? False
			name = Path.filename(entry).map_ok(Path.display) ?? ""
			excluded = match exclude {
				Exclude(cur) => name == cur
				ExcludeNone => False
			}
			if is_dir and name.starts_with("session-") and !excluded {
				# In SQLite WAL mode, recent writes update pigeon.db-wal before checkpointing.
				match latest_mtime!(entry) {
					Ok(modified) if now.since(modified) >= max_age => {
						$stale = $stale.append({ name, path: entry })
					}
					_ => {}
				}
			}
		}
		Ok($stale)
	}

	latest_mtime! : Path => Try(Utc, [NoMtime])
	latest_mtime! = |dir| {
		candidates = [dir, dir.join("pigeon.db"), dir.join("pigeon.db-wal")]
		var $newest = Err(NoMtime)
		for p in candidates {
			match Path.time_modified!(p) {
				Ok(t) => {
					$newest = match $newest {
						Err(NoMtime) => Ok(t)
						Ok(cur) if t > cur => Ok(t)
						Ok(cur) => Ok(cur)
					}
				}
				Err(_) => {}
			}
		}
		$newest
	}

	delete_session_dir! : Path => Try({}, [PruneErr(IOErr, Path)])
	delete_session_dir! = |dir|
		Path.delete_all!(dir).map_err(|PathErr(err, path)| PruneErr(err, path))
}
