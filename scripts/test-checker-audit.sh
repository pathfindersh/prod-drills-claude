#!/usr/bin/env bash
# Stub test for checker-audit.sh: `aws` is replaced, no network.
set -euo pipefail
here="$(cd "$(dirname "$0")" && pwd)"
work="$(mktemp -d)"; trap 'rm -rf "$work"' EXIT
mkdir "$work/bin"
cat > "$work/bin/aws" <<'STUB'
#!/usr/bin/env bash
ev() { jq -cn --arg u "$1" '{requestReceivedTimestamp:"2026-01-01T00:00:00Z",verb:"list",requestURI:"/api/v1/pods?limit=1",responseStatus:{code:200},user:{username:$u},sourceIPs:["192.0.2.1"]}'; }
[ "$MODE" = fail ] && { echo "An error occurred (AccessDenied)" >&2; exit 254; }
case "$*" in
  *--filter-pattern*) if [ "$MODE" = checker ]; then ev ":ConfigRuleCheckerSession1" | jq -Rs '[.]'; else echo '[]'; fi ;;
  *) if [ "$MODE" = empty ]; then echo '[]'; else ev "system:apiserver" | jq -Rs '[., .]'; fi ;;
esac
STUB
chmod +x "$work/bin/aws"
rc=0
t() { # mode status must-contain
  local got=0; rm -f "$work/out.tsv"
  PATH="$work/bin:$PATH" MODE="$1" AWS_REGION=us-east-1 CHECKER_AUDIT_OUT="$work/out.tsv" "$here/checker-audit.sh" > "$work/log" 2>&1 || got=$?
  if [ "$got" = "$2" ] && grep -qF -- "$3" "$work/log"; then echo "ok   $1 -> exit $got"
  else echo "FAIL $1: exit $got, want $2 with '$3'"; cat "$work/log"; rc=1; fi
}
t checker 0 "1 checker events written"
grep -q 'ConfigRuleCheckerSession1' "$work/out.tsv" && ! grep -q '192.0.2.1' "$work/out.tsv" && echo "ok   tsv has the user, no source IP" || { echo "FAIL tsv content"; rc=1; }
t others 3 "2 system:apiserver"
[ ! -e "$work/out.tsv" ] && echo "ok   no tsv without checker events" || { echo "FAIL tsv written"; rc=1; }
t empty 1 "no events at all"
t fail 1 "could not read"
exit $rc
