#!/usr/bin/env bash
# Stub test for netpol-proof.sh verdicts: kubectl is replaced, no cluster.
here="$(cd "$(dirname "$0")" && pwd)"
work="$(mktemp -d)"; trap 'rm -rf "$work"' EXIT
mkdir "$work/bin"
cat > "$work/bin/kubectl" <<'STUB'
#!/bin/sh
case "$*" in
  "config current-context") echo arn:aws:eks:us-east-1:123456789012:cluster/demo-eks ;;
  *"label pod netpol-probe app.kubernetes.io/name=cartservice") touch "$W/labelled" ;;
  *"label pod netpol-probe app.kubernetes.io/name-") rm -f "$W/labelled" ;;
  *exec*)
    case "$MODE" in
      broken) exit 1 ;;
      nodns) echo NODNS ;;
      open) echo PONG; echo RAN ;;
      closed) echo RAN ;;
      enforced) [ -e "$W/labelled" ] && echo PONG; echo RAN ;;
    esac ;;
  "apply -f -") cat >/dev/null ;;
esac
STUB
chmod +x "$work/bin/kubectl"; rc=0
t() { # mode expected-exit
  rm -f "$work/labelled"; PATH="$work/bin:$PATH" W="$work" MODE="$1" NETPOL_WAIT=0 "$here/netpol-proof.sh" >"$work/out" 2>&1; code=$?
  if [ "$code" = "$2" ] || { [ "$2" = nonzero ] && [ "$code" != 0 ]; }; then echo "ok   $1 -> exit $code"; else echo "FAIL $1: exit $code"; cat "$work/out"; rc=1; fi
}
t enforced 0
t open 1          # nothing enforced
t closed 1        # everything blocked: the positive control fails
t broken nonzero  # a failed exec must not read as "blocked"
t nodns nonzero
exit $rc
