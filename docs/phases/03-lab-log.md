# Phase 3 lab log

Session-by-session notes, decisions, known limitations and follow-ups. The phase write-up is [03-application.md](03-application.md).

## RESUME HERE (read first)

**Where things stand (2026-11-30):** Lab 3 is finished and torn down. Steps 4a, 5, 6, 8, 9 (`down`) and the NetworkPolicy proof passed. Next: PR #8 squash-merged, then the list below.

**Next session:**
1. `up` **without** `GITOPS_REVISION` (Argo follows `main`); check NetworkPolicy is enforced from node creation; run `scripts/netpol-proof.sh`.
2. "Expected leftovers" per environment, so the kept log group alone does not make `down` exit 3.
3. Check whether the audit log records pod **create request bodies** (that would be a complete record of short-lived hook pods; the alternative is faster snapshots).
4. If the checker deletes the cluster again: move to the personal AWS account (budgets, S3 state, tags, auto-down) **before Phase 4**.

Also never run in a lab yet: the background pod snapshots.

**Production decision (recorded, NOT built):** the `personal` environment enables EKS audit logging with **30-day retention**. That needs the log group managed by Terraform (EKS-created groups never expire).

State: branch `feat/phase-3-application`, PR #8 DRAFT, not merged. Lab for kodekloud: **prefix delegation OFF (17 pods/node)**; on for personal.

### Lab 3: the checker inspected the cluster and spared it (2026-11-30, account 846072898885)

- `CreateCluster` 13:49:18 IST; `up` finished 14:12: 25 apps Synced+Healthy, both NLB Gateways `PROGRAMMED`. Audit logging confirmed ON (2 audit streams), so option A (just try it) was not refused. First real run of `cluster_log_types`.
- CloudTrail: `CreateAccessEntry` 13:59:38 and `AssociateAccessPolicy` 13:59:50 by session 307936, the same opening steps as in the session that deleted a cluster.
- `scripts/checker-audit.sh` on real logs: **16 events**, two checker sessions, all `list`, all HTTP 200:

| time (IST) | session | calls |
|---|---|---|
| 14:00:34 - 14:00:48 | `ConfigRuleCheckerSession307936` | namespaces (x4), pods in `argocd`, `default` |
| 14:03:05 - 14:03:06 | `ConfigRuleCheckerSession290065` | namespaces (x3), pods in `argocd`, `default`, `envoy-gateway-system`, `monitoring`, `shop-dev`, `shop-prod`, `shop-test` |

- It never listed pods in `kube-system` (nor `kube-public`, `kube-node-lease`). At 14:00 the other namespaces did not exist yet (the first of them appeared at 14:01:15).
- Then it left the cluster alone (final check below).
- **Final audit (before `down`): still 16 events, only 14:00 and 14:03 IST.** No Kubernetes API call by the checker after `test-env` (14:35), the NetworkPolicy change to `kube-system` (about 15:01) or the restarts. In CloudTrail the checker kept calling `ModifyInstanceAttribute` (84 calls from 14:04 to 16:04) and made no EKS call.
- **Conclusion:** the checker decides within about 4 minutes of the Argo install, then leaves the cluster's API alone. So whatever triggered Lab 2's deletions (4-5 minutes after the Argo install) must have existed during early sync.
  - Limits: one spared run observed from inside; that Lab 2 followed the same timing of inspection is inferred, not seen.
  - **Gap in the evidence plan:** the snapshot window covers that period, but snapshots every 2 minutes can miss short-lived pods, and the first one is taken only after the Argo install returns. Hook jobs do come and go here (`argocd-redis-secret-init`, deleted at 14:00:13 and again later; `envoy-gateway-gateway-helm-certgen`, deleted 14:05:30). Possible improvement (not built): start before the Argo install, every 20-30 s for the first 5 minutes.
- `scripts/netpol-proof.sh` **run live** (owner): A blocked, B (labelled) reaches redis, C blocked, exit 0.
- **`down` (owner, ~16:15): clean teardown, exit 3, 5m51s.** Gateways deleted in 12s (first capture of that step), load balancer wait 5s, 2 PVCs deleted, 23/23 destroyed, no orphan volumes. The leftover check named only the log group; no load balancers, target groups or security groups.
- **Reading (inference):** the checker judges pod specs outside the system namespaces. The audit log has no response bodies, so we cannot see what it read, and a spared run does not show what a deleted one differs in.
- Step 4a **PASSED** (owner, public entrance): `/` 200, `/dev` 302 -> `/dev/`, `/dev/` 200, `/test` 302 -> `/test/`, `/test/` 503, `/argocd/` 404, `/grafana/` 404. The admin UIs are not reachable through the public entrance.
- **Lab limitation: the checker switches the nodes' CPU credits to `standard`.** `ConfigRuleCheckerSession625119` ran `ModifyInstanceCreditSpecification` on all 3 nodes at 14:00:30 (CloudTrail; all three show `standard` now). t3 defaults to `unlimited` and starts with no credits, so a node is then held to its baseline (20% per vCPU for t3.medium) when its balance is 0. Measured: one node sat at ~19-20% CPU with `CPUCreditBalance` 0.0 for about 10 minutes after `up` started its work; the other two stayed below baseline. It likely explains the slower Argo sync (754s against 571s earlier), **not proven**. Not what deletes clusters (this one was spared).
- `./bootstrap.sh status` now shows each node's credit mode, balance and CPU%, and warns when a `standard` node's balance is below 1.
- Step 5 **PASSED, admin lock proven both ways:** from the allow-listed IP admin answered 200 (step 4b); from AWS CloudShell (an outside IP) public `/` -> 200 and admin `/argocd/` -> `000` timeout (dropped before reaching the proxy).
  - A first attempt from a phone on mobile data was **inconclusive**: the public shop failed too (likely the browser upgrading to HTTPS; the load balancers are HTTP only).
  - **Lesson: a negative test needs a positive control from the same vantage point.** "Admin unreachable" means nothing unless something that should work from there does. CloudShell is the reliable outsider.
  - Not separately checked: the node security group rules themselves.
- Step 6 **PASSED** (owner): `test-env.sh up` -> 6 test apps Synced+Healthy, 6 pods 1/1 with 0 restarts, redis PVC 1Gi `Bound` on `gp2-csi`, 49 pods; `/test/`, `/`, `/dev/` 200; add to cart worked in the browser, placing an order failed as expected (no checkout, payment or email in the browse variant). `test-env.sh down` -> ApplicationSet and 6 apps deleted, PVC deleted, `shop-test` empty, 43 pods, `/test/` 503, `/` and `/dev/` 200, no test EBS volume left.
- Step 8 **PASSED** (owner, while test was up): `shop-dev` 8 + `shop-prod` 9 + `shop-test` 6 = 23 containers, 0 not from `ghcr.io/pathfindersh` by digest.
- Steps 4b and orders (owner): admin `/grafana/` 302 -> `/grafana/login` 200; an order worked on `/` and on `/dev/`. The header still says "local" (banner deferred to the CI phase).
- **Finding: UI success hides a failed side effect.** The `dev` order page claims a confirmation email was sent, but `dev` has no `emailservice`. `checkoutservice` logged at 09:18:39Z, severity `warning`: `failed to send order confirmation ... rpc error: code = Unavailable desc = name resolver error: produced zero addresses`, and returned success (`src/checkoutservice/main.go`). The page text is unconditional (`src/frontend/templates/order.html`).
- **Second finding in the same lines:** both the failure and the success log message include the customer's email address, so personal data goes into logs. Fix when `src/` gets its own image builds.
- **NetworkPolicy enforcement PROVEN** (owner, manual lab patch, NOT in code). Snapshot and settings backups taken first.
  - Before: an unlabelled probe pod in `shop-dev` reached `redis-cart` (`PONG`): the policies existed but blocked nothing.
  - Enabled: `amazon-vpc-cni` ConfigMap `enable-network-policy-controller=true` (21 `PolicyEndpoint` objects: argocd 4, shop-dev 8, shop-prod 9), then the `aws-eks-nodeagent` flag `--enable-network-policy=true` (rolled 1 -> 2 -> 3, 0 restarts, every pod stayed ready).
  - After, same pod: unlabelled -> timed out (exit 143); labelled `app.kubernetes.io/name=cartservice` -> `PONG`; label removed -> timed out. The name resolved each time. The labelled probe did not appear in the `cartservice` endpoints.
  - Note: the label is all it took to get redis access (see follow-up (f)).
  - **After enabling, connections opened before enforcement failed once** per client -> server pair: `frontend` -> `productcatalogservice` "reset by peer", `frontend` -> `shippingservice` "EOF", `checkoutservice` -> `productcatalogservice` "failed to get product". The policies were correct; the causes were the old gRPC connections.
  - Fix: rolling restart of the Deployments one at a time (pod slots), `dev` then `prod`. The `prod` loop stopped after `frontend`; `paymentservice`, `productcatalogservice` and `shippingservice` were restarted by hand. Redis was not restarted. No Pending pods, Argo not-ok 0.
  - After the restarts, add to cart + place order worked first time on `/dev/` ($27.48) and `/` ($36.47). Probe deleted.
  - Rechecked at 15:51 with enforcement on: 25 apps Synced+Healthy, 43 pods all ready, admin `/argocd/` 200.
  - **Lessons:** (1) enable enforcement when nodes are created, or pair it with a rolling restart; (2) only the client workloads need restarting, they hold the connections (leaf services don't); (3) **reset/EOF = stale connection, timeout = policy block.**
- The admin IP had changed since the previous lab (ISP rotation); `up` detected the new one and the owner confirmed it against the browser. No address is recorded here.

### Lab 2 results: disk rule ruled out (2026-11-26, account 598483939550; reported by the owner)

| run | node and volume disks | checker deleted the cluster | after Argo install |
|---|---|---|---|
| 1 | gp3, 30GiB root | 02:02:57 IST | ~4-5 min, while apps were syncing |
| 2 | gp2, 20GiB root | 02:57:03 IST | ~4-5 min, while apps were syncing |

- **The disk rule is ruled out as the cause:** the cluster that followed it was deleted too. The gp2 config stays (it matches the documented rules), but it fixes nothing here.
- An earlier account the same day (afternoon) survived 2h. Why accounts differ is unknown.
- **`down` exit 3 on real AWS again:** it reported 2 leftover NLBs and the EKS cluster security group. **Gap:** target groups are not checked.
- Cause still unknown. Both deletions came while Argo was creating objects, so the next step is to see the checker's Kubernetes API calls.

**Pod snapshots (code, stub-tested, not yet run in a lab):** `up` starts `scripts/snapshot-pods.sh` after the Argo install (every 2 min for 20 min, `~/checker-snapshots/<account>/`, `CHECKER_SNAPSHOTS=0` turns it off; default off for personal), `down` stops it. It shows pod specs near the time the checker read them, not necessarily the exact ones.

**Applied in code after Lab 2 (stub-tested, NOT yet run on a cluster):**
1. kodekloud: `cluster_log_types = ["audit"]`, set at cluster creation. The log group `/aws/eks/demo-eks/cluster` stays outside Terraform, so `down` keeps the evidence.
2. Leftover check: also target groups and that log group; each makes `down` exit 3, as does a failed call. **So a kodekloud `down` is now expected to exit 3 and name the log group.**
3. `scripts/checker-audit.sh`: checker's Kubernetes calls to `~/checker-audit.tsv`; if the filter matches nothing it prints the distinct usernames (exit 3).
4. Session length is a setting, `LAB_SESSION_MINUTES` (default 180 for kodekloud; KodeKloud sessions are now 3 hours by default), reminder 15 min before the end.

**IAM for audit logging: not confirmed** (checked read-only in account 846072898885; owner chose to try it with one `up`; if refused, stop, revert and raise a KodeKloud support ticket). `iam:ListAttachedUserPolicies` was refused by an explicit deny in `AWS_EKSECSWithConditions`. `simulate-principal-policy` says `logs:FilterLogEvents` / `StartQuery` / `DescribeLogGroups` are allowed, and `implicitDeny` for `eks:UpdateClusterConfig` and `logs:CreateLogGroup`; it also says `implicitDeny` for `eks:CreateCluster`, which does work, so its denials are not reliable here.

### Session 7: the checker deleted the cluster again (2026-11-26)

**(Written before the gp2 test; result above.)** The gp2 change: kodekloud has a gp2 20GiB node root volume and default StorageClass `gp2-csi`; personal stays gp3 30GiB. The unverified items from session 6 (below) are all still open.

PR #8 will be **squash-merged** (an earlier commit on the branch contains an IP address that must not reach `main`'s history).

CloudTrail timeline (IST, checker session `ConfigRuleCheckerSession879972`):

| time | event |
|---|---|
| 01:48:18 | our `CreateCluster` |
| 01:55:56 - 01:59:41 | checker: `ListClusters`, `DescribeCluster`, IAM user listing, `GetCallerIdentity`; one `AssumeRole` of its own got `AccessDenied` |
| 02:00:31 | `CreateAccessEntry` on `demo-eks` (its own role) |
| 02:01:11 - 02:01:13 | (ours) EBS CSI driver creates two 1Gi **gp3** volumes for `data-redis-cart-0` in `shop-dev` and `shop-prod` |
| 02:01:20 | `AssociateAccessPolicy` `AmazonEKSClusterAdminPolicy` |
| 02:02:56 | `ListNodegroups`, `ListFargateProfiles` |
| 02:02:57 | `DeleteCluster` |

- **The reason is not visible in CloudTrail.** The events show what the checker called, not what rule failed. It gave itself cluster-admin first, so it may have inspected objects through the Kubernetes API, which CloudTrail does not record (inference).
- **Wrong hypothesis: load balancers.** We suspected the entrances (NLBs) might be involved. No load balancer existed: no `CreateLoadBalancer` event tonight and `elbv2` was empty. Ruled out for this deletion. (Separate and still true: in session 6 the checker deleted two Classic ELBs.)
- **Suspect at the time, since ruled out: disk type.** KodeKloud's documented EKS rules (quoted by the owner): self-managed nodes only, `t*.nano`-`medium`, disk type **gp2 only**, max 30GB per node. We use gp3 for the node root volume (launch template) and for the default StorageClass.
- **Evidence against it:** earlier clusters also used gp3 for both and were not deleted (session 4 A/B run, ~70 min; session 6, about 2h). Either enforcement is not consistent or something else differs. One surviving run after switching to gp2 will not prove the cause.
- **Also unchecked:** if "30GB per node" counts every attached volume, a 30GB root plus a 1Gi PVC is over it.
- **`down` after the external deletion: VERIFIED.** It skipped the Kubernetes steps, removed `kubernetes_config_map_v1.aws_auth` from state, destroyed 21 resources, **deleted the two orphaned redis volumes** (first real run of that path), reported one leftover security group (`eks-cluster-sg-demo-eks-855462307`, created by EKS, report only) and ended with `WARN: down finished in 3m16s BUT the leftover check is NOT clean - read the warnings above (exit 3)`, exit code 3.
- **That was the first real run of the fail-closed teardown code, and it earned its keep:** exit 3 caught the EKS cluster security group `sg-01203fdf34762d14e` that survived the deleted cluster (the older check would have printed "clean"), and the orphan-volume step deleted exactly the two cluster-tagged redis volumes. The owner then had the group deleted; re-running only the leftover check returned `leftover check clean (no cluster, instances, unattached volumes, load balancers, security groups)`, return code 0.

**Verified in session 4 (owner ran everything in the lab):**
1. **Node user_data fix.** First nodes launched but never joined (`user_data` indented 4 spaces). Fixed with `infra/terraform/templates/user_data.tpl` + `scripts/test-user-data.sh` (byte-exact golden files). Applied the new launch template, terminated the 3 broken instances, the replacements joined with **17 pods each**.
2. **Helm edge case.** The failed first Argo install left release `argocd` in `STATUS: failed`; `up` skipped the install, then `root.yaml` failed (no `Application` kind). Manual fix: `helm uninstall argocd` + `up` (fresh OCI install, 18 apps Synced/Healthy, up 6m1s). Fixed in code: `argo_helm_action` in `bootstrap.sh` (skip only when `deployed`; absent -> install; failed/pending -> warn, uninstall, reinstall; other helm errors -> stop). Tested only against a stubbed `helm` (deployed/failed/pending-install/not-found/unreachable) plus `bash -n`; NOT yet exercised in a real failed-install.
3. **A/B test, prefix delegation OFF: cluster survives.** Final: the cluster lived ~70 min (14:16-15:25), untouched, until our own `down` (the earlier prefix-ON run was deleted ~4 min after its nodes appeared). Strong evidence (still circumstantial, one run each) that prefix delegation trips KodeKloud's checker. Decision: keep `enable_prefix_delegation=false` for kodekloud, `true` for personal.
4. **Cluster tag on CSI volumes: VERIFIED.** With `controller.k8sTagClusterId: demo-eks`, the volume for `data-redis-cart-0` carries the cluster tag, so `down`'s orphan cleanup has a safe delete criterion:
   `aws ec2 describe-volumes --region us-east-1 --filters Name=tag-key,Values=kubernetes.io/cluster/demo-eks --query 'Volumes[].[VolumeId,Tags[?Key==`kubernetes.io/cluster/demo-eks`].Value|[0]]' --output text` -> `vol-0627da1252065e062   owned`. (The orphan-delete step ran in the normal teardown below and correctly found nothing; its DELETE path is still untested.)
5. **`down` with the new flow: VERIFIED (normal teardown).** Scale-to-0 -> PVC deleted (3s) -> `terraform destroy` (23 resources) -> orphan-volume step ran, found nothing (expected) -> leftover check clean; `down` took 6m52s. Not yet exercised: `down` after an external cluster deletion, and actually deleting a tagged orphan.

History (session 3, prefix ON): the playground checker `ConfigRuleCheckerSession840813` (CloudTrail, 01:05:36-48) described instances/VPCs, modified instance credit spec/attributes on our nodes, listed nodegroups/Fargate profiles, then called `DeleteCluster`; no direct ENI calls. Fresh `up` with prefix delegation itself worked (13m58s, 110 pods/node, 18 apps Healthy).

**Session 5 (code only, NO lab): test/prod sizing and the entrances are written, NOT yet run on a cluster.**

Sizing (17 pods/node, 51 slots; platform figures from an earlier lab):

| | pods | CPU req | memory req |
|---|---|---|---|
| Platform (node-exporter off) | 23 | 1330m | ~2004Mi |
| Envoy Gateway (controller + 2 proxies) | 3 | 200m | 512Mi |
| prod: order core + email | 9 | 970m | 712Mi |
| dev: order core | 8 | 870m | 648Mi |
| **steady state** | **43/51 (8 free, 15.7%)** | 3370m/5790m (58%) | 3876/9880Mi (39%) |
| + test (browse + cart, default) | 49/51 | 70% | 44% |
| + test (order core, short runs) | 51/51 | 73% | 46% |

Not deployed anywhere in the lab: ad, recommendation, loadgenerator (and email outside prod). The frontend/checkout code tolerates their absence (read from `src/`, not tested live). Orders can be placed in prod, dev and `--order` test.

What was written:
- `platform/apps`: per-env service lists (`onlineBoutique.environments`), `values-kodekloud.yaml` / `values-personal.yaml` (chosen by `--env`), Envoy Gateway 1.10.0 (wave 1), `gateway` app (wave 2).
- `platform/gateway`: public Gateway (`/`, `/dev`, `/test`) and admin Gateway (`/argocd`, `/grafana`) with `loadBalancerSourceRanges`; hostnames, paths, CIDRs are values; **no CIDR = no admin load balancer**; CIDRs broader than /16 are refused. `/test` points to the permanent `test-entry` Service (no endpoints -> expected 503).
- Argo CD (`server.rootpath/basehref`) and Grafana (`serve_from_sub_path`) under sub-paths: port-forward URLs are now `localhost:8080/argocd` and `localhost:3000/grafana/`.
- `bootstrap.sh`: detects your public IP (`ADMIN_CIDR` overrides), never committed; `down` deletes Gateways before the load balancer Services.
- `scripts/test-env.sh up [--order]|down|status` (ephemeral test); `scripts/validate-platform.sh` (offline checks).
- Checked offline: `validate-platform.sh`, `validate-charts.sh dev test prod` (36/36 clean), `bash -n`, IP detection with a stubbed `curl`, argo-cd and kube-prometheus-stack renders accept the new keys.

**Lab session 6 results so far** (started 16:05 IST, account 533267040025):
- Step 1: `GITOPS_REVISION=feat/phase-3-application ./bootstrap.sh up --env kodekloud` -> 25 apps Synced/Healthy, no unhealthy pods, 17 pods/node, admin allow-list = owner's public IP (confirmed from the browser). argocd-server and Grafana probes pass with sub-paths.
- Step 2: `kubectl get pods -A --field-selector=status.phase!=Succeeded,status.phase!=Failed --no-headers | wc -l` -> 43; requests CPU 3390m/5790m (58.5%), memory 3940Mi/~9880Mi (40%): matches the plan.

- NLB fix: both load balancers are type `network`, state `active`; created ~17:02 IST and still present at 17:46 (~44 min; the Classic ones were deleted within minutes). So in-tree NLBs survived the checker in this session.
- Step 4 **PARTIAL** (owner, curl via the NLBs): public `/` -> 200; admin `/argocd/` -> 200 from the owner's IP (allow-listed). Positive path verified.
  - **NOT verified:** admin refused from a non-listed source (the deny test); public `/dev/`, `/test/` (503) and the slash redirects; admin `/grafana/`; public NLB returning 404 for admin paths; node security group rules.
- Steps 5-9 not verified (deny test, ephemeral test up/down, ownership check, `down` with Gateways).

- Step 9 (owner): `down` clean in 5m55s with the NLB entrances, **but** two orphaned `k8s-elb-*` security groups remained and were not reported (see Problems). Output of the new "delete Gateways" step was not captured.

**Still open for the next lab (needs a fresh `up`; the numbering is the list below):** step 4 rest (`/dev/`, `/test/` -> 503, redirects, `/grafana/`, public 404 for admin paths), step 5 (admin DENY from a non-listed source + node security group rules), step 6 (test up/down), step 8 (ownership check; NetworkPolicy if time), step 9 again (watch the Gateway step and security groups). Also: NLB survival was ~44 min once; watch it again.

**Next lab, in order (steps not listed above are UNVERIFIED):**
1. `GITOPS_REVISION=feat/phase-3-application ./bootstrap.sh up --env kodekloud`; all apps Synced+Healthy; note the printed allow-list CIDR.
2. Capacity: `kubectl get pods -A --no-headers | wc -l` (expect ~43) and `kubectl describe nodes`.
3. `kubectl get gateway -n envoy-gateway-system` -> two addresses (DNS may take a few minutes).
4. Public: `curl -sI http://<public>/`, `/dev/`, `/test/` (expect 200, 200, 503); `/dev` and `/test` redirect (302). Order in prod and dev in a browser.
5. Admin from your IP: `http://<admin>/argocd/`, `/grafana/`. From another source (not on the list, e.g. a phone on mobile data, or a pod in the cluster, whose egress is the node IP) the connection must time out. Show the ELB security group rules too. Check that the public LB returns 404 for `/argocd` and `/grafana`.
6. `scripts/test-env.sh up`, `/test/` -> 200, `scripts/test-env.sh down`, `/test/` -> 503.
7. Likely trouble spots: argocd-server probes with rootpath (chart keeps `/healthz`); Grafana probe `/api/health` and its Prometheus target `/metrics` with sub-path; 503 (not 500) for the empty Service; EnvoyProxy source ranges reaching the AWS load balancer.
8. Ownership check on `shop-*` images; NetworkPolicy enforcement only if time remains.
9. `down`: watch the new "delete Gateways" step and that no load balancers remain.

### Decision: how the load balancers are made (session 6)
| | option 1 (chosen for the lab) | option 2 (decided for production: `personal` / v2.0.0, NOT built yet) |
|---|---|---|
| how | in-tree cloud provider + `aws-load-balancer-type: nlb` annotation | AWS Load Balancer Controller, NLB in **IP mode**; admin load balancer `scheme=internal`, reached over a **VPN** |
| why | config-only change, no new controller or IAM, fits the playground's restricted IAM | targets pods directly, supports NLB security groups, and the admin entrance is not on the internet at all |
| trade-off | instance targets via NodePort; source ranges are expected to be enforced by rules on the **node** security group (public entrance's NodePort also reachable on node public IPs) | needs IAM (IRSA / Pod Identity), another controller to run, and a VPN |

### Known lab limitations (kodekloud)
- **No node metrics history:** node-exporter is off (3 pod slots). `kubectl top nodes` still works; `personal` keeps node-exporter.
- **A node drain does not fully fit:** 2 nodes hold 34 pods but about 38 or fewer total are needed; during a node replacement some pods stay Pending until the new node joins.
- **Test uses the headroom:** no deploys (and no drains) while test runs; the 8-pod order variant leaves 0 free slots.
- **Memory limits are overcommitted:** up to ~120% of allocatable on one node (measured: limits 3968Mi / 2656Mi / 2708Mi vs ~3293Mi per node; other nodes 81-82%). Requests are only ~40%, so scheduling is fine, but if many pods on one node grow toward their limits at once the node hits memory pressure and the kubelet evicts pods (or the kernel OOM-kills).
- Single replica everywhere; plain HTTP on both entrances until TLS (Phase 3.5), so admin passwords cross the internet unencrypted: the source-IP allow-list limits who can connect, it does not encrypt.

If a lab shows `DELETING` unexpectedly: `aws eks describe-cluster`, read CloudTrail before re-running `up`; `down` removes orphaned ASG/instances.

---

## RESUME HERE (for 3b, continued)

State at end of session 2 (branch `feat/phase-3-application`, PR #8 still DRAFT, not merged):
- DONE and verified: prefix delegation (maxPods 110 on all 3 nodes, CNI patched before nodes), node rollout, shop-dev healthy with the same redis PVC.
- DONE and verified: `./bootstrap.sh down` with the PVC fix (5m04s, clean leftover check). Lab is torn down; the next session starts from zero (`up`).
- NOT done: test + prod, gateways, proofs, ownership check, NetworkPolicy enforcement.
- Dev will not exist in a new lab unless Argo tracks this branch: `GITOPS_REVISION=feat/phase-3-application ./bootstrap.sh up --env kodekloud` (or merge PR #8 first).

Next session, in order:
1. **Fresh-up verification of prefix delegation.** On a brand-new cluster (`up` from zero) check `kubectl get nodes -o custom-columns=NAME:.metadata.name,PODS:.status.allocatable.pods` shows 110 straight away, and that the CNI env was set before the nodes joined (`terraform_data.cni_prefix` precedes the ASG). Only the in-place path (existing cluster) is verified so far.
2. **Capacity math before enabling environments.** One full environment requests 1.57 CPU / 1.37 GiB; platform ~1.36 CPU. Dev + test + prod at defaults = ~6.07 CPU > 5.79 allocatable. Plan: loadgenerator off in test/prod, trimmed requests in test, prod 2 replicas only for frontend. Recompute from live `kubectl describe nodes` before syncing. Pod slots are no longer the limit.
3. **Test + prod.** Fill `values-test.yaml` / `values-prod.yaml` (stubs now), add `test`, `prod` to `onlineBoutique.environments` in `platform/apps/values.yaml`. The frontend supports `BASE_URL` natively (`src/frontend/main.go`), so set `BASE_URL=/dev`, `/test` per env and none for prod; no URL rewriting.
4. **Gateways (Envoy Gateway, Gateway API; not ingress-nginx).** Two Gateways = two LoadBalancers. PUBLIC: `/` -> shop-prod, `/dev`, `/test`. ADMIN: `/argocd`, `/grafana`, locked with `loadBalancerSourceRanges` (EnvoyProxy `envoyService`). Hostnames, paths and CIDRs are VALUES in `platform/apps/values.yaml`. `bootstrap.sh up` detects the current public IP (HTTPS lookup, env override) and passes it as a Helm parameter; never committed. Argo CD: `server.rootpath` + `basehref` = `/argocd`; Grafana: `root_url` + `serve_from_sub_path`. Watch for the Phase 2 chart-download timeout (Envoy Gateway chart is OCI).
5. **Proofs.** Shop via public LB on all 3 paths; admin URLs work from the owner's IP and are unreachable from another source (e.g. a short-lived pod/other host curling the ELB DNS, plus the ELB security group rules).
6. **Ownership check:** every container image in `shop-*` is `ghcr.io/pathfindersh/...@sha256:...`.
7. **NetworkPolicy enforcement** (`aws-eks-nodeagent` is already present, mode `standard`; likely only the node-agent enable flag) plus a proof that a policy blocks traffic.
8. **End of session:** `down` with the PVC fix is VERIFIED (see section 4); just run it again. Then mark PR ready; owner merges; re-point Argo to main.
9. Known loose ends: `busybox` mirrored but unused; `shoppingassistantservice` address is dead; plain HTTP on both entrances until TLS (Phase 3.5).

---

## Follow-ups
- **(a) Phase 3.5 - domain, TLS, SSO.** Buy a domain, then: hostnames as Gateway/HTTPRoute values (already planned as values, no rewrite), TLS via cert-manager (Let's Encrypt) on both entrances, SSO for Argo CD and Grafana (GitHub first; Entra ID or Keycloak optional), secrets via SOPS (scaffold exists). Until then both entrances are plain HTTP: a KNOWN GAP, mitigated only by the admin load balancer's source-IP allow-list.
- **(b) Personal-AWS production cluster - secrets.** Use AWS Secrets Manager with the External Secrets Operator, authenticated through IRSA or EKS Pod Identity. Never plain Kubernetes Secrets or values in Git. The chart already only *references* secrets (`secretRef`), so it needs no change.
- **(d) Phase 6 drill: alert on the silently failed email (idea, not built).** Detect it in two places, because each misses something:
  - *Metric (PrometheusRule, works with what is installed):* in prod, alert when `emailservice` has no available replica **or the series is missing**: `absent(kube_deployment_status_replicas_available{namespace="shop-prod",deployment="emailservice"} > 0)` for 5m. Catches "not deployed / not ready", not a running service that returns errors.
  - *Log-based (needs log collection, e.g. Loki, not installed):* alert on any `failed to send order confirmation` in `shop-prod`. Catches every failed send. Better still, have checkout count failures in a metric (needs a code change).
  - *Drill:* scale prod `emailservice` to 0, place an order (it succeeds), and see whether anyone is told.
- **(c) Environment banner in the shop (deferred to the CI phase, not built).** The header says "local" everywhere. `ENV_PLATFORM` only accepts cloud names, so it cannot say PROD/DEV/TEST. Proposal: a small change in `src/frontend` (an `ENV_BANNER` env var that overrides the banner text and colour), set per environment in `values-<env>.yaml`, plus a workflow that builds and pushes our own frontend image (today we only mirror upstream images), then pin the new digest.

## Commands from earlier labs (verified then)

### Prefix delegation + node rollout (session 2, all run by the owner, output confirmed)
```bash
cd infra/terraform
terraform plan  -var-file=envs/kodekloud.tfvars -var region=us-east-1 -out=p3b.tfplan   # 1 to add, 2 to change, 0 to destroy
terraform apply p3b.tfplan                      # CNI rolled out BEFORE the ASG update; Apply complete! 1 added, 2 changed
kubectl -n kube-system get ds aws-node -o jsonpath='{.spec.template.spec.containers[0].env[?(@.name=="ENABLE_PREFIX_DELEGATION")].value}{"\n"}'   # true

# per node (repeat x3, one at a time):
kubectl cordon <node>
kubectl drain <node> --ignore-daemonsets --delete-emptydir-data --timeout=180s
aws ec2 terminate-instances --region us-east-1 --instance-ids <instance-id> --query 'TerminatingInstances[0].CurrentState.Name'   # shutting-down
kubectl get nodes -w                            # replacement node appears Ready in ~2-3 min
kubectl get nodes -o custom-columns=NAME:.metadata.name,PODS:.status.allocatable.pods   # 17 -> 110

kubectl get pods,pvc -n shop-dev                # 12/12 Running, 0 restarts; data-redis-cart-0 Bound (same PV as before)
```
Result: allocatable pods 17 -> 110 on all 3 nodes; same redis PV reattached after its node was replaced.
Fresh-`up` path verified in session 3 (13m58s, `cni_prefix` before the ASG, 110 pods on all nodes) - but the lab was then deleted by the playground; see RESUME HERE.

### Teardown with a PVC in use (session 2, run by the owner, output confirmed)
```bash
./bootstrap.sh down --env kodekloud
#  ==> stop Argo CD controller           (3s)
#  ==> delete LoadBalancer Services      (2s)
#  ==> scale workloads in PVC namespaces to 0 (release volumes)   (37s)
#  ==> delete PVCs: persistentvolumeclaim "data-redis-cart-0" deleted from shop-dev namespace   (4s)
#  ==> terraform destroy: "Destroy complete! Resources: 23 destroyed."   (includes terraform_data.cni_prefix)
#  ==> leftover check clean (no cluster, instances, unattached volumes, load balancers)
#  ==> down complete in 5m4s
```
No timeout on the PVC and no manual scale needed: the earlier `pvc-protection` failure is fixed.
- **(e) Enforcement in code (BUILT 2026-11-30, stub-tested, NOT yet run on a fresh cluster).** `enable_network_policy` in tfvars (`true` for kodekloud and personal), applied by `scripts/cni-prefix-delegation.sh` (name kept) through `terraform_data.cni_prefix` before the node group exists, and again by `up`. `scripts/netpol-proof.sh` repeats the three-state proof on a live cluster (run live once, passed). Rejected: the EKS `vpc-cni` addon (cannot be deleted in the playground) and managing `aws-node` through Argo. Open risk: on kodekloud it has only been switched on by hand on an already inspected cluster.
- **(f) Production hardening for NetworkPolicy (not built).**
  - Default-deny **ingress and egress** per namespace, then explicit allows: DNS to kube-dns on 53 UDP/TCP, and for Argo CD its route to GitHub (plain NetworkPolicy has no hostname rules: use address ranges or an egress proxy).
  - Cover what has no policy today: `monitoring`, `envoy-gateway-system`, the applicationset controller; a namespace default-deny for `shop-test` (its services do get the chart's policies when deployed).
  - Narrow `frontend` and `argocd-server`, which accept any source, to the Envoy proxies.
  - **Labels are the identity.** Anyone who can create or patch pods in a namespace can label one `cartservice` and reach redis. Limit those rights with RBAC; RBAC cannot restrict *which* labels are set, so add an admission policy for that.
  - Consider the CNI's `strict` enforcing mode: in `standard` mode a new pod is open until its policies are applied.

