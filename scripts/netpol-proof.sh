#!/usr/bin/env bash
# Live proof that NetworkPolicy is enforced, with a positive control from the same pod: a temporary pod in
# shop-dev must NOT reach redis-cart, must reach it once labelled as cartservice, and must not again without
# the label. Creates and deletes the pod "netpol-probe". Needs shop-dev. Exit 0 = enforced, 1 = not proven.
set -euo pipefail
ns=shop-dev; pod=netpol-probe; wait_s="${NETPOL_WAIT:-20}"
ctx="$(kubectl config current-context)"
[[ "$ctx" == */demo-eks ]] || { echo "STOP: context '$ctx' is not this lab's cluster" >&2; exit 1; }
img="$(kubectl -n $ns get pod redis-cart-0 -o jsonpath='{.spec.containers[0].image}')"
trap 'kubectl -n $ns delete pod $pod --ignore-not-found --wait=false >/dev/null' EXIT
kubectl apply -f - >/dev/null <<YAML
apiVersion: v1
kind: Pod
metadata: { name: $pod, namespace: $ns, labels: { purpose: netpol-probe } }
spec:
  restartPolicy: Never
  securityContext: { runAsNonRoot: true, runAsUser: 999, runAsGroup: 999, seccompProfile: { type: RuntimeDefault } }
  containers:
    - name: probe
      image: $img
      command: [sleep, "600"]
      resources: { requests: { cpu: 10m, memory: 16Mi }, limits: { cpu: 50m, memory: 32Mi } }
      securityContext: { allowPrivilegeEscalation: false, readOnlyRootFilesystem: true, capabilities: { drop: [ALL] } }
YAML
kubectl -n $ns wait --for=condition=Ready pod/$pod --timeout=90s >/dev/null
reach() { # yes | no; a name that does not resolve or a failed exec is an error, never "blocked"
  local out
  out="$(kubectl -n $ns exec $pod -- sh -c 'getent hosts redis-cart >/dev/null || { echo NODNS; exit 0; }; timeout 5 redis-cli -h redis-cart ping || true; echo RAN')"
  grep -q RAN <<<"$out" || { echo "STOP: probe command did not run (or no DNS): $out" >&2; return 1; }
  if grep -q PONG <<<"$out"; then echo yes; else echo no; fi
}
rc=0
check() { # <step> <expected> ; sleeps first so label changes reach the agents
  sleep "$wait_s"; local got; got="$(reach)"
  if [ "$got" = "$2" ]; then echo "ok   $1: reaches redis=$got"; else echo "FAIL $1: reaches redis=$got, want $2"; rc=1; fi
}
check "A unlabelled" no
kubectl -n $ns label pod $pod app.kubernetes.io/name=cartservice >/dev/null
check "B labelled cartservice (positive control)" yes
kubectl -n $ns label pod $pod app.kubernetes.io/name- >/dev/null
check "C label removed" no
exit $rc
