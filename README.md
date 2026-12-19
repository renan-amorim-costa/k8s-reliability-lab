# k8s-reliability-lab

**Things are broken here on purpose. The recovery is measured, and every failure
is written down with its evidence.**

![Four looping scenes: a broken release rolled back by Argo Rollouts in 30 s, a manual change undone by Argo CD in 3.3 s, a pod that fails its health check and gets no traffic, and a message set aside after four tries](docs/failures.svg)

The evidence for each one:
[broken release](scenarios/019-a-broken-canary-rolls-itself-back.md) ·
[change by hand](scenarios/004-manual-drift-undone-by-argocd.md) ·
[cannot serve](scenarios/003-bad-release-blocked-by-readiness.md) ·
[message that never succeeds](scenarios/006-poison-message-dead-lettered.md)

## Why I built this

Most Kubernetes examples show an application going up. That is the easy half.
My work is keeping things running, so I wanted the other half: what happens
when a release is bad, a pod dies, a key is lost, or someone changes the
cluster by hand and nobody notices.

I built this lab to put three practices together and see where each one stops
working:

- **Kubernetes:** what it recovers on its own, and what it only appears to
- **SRE:** measure what the user gets, not what the dashboard says, and let
  the error rate decide whether a release goes on
- **GitOps:** Git says what should be running, and the cluster keeps itself
  equal to it

The question behind every scenario is the same: **do you know when it is
broken, how does it recover, and what do you do when it does not?**

**Short on time? Read these three:**

1. [A broken canary rolls itself back](scenarios/019-a-broken-canary-rolls-itself-back.md), and the one line of query
   that sends the same broken version to everyone
2. [A rolling update with zero downtime on paper](scenarios/013-rolling-update-drops-requests.md) that lost
   requests in four rollouts out of four
3. [A CI check that could never fail](scenarios/016-ci-injects-the-failure.md), found by breaking things
   more than once

When something is wrong and there is no time to read:
[the troubleshooting runbook](docs/runbook.md).

## How it fits together

![Architecture: a change goes from Git through CI to Argo CD and the cluster; users reach the pods through a Gateway that splits traffic between a stable version and a canary; Prometheus measures the canary and Argo Rollouts decides](docs/architecture.svg)

Open a piece to see how it was broken:

<details>
<summary><b>1. Git and CI: what a change has to pass</b></summary>

Two checks run at the same time on every pull request: security gates, and a
smoke test that deploys the change to a real cluster.

- [The image gate blocks the official image](scenarios/007-image-gate-blocked-the-upstream-image.md) (007)
- [The pipeline was green on a broken release](scenarios/008-pipeline-catches-the-bad-release.md) (008)
- [One tag, ten different images](scenarios/009-one-tag-ten-images.md) (009)
- [The code gate's first finding was the pipeline itself](scenarios/011-code-gate-flags-the-pipeline-itself.md) (011)
- [CI injects the failure, and one of its checks could never catch it](scenarios/016-ci-injects-the-failure.md) (016)

</details>

<details>
<summary><b>2. Argo CD: Git says what runs</b></summary>

Whatever is in `apps/` on `main` is what runs. Changes by hand are undone.

- [Someone scales the deployment by hand](scenarios/004-manual-drift-undone-by-argocd.md) (004)
- [A bad release is rolled back through Git](scenarios/005-bad-commit-reverted-in-git.md) (005)
- [A config change reached every pod, and nginx kept serving the old one](scenarios/012-config-change-never-reached-nginx.md) (012)

</details>

<details>
<summary><b>3. Traffic: what the user gets</b></summary>

Failed requests are counted at the client, not read from a status.

- [A pod is deleted](scenarios/001-pod-deleted.md) (001)
- [Does the Service notice a pod that died?](scenarios/002-service-endpoint-drift.md) (002)
- [A release that starts but cannot serve](scenarios/003-bad-release-blocked-by-readiness.md) (003)
- [A rolling update that still drops requests](scenarios/013-rolling-update-drops-requests.md) (013)
- [A broken canary, and a cluster that says it is fine](scenarios/018-a-canary-takes-its-share-of-the-failures.md) (018)

</details>

<details>
<summary><b>4 and 5. Prometheus and Argo Rollouts: the release decides for itself</b></summary>

Each new version starts with 10% of the traffic. Its own error rate decides
whether it goes on or goes back.

- [A broken canary rolls itself back](scenarios/019-a-broken-canary-rolls-itself-back.md) (019)

</details>

<details>
<summary><b>Data and secrets: what is lost, and what is only locked</b></summary>

Secrets are encrypted in Git and in the cluster. The database was killed while
it was being written to.

- [A Secret stored in plain text](scenarios/014-secret-stored-in-plain-text.md) (014)
- [A Secret through GitOps](scenarios/015-secret-through-gitops.md) (015)
- [The database pod dies: which writes survive?](scenarios/017-the-data-outlives-the-pod.md) (017)

</details>

<details>
<summary><b>Beside the cluster: RabbitMQ and Jenkins</b></summary>

A work queue, and the same security gates on a Jenkins built from code.

- [A message that can never succeed](scenarios/006-poison-message-dead-lettered.md) (006)
- [A build that fails on a network nobody configured](scenarios/010-jenkins-build-fails-on-dns.md) (010)

</details>

[docs/how-this-was-built.md](docs/how-this-was-built.md) has the order things
were built in, the question behind each stage, and the measurements that turned
out to be wrong.

## Lab setup

Everything runs locally. No cloud account, no cost.

| Tool | Version used |
|---|---|
| kind | v0.33.0 |
| Kubernetes (node image) | v1.37.0 |
| kubectl | v1.36.1 |
| Docker Desktop | 29.7.2 |

```bash
bash cluster/encryption-config.sh      # key for Secrets at rest, kept out of Git
kind create cluster --config cluster/kind-cluster.yaml
kubectl apply -k platform/sealed-secrets   # opens the SealedSecrets in apps/ (scenario 015)
kubectl apply -k apps/
```

The automatic rollback is installed apart, in this order: `gateway/`,
`rollouts/controller.yaml`, `rollouts/prometheus.yaml`, `rollouts/front.yaml`.
The first lines of each file have the commands.

The cluster definition is versioned in `cluster/kind-cluster.yaml`: one control
plane and two workers. Three nodes rather than one, because with a single node
the scheduler has no decision to make - and because kind removes the control
plane taint on single-node clusters, which hides how a real cluster behaves.

The cluster node is itself a Docker container - `docker ps` shows it as
`lab-control-plane`, running the `kindest/node` image. That is what kind means:
Kubernetes IN Docker.

## What is here today

```
cluster/      kind cluster definition, with Secrets encrypted at rest
apps/         Kubernetes manifests (Kustomize), secrets only as SealedSecrets
platform/     cluster add-ons: the Sealed Secrets controller, pinned by digest
image/        the Dockerfile the pipeline builds, scans and publishes; image/TAG names it
scripts/      checks shared by GitHub Actions and Jenkins (pinned digest, exception guard),
              measure-rollout.sh, which counts failed requests during a rollout,
              measure-gateway.sh, which counts who answered through the Gateway,
              measure-canary.sh, which releases a version and watches what happens, and
              scenario-table.py, which builds the table below from scenarios/
jenkins/      Jenkins controller as code (JCasC + Job DSL) and a Groovy shared library
Jenkinsfile   the security gates as a Jenkins pipeline
gitops/       Argo CD Application that keeps apps/ in sync with main
messaging/    RabbitMQ 4 in Docker Compose + Node.js producer, consumer, depth alert
storage/      PostgreSQL on a persistent volume, and the client that checks what it lost
gateway/      Gateway API route served by Envoy Gateway, with a canary split by weight
rollouts/     Argo Rollouts and Prometheus: a release that stops itself
scenarios/    one file per failure scenario - the source of truth
docs/         troubleshooting runbook, how this was built, the drawings
.github/      security pipeline
```

`apps/web-deployment.yaml` - three replicas of a non-root nginx image built in
this repository, with the health contract: startup, readiness and liveness
probes, a memory limit, a read-only root filesystem and every Linux capability
dropped. Rolling updates never take a ready pod away before its replacement is
ready (`maxUnavailable: 0`), and a pod keeps serving for 5 s after it is told
to stop, while the Service forgets it (scenario 013). The nginx configuration
comes from a ConfigMap generated by Kustomize (`apps/kustomization.yaml`) whose
name carries a hash of its content, so a config change rolls the pods
(scenario 012).

`apps/web-service.yaml` - a stable name and address in front of those three
pods, selected by label, never by IP.

`gitops/web-app.yaml` - an Argo CD Application with automated sync, prune and
self-heal: whatever is in `apps/` on `main` is what runs. Scenarios 004 and 005
measure both directions.

`.github/workflows/smoke.yml` - on every pull request, checks that the manifest
pins the digest the registry has, creates a throwaway three-node kind cluster
in CI, deploys `apps/` (pulling the image by that digest), waits for the
rollout and calls the Service from inside the cluster, then checks that
`/private/` answers 401 without the password and 200 with a test one: the
behaviour, not only the syntax. Last, it rolls every pod under traffic and
fails if a single request is lost. Scenarios 008, 009, 015 and 016.

`.github/workflows/security.yml` - secret scan (gitleaks 8.30.1, the same
version as Jenkins, with one measured exception in `.gitleaks.toml`), manifest scan
(Trivy config), code and dependencies (Semgrep SAST, Trivy filesystem SCA;
scenario 011), then the image: build, a guard that the running config does
not use the features behind accepted CVEs, Trivy gate on HIGH/CRITICAL, SBOM
(CycloneDX, Syft) and, on `main` only, push to GHCR. Scenario 007 is the story
of getting that gate to green. Every action in every workflow is pinned by
commit SHA, and six jobs across the three workflows (security, smoke,
docs) are required to merge into `main`.

`Jenkinsfile` + `jenkins/` - the same gates as the security workflow, on
Jenkins: secrets (gitleaks), manifests (Trivy config), pinned digest, build,
exception guard, image gate (Trivy, `.trivyignore`), CycloneDX SBOM archived
as a build artifact. The steps are a Groovy shared library
(`jenkins/shared-library/vars`: `gitleaksScan`, `trivyGate`, `cyclonedxSbom`)
that Jenkins loads from this repository. The controller itself is code: plugins,
security, the library and the job come from `jenkins/casc.yaml`, so
`docker compose up` in `jenkins/` gives a configured Jenkins with no clicks.
Tools run as containers against a `docker:dind` daemon, so the agent only needs
the docker CLI. Lab shortcuts, stated: builds run on the controller and dind is
privileged. Measured: the job runs green in 51 s (scenario 010, after a DNS
fix for the nested containers).

`messaging/` - a work queue with a dead-letter exchange and a delivery limit,
and the scripts that break it on purpose. Scenario 006.

`storage/` - one PostgreSQL in a StatefulSet with a persistent volume, and a
client that records which writes were confirmed. Scenario 017.

`gateway/` - the way in for traffic. Gateway API, served by Envoy Gateway
v1.10.1, instead of an Ingress: the ingress-nginx project was retired. An
HTTPRoute splits requests between `web` and a one-pod canary by weight, and the
canary ships with a second config that breaks it on purpose. Scenario 018.

`rollouts/` - the same canary with nobody watching. Argo Rollouts moves the
weight in steps (10%, 50%, 100%) and asks Prometheus for the new version's
error rate at each one; two bad answers and the weight goes back to 0.
Prometheus reads only the Gateway's counters, the plugin that moves the weight
is checked by checksum, and its role can touch one route. It is applied by
hand, not by Argo CD, because both would write to the same route. Scenario 019.

## Failure scenarios

<!-- BEGIN:scenarios -->
<!-- generated by scripts/scenario-table.py from scenarios/*.md; edit those, not this -->

| ID | Scenario | What broke | Who recovered it | Recovery |
|---|---|---|---|---|
| 001 | Pod deleted by hand | one of three replicas | replicaset-controller + scheduler + kubelet | under 1s warm, 6-8s cold |
| 002 | Does the Service notice a pod that died? | one third of the traffic | endpoints controller | 1s warm |
| 003 | A release that starts but cannot serve - does it take traffic? | one release; zero user impact | readiness probe + `maxUnavailable: 0`, then `rollout undo` | 0.3s (undo) |
| 004 | Someone scales the deployment by hand - who notices? | two thirds of the capacity for ~3s | Argo CD self-heal (under 1s to act) | 3.3s |
| 005 | A bad release reaches main - roll back through Git | one release; no traffic to the bad pod | `git revert` + Argo CD automated sync | 326s (polling) |
| 006 | A message that can never succeed - does it block the queue? | one consumer spinning forever (38,509 redeliveries) | `basic.reject` + delivery limit + dead-letter exchange | n/a |
| 007 | The security gate blocks the official image - what does it take to ship? | none in the cluster | upgrade, rebuild, expiring risk acceptance with a guard | n/a |
| 008 | The pipeline is green on a broken release - make it catch one | none, caught before the merge | smoke test on a throwaway kind cluster in CI | red in 3 min 9 s |
| 009 | One tag, ten different images - which one is running? | every node that pulls the tag later | pin by digest, checked in CI; publish each tag once | 60s push to pinned pods |
| 010 | The same pipeline on Jenkins - the build fails on a network nobody configured | every Jenkins build | explicit DNS for the Docker-in-Docker daemon | red build #1, green build #2 in 51s |
| 011 | A code and dependency gate - its first finding is the pipeline itself | none in the cluster; 12 actions pulled by a movable tag | actions pinned by commit SHA; SCA runs even when SAST failed | gate red in 23 s, green in 32 s; bad PR blocked |
| 012 | A config change reaches every pod - and nginx keeps serving the old one | every pod, for as long as nobody restarts them | ConfigMap name hashed by Kustomize, so the change rolls the pods | old config still served 3 min 40 s after the file changed; ~10 s with the fix |
| 013 | A rolling update with maxUnavailable 0 still drops requests | 1 to 3 requests per rollout | 5 s preStop sleep | 4 of 4 rollouts lost requests before, 0 of 3 after |
| 014 | A Secret is stored in plain text - and once encrypted, the key can take the API down | every Secret, Argo CD's included | encryption at rest in the cluster definition, key outside Git, every Secret rewritten | 5 of 6 in plain text before, 0 after; API unready until the bad object was removed |
| 015 | A Secret through GitOps - the value stays out of Git, and the controller's key becomes the one to lose | every Secret delivered through Git | Sealed Secrets; key backup outside Git; CI tests that `/private/` asks for the password | Secret back 2 s after the key was restored, stuck rollout done in 76 s |
| 016 | CI injects the failure - and one of its two checks could never catch it | none, caught before the merge | smoke rolls every pod under traffic and fails on one lost request; the check that caught nothing was removed | 5 of 5 runs red without the preStop, in 3 min to 3 min 20 s |
| 017 | The database pod dies - which writes survive, and what a volume does not protect | every confirmed write, with no volume; the database, for as long as its node is away | StatefulSet + PersistentVolumeClaim; a backup when the volume itself is gone | 0 confirmed writes lost in 6 pod and process kills; restore from backup in 7 s, 258 rows short |
| 018 | A canary takes 10% of the traffic - and a broken one fails 10% of the users while Kubernetes says it is fine | a canary release that answered 500 on every page while its pod stayed Ready; a misspelled backend name | a person setting the canary's weight to 0 on the HTTPRoute; nothing in Kubernetes raised an alarm | about 10% of requests failed (97 to 106 of 1,000); a weight change reached Envoy in 0.15 s |
| 019 | A broken canary rolls itself back - and with one careless query the same release reaches everyone | 10% of the requests for 30 s; with a query that reads no data as 0, every request | Argo Rollouts, on the canary's error rate in Prometheus; nobody had to act | 5 of 5 broken releases rolled back in 30 to 32 s, 42 to 53 requests failed each; 4 of 4 good ones lost none |

19 scenarios documented, all 19 measured.

<!-- END:scenarios -->

Each scenario lives in its own file under `scenarios/`, with the blast radius,
how it was detected, who recovered it and how long that took. The table above is
generated from those files (`python3 scripts/scenario-table.py`), and the docs
workflow fails when the two disagree.

## Design decisions

**Declarative over imperative.** The first version of this deployment was
created with `kubectl create deployment`. Running it twice fails with
`already exists`. The manifest plus `kubectl apply` converges instead: it ran
six times in a row, once as `created` and five times as `unchanged`. That
property is the reason a pipeline can run it, and the reason Argo CD can run it
in a loop later.

**Image tags are pinned, never `latest`.** `nginx:1.29-alpine` instead of
`nginx`. Two reasons: a pinned tag makes the pod template - and therefore the
ReplicaSet hash - deterministic, so a rollout happens when *we* change
something, not when upstream does. And alpine is 26 MB against 63 MB for the
default image, which the kubelet reports in the pull event: 60% less to pull on
every node.
*Update:* the deployment now runs an image built here from
`nginxinc/nginx-unprivileged:1.30.6-alpine3.24` (non-root, port 8080) -
scenario 007 explains why - and it is pinned by **digest**, not by tag:
the same tag held ten different images in one afternoon (scenario 009).

**Changing the image takes two commits.** First, change `image/` and bump
`image/TAG`: CI builds, scans and publishes that tag once, and prints its
digest. Then pin that digest in `apps/web-deployment.yaml`: smoke checks the
pin against the registry and Argo CD rolls it out. A published tag is never
overwritten.

**Local cluster, not managed.** EKS would cost money per hour and add IAM to
every lesson. The reliability behaviour this lab is about - reconciliation,
probes, eviction, rollback - is identical on kind.

## Lessons learned

**"No data" is not "no errors".** The same broken version, released twice with
no traffic: a query that kept "no data" apart stopped it in 62 s, and one that
turned it into 0 sent it to 100% in two minutes, reporting success. The queue
alert in this repository had the same defect: with its queues missing, it said
OK. Scenario 019.

**Ready means the probe passed, not that users are served.** A canary that
answered 500 on every page stayed Ready, the rollout said `successfully rolled
out`, and the route said `Accepted`. At weight 10 it failed 97 to 106 of every
1,000 requests, and nothing in Kubernetes raised an alarm. Moving the weight
back took 0.15 s; noticing was the slow part. Scenario 018.

**A volume survives the pod, not the node and not its own deletion.** With no
volume, 135 confirmed writes vanished and the new pod still said Ready. With
one, six kills lost nothing. But with its node out, the database waited for
that node and nothing else, and when the volume was deleted, the backup was
258 rows behind. Scenario 017.

**Break it on purpose, more than once, to know that a check works.** CI got
two failure injections to protect the zero-downtime rollout. With the fix
removed, one was red five times out of five. The other was green five times
out of five with the defect in, so it was deleted. On `main` the two had
looked equally good. Scenario 016.

**Valid syntax is not correct behaviour.** A password page answered 200 with no
password at all - nginx ran `return` before the password check - and the
pipeline's `nginx -T` guard passed it. CI now asks the page itself: 401
without the password, 200 with it. The same scenario found the pipeline had
been red for three pushes, a secret scanner whose version was not pinned, and
a scan that covered only the pushed commits while its comment said "whole
history". Scenario 015.

**A file that changed is not a process that changed.** A config change to a
ConfigMap with a fixed name reached the file in every pod in 15 to 18 s, and
nginx went on serving the old configuration, because nothing told it to
reload. Argo CD said Synced and Healthy the whole time. With a content hash in
the ConfigMap's name, the change becomes a rollout like any other, and every
pod served it about 10 s after the refresh. Scenario 012.

**A Secret is encoded, not hidden.** In etcd the value was stored exactly as
typed. Turning on encryption at rest encrypted the next write and nothing
already stored, so every Secret had to be rewritten - five of six were in
plain text, four of them Argo CD's. Then the key became the risk: with a wrong
key, one Secret written under it made the namespace impossible to list and
kept the API server unready even after the right key was back. Scenario 014.

**Zero downtime is measured at the client.** A rolling update with
`maxUnavailable: 0` lost 1 to 3 requests in each of four rollouts while every
status in the cluster was green: the stop signal and the routing update race
each other, and nginx stops in under 300 ms. A 5 s preStop sleep took it to
zero in three rollouts out of three. Scenario 013.

**Pin the pipeline, not only the image.** The first run of a SAST gate failed
on the workflows themselves: twelve actions pulled by tag, the same mistake
scenario 009 fixed for the image. A tag can be moved to other code after
review; a commit SHA cannot. The same run taught two more things: a gate that
stops at the first failed step hid four dependency CVEs behind one code
finding, and a scanner on a Windows checkout (CRLF) reported a false finding
that CI (LF) did not. Scenario 011.

**A tag is a name, a digest is the thing.** `1.30.6-patch1` held ten
different images in one afternoon, because every push to `main` rebuilt and
re-pushed it. The cluster was running the first of the ten and nobody could
tell, because `IfNotPresent` meant no node ever asked the registry again. The
manifest now pins the digest, smoke checks the pin against the registry, and
CI publishes a tag once (scenario 009).

**Test that it works, not only what it is made of.** The security pipeline
passed a release whose readiness probe pointed at a 404 (scenario 005). A smoke
job that deploys to a throwaway kind cluster in CI and waits for the rollout
failed the same change on a pull request in 3 min 9 s, and printed the 404
from the probe in its own log (scenario 008).

**Git is polled, the cluster is watched.** Argo CD undid a manual
`kubectl scale` in under a second (scenario 004) - and still the two pods it
had deleted were gone, so the service ran on one replica for three seconds.
A revert pushed to `main` took 5 min 26 s to be applied (scenario 005), all of
it waiting for the poll; the rollback itself took a second. Same tool, two
clocks, and the slow one is fine only because the readiness probe kept the bad
release away from traffic the whole time.

**A retry limit you have not watched fire is a hope, not a control.** The
queue had a dead-letter exchange and `x-delivery-limit: 3` and looked right on
paper. On RabbitMQ 4.4.2 two failing messages were redelivered 38,509 times,
because the consumer returned them with `basic.nack`, which RabbitMQ 4.3+ no
longer counts as a failed delivery. Switching to `basic.reject` made the limit
fire after four tries. Scenario 006 has both runs.

**A gate that blocks the official image is the gate working.** The upstream
nginx image failed the HIGH/CRITICAL scan on the first run. Getting to green
took a base upgrade, a rebuild with the distribution's fixes and an explicit,
expiring acceptance for six CVEs in features this server does not use - with a
pipeline check that fails if someone turns one of those features on. Scenario
007.

**A Service watches, it does not remember.** Deleting one of three pods
dropped its address from the endpoint list immediately, and a few seconds later
the list was back at three - with a *different* third address. Being back at
three is not the same as being the same list: a Service that had memorised its
backends would keep sending one request in three to a dead address, a silent
33% error rate with nobody having touched anything. Nothing in the Service
manifest mentions an IP; a controller keeps the list in sync with whatever
wears the label. (`v1 Endpoints` is deprecated in favour of `EndpointSlice`,
which scales to services with thousands of backends.)

**Service names carry their namespace.** `nslookup web` from inside the cluster
resolves to `web.default.svc.cluster.local` - service, namespace, type, cluster
domain. The resolver tries a list of suffixes in order, which is why `web`
alone works from the same namespace and why a name from another namespace
simply does not exist until it is written in full.

**Attaching to a short-lived pod loses its output.** `kubectl run --rm -i`
printed nothing for a container that ran six curls and exited: the process
finished before kubectl managed to attach. The output existed and was gone.
Dropping `--rm -i`, letting the pod run to completion and then reading
`kubectl logs` makes it deterministic - the same rule as below, applied to
output instead of to timing.

**`lastTransitionTime` is the last transition, not the first.** Two pods in
this lab show `CREATED` and `READY_AT` thirteen hours apart, because their
containers restarted when Docker came back up in the morning. Measuring
`created → ready` is only valid for a pod whose Ready condition has never
flipped before.

**A command that exits zero can still lie.** The first attempt at measuring
recovery wrapped `kubectl rollout status` in a timer and reported 0.548
seconds. The command succeeded and the number looked plausible, but
`rollout status` had asked the Deployment whether it was complete *before the
controller noticed the pod was gone* - so the timer measured the question, not
the recovery. The oracle cannot be the command; it has to be the artifact. The
pod's own `creationTimestamp` and Ready condition give a number that is
auditable.

**`Ready` without a readiness probe means "the process started".** The
replacement pod reported Ready in the same second it was created. Not because
Kubernetes is fast, but because nothing was defined to ask the application
whether it actually answers. A container can be `1/1 Running` and serve
nothing. Every recovery number measured before the health contract exists is
optimistic, and is labelled as such.

**Taints are why the control plane stayed empty.** On the three-node cluster
all three pods landed on the two workers, two on one and one on the other. The
control plane carries `node-role.kubernetes.io/control-plane` as a taint - a
"do not disturb" sign - and only pods with a matching toleration may live
there. kind removes that sign on single-node clusters, which is why the
one-node version of this lab scheduled everything onto the control plane.

**`kubectl describe pod` beats `kubectl get events`.** Reading all cluster
events means reading sixty unordered lines where four of them matter. The
`Events:` section at the bottom of `describe` shows only that pod's story, in
order, with the actor in the `From` column. Filter the scope before reading.

**The cluster names its own actors.** In the events, `deployment-controller`
says it scaled the ReplicaSet, `replicaset-controller` says it created the pod,
`default-scheduler` says it *assigned* the pod to a node, and `kubelet` pulls
the image and starts the container. Four actors, in that order, every time a pod
is born. Deleting a pod is the shortest way to watch the whole chain.

**No requests or limits means `QoS Class: BestEffort`.** The pod is then first
in line to be killed when the node runs out of memory. Visible in `describe`
before it ever becomes an incident.

## Roadmap

- [x] three-node cluster, to watch the scheduler actually choose
- [x] Service and internal DNS
- [x] traffic in through Gateway API (Envoy Gateway; the Ingress controller was retired), split by weight and measured (018)
- [x] ConfigMap: config as part of the release, hashed name (012)
- [x] Secret: encrypted at rest, key outside Git, a wrong key measured (014)
- [x] a Secret delivered through GitOps without its value in Git: Sealed Secrets, key loss and restore measured (015)
- [x] probes and resource requests - the health contract
- [x] rolling update and rollback
- [x] storage: confirmed writes survive a dead pod; limits with a lost node and a lost volume measured (017)
- [x] troubleshooting runbook: from the symptom to the command, each entry from a failure measured here ([docs/runbook.md](docs/runbook.md))
- [x] Argo CD and GitOps reconciliation - drift undone in under 1s, revert applied in 5.5 min (004, 005)
- Not done, by decision: a GitHub webhook so a revert does not wait for the poll. It needs Argo CD reachable from the internet, and asking for a refresh by hand does the same in seconds (012)
- [x] security pipeline: secret scan, manifest scan, image gate, SBOM, GHCR
- [x] messaging: dead-letter exchange and bounded retries, measured (006)
- [x] zero-downtime rolling update, measured at the client (013)
- [x] progressive delivery with automatic rollback on error rate (019)
- [x] scenario table generated from the scenario files and checked in CI
- [x] CI that spins a real cluster and refuses a release that never becomes Ready (008)
- [x] smoke and the security checks required to merge into `main` (ruleset; admin bypass for the one-person push flow)
- [x] image pinned by digest, each tag published once (009)
- [x] the same gates on Jenkins: Jenkinsfile, Groovy shared library, controller as code (010)
- [x] SAST (Semgrep) and SCA (Trivy filesystem), every action pinned by commit SHA (011)
- [x] CI that injects the failure and counts lost requests, proven red 5 of 5 with the defect in (016)

## Cost

Zero. The whole lab runs in containers on a laptop, and `kind delete cluster
--name lab` returns the machine.
