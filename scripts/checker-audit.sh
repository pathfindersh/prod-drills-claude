#!/usr/bin/env bash
# What did the playground checker do through the Kubernetes API? Reads the EKS audit log from
# CloudWatch and writes the checker's calls to ~/checker-audit.tsv (outside the repo; override with
# CHECKER_AUDIT_OUT). Columns: time, verb, request URI, response code, username. Source IPs are left out.
# Run it in the same lab session: the logs go away with the account.
# Exit codes: 0 checker events written; 1 could not read the logs; 3 no checker events (the distinct
# usernames seen are printed instead).
set -euo pipefail
REGION="${AWS_REGION:-$(aws configure get region 2>/dev/null || true)}"
[ -n "$REGION" ] || { echo "STOP: no region: set AWS_REGION" >&2; exit 1; }
GROUP="/aws/eks/demo-eks/cluster"
OUT="${CHECKER_AUDIT_OUT:-$HOME/checker-audit.tsv}"
work="$(mktemp -d)"; trap 'rm -rf "$work"' EXIT

fetch() { # [extra args] -> JSON array of log messages in $work/msg.json
  aws logs filter-log-events --region "$REGION" --log-group-name "$GROUP" \
    --log-stream-name-prefix kube-apiserver-audit- "$@" --query 'events[].message' --output json > "$work/msg.json" \
    || { echo "STOP: could not read $GROUP (AWS error above)" >&2; exit 1; }
}

fetch --filter-pattern '{ $.user.username = "*ConfigRuleCheckerSession*" }'
jq -r '.[] | fromjson? | [.requestReceivedTimestamp, .verb, .requestURI, ((.responseStatus.code // "-")|tostring), .user.username] | @tsv' \
  "$work/msg.json" | sort -u > "$work/out.tsv"

if [ -s "$work/out.tsv" ]; then
  cp "$work/out.tsv" "$OUT"
  echo "$(wc -l < "$OUT") checker events written to $OUT"
  echo "--- by verb and path (query string removed)"
  awk -F'\t' '{ sub(/\?.*/, "", $3); print $2 " " $3 " " $4 }' "$OUT" | sort | uniq -c | sort -rn | head -n 40
  echo "--- last 25 events"
  tail -n 25 "$OUT" | cut -f1-4
  exit 0
fi

echo "No events matched the checker filter. Distinct usernames in the audit log (count, name):"
fetch
[ "$(jq length "$work/msg.json")" -gt 0 ] || { echo "STOP: the audit log has no events at all" >&2; exit 1; }
jq -r '.[] | fromjson? | .user.username // "-"' "$work/msg.json" | sort | uniq -c | sort -rn
exit 3
