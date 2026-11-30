#!/usr/bin/env bash
# Pod specs as the playground checker could have seen them: `kubectl get pods -A -o yaml` every 2 min
# for 20 min, to match against the audit log (scripts/checker-audit.sh). Read only. `up` starts it in
# the background after the Argo install; `down` stops it.
# Files: ~/checker-snapshots/<account>/<UTC time>Z.yaml, readable by the owner only, outside the repo.
# Settings: SNAPSHOT_DIR, SNAPSHOT_INTERVAL (seconds, 120), SNAPSHOT_COUNT (11 = minute 0..20).
# Usage: scripts/snapshot-pods.sh <kube-context ending in /demo-eks> <account-id>
set -u
umask 077
ctx="${1:-}"; account="${2:-}"
[[ "$ctx" == */demo-eks && "$account" =~ ^[0-9]{12}$ ]] || { echo "STOP: need a context ending in /demo-eks and an account id" >&2; exit 2; }
dir="${SNAPSHOT_DIR:-$HOME/checker-snapshots}/$account"
mkdir -p "$dir" || exit 1
interval="${SNAPSHOT_INTERVAL:-120}"; count="${SNAPSHOT_COUNT:-11}"
fails=0
for i in $(seq 1 "$count"); do
  now="$(date -u +%Y%m%dT%H%M%SZ)"
  out="$dir/$now.yaml"; [ ! -e "$out" ] || out="$dir/$now-$i.yaml"
  # to a temporary name first: a failed or cut-off call must never look like a snapshot
  if kubectl --context "$ctx" get pods -A -o yaml --request-timeout=30s > "$out.tmp"; then
    mv "$out.tmp" "$out"; fails=0; echo "$now snapshot $i/$count -> $out"
  else
    rm -f "$out.tmp"; fails=$((fails+1)); echo "$now snapshot $i/$count FAILED ($fails in a row)"
    [ "$fails" -lt 3 ] || { echo "$now giving up after 3 failures (cluster gone?)"; exit 1; }
  fi
  [ "$i" -eq "$count" ] || sleep "$interval"
done
