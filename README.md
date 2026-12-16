# k8s-reliability-lab

A Kubernetes lab built from the operations side: things are broken on purpose,
the recovery is measured, and every scenario is written down with the evidence.

The question this repository answers is not *"can you deploy on Kubernetes"*.
It is **"do you know when it is broken, how it recovers on its own, and what to
do when it does not"**.

If you would rather read the reasoning than the result,
[docs/how-this-was-built.md](docs/how-this-was-built.md) records the order
things were built in, the question each stage answers, and the measurements
that turned out to be wrong.

## Why this exists

Most Kubernetes labs show an application going up. That is the easy half. The
half that matters in production is what happens at 3am when a node dies, when a
container is running but not working, or when someone changes the cluster by
hand and nobody notices.

So this lab is organised around failure instead of around deployment:

- a service with a **health contract** - probes that tell *running* apart from *working*
- a **catalogue of failures injected on purpose**, each with measured recovery
- **GitOps** that undoes manual drift in front of you
- **zero-downtime releases** with automatic rollback when the error rate rises
- a **troubleshooting runbook** - what to look at, in which order

## Lab setup

Everything runs locally. No cloud account, no cost.

| Tool | Version used |
|---|---|
| kind | v0.33.0 |
| Kubernetes (node image) | v1.37.0 |
| kubectl | v1.36.1 |
| Docker Desktop | 29.7.2 |

```bash
kind create cluster --config cluster/kind-cluster.yaml
kubectl apply -f apps/
```

The cluster definition is versioned in `cluster/kind-cluster.yaml`: one control
plane and two workers. Three nodes rather than one, because with a single node
the scheduler has no decision to make - and because kind removes the control
plane taint on single-node clusters, which hides how a real cluster behaves.

The cluster node is itself a Docker container - `docker ps` shows it as
`lab-control-plane`, running the `kindest/node` image. That is what kind means:
Kubernetes IN Docker.

## What is here today

```
cluster/      kind cluster definition
apps/         Kubernetes manifests
image/        the Dockerfile the pipeline builds, scans and publishes; image/TAG names it
scripts/      checks shared by GitHub Actions and Jenkins (pinned digest, exception guard)
jenkins/      Jenkins controller as code (JCasC + Job DSL) and a Groovy shared library
Jenkinsfile   the security gates as a Jenkins pipeline
gitops/       Argo CD Application that keeps apps/ in sync with main
messaging/    RabbitMQ 4 in Docker Compose + Node.js producer, consumer, depth alert
scenarios/    one file per failure scenario - the source of truth
docs/         how this was built
.github/      security pipeline
```

`apps/web-deployment.yaml` - three replicas of a non-root nginx image built in
this repository, with the health contract: startup, readiness and liveness
probes, a memory limit, a read-only root filesystem and every Linux capability
dropped. Rolling updates never take a ready pod away before its replacement is
ready (`maxUnavailable: 0`).

`apps/web-service.yaml` - a stable name and address in front of those three
pods, selected by label, never by IP.

`gitops/web-app.yaml` - an Argo CD Application with automated sync, prune and
self-heal: whatever is in `apps/` on `main` is what runs. Scenarios 004 and 005
measure both directions.

`.github/workflows/smoke.yml` - on every pull request, checks that the manifest
pins the digest the registry has, creates a throwaway three-node kind cluster
in CI, deploys `apps/` (pulling the image by that digest), waits for the
rollout and calls the Service from inside the cluster. Scenarios 008 and 009.

`.github/workflows/security.yml` - secret scan (gitleaks), manifest scan
(Trivy config), code and dependencies (Semgrep SAST, Trivy filesystem SCA;
scenario 011), then the image: build, a guard that the running config does
not use the features behind accepted CVEs, Trivy gate on HIGH/CRITICAL, SBOM
(CycloneDX, Syft) and, on `main` only, push to GHCR. Scenario 007 is the story
of getting that gate to green. Every action in both workflows is pinned by
commit SHA, and all five jobs are required to merge into `main`.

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

## Failure scenarios

<!-- BEGIN:scenarios -->

| ID | Scenario | What broke | Who recovered it | Recovery |
|---|---|---|---|---|
| 001 | Pod deleted by hand | one of three replicas | replicaset-controller + scheduler + kubelet | under 1s warm, 6-8s cold |
| 002 | Does the Service notice a pod that died? | one third of the traffic | endpoints controller | 1s warm |
| 003 | A release that starts but cannot serve - does it take traffic? | one release; zero user impact | readiness probe + `maxUnavailable: 0`, then `rollout undo` | 0.3s (undo) |
| 004 | Someone scales the deployment by hand - who notices? | two thirds of the capacity for ~3s | Argo CD self-heal (under 1s to act) | 3.3s |
| 005 | A bad release reaches main - roll back through Git | one release; no traffic to the bad pod | `git revert` + Argo CD automated sync | 326s (polling) |
| 006 | A message that can never succeed - does it block the queue? | one consumer spinning forever (38,509 redeliveries) | `basic.reject` + delivery limit + dead-letter exchange | n/a |
| 007 | The security gate blocks the official image | none in the cluster | upgrade, rebuild, expiring risk acceptance with a guard | n/a |

| 008 | The pipeline is green on a broken release - make it catch one | none, caught before the merge | smoke test on a throwaway kind cluster in CI | red in 3 min 9 s |

| 009 | One tag, ten different images - which one is running? | every node that pulls the tag later | pin by digest, checked in CI; publish each tag once | 60s push to pinned pods |
| 010 | The same pipeline on Jenkins - the build fails on a network nobody configured | every Jenkins build | explicit DNS for the Docker-in-Docker daemon | red build #1, green build #2 in 51s |
| 011 | SAST and SCA added - the first finding is the pipeline itself | none in the cluster; 12 actions pulled by a movable tag | actions pinned by commit SHA; SCA runs even when SAST failed | gate red in 23 s, green in 32 s; bad PR blocked |

11 scenarios documented, all 11 measured.

<!-- END:scenarios -->

Each scenario lives in its own file under `scenarios/`, with the blast radius,
how it was detected, who recovered it and how long that took. The table above is
kept in step with those files by hand for now; generating it is on the roadmap.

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
- [ ] Ingress
- [ ] ConfigMap and Secret
- [x] probes and resource requests - the health contract
- [x] rolling update and rollback
- [ ] storage
- [ ] troubleshooting runbook
- [x] Argo CD and GitOps reconciliation - drift undone in under 1s, revert applied in 5.5 min (004, 005)
- [ ] GitHub webhook so a revert does not wait for the poll
- [x] security pipeline: secret scan, manifest scan, image gate, SBOM, GHCR
- [x] messaging: dead-letter exchange and bounded retries, measured (006)
- [ ] zero-downtime strategies with automatic rollback
- [ ] generated documentation enforced by CI
- [x] CI that spins a real cluster and refuses a release that never becomes Ready (008)
- [x] smoke and the security checks required to merge into `main` (ruleset; admin bypass for the one-person push flow)
- [x] image pinned by digest, each tag published once (009)
- [x] the same gates on Jenkins: Jenkinsfile, Groovy shared library, controller as code (010)
- [x] SAST (Semgrep) and SCA (Trivy filesystem), every action pinned by commit SHA (011)
- [ ] CI that injects the failure and measures recovery

## Cost

Zero. The whole lab runs in containers on a laptop, and `kind delete cluster
--name lab` returns the machine.
