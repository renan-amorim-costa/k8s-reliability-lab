---
id: "006"
title: A message that can never succeed - does it block the queue?
table_broke: "one consumer spinning forever (38,509 redeliveries)"
table_recovered_by: "`basic.reject` + delivery limit + dead-letter exchange"
table_recovery: "n/a"
blast_radius: one consumer spinning on two messages forever (run 1 - 38,509 redeliveries); the rest of the queue kept flowing
detection: node messaging/queue-depth.js (exit 2 when the DLQ is not empty)
recovered_by: nack without requeue + dead-letter exchange for poison; basic.reject + x-delivery-limit 3 for the retry loop
recovery_seconds_warm: "n/a"
measurement: "consumer log + queue-depth.js + rabbitmqctl list_queues; run 1 (basic.nack) looped 38,509 times, run 2 (basic.reject) dead-lettered after 4 failed deliveries"
status: measured
---

## The question

A malformed message that is requeued on failure comes straight back to the
consumer, forever. Does the topology park it where a human can see it, and does
a message that keeps failing stop being retried?

## What to do

```powershell
cd messaging
docker compose up -d
docker compose ps                               # wait for healthy
npm install
node consumer.js                                # terminal 1
node producer.js 20 7 9                         # terminal 2: 20 orders, every 7th poison, every 9th flaky
node queue-depth.js 100 0                       # ALERT on orders.dlq, exit code 2
echo $LASTEXITCODE
docker exec lab-rabbitmq rabbitmqctl list_queues name type messages_ready messages_unacknowledged
```

Expected: orders 7 and 14 dead-lettered at once (poison); order 9 and 18
retried until the delivery limit and then dead-lettered; the other 16 acked.

## What the broker did

### Run 1 - 2026-12-16, `rabbitmq:4-management` (RabbitMQ 4.4.2), consumer requeuing with `basic.nack`

The producer published and confirmed all 20. The consumer printed the same two
lines in a loop until it was stopped by hand:

```
order 18: failed, requeue (previous deliveries: 0)
order 9: failed, requeue (previous deliveries: 0)
...
totals { ack: 16, dlq: 2, retry: 38509 }
```

- The 16 valid orders were acked and the 2 poison orders (7 and 14) were rejected
  without requeue, as expected.
- Orders 9 and 18 were redelivered **38,509 times** in a few minutes, and
  `x-delivery-count` stayed at **0** on every delivery. The `x-delivery-limit: 3`
  never fired. The queue was not blocked (prefetch 10, the other orders went
  through), but one consumer spent its time spinning on two messages.
- `node queue-depth.js 100 0`, run right after the producer, reported
  `orders.dlq ready=0` and exit code 0, although the consumer had already
  dead-lettered 2 messages. Probable cause (not yet checked): the management API
  serves statistics sampled every few seconds, so a check run immediately after
  the event can read the state before it.

**Why.** From RabbitMQ 4.3, quorum queues keep two counters. `acquired-count`
goes up every time a message is handed back to the queue; `delivery-count` goes
up only when the return counts as a **failed** delivery, and the delivery limit
compares against `delivery-count`. AMQP 0.9.1 `basic.nack` with requeue does not
count as a failure; `basic.reject` and a consumer crash do. The 4.3 docs say it
directly: consumers that use `basic.nack` with requeue and rely on the delivery
limit "should switch to `basic.reject`. Otherwise such messages can be
redelivered indefinitely."
Sources: [RabbitMQ 4.3 release](https://www.rabbitmq.com/blog/2026/04/23/rabbitmq-4.3-release),
[Quorum queues, 4.3 docs](https://www.rabbitmq.com/docs/4.3/quorum-queues).

**Change.** `consumer.js` now requeues with `basic.reject` by default and logs
both headers (`x-delivery-count` = failed, `x-acquired-count` = acquired).
`node consumer.js 10 nack` still reproduces run 1.

### Run 2 - same day, same broker, consumer requeuing with `basic.reject`

Both queues purged, 20 orders published again, then the consumer started:

```
order 7: poison, dead-lettered
order 9: failed, reject requeue (failed: 0, acquired: 0)
order 14: poison, dead-lettered
order 18: failed, reject requeue (failed: 0, acquired: 0)
order 9: failed, reject requeue (failed: 1, acquired: 1)
order 18: failed, reject requeue (failed: 1, acquired: 1)
order 9: failed, reject requeue (failed: 2, acquired: 2)
order 18: failed, reject requeue (failed: 2, acquired: 2)
order 9: failed, reject requeue (failed: 3, acquired: 3)
order 18: failed, reject requeue (failed: 3, acquired: 3)
```

and then silence. Ten seconds later:

```
ALERT orders.dlq    ready=4 unacked=0 consumers=0
ok    orders.work   ready=0 unacked=0 consumers=1
exit code 2

rabbitmqctl list_queues:  orders.work  quorum  0  0
                          orders.dlq   quorum  4  0
```

- Orders 9 and 18 were tried four times each (failed count 0, 1, 2, 3). The
  fourth rejection took the failed count to 4, past `x-delivery-limit: 3`, and
  the broker dead-lettered them. The loop that ran 38,509 times in run 1 stopped
  after 8 retries.
- The DLQ holds exactly the 4 messages it should: 7 and 14 (poison) and 9 and
  18 (retries exhausted). `orders.work` is empty, so the other 16 were acked.
  The consumer was not stopped with Ctrl+C in this run, so the 16 comes from the
  queue counts, not from the consumer's own totals line.
- The alert fired: `ALERT orders.dlq`, exit code 2, matching `rabbitmqctl`.

The order of the log lines is worth a look: `order 7` and `order 9` printed
before the "consuming" banner. The 20 messages were already waiting when the
consumer connected, so the broker started delivering the moment `consume` was
registered, before the next line of the script ran.

## Lesson

**A retry limit you have not watched fire is a hope, not a control.** The
topology had a DLX and `x-delivery-limit: 3` from the start and looked correct
on paper. On RabbitMQ 4.4.2 it did nothing for 38,509 redeliveries, because the
consumer returned messages with `basic.nack`, which the broker no longer counts
as a failure. The fix was one call (`basic.reject`), but it was only found by
running the failure on purpose and reading the counter on every delivery.

**Read both counters.** `x-delivery-count` is what the limit enforces;
`x-acquired-count` is how many times the message was handed out. If the second
climbs and the first does not, the limit will never fire. That is a dashboard
query, not something to discover in an incident.

**Poison and transient are different failures.** A message that can never
succeed (7, 14) goes to the DLQ at once: retrying cannot fix it, it only burns
the consumer. A message that might succeed later (9, 18) earns a bounded number
of tries. The consumer decides which is which; the broker only enforces the
bound.

**An alert read seconds after the event can be stale.** Run 1's check, taken
right after publishing, said the DLQ was empty when it already held 2. The
same check minutes later, and run 2's check after a 10-second wait, were right.
An alert on DLQ depth needs a `for:` window measured in sampling intervals, not
a single reading.

**Next:** retries here happen back to back. RabbitMQ 4.3+ can space them out
on the queue itself (`x-delayed-retry-type`, `-min`, `-max`), which is the
difference between hammering a dependency that is down and giving it room to
come back. Not measured yet.
