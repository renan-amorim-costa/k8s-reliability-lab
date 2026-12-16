---
id: "001"
title: Pod deleted by hand
table_broke: "one of three replicas"
table_recovered_by: "replicaset-controller + scheduler + kubelet"
table_recovery: "under 1s warm, 6-8s cold"
blast_radius: one of three replicas
detection: kubectl get pods
recovered_by: replicaset-controller + default-scheduler + kubelet
recovery_seconds_warm: "<1"
recovery_seconds_cold: "6-8"
measurement: pod object timestamps (creationTimestamp vs Ready condition lastTransitionTime)
status: measured
bias: no readiness probe defined - Ready means started, not serving
lesson: 3
---

## What was done

A Deployment declares three replicas on a three-node cluster (one control
plane, two workers). One pod was deleted directly:

```powershell
$p = (kubectl get pods -l app=web -o name)[0]
kubectl delete $p --wait=false
```

## What the cluster did

No human action followed. The desired state was still three, so:

1. **replicaset-controller** compared desired three against two and created a
   new Pod object, with no node assigned.
2. **default-scheduler** assigned the new pod to a node.
3. **kubelet** on that node started the container - the image was already
   cached there, so there was no pull.

## Measured recovery

Measured from the pod object itself, not from a stopwatch:

```powershell
kubectl get pods -l app=web -o custom-columns="POD:.metadata.name,CREATED:.metadata.creationTimestamp,READY_AT:.status.conditions[?(@.type=='Ready')].lastTransitionTime"
```

| Pod | Created | Ready | Delta |
|---|---|---|---|
| web-d489c9cb5-s4b75 (original) | 00:12:59Z | 00:13:05Z | 6s - image pulled |
| web-d489c9cb5-qgnwd (original) | 00:12:59Z | 00:13:07Z | 8s - image pulled |
| web-d489c9cb5-5vljm (replacement) | 00:16:11Z | 00:16:11Z | under 1s - image cached |

**Cold start: 6 to 8 seconds. Warm start: under 1 second**, at the one-second
resolution the API records.

## Known bias in this number

The replacement pod reports `Ready` in the same second it was created because
**no readiness probe is defined**. Without a probe, Kubernetes marks a
container ready as soon as the process starts - not when the application
actually answers. So the warm number is optimistic: it measures *process
started*, not *serving traffic*.

To be re-measured once the health contract exists, in the probes stage.

## Discarded measurement method

The first attempt wrapped `kubectl rollout status` in a timer:

```powershell
kubectl delete $p --wait=false
Measure-Command { kubectl rollout status deployment/web --timeout=120s }
```

It returned **0.548 seconds** - and that was wrong. `rollout status` asked the
Deployment whether it was complete *before the controller had noticed the pod
was gone*, got "yes, 3 of 3 available", and returned immediately. The timer
measured the question, not the recovery.

The command exited zero and printed a plausible number, which is the worst
kind of wrong. The fix was to stop trusting the command and read the artifact:
the pod's own timestamps.

## Why it matters

Deleting a pod is not an outage, it is a test of the reconciliation loop. The
same loop brings pods back when a node dies, and it is the mechanism Argo CD
later points at a Git repository instead of at a replica count.

A pod has an owner - `kubectl describe pod` shows `Controlled By:
ReplicaSet/<name>`. Deleting the pod does not remove the intent, so the owner
rebuilds it.
