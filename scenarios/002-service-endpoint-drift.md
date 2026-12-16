---
id: "002"
title: Does the Service notice a pod that died?
table_broke: "one third of the traffic"
table_recovered_by: "endpoints controller"
table_recovery: "1s warm"
blast_radius: one third of the traffic for a service with three backends
detection: kubectl get endpoints web
recovered_by: endpoints controller (after replicaset-controller + scheduler + kubelet)
recovery_seconds_warm: "1"
measurement: pod object timestamps (creationTimestamp vs Ready condition lastTransitionTime)
status: measured
bias: no readiness probe defined - Ready means started, not serving
lesson: 4
---

## The question

Pod IPs are not stable. The three pods in this lab were created the night
before with addresses `10.244.0.5`, `.6` and `.7`; after the machine was
restarted they came back as `10.244.1.2`, `10.244.2.2` and `10.244.2.3`.
Nobody changed anything.

So if a Service kept a copy of that list, it would be wrong by morning. Does it
watch, or does it remember?

## What was done

```powershell
kubectl get endpoints web          # before
$p = (kubectl get pods -l app=web -o name)[0]
kubectl delete $p --wait=false
kubectl get endpoints web          # immediately after
Start-Sleep -Seconds 6
kubectl get endpoints web          # a few seconds later
```

## What the cluster did

| Moment | Endpoints |
|---|---|
| before | `10.244.1.2` · `10.244.2.2` · `10.244.2.3` |
| immediately after the delete | `10.244.1.2` · `10.244.2.2` |
| 6 seconds later | `10.244.1.2` · `10.244.2.2` · **`10.244.1.6`** |

The dead pod's address left the list the moment it was deleted. The list came
back to three a few seconds later - **with a different third address**. The
replacement pod was `web-d489c9cb5-sf857`, born on `lab-worker` with IP
`10.244.1.6`.

That is the whole point: being back at three is not the same as being the same
list. A Service that had memorised its backends would still be sending one
request in three to an address that no longer answers - a silent 33% error
rate with nobody having touched the system.

Nothing in `apps/web-service.yaml` mentions an IP. The Service declares
`selector: app: web`, and a controller keeps the address list in sync with
whatever currently wears that label.

## Measured recovery

```
POD                   CREATED                READY_AT
web-d489c9cb5-sf857   2026-10-06T13:42:43Z   2026-10-06T13:42:44Z
```

**1 second**, with the image already cached on the node.

## Known bias and method limitation

**Bias:** no readiness probe is defined, so `Ready` means the process started,
not that it serves traffic. The number is optimistic by construction.

**Method limitation:** `lastTransitionTime` is the *last* time the condition
changed, not the first. The two surviving pods in the same output show
`CREATED 2026-10-06T00:12:59Z` and `READY_AT 2026-10-06T13:29:41Z` - thirteen
hours apart - because their containers restarted when Docker came back up that
morning. So `created → ready` is only a valid measurement for a pod whose
Ready condition has never flipped before. For anything that restarted, it is
meaningless.

## Side observations

- The replacement landed on `lab-worker`, not on `lab-worker2` where the dead
  pod lived. The scheduler chooses again from scratch; it does not try to
  replace in place.
- The new address was `10.244.1.6`, not the `.3` that had just been freed.
  Addresses are not reused immediately, so no assumption can be made about one
  coming back.
- `RESTARTS` is per pod lifetime: the survivors showed `1` (the morning
  restart), the newborn showed `0`.
