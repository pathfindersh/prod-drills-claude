#!/usr/bin/env bash
# Stub test for snapshot-pods.sh and the start/stop in bootstrap.sh: kubectl is replaced, no cluster.
set -u
here="$(cd "$(dirname "$0")" && pwd)"
work="$(mktemp -d)"; trap 'rm -rf "$work"' EXIT
mkdir "$work/bin"
cat > "$work/bin/kubectl" <<'STUB'
#!/bin/sh
case "$*" in
  "config current-context") echo arn:aws:eks:us-east-1:123456789012:cluster/demo-eks ;;
  *) echo "kind: List"; [ "${MODE:-ok}" = ok ] || exit 1 ;;
esac
STUB
chmod +x "$work/bin/kubectl"; export PATH="$work/bin:$PATH"
ctx=arn:aws:eks:us-east-1:123456789012:cluster/demo-eks; acct=123456789012; rc=0
ok() { echo "ok   $1"; }; bad() { echo "FAIL $1"; rc=1; }
count() { find "$1" -name "$2" | wc -l; }

SNAPSHOT_DIR="$work/a" SNAPSHOT_INTERVAL=0 SNAPSHOT_COUNT=3 "$here/snapshot-pods.sh" $ctx $acct >/dev/null
[ $? = 0 ] && [ "$(count "$work/a" '*.yaml')" = 3 ] && ok "3 snapshots written, none overwritten" || bad "success run"
[ -z "$(find "$work/a" -type f -perm /077)" ] && ok "files readable by the owner only" || bad "permissions"
MODE=fail SNAPSHOT_DIR="$work/b" SNAPSHOT_INTERVAL=0 SNAPSHOT_COUNT=9 "$here/snapshot-pods.sh" $ctx $acct >"$work/b.log" 2>/dev/null
[ $? = 1 ] && [ "$(count "$work/b" '*')" -le 2 ] && [ "$(count "$work/b" '*.yaml*')" = 0 ] && [ "$(grep -c FAILED "$work/b.log")" = 3 ] \
  && ok "failed calls leave no file; stops after 3" || bad "failure run"
SNAPSHOT_DIR="$work/c" "$here/snapshot-pods.sh" arn:aws:eks:x:y:cluster/other $acct >/dev/null 2>&1
[ $? = 2 ] && [ ! -e "$work/c" ] && ok "another cluster's context is refused" || bad "context check"

boot() { # <env> <CHECKER_SNAPSHOTS> <commands>
  CHECKER_SNAPSHOTS="$2" E="$1" W="$work" bash -c '
    source "'"$here"'/../bootstrap.sh" >/dev/null 2>&1; set +e
    ENV_NAME="$E"; ACCOUNT=123456789012; RUN_DIR="$W/run-$E"; export SNAPSHOT_DIR="$W/s-$E" SNAPSHOT_INTERVAL=30
    '"$3" 2>&1
}
o="$(boot kodekloud "" 'start_snapshots; sleep 1; snapshot_running && echo RUNNING; p=$(cat $RUN_DIR/snapshot.pid); start_snapshots; stop_snapshots; sleep 1; kill -0 $p 2>/dev/null || echo STOPPED')"
grep -q RUNNING <<<"$o" && grep -q "already running" <<<"$o" && grep -q STOPPED <<<"$o" && ok "kodekloud: starts once, down stops it" || { bad "start/stop"; echo "$o"; }
o="$(boot personal "" 'start_snapshots; ls $RUN_DIR/snapshot.pid')"; grep -q "No such file" <<<"$o" && ok "personal: off by default" || bad "personal default"
o="$(boot kodekloud 0 'start_snapshots; ls $RUN_DIR/snapshot.pid')"; grep -q "No such file" <<<"$o" && ok "CHECKER_SNAPSHOTS=0 -> off" || bad "switch off"
o="$(boot kodekloud "" 'mkdir -p $RUN_DIR; echo $$ > $RUN_DIR/snapshot.pid; stop_snapshots; echo ALIVE')"; grep -q ALIVE <<<"$o" && ok "a reused pid that is not our script is not killed" || bad "pid reuse"
exit $rc
