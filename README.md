# k8s-reliability-lab

A Kubernetes lab built from the operations side: things are broken on purpose,
the recovery is measured, and every scenario is written down with the evidence.

The question this repository answers is not *"can you deploy on Kubernetes"*.
It is **"do you know when it is broken, how it recovers on its own, and what to
do when it does not"**.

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
kind create cluster --name lab
kubectl apply -f apps/
```

The cluster node is itself a Docker container - `docker ps` shows it as
`lab-control-plane`, running the `kindest/node` image. That is what kind means:
Kubernetes IN Docker.

## What is here today

```
apps/         Kubernetes manifests
scenarios/    one file per failure scenario - the source of truth
gitops/       Argo CD applications (empty until the GitOps stage)
docs/         runbook and architecture (empty until there is something to say)
tools/        documentation generator
```

`apps/web-deployment.yaml` - three replicas of nginx, image tag pinned, labels
matching the selector.

## Failure scenarios

<!-- BEGIN:scenarios -->

| ID | Scenario | What broke | Who recovered it | Recovery |
|---|---|---|---|---|
| 001 | Pod deleted by hand | one of three replicas | replicaset-controller + scheduler + kubelet | not measured yet |

1 scenario documented, 0 with measured recovery.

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

- [ ] three-node cluster, to watch the scheduler actually choose
- [ ] Service, internal DNS and Ingress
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
