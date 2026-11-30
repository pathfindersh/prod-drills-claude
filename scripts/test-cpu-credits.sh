#!/usr/bin/env bash
# Stub test for bootstrap.sh cpu_credits: `aws` is replaced, no network.
ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
source "$ROOT_DIR/bootstrap.sh" >/dev/null 2>&1 || true
set +e
REGION=us-east-1; CLUSTER_NAME=demo-eks; rc=0
MODE=standard; BAL=4.8; FAIL_ON=""
aws() {
  local key
  case "$*" in
    "ec2 describe-instances"*) key=instances ;;
    "ec2 describe-instance-credit-specifications"*) key=mode ;;
    *CPUCreditBalance*) key=balance ;;
    *CPUUtilization*) key=cpu ;;
    *) echo "unexpected call: $*" >&2; return 99 ;;
  esac
  [ "$FAIL_ON" = "$key" ] && { echo "An error occurred (AccessDenied) when calling $key" >&2; return 254; }
  case "$key" in instances) echo i-aaa ;; mode) echo "$MODE" ;; balance) echo "$BAL" ;; cpu) echo 19.53 ;; esac
}
t() { # name must-contain [must-not]
  local out; out="$(cpu_credits 2>&1 | sed 's/\x1b\[[0-9;]*m//g')"
  if grep -qF -- "$2" <<<"$out" && { [ -z "${3:-}" ] || ! grep -qF -- "$3" <<<"$out"; }; then echo "ok   $1"
  else echo "FAIL $1"; echo "$out"; rc=1; fi
}
t "healthy standard node: shown, no warning" "mode=standard  credit-balance=4.8  cpu=19.5%" "WARN"
BAL=0.0;  t "standard with no credits -> throttle warning" "is throttled"
MODE=unlimited; t "unlimited with no credits -> no throttle warning" "mode=unlimited" "throttled"; MODE=standard
BAL=None; t "no data point -> could not check, shown as ?" "no data point yet"; t "no data is not called throttled" "credit-balance=?" "throttled"; BAL=4.8
for k in instances mode balance cpu; do FAIL_ON=$k; t "failed call ($k) -> could not check" "could not check"; done
exit $rc
