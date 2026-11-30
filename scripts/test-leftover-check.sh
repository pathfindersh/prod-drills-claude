#!/usr/bin/env bash
# Stub test for bootstrap.sh leftover_check / delete_orphan_volumes. No AWS access: `aws` is replaced.
# Usage: scripts/test-leftover-check.sh
ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
source "$ROOT_DIR/bootstrap.sh" >/dev/null 2>&1 || true
set +e
REGION=us-east-1; CLUSTER_NAME=demo-eks
LOG="$(mktemp)"; trap 'rm -f "$LOG"' EXIT
FAIL_ON=""; FOUND=0; ONLY=""; rc=0

aws() {
  local key
  case "$*" in
    "eks list-clusters"*) key=clusters ;;
    "ec2 describe-instances"*) key=instances ;;
    "ec2 describe-volumes"*) key=volumes ;;
    "elbv2 describe-load-balancers"*) key=elbv2 ;;
    "elb describe-load-balancers"*) key=elb ;;
    "elbv2 describe-target-groups"*) key=tg ;;
    "logs describe-log-groups"*) key=loggroup ;;
    "ec2 describe-security-groups"*tag-key*) key=sg-tag ;;
    "ec2 describe-security-groups"*group-name*) key=sg-name ;;
    "ec2 delete-"*) echo "DELETE $*" >> "$LOG"; return 0 ;;
    *) echo "unexpected call: $*" >&2; return 99 ;;
  esac
  if [ "$FAIL_ON" = "$key" ] || [ "$FAIL_ON" = all ]; then
    echo "An error occurred (AccessDenied) when calling $key" >&2; return 254
  fi
  if [ "$FOUND" = 1 ] || [ "$ONLY" = "$key" ]; then
    case "$key" in
      sg-tag|sg-name) printf 'sg-aaa\tk8s-elb-aaa\n' ;;
      elb) echo classic-lb-1 ;;
      tg) echo k8s-tg-1 ;;
      loggroup) echo /aws/eks/demo-eks/cluster ;;
    esac
  fi
}

run() { "$@" 2>&1 | sed 's/\x1b\[[0-9;]*m//g'; }
expect() { # <name> <output> <must contain> [must NOT contain]
  if ! grep -qF -- "$3" <<<"$2"; then echo "FAIL $1: missing '$3'"; echo "$2"; rc=1
  elif [ -n "${4:-}" ] && grep -qF -- "$4" <<<"$2"; then echo "FAIL $1: must not contain '$4'"; echo "$2"; rc=1
  else echo "ok   $1"; fi
}

out="$(run leftover_check)"
expect "all checks run, nothing found -> clean" "$out" "leftover check clean" "WARN"

for k in clusters instances volumes elbv2 elb tg loggroup sg-tag sg-name all; do
  FAIL_ON=$k; out="$(run leftover_check)"
  expect "failed call ($k) -> warned" "$out" "WARN: could not check " "leftover check clean"
  expect "failed call ($k) -> error text shown, not clean" "$out" "AccessDenied" "leftover check clean"
done
FAIL_ON=""

FOUND=1; out="$(run leftover_check)"
expect "security group reported, not clean" "$out" "sg-aaa" "leftover check clean"
expect "classic ELB reported" "$out" "classic load balancers: classic-lb-1"
[ "$(grep -c '^sg-aaa' <<<"$out")" = 1 ] && echo "ok   same group from both queries listed once" || { echo "FAIL duplicate groups"; rc=1; }
FOUND=0

# return codes
leftover_check >/dev/null 2>&1; [ $? = 0 ] && echo "ok   returns 0 when clean" || { echo "FAIL rc clean"; rc=1; }
# target groups and the log group, each as the ONLY leftover
for k in tg:k8s-tg-1 loggroup:/aws/eks/demo-eks/cluster; do
  ONLY=${k%%:*}; out="$(run leftover_check)"; leftover_check >/dev/null 2>&1; code=$?
  expect "only ${ONLY} left -> named, not clean" "$out" "${k#*:}" "leftover check clean"
  [ "$code" = 1 ] && echo "ok   only ${ONLY} left -> returns 1" || { echo "FAIL rc only $ONLY"; rc=1; }
  FAIL_ON=$ONLY; ONLY=""; leftover_check >/dev/null 2>&1; [ $? = 1 ] && echo "ok   ${FAIL_ON} call fails -> returns 1" || { echo "FAIL rc failed $FAIL_ON"; rc=1; }; FAIL_ON=""
done

FOUND=1; leftover_check >/dev/null 2>&1; [ $? = 1 ] && echo "ok   returns 1 on findings" || { echo "FAIL rc findings"; rc=1; }; FOUND=0
FAIL_ON=elbv2; leftover_check >/dev/null 2>&1; [ $? = 1 ] && echo "ok   returns 1 when a check fails" || { echo "FAIL rc failed call"; rc=1; }; FAIL_ON=""

FAIL_ON=volumes; out="$(run delete_orphan_volumes)"
expect "volume cleanup: failed describe is reported" "$out" "could not check orphaned volumes"
[ ! -s "$LOG" ] && echo "ok   nothing was ever deleted" || { echo "FAIL delete calls:"; cat "$LOG"; rc=1; }
exit $rc
