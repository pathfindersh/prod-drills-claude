# Phase 3 - Application deployment

## 1. Goal
Run the Online Boutique shop in `dev`, `test` and `prod` from our own repo and our own registry, deployed by Argo CD through one shared Helm chart, reachable through two entrances: a public one for the shop and an admin one for Argo CD and Grafana that only listed addresses can reach.

## 2. Architecture
```
mirror-images (GitHub Actions) --same digest--> ghcr.io/pathfindersh/<svc>@sha256:...  (public)
git repo --> root app --> platform apps + ApplicationSet online-boutique (service x env)
                                  chart: charts/microservice, values: apps/online-boutique/<svc>/

 internet --> public NLB --> Envoy (Gateway "public")  /      -> shop-prod  (9 pods)
                                                       /dev/  -> shop-dev   (8 pods)
                                                       /test/ -> shop-test  (empty -> 503; 6 or 8 pods when up)
 allow-listed IP --> admin NLB --> Envoy (Gateway "admin")  /argocd/  -> argocd
                                                            /grafana/ -> monitoring

 NetworkPolicy enforced by the VPC CNI (ingress policies per service)
 3 x t3.medium, 17 pods/node: 43 pods steady, 49 with the browse test
 kodekloud: gp2 disks, 20GiB root, default StorageClass gp2-csi, EKS audit log -> CloudWatch
```

## 3. What was built
| file/resource | purpose |
|---|---|
| `src/<service>/`, `src/protos`, `src/UPSTREAM.md` | One-time copy of 11 services (Apache-2.0), upstream commit `c7cb6d5` |
| `.github/workflows/mirror-images.yml` (on `main`, PR #7) | Mirrors images to GHCR and checks digests match |
| `ghcr.io/pathfindersh/<name>` (13 packages) | Our images; outlive the playground |
| `charts/microservice/` | Shared chart: Deployment or StatefulSet, Service, ConfigMap, SA, NetworkPolicy, HPA/PDB, schema |
| `apps/online-boutique/<svc>/values*.yaml` | Per-service config, image digest, per-environment overrides |
| `platform/apps/` (`values-kodekloud.yaml`, `values-personal.yaml`) | App of Apps, ApplicationSet, which services run in which environment |
| `platform/gateway/` | Two Gateways, routes, admin source allow-list (no CIDR = no admin entrance) |
| `platform/storage/` | StorageClasses; the default is a per-environment value |
| `infra/terraform/` | Node disk type/size, prefix delegation switch, `cluster_log_types`, `templates/user_data.tpl` |
| `bootstrap.sh` | Admin IP detection, safer `down` (exit 3 when leftovers), session timer, CPU credits in `status`, pod snapshots |
| `scripts/cni-prefix-delegation.sh`, `enable_network_policy` | CNI settings applied before nodes join, including NetworkPolicy enforcement |
| `scripts/netpol-proof.sh` | Live three-state enforcement proof |
| `scripts/test-env.sh` | Ephemeral test environment |
| `scripts/checker-audit.sh`, `scripts/snapshot-pods.sh` | Evidence about the playground checker |
| `scripts/validate-*.sh`, `scripts/check-*.sh`, `scripts/test-*.sh` | Offline checks and stub tests |

## 4. Working commands
Run in order. Each was run and gave the shown result; "Lab 3" is 2026-11-30. Commands from earlier labs are in the [lab log](03-lab-log.md).
```bash
# Once, from earlier in the phase (images)
# Mirror images (needs PR #7 on main)
gh workflow run mirror-images.yml --ref main
gh run watch $(gh run list --workflow mirror-images.yml -L1 --json databaseId -q '.[0].databaseId')
#   -> run succeeded (4m18s, run 45426379819), digest table in the run summary

# Verify a mirrored digest equals upstream (anonymous, no login)
skopeo inspect --raw docker://ghcr.io/pathfindersh/frontend:v0.10.7 | sha256sum
skopeo inspect --raw docker://us-central1-docker.pkg.dev/online-boutique-ci/microservices-demo/frontend:v0.10.7 | sha256sum
#   -> identical hashes (frontend: e1cbd4561d3c9d27...)

# Bring the lab up (Lab 3; LAB_SESSION_MINUTES = minutes left in the playground session)
LAB_SESSION_MINUTES=$(( ($(date -d '16:38' +%s) - $(date +%s)) / 60 )) \
GITOPS_REVISION=feat/phase-3-application ./bootstrap.sh up --env kodekloud
#   -> 25 apps Synced+Healthy, both Gateways PROGRAMMED

# Audit logging is really on
aws eks describe-cluster --region us-east-1 --name demo-eks --query 'cluster.logging.clusterLogging[?enabled].types' --output text   # audit
aws logs describe-log-streams --region us-east-1 --log-group-name /aws/eks/demo-eks/cluster \
  --log-stream-name-prefix kube-apiserver-audit- --query 'logStreams[].logStreamName' --output text      # 2 stream names
scripts/checker-audit.sh      # -> 16 checker events written to ~/checker-audit.tsv
./bootstrap.sh status         # -> nodes Ready, credit mode/balance/CPU per node, Argo apps

# Public entrance
PUB=$(kubectl get gateway public -n envoy-gateway-system -o jsonpath='{.status.addresses[0].value}')
for p in / /dev /dev/ /test /test/ /argocd/ /grafana/; do
  printf '%-10s ' "$p"; curl -s -o /dev/null -w '%{http_code} %{redirect_url}\n' --max-time 10 "http://$PUB$p"
done
#   -> 200 | 302 .../dev/ | 200 | 302 .../test/ | 503 | 404 | 404

# Admin entrance, from the allow-listed address
ADM=$(kubectl get gateway admin -n envoy-gateway-system -o jsonpath='{.status.addresses[0].value}')
curl -s -o /dev/null -w '%{http_code}\n' --max-time 10 "http://$ADM/argocd/"     # 200
curl -s -o /dev/null -w '%{http_code} %{redirect_url}\n' --max-time 10 "http://$ADM/grafana/"   # 302 .../grafana/login (which answers 200)
# Same two URLs from AWS CloudShell (an outside address; paste the two hostnames there)
curl -s -o /dev/null -w '%{http_code}\n' --max-time 10 "http://$PUB/"            # 200  (positive control)
curl -s -o /dev/null -w '%{http_code}\n' --max-time 10 "http://$ADM/argocd/"     # 000  (timeout: blocked)

# Ephemeral test environment
scripts/test-env.sh up        # -> free pod slots checked, test (browse) requested
scripts/test-env.sh status    # -> 6 apps Synced+Healthy, 6 pods Running, PVC Bound on gp2-csi
kubectl get pods -A --field-selector=status.phase!=Succeeded,status.phase!=Failed --no-headers | wc -l   # 49

# Image ownership (run while test is up)
kubectl get pods -A -o json \
| jq -r '.items[] | select(.metadata.namespace|startswith("shop-")) | .metadata.namespace as $ns | .metadata.name as $p
         | ((.spec.initContainers // []) + .spec.containers)[] | "\($ns) \($p) \(.image)"' \
| awk '{n[$1]++; if ($3 !~ /^ghcr\.io\/pathfindersh\/[^@]+@sha256:[0-9a-f]+$/) {print "NOT OURS: " $0; bad++}}
       END {for (k in n) {print k, n[k], "containers"; t+=n[k]}; print "total", t+0, "not-ours", bad+0}'
#   -> shop-dev 8, shop-prod 9, shop-test 6, total 23 not-ours 0

scripts/test-env.sh down      # -> test removed; /test answers 503 again   (43 pods)
aws ec2 describe-volumes --region us-east-1 --filters Name=tag:kubernetes.io/created-for/pvc/namespace,Values=shop-test \
  --query 'Volumes[].[VolumeId,State]' --output text                                # prints nothing
```
In the browser, an order placed through the public entrance succeeded on `/` and on `/dev/`.

NetworkPolicy enforcement, switched on by hand in Lab 3 (`probe`: a temporary pod from the redis image with no app label):
```bash
kubectl -n shop-dev exec probe -- sh -c 'getent hosts redis-cart; timeout 5 redis-cli -h redis-cart ping; echo "exit=$?"'   # before: PONG, exit=0
kubectl -n kube-system patch configmap amazon-vpc-cni --type=merge -p '{"data":{"enable-network-policy-controller":"true"}}'
kubectl get policyendpoints -A                                                  # 21 objects after ~1 min
kubectl -n kube-system patch ds aws-node --type=json -p '[{"op":"test","path":"/spec/template/spec/containers/1/args/1","value":"--enable-network-policy=false"},{"op":"replace","path":"/spec/template/spec/containers/1/args/1","value":"--enable-network-policy=true"}]'
kubectl -n kube-system rollout status ds/aws-node --timeout=180s
kubectl -n shop-dev exec probe -- sh -c 'getent hosts redis-cart; timeout 5 redis-cli -h redis-cart ping; echo "exit=$?"'   # after: exit=143 (blocked)
kubectl -n shop-dev label pod probe app.kubernetes.io/name=cartservice          # same command now: PONG, exit=0
kubectl -n shop-dev label pod probe app.kubernetes.io/name-                     # same command now: exit=143
# then restart the client Deployments one at a time (kubectl -n <ns> rollout restart deployment/<name>)

# The same three-state proof as one script (run after the manual steps above)
scripts/netpol-proof.sh       # -> ok A (blocked), ok B (reaches redis), ok C (blocked), exit 0
```

Teardown, end of Lab 3:
```bash
./bootstrap.sh down --env kodekloud; echo "exit=$?"
#   -> Gateways deleted (12s), load balancer wait 5s, 2 PVCs deleted, 23/23 destroyed, no orphan volumes,
#      leftover check names ONLY the log group /aws/eks/demo-eks/cluster (kept on purpose); 5m51s, exit=3
```
Not verified: the node security group rules, the 8-pod order variant, enforcement set at node creation by the code (`up` on a fresh cluster).

## 5. Problems hit and fixes
| error message | root cause | command that failed | command that worked | lesson |
|---|---|---|---|---|
| `timed out waiting for the condition on persistentvolumeclaims/data-redis-cart-0` during `./bootstrap.sh down` | `redis-cart-0` still mounted the PVC; the `kubernetes.io/pvc-protection` finalizer blocks deletion while a pod uses it | `kubectl delete pvc --all -A --wait=true` | `kubectl -n shop-dev scale statefulset,deployment --all --replicas=0`, then re-run `./bootstrap.sh down`. `down` now does the scale-down itself (Argo is stopped first so selfHeal cannot undo it) | Stateful workloads must be stopped before their volumes can be deleted; teardown order matters |
| `./bootstrap.sh down` fails on the `aws-auth` refresh after the cluster was deleted externally (Terraform kubernetes provider falls back to `localhost:80`) | The cluster is gone, so the kubernetes provider has no endpoint to read `kubernetes_config_map_v1.aws_auth` from; destroy cannot refresh it | `./bootstrap.sh down --env kodekloud` | `terraform -chdir=infra/terraform state rm kubernetes_config_map_v1.aws_auth`, then `./bootstrap.sh down --env kodekloud` (destroyed 21 resources) | Kubernetes-API-backed Terraform resources die with the cluster; if the cluster is already gone, drop them from state instead of refreshing them |
| Leftover check found an orphaned EBS volume (`data-redis-cart-0`) after `down` on an externally deleted cluster | The EBS CSI driver creates the volume outside Terraform and only the in-cluster controller (gone) would delete it; our PVC cleanup step was skipped because there was no cluster | (none; `down` completed, leftover check reported it) | Owner confirmed the volume's tags were ours, then deleted it manually; leftover check clean afterwards | `down` must handle a missing cluster by deleting leftover volumes tagged for this cluster, never untagged ones |
| Nodes launched but never joined the cluster (instances running, no nodes in `kubectl get nodes`) after `up` with the toggle commit | The rendered `user_data` was indented 4 spaces on EVERY line (`    MIME-Version: 1.0`): a heredoc with `%{ if }` directives had its `<<-` indentation stripping computed wrongly, so the MIME multipart was unparseable and nodeadm never received its NodeConfig. My isolated render test compared content and printed the indentation without my noticing; it did not pin exact bytes | `terraform apply` with the `<<-EOT` + `%{~ if ~}` heredoc in `nodes.tf` | `user_data` now comes from `templates/user_data.tpl` (column 0) via `templatefile()`; `scripts/test-user-data.sh` asserts line 1 is exactly `MIME-Version: 1.0` and byte-identity with golden files from the known-good git versions (on = `b00f01a`, off = `29ef43d`) for both toggle values; verified to FAIL on an indented template | A test must pin the exact bytes of anything a boot-time parser consumes; never put template directives inside an indented heredoc; run `scripts/test-user-data.sh` after any change to node user_data. VERIFIED in the lab: new launch template applied, 3 broken instances terminated, replacements joined with 17 pods each |
| `up` skipped the Argo install after a failed first install, then `root.yaml` failed (no `Application` kind) | `helm status argocd` succeeds for a release in `STATUS: failed`, so `up` thought Argo was installed; nothing usable had been installed (no CRDs) | `./bootstrap.sh up --env kodekloud` (second run) | `helm uninstall argocd -n argocd` then `./bootstrap.sh up --env kodekloud` (fresh OCI install, 18 apps Synced/Healthy, 6m1s). Code now does this itself: skip only if `deployed`, otherwise warn + uninstall + reinstall (stub-tested) | A release's existence is not its health; check `.info.status` |
| Order page says "We've sent you a confirmation email" in `dev`, which has no `emailservice` | The page text is fixed; checkout treats the email as best-effort: on error it only logs a warning (`name resolver error: produced zero addresses`) and returns success | Placing an order on `/dev/` | Not fixed (finding, see the lab log) | A successful response can hide a failed side effect; a warning nobody watches is silence |
| "reset by peer", "EOF", "failed to get product" right after enabling NetworkPolicy enforcement, with correct policies | Connections opened before enforcement started (gRPC keeps them for a long time) | Enabling enforcement under running pods | `kubectl -n <ns> rollout restart deployment/<client>`, one at a time. Code now enables it before nodes join | Reset/EOF = stale connection; timeout = policy block |
| Admin deny test from a phone on mobile data proved nothing | The public shop failed from the phone too; likely the browser upgraded to HTTPS and the load balancers only speak HTTP | Opening the URLs in the phone browser | From AWS CloudShell: `curl` public `/` (200, control) then admin `/argocd/` (`000`) | A negative test needs a positive control from the same vantage point |
| Both entrance load balancers disappeared minutes after `up` (Services and Gateways still showed the old hostnames, Argo still `Synced Healthy`, 0 load balancers in AWS) | CloudTrail: the playground checker `ConfigRuleCheckerSession540890` deleted both **Classic** ELBs (the in-tree default) at 16:34:58-59. The cluster stayed ACTIVE | `up` with Envoy Gateway's default LoadBalancer Services | In-tree **NLB** (survived ~44 min, see session 6 results) via `service.beta.kubernetes.io/aws-load-balancer-type: nlb` (`serviceAnnotations` in `platform/gateway/values.yaml`), then delete the two Services so they are recreated (the controller does not notice a load balancer deleted behind its back). Result: see the decision section | Kubernetes status is not proof that a cloud resource exists: check the cloud API; playgrounds may delete resource types |
| Two security groups left behind after a "clean" `down`: `sg-02882ab47e90eea74` (`k8s-elb-a09d0777...`, admin) and `sg-02ca924bb95bdaf34` (`k8s-elb-a7129fa9...`, public), both tagged `kubernetes.io/cluster/demo-eks=owned` | They belonged to the Classic ELBs the checker deleted directly in AWS. Likely (not proven): the in-tree controller only removes an ELB's security group when it deletes that ELB itself. `leftover_check` never looks at security groups (and checks only `elbv2`, not Classic ELBs) | `./bootstrap.sh down --env kodekloud` -> reported clean | Fixed in code (ran on real AWS since: `down` reported leftover NLBs and the EKS cluster security group and exited 3): `leftover_check` also reports security groups tagged for the cluster or named `k8s-elb-*` and Classic ELBs (report only, no auto-delete), and any failed describe call is reported as `could not check <thing>` and is never shown as clean; `down` exits 3 when the check is not clean; the load balancer wait treats a failed call as "still there" and stops with the AWS error (before, a failed `elbv2` call plus an empty Classic list read as "gone") (`scripts/test-leftover-check.sh`, `scripts/test-down.sh`). Manual check: `aws ec2 describe-security-groups --region us-east-1 --filters Name=group-name,Values=k8s-*` | A "clean" teardown is only as good as the list of resource types it checks; in a long-lived account these accumulate |
| Cluster deleted by the playground ~14 min after `CreateCluster` with prefix delegation OFF and no load balancer in the account | **Unknown.** CloudTrail: `ConfigRuleCheckerSession879972` added a cluster-admin access entry, then called `DeleteCluster` ~2.5 min later. The gp2-only disk rule was suspected, then ruled out | `up --env kodekloud` | `./bootstrap.sh down --env kodekloud` cleaned up (exit 3, one EKS security group left). gp2 + 20GiB root was deleted too (disk rule ruled out). Audit logging added; the next cluster was inspected and spared (see the lab log) | A plausible hypothesis is not a cause: check that the suspected resource even existed |
| Cluster deleted by the playground ~15 min after fresh `up` (kubectl: `no such host`; `aws eks describe-cluster` -> `DELETING`) | CloudTrail shows the playground checker `ConfigRuleCheckerSession840813` calling `DeleteCluster` at 01:05:48 after inspecting instances. **Root cause not proven, but the A/B test (same lab, prefix delegation OFF, alive 70+ min) strongly points at prefix delegation** | `./bootstrap.sh up --env kodekloud` (prefix delegation on) then `kubectl get nodes` | none; lab ended. Next: toggle prefix delegation off for kodekloud and A/B test (lab log) | Playground rules can delete resources that look non-standard; keep risky features behind a per-env toggle and test one change at a time |
| `Cannot evict pod ... would violate the pod's disruption budget` (coredns) while draining node 2 | coredns PodDisruptionBudget: only 1 of 2 replicas may be down | `kubectl drain <node> ...` (first attempt) | same command, retried/left running; it succeeded once the first coredns pod was Ready on another node. No `--disable-eviction`. | The PDB is doing its job; wait for it, do not force |
| (no error) `kubeconform` hung, no output | schema download from GitHub stalled | `helm template ... \| kubeconform -strict -` | `kubeconform -cache <dir>` with `timeout`+retry (built into `scripts/validate-charts.sh`) | CI tools that fetch schemas need a cache and a timeout |
| `workflow_dispatch` unavailable on branch | GitHub only dispatches workflows present on the default branch | (anticipated, not run) `gh workflow run --ref <branch>` | workflow shipped in tiny PR #7 to main first | Workflows live on main even if everything else is on a feature branch |
| image `manifest unknown` / 403 for guessed path | upstream v0.10.7 images are published under `online-boutique-ci`, not `google-samples` | `skopeo inspect docker://us-central1-docker.pkg.dev/google-samples/microservices-demo/frontend:v0.10.7` | same with `.../online-boutique-ci/microservices-demo/...` | Verify the registry path anonymously before building automation on it |
| `redis:alpine` is a moving tag | upstream manifest uses it | n/a | mirror `redis:7.4.9-alpine`, deploy by digest | Pin versions at mirror time, digest at deploy time |

## 6. How to verify
- `./bootstrap.sh status` -> 3 nodes Ready, all apps Synced+Healthy.
- Offline: `scripts/validate-platform.sh`, `scripts/validate-charts.sh dev test prod`, `for t in scripts/test-*.sh; do "$t" || echo "FAILED $t"; done`.
- Public entrance: the loop in section 4. Admin: 200 from the listed address **and** a timeout from CloudShell while CloudShell still gets 200 from the public one.
- Ownership: the command in section 4 ends with `not-ours 0` and a total above 0.
- NetworkPolicy: `scripts/netpol-proof.sh` ends with three `ok` lines: blocked, allowed when labelled, blocked.
- Argo runs `helm template`: `helm list -A` shows no shop releases.

## 7. Rollback / teardown
- Remove test: `scripts/test-env.sh down`. Remove an environment: empty its list under `onlineBoutique.environments` and push (Argo prunes).
- Remove the admin entrance: no CIDR (`detectedCidr` and `extraCidrs` empty) renders no admin Gateway.
- Stop following the branch: `./bootstrap.sh up --env kodekloud` without `GITOPS_REVISION` (back to `main`).
- End of session: `./bootstrap.sh down --env kodekloud`. On kodekloud expect **exit 3** naming the audit log group, which is kept on purpose; read anything else it names.
- GHCR packages and Git are the durable state.

## 8. Concepts
- **Helm vs Kustomize.** Helm = templating plus a values schema: one chart serves 12 services, `values.schema.json` rejects bad input, and the interface is explicit. Cost: Go-template YAML is harder to read. Kustomize = patch plain YAML: transparent and no templating language, but 12 near-identical services would mean 12 bases or heavy patching, and there is no schema. We chose Helm because "one chart, many services" is the whole point; Kustomize would suit a single app with small per-env tweaks. They can combine, we did not need to.
- **Why `helm list` shows nothing.** Argo CD does not run `helm install`. It runs `helm template`, then applies the YAML itself (like `kubectl apply` with diffing, pruning and health). There is no Helm release Secret in the cluster; Git is the source of truth and Argo is the only writer. Analogy: Helm is the recipe, Argo is the chef who cooks and then compares the dish to the recipe forever. Production value: no second state store to drift, and rollbacks are `git revert`.
- **Why images are pinned by digest.** A tag (`v0.10.7`, `alpine`) is a movable label; a digest (`sha256:...`) is the content hash. Pulling by digest guarantees the same bytes on every node, in every environment, today and in a year, and tamper/replace is detectable. Analogy: tag = a name on a parcel, digest = the parcel's fingerprint. The schema enforces it so nobody sneaks in `:latest`.
- **GITHUB_TOKEN vs PAT for GHCR.** The built-in `GITHUB_TOKEN` is created per run, scoped by the workflow's `permissions:` (`packages: write`), expires when the run ends, and nothing is stored. Fine-grained PATs cannot push to GHCR (classic PATs can, but they are long-lived and broad). So CI pushes, never a laptop; the credential cannot leak because it does not exist outside the run.
- **Redis as StatefulSet, not Deployment.** An EBS volume is ReadWriteOnce: attachable to one node. A Deployment's RollingUpdate starts the new pod before stopping the old one; if they land on different nodes the new pod hits a Multi-Attach error and the rollout hangs. A StatefulSet stops the old pod first and gives each replica its own PVC. Trade-off: brief downtime on update (acceptable for a cart cache; for real data use replication).
- **Prefix delegation (caveat: unproven interaction with the KodeKloud playground, see the [lab log](03-lab-log.md)).** Normally each pod gets its own secondary IP from an ENI slot; a t3.medium has 3 ENIs x 6 IPs, giving 17 pods. With prefix delegation each slot holds a /28 (16 IPs), so ~110 pods fit. Analogy: instead of handing out single parking tickets, the car park hands out whole rows. Ordering matters: the kubelet's `maxPods` (nodes.tf) and the CNI mode must agree; if a node advertises 110 without prefix mode, pods schedule and then fail for lack of IPs. Hence the CNI patch runs first (Terraform dependency), and nodes must be replaced for the new `maxPods` to apply.
- **Draining and PodDisruptionBudgets.** `kubectl drain` evicts pods through the eviction API, which respects PDBs: coredns allows only one replica to be down, so the second eviction is refused until the first replacement is Ready elsewhere. That pause is the safety net that kept DNS up during the node rollout. Never force past a PDB in production; wait, or fix capacity. Rolling nodes one at a time, with the cluster healthy between each, is the manual equivalent of a surge-free rolling update.
- **Pod slots.** On EKS with the VPC CNI each pod needs an ENI IP; t3.medium allows 17 pods. Capacity planning must count pods, not just CPU/memory.
- **NetworkPolicy** is default-deny ingress with an allow list per service. It is only enforced if the CNI enables it (`enable_network_policy`); until then the objects exist and block nothing. Enforcement identifies callers by their labels. Switching it on under running pods breaks open connections until clients restart.
- **Gateway API and two entrances.** A Gateway is a front door (here one load balancer each); an HTTPRoute says which path goes to which Service. Two doors let one be public and the other restricted by source address. The allow-list limits who connects; it does not encrypt.
- **Negative tests need a positive control.** "I cannot reach it" proves a lock only if the same machine can reach something it should.
- **Audit logs against CloudTrail.** CloudTrail records AWS API calls; Kubernetes API calls (who listed which pods) appear only in the EKS audit log, without response bodies here.
- **CPU credits.** A t3 earns credits while idle and spends them to burst. In `standard` mode with none left it is held to its baseline, like a prepaid phone with an empty balance.

## 9. Interview questions
1. *Why pin images by digest instead of tag?* Tags are mutable; a digest identifies exact content, so deployments are reproducible and tampering is detectable.
2. *Why doesn't `helm list` show Argo-deployed charts?* Argo renders with `helm template` and applies manifests itself; no Helm release object exists. Git plus Argo is the state.
3. *A Deployment with an RWO volume hangs on rollout. Why, and the fix?* Multi-Attach: the new pod is scheduled while the old one holds the EBS volume. Use a StatefulSet (or `strategy: Recreate`).
4. *You show that an address cannot reach the admin page. What else must you show?* That the same address can reach something it should (here the public shop); otherwise the failure could be the network or the client.
5. *Your cluster has CPU left but pods stay Pending on small instances. Why?* Per-node pod limit from ENI/IP capacity (17 on t3.medium); check `kubectl describe node` allocatable pods.

## 10. Break it
1. **Mutable/unavailable image:** change a digest to a nonexistent one (or make the GHCR package private). Pods go `ImagePullBackOff`; Argo shows Degraded. Diagnose with `kubectl describe pod`, fix by restoring the digest/visibility.
2. **Multi-Attach hang:** change redis-cart back to a Deployment with an RWO PVC and roll it. Rollout stalls with `Multi-Attach error for volume`.
3. **Pod-slot exhaustion:** enable test + prod without trimming. New pods sit `Pending` with `Too many pods`; CPU graphs look healthy, which is the trap.
