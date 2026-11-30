#!/usr/bin/env bash
# VPC CNI settings that must be in place BEFORE nodes join: prefix delegation and NetworkPolicy enforcement.
# 1. Prefix delegation: set it to the requested state (each ENI slot hands out a /28 = 16 IPs,
# so t3.medium runs ~110 pods instead of 17). MUST be applied BEFORE nodes advertise maxPods=110
# (nodes.tf), otherwise the scheduler would place pods the CNI cannot give IPs to.
# ENABLE_PREFIX_DELEGATION=true|false is required; setting the value it already has is a no-op
# (no DaemonSet rollout), so running this with false on a default cluster changes nothing.
# 2. NetworkPolicy enforcement (ENABLE_NETWORK_POLICY=true|false): the amazon-vpc-cni ConfigMap switches the
# controller, the aws-eks-nodeagent flag switches enforcement on the nodes. Before any node exists, every pod
# starts already enforced. Turning it on with pods running breaks their open connections (resets/EOF) until
# the CLIENT workloads are restarted.
# Idempotent. Called by Terraform (terraform_data.cni_prefix, before the node ASG exists) and by
# `bootstrap.sh up` as a drift safety net. Uses its own temp kubeconfig, never your current context.
set -euo pipefail
: "${CLUSTER_NAME:?}" "${REGION:?}" "${ENABLE_PREFIX_DELEGATION:?must be true or false}" "${ENABLE_NETWORK_POLICY:?must be true or false}"
case "$ENABLE_NETWORK_POLICY" in true|false) ;; *) echo "ENABLE_NETWORK_POLICY must be true or false" >&2; exit 2 ;; esac
case "$ENABLE_PREFIX_DELEGATION" in true|false) ;; *) echo "ENABLE_PREFIX_DELEGATION must be true or false" >&2; exit 2 ;; esac
KUBECONFIG="$(mktemp)"; export KUBECONFIG
trap 'rm -f "$KUBECONFIG"' EXIT
aws eks update-kubeconfig --region "$REGION" --name "$CLUSTER_NAME" --kubeconfig "$KUBECONFIG" >/dev/null
for i in $(seq 1 60); do   # the aws-node DaemonSet appears a little after the cluster turns ACTIVE
  kubectl -n kube-system get ds aws-node >/dev/null 2>&1 && break
  sleep 5
done
kubectl -n kube-system get ds aws-node >/dev/null
if [ "$ENABLE_PREFIX_DELEGATION" = true ]; then
  kubectl -n kube-system set env ds/aws-node ENABLE_PREFIX_DELEGATION=true WARM_PREFIX_TARGET=1
else
  kubectl -n kube-system set env ds/aws-node ENABLE_PREFIX_DELEGATION=false
fi

# NetworkPolicy: find the node agent's flag by name (never by position) and change it only if it differs.
kubectl -n kube-system patch configmap amazon-vpc-cni --type=merge \
  -p "{\"data\":{\"enable-network-policy-controller\":\"$ENABLE_NETWORK_POLICY\"}}"
found="$(kubectl -n kube-system get ds aws-node -o json | jq -r '
  .spec.template.spec.containers | to_entries[] | select(.value.name=="aws-eks-nodeagent") | .key as $c
  | .value.args | to_entries[] | select(.value|startswith("--enable-network-policy=")) | "\($c) \(.key) \(.value)"')"
want="--enable-network-policy=$ENABLE_NETWORK_POLICY"
if [ -z "$found" ]; then
  [ "$ENABLE_NETWORK_POLICY" = false ] || { echo "STOP: no --enable-network-policy flag on aws-eks-nodeagent: cannot enforce" >&2; exit 1; }
else
  read -r c a current <<<"$found"
  if [ "$current" != "$want" ]; then
    path="/spec/template/spec/containers/$c/args/$a"
    kubectl -n kube-system patch ds aws-node --type=json \
      -p "[{\"op\":\"test\",\"path\":\"$path\",\"value\":\"$current\"},{\"op\":\"replace\",\"path\":\"$path\",\"value\":\"$want\"}]"
    if [ "$ENABLE_NETWORK_POLICY" = true ] && [ -n "$(kubectl get nodes -o name)" ]; then
      echo "WARN: enforcement switched on with nodes running: restart client Deployments (kubectl rollout restart), one at a time" >&2
    fi
  fi
fi
kubectl -n kube-system rollout status ds/aws-node --timeout=300s
