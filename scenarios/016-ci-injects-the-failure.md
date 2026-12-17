---
id: "016"
title: CI injects the failure - and one of its two checks could never catch it
table_broke: "none, caught before the merge"
table_recovered_by: "smoke rolls every pod under traffic and fails on one lost request; the check that caught nothing was removed"
table_recovery: "5 of 5 runs red without the preStop, in 3 min to 3 min 20 s"
blast_radius: none in the cluster; the risk is a pull request that quietly undoes scenario 013
detection: smoke workflow, step "inject - roll every pod under traffic (a release)"
recovered_by: the pull request is never merged
recovery_seconds_warm: "n/a"
measurement: "GitHub Actions runs 49909054370 (main, green) and 49916561375 (pull request #4, five attempts, all red); a throwaway three-node kind cluster for the repeated local runs; 2026-12-16"
status: measured
---

## The question

Scenario 013 found that a rolling update loses requests and fixed it with a
5 s preStop sleep. Nothing protected the fix: those three lines can be deleted
in any pull request, and every check stays green, because the rollout still
completes. Can CI inject the failure itself, and does it catch that change
every time or only when it is lucky?

## What was added

Two steps in `.github/workflows/smoke.yml`, on the throwaway cluster, both
using `scripts/measure-rollout.sh` - one request every 0.2 s through the
Service, and one failed request fails the job:

- **restart**: rolls every pod, as a release does
- **kill**: deletes one pod, as a drain or an eviction does

The script also fails when it sent too few requests. Without that guard, a
traffic loop that never ran reported `requests=0 failed=0` and passed; tested
by breaking the loop on purpose.

## What happened

On `main`, with the preStop, both were green: 193 requests and 145, 0 failed.

Then pull request #4 removed the preStop. Smoke went red and the ruleset
blocked the merge - on **one** lost request out of 181. That is too thin to
trust, so the same commit ran four more times:

| Attempt | restart: failed / requests | kill: failed / requests |
|---|---|---|
| 1 | 1 / 181 | 0 / 143 |
| 2 | 3 / 160 | 0 / 143 |
| 3 | 3 / 161 | 0 / 144 |
| 4 | 2 / 179 | 0 / 143 |
| 5 | 4 / 165 | 0 / 144 |

**restart** caught it five times out of five. **kill** caught it zero times
out of five: green, with the defect in.

So what is kill able to catch? Measured on a separate local cluster:

| Deployment | Runs of kill | Runs that lost requests |
|---|---|---|
| 3 replicas, preStop | 1 | 0 |
| 3 replicas, no preStop | 6 | 2 |
| 1 replica, preStop | 3 | 0 |
| 1 replica, no preStop | 3 | 3 |

The guess was that it would at least catch a Deployment cut down to a single
replica. It does not: the old pod keeps serving during its 5 s sleep, and here
the replacement was ready before that. It only fails reliably with both
mistakes at once, and restart already catches one of them alone: on the same
local cluster, restart without the preStop failed 3 runs out of 3.

**The kill step was removed from CI.** The mode stays in the script, for
measuring by hand.

## Lessons

**A check that is green with the defect in is worse than no check.** It costs
30 s per pull request and says "a lost pod is safe" when it did not look.
Finding that out took breaking the thing on purpose; a green run on `main`
looks exactly the same either way.

**Run the bite test more than once.** The first run was red by a single
request. Once would have proved that the gate can catch the change, not that
it does.

**Why restart is the stronger one.** It stops three pods instead of one, so
it gives the race of scenario 013 three chances per run.

**Limits.** Five runs on GitHub's runners and three locally is evidence, not a
guarantee: the gate depends on a race, and a lucky run can pass. It covers a
client inside the cluster that opens a new connection per request. A release
that answers 200 with the wrong content passes.
