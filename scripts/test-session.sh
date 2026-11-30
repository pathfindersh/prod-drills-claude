#!/usr/bin/env bash
# Stub test for the session length setting in bootstrap.sh. No AWS.
ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
rc=0
t() { # env LAB_SESSION_MINUTES expected
  local got
  got="$(LAB_SESSION_MINUTES="$2" E="$1" bash -c 'source "'"$ROOT_DIR"'/bootstrap.sh" >/dev/null 2>&1; ENV_NAME="$E"; session_config; echo "$SESSION_LIMIT_MIN/$WARN_AT_MIN"' 2>&1 | sed 's/\x1b\[[0-9;]*m//g')"
  [[ "$got" == $3 ]] && echo "ok   env=$1 LAB_SESSION_MINUTES='$2' -> $got" || { echo "FAIL env=$1 '$2': $got (want $3)"; rc=1; }
}
t kodekloud ""  "180/165"
t ""        ""  "180/165"
t personal  ""  "0/0"
t kodekloud 120 "120/105"
t personal  60  "60/45"
t kodekloud abc "STOP:*"
exit $rc
