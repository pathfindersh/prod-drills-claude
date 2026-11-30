#!/usr/bin/env bash
# Stub test for scripts/cni-prefix-delegation.sh (NetworkPolicy part): aws and kubectl are replaced.
here="$(cd "$(dirname "$0")" && pwd)"
work="$(mktemp -d)"; trap 'rm -rf "$work"' EXIT
mkdir "$work/bin"; printf '#!/bin/sh\nexit 0\n' > "$work/bin/aws"
cat > "$work/bin/kubectl" <<'STUB'
#!/bin/sh
echo "$*" >> "$LOG"
case "$*" in
  *"get ds aws-node -o json") printf '{"spec":{"template":{"spec":{"containers":[{"name":"aws-node"},{"name":"aws-eks-nodeagent","args":["--x=1"%s]}]}}}}' "$FLAG" ;;
  "get nodes -o name") printf '%s' "$NODES" ;;
esac
STUB
chmod +x "$work/bin/"*
rc=0
run() { # <want> <current flag json> <nodes>
  : > "$work/log"
  PATH="$work/bin:$PATH" LOG="$work/log" FLAG="$2" NODES="$3" CLUSTER_NAME=demo-eks REGION=us-east-1 \
    ENABLE_PREFIX_DELEGATION=false ENABLE_NETWORK_POLICY="$1" "$here/cni-prefix-delegation.sh" > "$work/out" 2>&1
  code=$?
}
ok() { echo "ok   $1"; }; bad() { echo "FAIL $1"; cat "$work/log" "$work/out"; rc=1; }
off=',"--enable-network-policy=false"'; on=',"--enable-network-policy=true"'
run true "$off" ""
[ $code = 0 ] && grep -q 'enable-network-policy-controller":"true"' "$work/log" && grep -q 'containers/1/args/1.*"value":"--enable-network-policy=true"' "$work/log" && ! grep -q WARN "$work/out" \
  && ok "enable before nodes: ConfigMap + flag patched by name, no restart warning" || bad "enable"
run true "$off" "node/a"; grep -q "WARN: enforcement switched on with nodes running" "$work/out" && ok "enable with nodes running -> restart warning" || bad "warn"
run true "$on" "node/a"; [ $code = 0 ] && ! grep -q 'patch ds' "$work/log" && ! grep -q WARN "$work/out" && ok "already on -> DaemonSet untouched" || bad "idempotent"
run false "$off" ""; [ $code = 0 ] && ! grep -q 'patch ds' "$work/log" && ok "off on a default cluster -> DaemonSet untouched" || bad "off"
run true "" ""; [ $code = 1 ] && grep -q "cannot enforce" "$work/out" && ok "flag missing -> stops, never silently unenforced" || bad "missing flag"
run maybe "$off" ""; [ $code = 2 ] && [ ! -s "$work/log" ] && ok "bad value refused before any call" || bad "bad value"
exit $rc
