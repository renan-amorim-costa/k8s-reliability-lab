# How this lab was built

Reading a repository at its final state hides the reasoning. This document
records the order things were built in, the question each stage answers, and
the traps found on the way - including the measurements that turned out to be
wrong.

## The cast, in plain language

The control plane is easiest to reason about as an office where no two people
speak to each other directly.

| Kubernetes | In the office |
|---|---|
| **Pod** | the person doing the work. Their desk number is the pod IP |
| **Label** | the uniform. Nobody here is recognised by name, only by uniform |
| **Node** | the building. On kind, each building is itself a Docker container |
| **Deployment** | the contract: *three people in blue uniform, at all times* |
| **ReplicaSet** | one generation of that contract. Change the uniform, and a new generation is issued |
| **etcd** | the register where the contract is written down |
| **kube-apiserver** | the front desk. Every request goes through it; nobody talks directly |
| **kube-controller-manager** | the clerk who only counts: *it says three, are there three?* |
| **kube-scheduler** | the agent who answers one question: *which building gets this desk?* |
| **kubelet** | the caretaker in each building, who seats the person and turns the machine on |
| **Taint / toleration** | a *do not disturb* sign on a building, and the pass that ignores it |
| **Service** | the company's single phone extension |
| **Endpoints** | the switchboard's list of which desks currently answer that extension |
| **Cluster DNS** | the phone book, where the full name is `extension.department.type.company` |

One sentence worth keeping: **the clerk counts, the agent assigns addresses,
the caretaker starts the machine.**

## Stage 1 - a workload that repairs itself

**Question.** What happens when one replica disappears and nobody is watching?

**Built.** A three-node `kind` cluster and a Deployment declaring three
replicas.

**What it proves.** Deleting a pod by hand brings back a *different* pod, not
the one that was deleted. The chain is visible in the cluster's own events,
with the actor named in each line: the controller-manager notices two against a
desired three and creates a Pod object with no node assigned; the scheduler
assigns a node; the kubelet starts the container. Nothing instructed a
replacement - the desired state was never withdrawn.

This is the difference between a workload and a process. A process that dies
stays dead.

**Worth noting.** On `kind`, a node is a Docker container. Stopping Docker
stops the cluster; starting it brings the cluster back with the Deployment
intact, because the intent lives in `etcd`, on disk, inside the control plane
node.

## Stage 2 - intent in a file instead of in shell history

**Question.** Can the same request be issued repeatedly without breaking?

**Built.** `apps/web-deployment.yaml`.

**What it proves.** The imperative form fails on the second run:
`kubectl create deployment` returns `already exists`. The declarative form
converges: the same manifest applied six times in a row reported `created`
once and `unchanged` five times.

That property is not a convenience. It is the precondition for a pipeline
running the same step on every commit, and later for a GitOps controller
applying the same manifests in a loop forever.

**Decisions made here.** The image tag is pinned rather than `latest`, so the
pod template - and therefore the ReplicaSet hash derived from it - changes only
when this repository changes, never when an upstream image moves. Switching to
the alpine variant also cut the pulled image from 63 MB to 26 MB, which the
kubelet reports in the pull event.

## Stage 3 - more than one place to put things

**Question.** Where does a pod go when there is an actual choice?

**Built.** `cluster/kind-cluster.yaml` - one control plane and two workers,
with the cluster definition versioned rather than living in a remembered
command.

**What it proves.** With two eligible nodes and three pods, scheduling spread
them two and one. None landed on the control plane: it carries
`node-role.kubernetes.io/control-plane` as a taint, and only pods with a
matching toleration may live there. This is also why a single-node `kind`
cluster is misleading - kind removes that taint when there is nowhere else to
run, which hides how a real cluster behaves.

**The trap found here.** The first attempt at measuring recovery wrapped
`kubectl rollout status` in a timer and reported **0.548 seconds**. The command
succeeded and the number looked plausible, but it had asked the Deployment
whether it was complete *before the controller noticed the pod was gone*, been
told "three of three available", and returned. The timer measured the question,
not the recovery.

The fix was to stop trusting the command and read the artifact: the pod's own
`creationTimestamp` against the `lastTransitionTime` of its Ready condition.
Cold start, with an image pull, measured 6 to 8 seconds; warm start, with the
image cached on the node, under one second.

## Stage 4 - a stable address in front of moving parts

**Observation that motivated it.** After a host restart, the three pods came
back with entirely different addresses - from `10.244.0.5-7` to `10.244.1.2`,
`10.244.2.2` and `10.244.2.3`. Nothing in the repository had changed. Pod
addresses are not identifiers.

**Built.** `apps/web-service.yaml`.

**What it proves.** The Service manifest contains no address at all, only
`selector: app: web`. A controller keeps the endpoint list in sync with
whatever currently wears that label. Deleting one of three pods dropped its
address from the list in the same instant, and seconds later the list was back
to three - with a *different* third address, belonging to the replacement pod.

Being back at three is not the same as being the same list. A Service that had
memorised its backends would keep routing one request in three to an address
that no longer answers: a silent one-third error rate with nobody having
touched the system.

Resolution works by name, and the name carries its namespace:
`web.default.svc.cluster.local` - service, namespace, type, cluster domain. A
short name resolves because the resolver walks a list of suffixes; a name in
another namespace does not resolve at all until it is written in full.

**The trap found here.** A throwaway pod run with `kubectl run --rm -i` printed
nothing: the container ran six requests and exited before kubectl finished
attaching. The output existed and was lost. Letting the pod run to completion
and reading `kubectl logs` afterwards is deterministic.

## The traps are one trap

Three measurements went wrong in three different ways, and all three have the
same shape: **the tool answered, but not the question being asked.**

| What was trusted | What it actually reported |
|---|---|
| `kubectl rollout status` exiting zero | the Deployment's status *before* the failure was noticed |
| live output from an attached pod | nothing, because the process outlived the attach by less than a second |
| `lastTransitionTime` | the *last* time Ready changed - thirteen hours late for a pod that had restarted |

The rule this lab follows from here on: **the oracle is the artifact, never the
command.** A number is recorded only with the method that produced it and the
conditions it holds under.

## The stages after that

From stage 5 on, each stage is one or more scenarios, and the question, the
method and the numbers are in the scenario's own file.

| Stage | The question | Scenarios |
|---|---|---|
| Health contract | does a release that cannot serve get traffic? | [003](../scenarios/003-bad-release-blocked-by-readiness.md) |
| GitOps | does a change made by hand survive, and how does a bad commit leave? | [004](../scenarios/004-manual-drift-undone-by-argocd.md), [005](../scenarios/005-bad-commit-reverted-in-git.md) |
| Messaging | does one bad message block the queue? | [006](../scenarios/006-poison-message-dead-lettered.md) |
| Pipeline | what does a green build prove? | [007](../scenarios/007-image-gate-blocked-the-upstream-image.md) to [011](../scenarios/011-code-gate-flags-the-pipeline-itself.md), [016](../scenarios/016-ci-injects-the-failure.md) |
| Config and secrets | does a change reach the process, and who can read the value? | [012](../scenarios/012-config-change-never-reached-nginx.md), [014](../scenarios/014-secret-stored-in-plain-text.md), [015](../scenarios/015-secret-through-gitops.md) |
| Zero downtime | is it zero at the client? | [013](../scenarios/013-rolling-update-drops-requests.md) |
| Storage | which confirmed writes survive? | [017](../scenarios/017-the-data-outlives-the-pod.md) |
| Traffic and progressive delivery | can a release stop itself? | [018](../scenarios/018-a-canary-takes-its-share-of-the-failures.md), [019](../scenarios/019-a-broken-canary-rolls-itself-back.md) |

The trap of the first stages came back in almost all of them, in other clothes:
Ready that meant "the probe passed", a pipeline that was green on a broken
release, a check that could never fail, and a query that read "no data" as
"no errors".

## What was left out on purpose

- **A webhook from GitHub to Argo CD.** It would cut the wait for a revert, but
  needs Argo CD reachable from the internet. A refresh asked for by hand does
  the same in seconds.
- **A managed cluster.** It costs money per hour, and the behaviour studied
  here is the same on kind.
- **HTTPS at the Gateway, latency as a release criterion, several Gateway
  replicas.** Not built and not measured. Each scenario ends with its own list
  of what it does not cover.
