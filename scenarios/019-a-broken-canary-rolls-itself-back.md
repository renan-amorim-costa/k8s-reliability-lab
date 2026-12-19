---
id: "019"
title: A broken canary rolls itself back - and with one careless query the same release reaches everyone
table_broke: "10% of the requests for 30 s; with a query that reads no data as 0, every request"
table_recovered_by: "Argo Rollouts, on the canary's error rate in Prometheus; nobody had to act"
table_recovery: "5 of 5 broken releases rolled back in 30 to 32 s, 42 to 53 requests failed each; 4 of 4 good ones lost none"
blast_radius: the canary's share of the traffic, until the analysis has two bad answers
detection: Prometheus reads Envoy's request counters, one set per version; the analysis asks for the canary's 5xx share every 10 s
recovered_by: Argo Rollouts sets the canary's weight to 0
recovery_seconds_warm: "30 to 32"
measurement: "kind v1.37.0, Argo Rollouts v1.11.0, Gateway API plugin v0.18.0, Envoy Gateway v1.10.1, Prometheus v3.17.0; about 15 requests per second from a pod inside the cluster, counted at the client; 2026-12-19"
status: measured
---

## The question

In scenario 018 a broken canary failed 10% of the requests while every signal
in Kubernetes was green, and a person had to notice and move the weight back.
Can the cluster do both? And the question that matters more: in which cases
does the automation get it wrong?

## The setup

`front` is the canary of scenario 018 with the person taken out
(`rollouts/front.yaml`). A Rollout replaces the Deployment. It gives the new
version 10% of the requests, asks Prometheus for that version's error rate,
goes to 50%, asks again, and then to 100%. Two answers of 5% or more and the
weight goes back to 0.

The broken version is the one from 018: `/` answers 500, `/healthz` answers
200, so its pod is Ready.

`scripts/measure-canary.sh` sends one command, the release. Then it only
watches, while a client counts what it gets.

## What happened

**Five broken releases, nobody touching anything:**

| Run | Rolled back after | Requests that failed | Last failure |
|---|---|---|---|
| 1 | 31 s | 42 | +28 s |
| 2 | 31 s | 53 of 690 | +30 s |
| 3 | 30 s | 44 of 661 | +29 s |
| 4 | 31 s | 46 of 677 | +30 s |
| 5 | 32 s | 48 of 694 | +31 s |

The total of run 1 is left out: the script failed to stop its own traffic.

**Four good releases** went 10%, 50%, 100% in 122 to 126 s: 8,818 requests,
0 failed.

**A partial failure.** A version that fails three requests in ten got answers
of 34% and 42% and was rolled back in 31 s, 16 requests failed.

## Where it can go wrong

**1. The counter that cannot tell the versions apart.** Out of the box, Envoy
Gateway puts both Services of a route in one Envoy cluster and counts them
together. For the version failing three in ten, that shared number peaked at
4.2% while the canary's own was over 40%. The limit is 5%: it would have
passed. A filter on each backend of the route makes Envoy keep one set of
counters per version.

**2. The fix had a defect of its own.** The first version of that route had a
filter on the canary only. The Envoy cluster then changed name every time the
weight left 0 or went back to it, and one good release lost a request to a 500
from Envoy itself, `cluster_not_found` in its log. Forty weight changes under
load, per run:

| Filter on | 5xx answered by Envoy |
|---|---|
| the canary only | 76, 73 |
| both backends | 1, 5 |
| none | 0 |

With a filter on both, the stable name never changes. A little remains, at the
moment the canary's cluster is created. The client in this test also ran out
of connections of its own; those are not in the table.

**3. No data read as good news.** The same broken version was released with no
traffic at all, with two queries:

| Query | What the analysis said | Result |
|---|---|---|
| the one in this repository: share of requests that failed | no data, five times | aborted after 62 s |
| errors per second, `or vector(0)` when there is no data | `0`, ten times, Successful | **100% after 122 s** |

The second looks reasonable and passes every check. It promoted a version that
answers 500 to everything, because nobody had asked it anything.

When traffic stopped halfway through a release, the answers were `0`, `0`,
`NaN`. Neither "good" nor "bad" is true of `NaN`, so the run was Inconclusive
and the Rollout paused at 10% for a person to decide.

**4. Prometheus is down.** A good release was aborted after 60 s: five
failed queries in a row. Users stayed on the old version; one request of
1,164 failed, for the reason in point 2. The cost of a dead
monitoring system is that nothing ships, not that anything ships unchecked.

**5. Going back after 100% is a release like any other.** With the broken
version promoted by the careless query, going back to the good one took the
same steps: 10%, 50%, 100%, 123 s, and 1,523 of 2,177 requests failed on the
way. Argo Rollouts has an option for this, `rollbackWindow`: going back to a
recent version skips the steps. It took about a second.

The option has an edge. It decides by the age of the ReplicaSet, not by how
the version did. With it on, the broken version, rolled back several times by
then, was older than the one running, so releasing it again counted as going
back: 100% in 2 s, with no analysis. It is off in this repository.

## Lessons

**Automatic rollback is only as good as its question.** The same tool, the
same broken version and the same steps gave a rollback in 30 s or a full
outage in two minutes. The difference was one line of query.

**"No data" needs its own answer.** Good, bad and unknown are three states. A
query that returns 0 when it knows nothing has only two. The same trap was
already in this repository: `messaging/queue-depth.js`, the queue alert,
answered OK when its queues did not exist, and read a missing count as 0. It
now says it could not check.

**30 s is a setting, not a speed.** It is the 20 s before the first question
plus 10 s to the second. Asking sooner, or deciding on one answer, would lose
fewer requests and roll back good releases more often.

**Give the robot the keys to one door.** The plugin's example binds a role
with every verb on every resource. Moving the weight needed `get` and `update`
on one route (`rollouts/controller.yaml`).

## Not measured

- Latency. A version that is slow and never fails would pass.
- A failure that only shows after 100%, when the analysis is over.
- This Rollout through Argo CD. The Rollout writes the weights in the route,
  and Argo CD would undo them unless told to ignore that field.
