---
id: "013"
title: A rolling update with maxUnavailable 0 still drops requests
table_broke: "1 to 3 requests per rollout"
table_recovered_by: "5 s preStop sleep"
table_recovery: "4 of 4 rollouts lost requests before, 0 of 3 after"
blast_radius: a few requests per rollout (1 to 3 measured), each one a refused connection or a 2 s timeout for that client
detection: scripts/measure-rollout.sh - traffic through the Service from inside the cluster during the rollout
recovered_by: a 5 s preStop sleep, so a pod keeps serving while the Service stops sending it traffic
recovery_seconds_warm: "n/a"
measurement: "kind v1.37.0; 4 rollouts without the fix (2 Argo CD syncs, 2 rollout restarts) and 3 with it (rollout restarts); one request every 0.2 s, 2 s timeout, curl exit code per failure; 2026-12-16"
status: measured
---

## The question

The Deployment never takes a ready pod away before its replacement is ready
(`maxUnavailable: 0`, `maxSurge: 1`), and readiness probes keep a pod that
cannot serve out of the Service (scenario 003). On paper a rolling update has
zero downtime. Does it, measured from a client?

## How it was measured

`scripts/measure-rollout.sh` sends a request through the Service from a pod
inside the cluster every 0.2 s, with a 2 s timeout, and records the status,
the config version header and curl's exit code. `restart` triggers the rollout
itself (`kubectl rollout restart`), so it can be repeated without a commit;
`wait` only measures while something else, here an Argo CD sync, rolls the
pods. The script exits 1 if any request failed.

## What happened

**Without the fix** - four rollouts, four with failures:

| Rollout | Trigger | Requests | Failed | Failures (UTC, curl exit code) |
|---|---|---|---|---|
| 1 | Argo CD sync of 6e59681 (scenario 012) | 265 | 3 | not recorded |
| 2 | `rollout restart` | 180 | 1 | 19:11:39 timeout (28) |
| 3 | `rollout restart` | 168 | 3 | 19:12:17 refused (7), 19:12:20 timeout (28), 19:12:25 timeout (28) |
| 4 | Argo CD sync of 1d0e240 (the fix itself; the pods leaving did not have it yet) | 216 | 2 | 19:19:25 timeout (28), 19:19:29 timeout (28) |

A second, independent client ran 1500 requests across rollouts 1 to 3:
8 failed.

Rollout 3 says `rollout finished` at 19:12:23. One of its failures is at
19:12:25: the rollout was complete and the old pod was still being sent
traffic.

The pod watch from rollout 1 shows how fast an old pod goes away: terminating
at 19:09:31.01, container exited at 19:09:31.29. nginx stops in under 300 ms.

**Why.** Deleting a pod starts two things at once, not one after the other:
the kubelet sends nginx its stop signal, and the endpoint controller removes
the pod from the Service's EndpointSlice, after which kube-proxy on every node
rewrites its rules. Until the rules on the client's node are rewritten, new
connections can still be sent to the old pod. If nginx has already closed the
port, the connection is refused (exit 7). If the pod's network is already gone,
the packet goes nowhere and the client waits until it gives up (exit 28).
`maxUnavailable: 0` protects the start of a pod's life, not the end.

**The fix** - `apps/web-deployment.yaml`:

```yaml
lifecycle:
  preStop:
    sleep: { seconds: 5 }
```

The preStop hook runs before the stop signal, so nginx keeps serving for 5 s
after the pod is marked for deletion - long enough for the Service to stop
sending it traffic. It uses the kubelet's built-in sleep action (accepted by this v1.37 cluster),
so the image does not need a shell or a `sleep` binary.

**With the fix** - three rollouts:

| Rollout | Trigger | Requests | Failed |
|---|---|---|---|
| 5 | `rollout restart` | 238 | 0 |
| 6 | `rollout restart` | 235 | 0 |
| 7 | `rollout restart` | 233 | 0 |

Before: 4 of 4 rollouts lost requests, 9 failures in 829 requests. After:
0 of 3, 0 in 706.

## Lessons

**"Zero downtime" is a claim about the client, so measure it at the client.**
Everything the cluster reported was green: Synced, Healthy, rollout complete,
three ready pods throughout. The failures showed up only in the traffic.

**The end of a pod's life needs the same care as the start.** Readiness probes
and `maxUnavailable: 0` decide when a pod starts receiving traffic. Nothing in
them decides when it stops, and the stop signal and the routing update race
each other.

**A rollout that says it finished is not a quiet one.** A request failed two
seconds after `kubectl rollout status` returned. Same rule as scenario 001:
the oracle is the artifact - here, the client's responses - not the command.

**Limits of this measurement.** One cluster (kind, three nodes), a client
inside the cluster opening a new connection per request, seven rollouts.
Clients that keep connections open, or traffic that enters through an
ingress or a cloud load balancer, add their own delays; the 5 s figure is
what worked here, not a universal value. The expected cost, not measured here, is that
each old pod takes about 5 s longer to go away.
