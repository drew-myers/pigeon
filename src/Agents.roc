Agents :: [].{
	Agent : {
		block_id : Str,
		session_id : Str,
		name : Str,
		parent_block_id : Try(Str, [Null]),
		created_at : Str,
	}

	Relation : [Self, Parent, Child, Peer]

	relation_of : Agent, Agent -> Relation
	relation_of = |caller, other|
		if other.block_id == caller.block_id {
			Self
		} else if caller.parent_block_id == Ok(other.block_id) {
			Parent
		} else if other.parent_block_id == Ok(caller.block_id) {
			Child
		} else {
			Peer
		}

	relation_to_str : Relation -> Str
	relation_to_str = |rel|
		match rel {
			Self => "self"
			Parent => "parent"
			Child => "child"
			Peer => "peer"
		}

	can_message : Relation, Bool -> Bool
	can_message = |rel, mesh|
		match rel {
			Parent | Child => True
			Peer => mesh
			Self => False
		}

	sanitize_id : Str -> Str
	sanitize_id = |id|
		id
			.replace_each(":", "-")
			.replace_each("/", "_")
			.replace_each("\\", "_")

	short_block_id : Str -> Str
	short_block_id = |block_id|
		Str.from_utf8(block_id.to_utf8().take_last(8)) ?? block_id

	is_generic_block_label : Str -> Bool
	is_generic_block_label = |label| {
		trimmed = label.trim()
		trimmed == "" or trimmed == "shell" or trimmed.starts_with("Block ")
	}

	is_generic_window_label : Str -> Bool
	is_generic_window_label = |label| {
		trimmed = label.trim()
		trimmed == "" or trimmed.starts_with("Window ")
	}

	validate_name : Str -> Try(Str, [EmptyName, ReservedName(Str)])
	validate_name = |raw| {
		name = raw.trim()
		if name == "" {
			Err(EmptyName)
		} else if name == "parent" or name == "self" or name == "me" {
			Err(ReservedName(name))
		} else {
			Ok(name)
		}
	}

	# Existing stored name beats PIGEON_NAME so a child's rename is not reverted
	# by its inherited process environment on subsequent commands.
	choose_name :
		{
			explicit : [Given(Str), None],
			env : [Given(Str), None],
			existing : [Existing(Str), Missing],
			rex_block_label : Str,
			rex_window_label : Str,
			block_id : Str,
		}
		-> Str
	choose_name = |opts| {
		rex_label =
			if !is_generic_block_label(opts.rex_block_label) {
				Given(opts.rex_block_label.trim())
			} else if !is_generic_window_label(opts.rex_window_label) {
				Given(opts.rex_window_label.trim())
			} else {
				None
			}
		match (opts.explicit, opts.existing, opts.env, rex_label) {
			(Given(n), _, _, _) => n
			(_, Existing(n), _, _) => n
			(_, _, Given(n), _) => n
			(_, _, _, Given(n)) => n
			_ => short_block_id(opts.block_id)
		}
	}

	check_live_name_available : Str, [Exclude(Str), ExcludeNone], List(Agent), Dict(Str, _) -> Try({}, [NameInUse(Str, Str)])
	check_live_name_available = |name, exclude, agents, live| {
		is_excluded = |block_id|
			match exclude {
				Exclude(id) => block_id == id
				ExcludeNone => False
			}
		match agents.find_first(|a| !is_excluded(a.block_id) and a.name == name and live.contains(a.block_id)) {
			Ok(conflict) => Err(NameInUse(name, conflict.block_id))
			Err(NotFound) => Ok({})
		}
	}

	resolve_target :
		Str,
		Agent,
		List(Agent),
		Dict(Str, _)
		-> Try(Agent, [NoParent, ParentNotRegistered(Str), UnknownTarget(Str), AmbiguousTarget(Str)])
	resolve_target = |query, caller, agents, live| {
		if query == "parent" {
			return match caller.parent_block_id {
				Err(Null) => Err(NoParent)
				Ok(parent_id) =>
					agents
						.find_first(|a| a.block_id == parent_id)
						.map_err(|_| ParentNotRegistered(parent_id))
			}
		}

		suffix_candidates =
			if query.count_utf8_bytes() >= 4 {
				agents.keep_if(|a| a.block_id.ends_with(query))
			} else {
				[]
			}

		passes = [
			agents.keep_if(|a| a.block_id == query),
			agents.keep_if(|a| a.name == query),
			suffix_candidates,
		]

		for candidates in passes {
			match disambiguate(query, candidates, live) {
				Ok(agent) => {
					return Ok(agent)
				}
				Err(AmbiguousTarget(q)) => {
					return Err(AmbiguousTarget(q))
				}
				Err(NoMatches) => {}
			}
		}

		Err(UnknownTarget(query))
	}

	disambiguate : Str, List(Agent), Dict(Str, _) -> Try(Agent, [NoMatches, AmbiguousTarget(Str)])
	disambiguate = |query, matches, live| {
		live_matches = matches.keep_if(|a| live.contains(a.block_id))
		match live_matches {
			[single] => Ok(single)
			[_, _, ..] => Err(AmbiguousTarget(query))
			[] => matches.last().map_err(|_| NoMatches)
		}
	}
}

expect Agents.sanitize_id("session:01a2-b86b") == "session-01a2-b86b"
expect Agents.short_block_id("block:01a241db-b86b-7c8a-a937-eb213b3d8da0") == "3b3d8da0"
expect Agents.short_block_id("abc") == "abc"
expect Agents.is_generic_block_label("") == True
expect Agents.is_generic_block_label("shell") == True
expect Agents.is_generic_block_label("Block 89abcdef") == True
expect Agents.is_generic_block_label("auth-worker") == False
expect Agents.is_generic_window_label("") == True
expect Agents.is_generic_window_label("Window 82fa678c") == True
expect Agents.is_generic_window_label("orchestrator") == False
expect Agents.validate_name("  ") == Err(EmptyName)
expect Agents.validate_name("parent") == Err(ReservedName("parent"))
expect Agents.validate_name(" auth-worker ") == Ok("auth-worker")

expect {
	orch = { block_id: "block:0001", session_id: "s1", name: "orch", parent_block_id: Err(Null), created_at: "t0" }
	child = { block_id: "block:0002", session_id: "s1", name: "w1", parent_block_id: Ok("block:0001"), created_at: "t1" }
	peer = { block_id: "block:0003", session_id: "s1", name: "p1", parent_block_id: Err(Null), created_at: "t2" }
	Agents.relation_of(orch, orch) == Self
		and Agents.relation_of(orch, child) == Child
		and Agents.relation_of(child, orch) == Parent
		and Agents.relation_of(orch, peer) == Peer
		and Agents.can_message(Parent, False) == True
		and Agents.can_message(Child, False) == True
		and Agents.can_message(Peer, False) == False
		and Agents.can_message(Peer, True) == True
		and Agents.can_message(Self, True) == False
}

# Explicit overrides existing; existing overrides PIGEON_NAME so renames stick.
expect {
	Agents.choose_name({
		explicit: Given("renamed"),
		env: Given("old-env"),
		existing: Existing("stored"),
		rex_block_label: "shell",
		rex_window_label: "tab",
		block_id: "block:000012345678",
	}) == "renamed"
}

expect {
	Agents.choose_name({
		explicit: None,
		env: Given("old-env"),
		existing: Existing("renamed"),
		rex_block_label: "shell",
		rex_window_label: "tab",
		block_id: "block:000012345678",
	}) == "renamed"
}

expect {
	Agents.choose_name({
		explicit: None,
		env: Given("from-env"),
		existing: Missing,
		rex_block_label: "shell",
		rex_window_label: "tab",
		block_id: "block:000012345678",
	}) == "from-env"
}

expect {
	Agents.choose_name({
		explicit: None,
		env: None,
		existing: Missing,
		rex_block_label: "shell",
		rex_window_label: "manual-tab",
		block_id: "block:000012345678",
	}) == "manual-tab"
}

expect {
	Agents.choose_name({
		explicit: None,
		env: None,
		existing: Missing,
		rex_block_label: "shell",
		rex_window_label: "Window 12345678",
		block_id: "block:000012345678",
	}) == "12345678"
}

expect {
	orch = { block_id: "block:0000aaaa0001", session_id: "s1", name: "orch", parent_block_id: Err(Null), created_at: "t0" }
	old_w = { block_id: "block:0000bbbb0002", session_id: "s1", name: "w1", parent_block_id: Ok(orch.block_id), created_at: "t1" }
	new_w = { block_id: "block:0000cccc0003", session_id: "s1", name: "w1", parent_block_id: Ok(orch.block_id), created_at: "t2" }
	live = Dict.from_list([(orch.block_id, {}), (new_w.block_id, {})])
	agents = [orch, old_w, new_w]
	Agents.resolve_target("w1", orch, agents, live) == Ok(new_w)
		and Agents.resolve_target("parent", new_w, agents, live) == Ok(orch)
		and Agents.resolve_target("parent", orch, agents, live) == Err(NoParent)
		and Agents.resolve_target("cccc0003", orch, agents, live) == Ok(new_w)
		and Agents.resolve_target("003", orch, agents, live) == Err(UnknownTarget("003"))
		and Agents.resolve_target("", orch, agents, live) == Err(UnknownTarget(""))
		and Agents.resolve_target("nope", orch, agents, live) == Err(UnknownTarget("nope"))
}
