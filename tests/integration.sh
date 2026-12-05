#!/usr/bin/env bash
set -euo pipefail

PGN="${1:-./result/bin/pgn}"
TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT

export PIGEON_STATE_DIR="$TMP/state"
FAKE_REX_DIR="$TMP/fake-rex"
mkdir -p "$FAKE_REX_DIR"
export FAKE_REX_DIR

# Fake rex CLI backed by simple JSON/state files in $FAKE_REX_DIR.
cat > "$TMP/fake-rex-bin" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail

DIR="$FAKE_REX_DIR"
mkdir -p "$DIR/blocks" "$DIR/status" "$DIR/process"

cmd="${1:-}"
shift || true

case "$cmd" in
  ls)
    sessions="[]"
    for f in "$DIR"/blocks/*.json; do
      [ -e "$f" ] || continue
      sid=$(jq -r '.session_id' "$f")
      sessions=$(jq -n --argjson arr "$sessions" --arg s "$sid" \
        'if ($arr | map(.session_id) | index($s)) != null then $arr else $arr + [{session_id: $s, label: $s}] end')
    done
    jq -n --argjson s "$sessions" '{sessions: $s}'
    ;;

  whoami)
    block="${REX_BLOCK:?REX_BLOCK missing}"
    meta="$DIR/blocks/$block.json"
    if [ ! -f "$meta" ]; then
      echo "unknown block $block" >&2
      exit 1
    fi
    sess=$(jq -r '.session_id' "$meta")
    jq -n --arg s "$sess" --arg b "$block" '{session_id: $s, block_id: $b}'
    ;;

  block)
    sub="${1:-}"
    shift || true
    case "$sub" in
      ls)
        sess=""
        while [ $# -gt 0 ]; do
          case "$1" in
            -s) sess="$2"; shift 2 ;;
            --json) shift ;;
            *) shift ;;
          esac
        done
        blocks="[]"
        for f in "$DIR"/blocks/*.json; do
          [ -e "$f" ] || continue
          if [ "$(jq -r '.session_id' "$f")" = "$sess" ]; then
            blocks=$(jq -n --argjson arr "$blocks" --slurpfile item "$f" \
              '$arr + [{block_id: $item[0].block_id, label: $item[0].label, window_id: $item[0].window_id}]')
          fi
        done
        jq -n --argjson b "$blocks" '{blocks: $b}'
        ;;
      call)
        block=""
        method=""
        while [ $# -gt 0 ]; do
          case "$1" in
            -s) shift 2 ;;
            -b) block="$2"; shift 2 ;;
            *) method="$1"; shift ;;
          esac
        done
        case "$method" in
          program_status)
            if [ -f "$DIR/status/$block.json" ]; then
              cat "$DIR/status/$block.json"
            else
              echo '{"records":[]}'
            fi
            ;;
          process)
            if [ -f "$DIR/process/$block.json" ]; then
              cat "$DIR/process/$block.json"
            else
              echo '{"last_exit":null}'
            fi
            ;;
          *)
            echo "unsupported block call: $method" >&2
            exit 1
            ;;
        esac
        ;;
    esac
    ;;

  window)
    sub="${1:-}"
    shift || true
    case "$sub" in
      ls)
        sess=""
        while [ $# -gt 0 ]; do
          case "$1" in
            -s) sess="$2"; shift 2 ;;
            --json) shift ;;
            *) shift ;;
          esac
        done
        windows="[]"
        for f in "$DIR"/blocks/*.json; do
          [ -e "$f" ] || continue
          if [ "$(jq -r '.session_id' "$f")" = "$sess" ]; then
            windows=$(jq -n --argjson arr "$windows" --slurpfile item "$f" '
              ($item[0]) as $b |
              if ($arr | map(.window_id) | index($b.window_id)) != null then
                $arr | map(if .window_id == $b.window_id then .layers[0].blocks += [{block_id: $b.block_id, label: $b.label}] else . end)
              else
                $arr + [{window_id: $b.window_id, label: ($b.window_label // ("Window " + ($b.window_id | split(":")[-1]))), layers: [{blocks: [{block_id: $b.block_id, label: $b.label}]}]}]
              end
            ')
          fi
        done
        jq -n --argjson w "$windows" '{windows: $w}'
        ;;
      new)
        label="${1:-}"
        shift || true
        sess=""
        cwd=""
        focus=""
        envs="[]"
        child_cmd="[]"
        in_cmd=0
        while [ $# -gt 0 ]; do
          if [ "$in_cmd" -eq 1 ]; then
            child_cmd=$(jq -n --argjson a "$child_cmd" --arg x "$1" '$a + [$x]')
            shift
            continue
          fi
          case "$1" in
            --) in_cmd=1; shift ;;
            -s) sess="$2"; shift 2 ;;
            -c) cwd="$2"; shift 2 ;;
            --focus=*) focus="${1#--focus=}"; shift ;;
            --env) envs=$(jq -n --argjson a "$envs" --arg x "$2" '$a + [$x]'); shift 2 ;;
            --json) shift ;;
            *) shift ;;
          esac
        done
        seq_file="$DIR/seq"
        n=1
        if [ -f "$seq_file" ]; then
          n=$(( $(cat "$seq_file") + 1 ))
        fi
        echo "$n" > "$seq_file"
        hex=$(printf '%08x' "$n")
        block_id="block:00000000-0000-7000-8000-0000${hex}"
        window_id="window:00000000-0000-7000-8000-0000${hex}"
        jq -n \
          --arg s "$sess" \
          --arg b "$block_id" \
          --arg w "$window_id" \
          --arg l "$label" \
          --arg c "$cwd" \
          --arg f "$focus" \
          --argjson e "$envs" \
          --argjson cmd "$child_cmd" \
          '{session_id: $s, block_id: $b, window_id: $w, window_label: $l, label: "shell", cwd: $c, focus: $f, envs: $e, cmd: $cmd}' \
          > "$DIR/blocks/$block_id.json"
        jq -n --arg b "$block_id" --arg w "$window_id" '{window_id: $w, block_ids: [$b]}'
        ;;
      *)
        echo "unsupported window subcommand: $sub" >&2
        exit 1
        ;;
    esac
    ;;

  api)
    sub="${1:-}"
    shift || true
    sess=""
    method=""
    payload=""
    while [ $# -gt 0 ]; do
      case "$1" in
        -s) sess="$2"; shift 2 ;;
        *)
          if [ -z "$method" ]; then
            method="$1"
          else
            payload="$1"
          fi
          shift
          ;;
      esac
    done
    if [ "$method" = "session.set_block_label" ]; then
      b=$(echo "$payload" | jq -r '.block_id')
      l=$(echo "$payload" | jq -r '.label')
      if [ -f "$DIR/blocks/$b.json" ]; then
        tmpf="$DIR/blocks/$b.json.tmp"
        jq --arg l "$l" '.label = $l' "$DIR/blocks/$b.json" > "$tmpf"
        mv "$tmpf" "$DIR/blocks/$b.json"
      fi
      echo '{"revision":2}'
    elif [ "$method" = "session.set_window_label" ]; then
      w=$(echo "$payload" | jq -r '.window_id')
      l=$(echo "$payload" | jq -r '.label')
      for f in "$DIR"/blocks/*.json; do
        [ -e "$f" ] || continue
        if [ "$(jq -r '.window_id' "$f")" = "$w" ]; then
          tmpf="$f.tmp"
          jq --arg l "$l" '.window_label = $l' "$f" > "$tmpf"
          mv "$tmpf" "$f"
        fi
      done
      echo '{"revision":3}'
    else
      echo "unsupported api method: $method" >&2
      exit 1
    fi
    ;;

  *)
    echo "unsupported fake rex command: $cmd" >&2
    exit 1
    ;;
esac
EOF
chmod +x "$TMP/fake-rex-bin"
export PIGEON_REX_BIN="$TMP/fake-rex-bin"

add_block() {
  local sess="$1" block="$2" label="${3:-shell}" win_label="${4:-}" win_id="${5:-window:$2}"
  mkdir -p "$FAKE_REX_DIR/blocks"
  if [ -z "$win_label" ]; then
    win_label="Window ${block: -8}"
  fi
  jq -n --arg s "$sess" --arg b "$block" --arg w "$win_id" --arg l "$label" --arg wl "$win_label" \
    '{session_id: $s, block_id: $b, window_id: $w, label: $l, window_label: $wl}' \
    > "$FAKE_REX_DIR/blocks/$block.json"
}

set_status() {
  local block="$1" json="$2"
  mkdir -p "$FAKE_REX_DIR/status"
  echo "$json" > "$FAKE_REX_DIR/status/$block.json"
}

set_process() {
  local block="$1" json="$2"
  mkdir -p "$FAKE_REX_DIR/process"
  echo "$json" > "$FAKE_REX_DIR/process/$block.json"
}

assert_eq() {
  local expected="$1" actual="$2" msg="$3"
  if [ "$expected" != "$actual" ]; then
    echo "FAIL: $msg" >&2
    echo "  expected: $expected" >&2
    echo "  actual:   $actual" >&2
    exit 1
  fi
}

assert_fails() {
  local desc="$1"
  shift
  if "$@" >/dev/null 2>&1; then
    echo "FAIL: expected failure for: $desc" >&2
    exit 1
  fi
}

SESS_A="session:aaaa0000-0000-7000-8000-000000000001"
SESS_B="session:bbbb0000-0000-7000-8000-000000000002"
ORCH_A="block:aaaa0000-0000-7000-8000-0000orch0001"
PEER_A="block:aaaa0000-0000-7000-8000-0000peer0002"
ORCH_B="block:bbbb0000-0000-7000-8000-0000orch0003"

add_block "$SESS_A" "$ORCH_A" "shell"
add_block "$SESS_A" "$PEER_A" "shell" "manual-tab"
add_block "$SESS_B" "$ORCH_B" "shell"
set_status "$ORCH_A" '{"records":[{"state":"working","updated_at":"2026-12-04T00:00:00Z"}]}'

echo "1. Auto-register root orchestrator"
reg_json=$(REX_BLOCK="$ORCH_A" "$PGN" register --json)
assert_eq "orch0001" "$(echo "$reg_json" | jq -r '.name')" "default name uses short block id"
assert_eq "null" "$(echo "$reg_json" | jq -r '.parent_block_id')" "root has null parent"
assert_eq "false" "$(echo "$reg_json" | jq 'has("notify_path")')" "register does not leak notify_path"

echo "2. Rename updates agent, Rex block label, and Rex window label"
ren_json=$(REX_BLOCK="$ORCH_A" "$PGN" rename orchestrator --json)
assert_eq "orchestrator" "$(echo "$ren_json" | jq -r '.name')" "rename updates agent"
assert_eq "orchestrator" "$(jq -r '.label' "$FAKE_REX_DIR/blocks/$ORCH_A.json")" "rename updates rex block label"
assert_eq "orchestrator" "$(jq -r '.window_label' "$FAKE_REX_DIR/blocks/$ORCH_A.json")" "rename updates rex window label"
assert_fails "rename rejects reserved name" env REX_BLOCK="$ORCH_A" "$PGN" rename parent

echo "3. Manual root peer falls back to non-generic Rex window label"
peer_reg=$(REX_BLOCK="$PEER_A" "$PGN" register --json)
assert_eq "manual-tab" "$(echo "$peer_reg" | jq -r '.name')" "uses non-generic rex window label when block label is shell"
assert_fails "rename rejects live duplicate name" env REX_BLOCK="$PEER_A" "$PGN" rename orchestrator
echo "4. Spawn worker-a and worker-b"
sp_a=$(REX_BLOCK="$ORCH_A" "$PGN" spawn worker-a --json -- pi --model small)
WORKER_A=$(echo "$sp_a" | jq -r '.block_id')
assert_eq "worker-a" "$(echo "$sp_a" | jq -r '.name')" "spawned worker-a"
assert_eq "false" "$(jq -r '.focus' "$FAKE_REX_DIR/blocks/$WORKER_A.json")" "focus defaults to false"
assert_eq '["pi","--model","small"]' "$(jq -c '.cmd' "$FAKE_REX_DIR/blocks/$WORKER_A.json")" "passes child command"
assert_eq "PIGEON_PARENT=$ORCH_A" "$(jq -r '.envs[0]' "$FAKE_REX_DIR/blocks/$WORKER_A.json")" "passes PIGEON_PARENT"
assert_eq "PIGEON_NAME=worker-a" "$(jq -r '.envs[1]' "$FAKE_REX_DIR/blocks/$WORKER_A.json")" "passes PIGEON_NAME"

# Duplicate live name rejected
assert_fails "duplicate live spawn name" env REX_BLOCK="$ORCH_A" "$PGN" spawn worker-a

# Reserved name rejected
assert_fails "reserved spawn name" env REX_BLOCK="$ORCH_A" "$PGN" spawn parent

# Spawn with --focus and --help inside child command
sp_b=$(REX_BLOCK="$ORCH_A" "$PGN" spawn worker-b --focus --json -- custom --help)
WORKER_B=$(echo "$sp_b" | jq -r '.block_id')
assert_eq "true" "$(jq -r '.focus' "$FAKE_REX_DIR/blocks/$WORKER_B.json")" "--focus sets true"
assert_eq '["custom","--help"]' "$(jq -c '.cmd' "$FAKE_REX_DIR/blocks/$WORKER_B.json")" "--help after -- passed to child"

set_status "$WORKER_A" '{"records":[{"state":"blocked","kind":"permission","updated_at":"2026-12-04T00:00:00Z"}]}'
set_process "$WORKER_B" '{"last_exit":0}'

echo "5. Send messages (arg + stdin + --help inside message body)"
s1=$(REX_BLOCK="$ORCH_A" "$PGN" send worker-a --json "implement auth --help")
assert_eq "1" "$(echo "$s1" | jq -r '.id')" "first message id is 1"
printf 'line one\nline two\n' | REX_BLOCK="$ORCH_A" "$PGN" send worker-a >/dev/null

echo "6. pgn ls visibility and live Rex statuses"
ls_orch=$(REX_BLOCK="$ORCH_A" "$PGN" ls --json)
assert_eq "2" "$(echo "$ls_orch" | jq '.agents | length')" "orchestrator sees 2 children, hides manual-tab peer"
assert_eq "blocked(permission)" "$(echo "$ls_orch" | jq -r '.agents[] | select(.name=="worker-a") | .status')" "worker-a blocked(permission)"
assert_eq "2" "$(echo "$ls_orch" | jq -r '.agents[] | select(.name=="worker-a") | .queued')" "worker-a has 2 queued"
assert_eq "exited(0)" "$(echo "$ls_orch" | jq -r '.agents[] | select(.name=="worker-b") | .status')" "worker-b exited(0)"

ls_a=$(REX_BLOCK="$WORKER_A" "$PGN" ls --json)
assert_eq "1" "$(echo "$ls_a" | jq '.agents | length')" "worker-a sees only parent when mesh off"
assert_eq "parent" "$(echo "$ls_a" | jq -r '.agents[0].relation')" "worker-a sees orchestrator as parent"

echo "7. pgn recv --peek and atomic pgn recv"
peeked=$(REX_BLOCK="$WORKER_A" "$PGN" recv --peek --json)
assert_eq "2" "$(echo "$peeked" | jq 'length')" "peek sees 2 messages"
assert_eq "parent" "$(echo "$peeked" | jq -r '.[0].from_relation')" "from_relation is parent"
assert_eq "parent" "$(echo "$peeked" | jq -r '.[0].reply_target')" "reply_target is parent"
assert_eq "implement auth --help" "$(echo "$peeked" | jq -r '.[0].body')" "message body preserved --help"

claimed=$(REX_BLOCK="$WORKER_A" "$PGN" recv --json)
assert_eq "2" "$(echo "$claimed" | jq 'length')" "claim returns 2 messages"
claimed_again=$(REX_BLOCK="$WORKER_A" "$PGN" recv --json)
assert_eq "0" "$(echo "$claimed_again" | jq 'length')" "second recv returns empty"

echo "8. Child replies via 'parent' alias"
REX_BLOCK="$WORKER_A" "$PGN" send parent "auth done" >/dev/null
orch_msgs=$(REX_BLOCK="$ORCH_A" "$PGN" recv --json)
assert_eq "1" "$(echo "$orch_msgs" | jq 'length')" "orchestrator receives child reply"
assert_eq "worker-a" "$(echo "$orch_msgs" | jq -r '.[0].from_name')" "from_name is worker-a"
assert_eq "child" "$(echo "$orch_msgs" | jq -r '.[0].from_relation')" "from_relation is child"
assert_eq "worker-a" "$(echo "$orch_msgs" | jq -r '.[0].reply_target')" "reply_target is worker-a"

echo "9. Topology enforcement & mesh toggle"
assert_fails "sibling send rejected with mesh off" env REX_BLOCK="$WORKER_A" "$PGN" send worker-b "hi sibling"
assert_fails "peer send rejected with mesh off" env REX_BLOCK="$ORCH_A" "$PGN" send manual-tab "hi peer"
assert_fails "self send rejected" env REX_BLOCK="$ORCH_A" "$PGN" send orchestrator "talking to myself"

REX_BLOCK="$ORCH_A" "$PGN" mesh on >/dev/null
assert_eq "true" "$(REX_BLOCK="$WORKER_A" "$PGN" mesh status --json | jq -r '.mesh')" "mesh is on"
REX_BLOCK="$WORKER_A" "$PGN" send worker-b "hi sibling" >/dev/null
REX_BLOCK="$ORCH_A" "$PGN" send manual-tab "hi peer" >/dev/null
assert_eq "1" "$(REX_BLOCK="$WORKER_B" "$PGN" recv --json | jq 'length')" "worker-b received sibling message"
assert_eq "1" "$(REX_BLOCK="$PEER_A" "$PGN" recv --json | jq 'length')" "manual-tab received peer message"

REX_BLOCK="$ORCH_A" "$PGN" mesh off >/dev/null
assert_fails "sibling send rejected after mesh off" env REX_BLOCK="$WORKER_A" "$PGN" send worker-b "nope"

echo "10. Closed block rejection & name reuse"
rm -f "$FAKE_REX_DIR/blocks/$WORKER_B.json"
assert_fails "send to closed block fails" env REX_BLOCK="$ORCH_A" "$PGN" send worker-b "anyone home?"
assert_eq "closed" "$(REX_BLOCK="$ORCH_A" "$PGN" ls --all --json | jq -r --arg id "$WORKER_B" '.agents[] | select(.block_id==$id) | .status')" "closed block shows status closed in --all"
sp_b2=$(REX_BLOCK="$ORCH_A" "$PGN" spawn worker-b --json)
WORKER_B2=$(echo "$sp_b2" | jq -r '.block_id')
test "$WORKER_B" != "$WORKER_B2"
REX_BLOCK="$ORCH_A" "$PGN" send worker-b "welcome back" >/dev/null
assert_eq "1" "$(REX_BLOCK="$WORKER_B2" "$PGN" recv --json | jq 'length')" "reused name delivers to new live block"

echo "11. Cross-session isolation & moved tab"
REX_BLOCK="$ORCH_B" "$PGN" register --name other-orch >/dev/null
assert_fails "session B cannot message session A block" env REX_BLOCK="$ORCH_B" "$PGN" send "$ORCH_A" "cross session"
# Move worker-a to session B in fake rex
tmpf="$FAKE_REX_DIR/blocks/$WORKER_A.json.tmp"
jq --arg s "$SESS_B" '.session_id = $s' "$FAKE_REX_DIR/blocks/$WORKER_A.json" > "$tmpf"
mv "$tmpf" "$FAKE_REX_DIR/blocks/$WORKER_A.json"
assert_fails "session A cannot message tab moved to session B" env REX_BLOCK="$ORCH_A" "$PGN" send worker-a "moved away"

echo "12. pgn log filtering and ordering"
log_all=$(REX_BLOCK="$ORCH_A" "$PGN" log --limit 3 --json)
assert_eq "3" "$(echo "$log_all" | jq 'length')" "log respects --limit 3"
first_id=$(echo "$log_all" | jq '.[0].id')
last_id=$(echo "$log_all" | jq '.[2].id')
test "$first_id" -lt "$last_id"
log_a=$(REX_BLOCK="$ORCH_A" "$PGN" log worker-a --json)
test "$(echo "$log_a" | jq 'length')" -ge 2
assert_fails "unknown help subcommand exits non-zero" "$PGN" help bogus

echo "13. Spawned child rename sticks despite inherited PIGEON_NAME"
REX_BLOCK="$WORKER_B2" PIGEON_NAME="worker-b" "$PGN" rename worker-b-renamed >/dev/null
ls_b2=$(REX_BLOCK="$WORKER_B2" PIGEON_NAME="worker-b" "$PGN" ls --json)
assert_eq "worker-b-renamed" "$(echo "$ls_b2" | jq -r '.self_name')" "rename persists despite PIGEON_NAME env"

echo "14. Context-aware pgn skill and --stub"
stub_out=$("$PGN" skill --stub)
echo "$stub_out" | grep -q '^name: pigeon$'
echo "$stub_out" | grep -q 'Run `pgn skill`'

orch_skill=$(REX_BLOCK="$ORCH_A" "$PGN" skill)
echo "$orch_skill" | grep -q 'Orchestrator'
echo "$orch_skill" | grep -q 'pgn spawn'

child_skill=$(REX_BLOCK="$WORKER_B2" "$PGN" skill)
echo "$child_skill" | grep -q 'Child Agent'
echo "$child_skill" | grep -q 'pgn send parent'
if echo "$child_skill" | grep -q 'pgn spawn'; then
  echo "FAIL: child skill should not advertise pgn spawn" >&2
  exit 1
fi

REX_BLOCK="$ORCH_A" "$PGN" mesh on >/dev/null
mesh_skill=$(REX_BLOCK="$WORKER_B2" "$PGN" skill)
echo "$mesh_skill" | grep -q 'Mesh Mode'
echo "$mesh_skill" | grep -q 'Your parent can also be addressed as `parent`'

general_skill=$(env -u REX_BLOCK "$PGN" skill)
echo "$general_skill" | grep -q '# Pigeon (`pgn`)'

echo "15. Prune stale dead sessions (>7d) via pgn prune and auto-prune on register"
DEAD_OLD="$PIGEON_STATE_DIR/session-dead0000-0000-7000-8000-000000000001"
DEAD_RECENT="$PIGEON_STATE_DIR/session-dead0000-0000-7000-8000-000000000002"
LIVE_OLD="$PIGEON_STATE_DIR/session-bbbb0000-0000-7000-8000-000000000002"
mkdir -p "$DEAD_OLD/notify" "$DEAD_RECENT/notify"
touch "$DEAD_OLD/pigeon.db" "$DEAD_RECENT/pigeon.db"
touch -t 202001010000 "$DEAD_OLD/pigeon.db" "$DEAD_OLD"
# Also backdate the live session B directory to verify live sessions are never pruned
touch -t 202001010000 "$LIVE_OLD/pigeon.db" "$LIVE_OLD"
if [ -f "$LIVE_OLD/pigeon.db-wal" ]; then
  touch -t 202001010000 "$LIVE_OLD/pigeon.db-wal"
fi

prune_out=$(env -u REX_BLOCK "$PGN" prune)
assert_eq "Pruned 1 stale session." "$prune_out" "pgn prune deletes only dead >7d session"
test ! -e "$DEAD_OLD"
test -d "$DEAD_RECENT"
test -d "$LIVE_OLD"

prune_again=$(env -u REX_BLOCK "$PGN" prune)
assert_eq "Nothing to prune." "$prune_again" "second prune is a no-op"

# Verify opportunistic auto-prune on register
DEAD_OLD2="$PIGEON_STATE_DIR/session-dead0000-0000-7000-8000-000000000003"
mkdir -p "$DEAD_OLD2/notify"
touch "$DEAD_OLD2/pigeon.db"
touch -t 202001010000 "$DEAD_OLD2/pigeon.db" "$DEAD_OLD2"
REX_BLOCK="$ORCH_A" "$PGN" register >/dev/null
test ! -e "$DEAD_OLD2"
test -d "$DEAD_RECENT"
test -d "$LIVE_OLD"

echo "16. Streaming pgn recv --watch --json (NDJSON)"
assert_fails "recv --peek --watch rejected" env REX_BLOCK="$ORCH_A" "$PGN" recv --peek --watch
REX_BLOCK="$ORCH_A" "$PGN" send worker-b-renamed "queued before watch" >/dev/null
WATCH_OUT="$TMP/watch.ndjson"
REX_BLOCK="$WORKER_B2" "$PGN" recv --watch --json > "$WATCH_OUT" &
WATCH_PID=$!
sleep 0.5
REX_BLOCK="$ORCH_A" "$PGN" send worker-b-renamed "sent while watching" >/dev/null
for _ in $(seq 1 25); do
  if [ "$(wc -l < "$WATCH_OUT")" -ge 2 ]; then
    break
  fi
  sleep 0.1
done
kill "$WATCH_PID" 2>/dev/null || true
wait "$WATCH_PID" 2>/dev/null || true
assert_eq "2" "$(wc -l < "$WATCH_OUT" | tr -d ' ')" "watch emitted 2 NDJSON lines"
assert_eq "queued before watch" "$(sed -n '1p' "$WATCH_OUT" | jq -r '.body')" "first streamed line matches pre-queued message"
assert_eq "sent while watching" "$(sed -n '2p' "$WATCH_OUT" | jq -r '.body')" "second streamed line matches live message"
assert_eq "pgn 0.1.0" "$("$PGN" --version)" "--version prints version"
assert_eq "pgn 0.1.0" "$("$PGN" -V)" "-V prints version"

echo "ALL INTEGRATION TESTS PASSED!"
