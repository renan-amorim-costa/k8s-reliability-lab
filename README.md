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
scenarios/    one file per failure scenario - the source of truth
gitops/       Argo CD applications (empty until the GitOps stage)
docs/         how this was built, runbook, architecture
tools/        documentation generator
```

`apps/web-deployment.yaml` - three replicas of nginx, image tag pinned, labels
matching the selector.

`apps/web-service.yaml` - a stable name and address in front of those three
pods, selected by label, never by IP.

## Failure scenarios

<!-- BEGIN:scenarios -->

| ID | Scenario | What broke | Who recovered it | Recovery |
|---|---|---|---|---|
| 001 | Pod deleted by hand | one of three replicas | replicaset-controller + scheduler + kubelet | under 1s warm, 6-8s cold |
| 002 | Does the Service notice a pod that died? | one third of the traffic | endpoints controller | 1s warm |

2 scenarios documented, 2 with measured recovery.

<!-- END:scenarios -->

Each scenario lives in its own file under `scenarios/`, with the blast radius,
how it was detected, who recovered it and how long that took. The table above is
generated from those files.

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

**Local cluster, not managed.** EKS would cost money per hour and add IAM to
every lesson. The reliability behaviour this lab is about - reconciliation,
probes, eviction, rollback - is identical on kind.

## Lessons learned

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
- [ ] probes and resource requests - the health contract
- [ ] rolling update and rollback
- [ ] storage
- [ ] troubleshooting runbook
- [ ] Argo CD and GitOps reconciliation
- [ ] zero-downtime strategies with automatic rollback
- [ ] generated documentation enforced by CI
- [ ] CI that spins a real cluster, injects the failure and measures recovery

## Cost

Zero. The whole lab runs in containers on a laptop, and `kind delete cluster
--name lab` returns the machine.
