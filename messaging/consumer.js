// Consumes orders.work with manual acks and a bounded prefetch.
//   valid    -> ack
//   poison   -> nack without requeue: straight to the DLQ (retrying cannot fix it)
//   flaky    -> nack with requeue: retried until x-delivery-limit dead-letters it
// Usage: node consumer.js [prefetch]
const amqp = require('amqplib');
const { declare } = require('./topology');

const prefetch = Number(process.argv[2] || 10);
const seen = { ack: 0, dlq: 0, retry: 0 };

(async () => {
  const conn = await amqp.connect(process.env.AMQP_URL || 'amqp://localhost');
  const ch = await conn.createChannel();
  await declare(ch);
  await ch.prefetch(prefetch);   // at most N unacked messages in flight for this consumer

  await ch.consume('orders.work', (msg) => {
    let order;
    try {
      order = JSON.parse(msg.content.toString());
    } catch {
      seen.dlq++; ch.nack(msg, false, false); return;
    }
    const attempt = msg.properties.headers['x-delivery-count'] || 0;
    if (order.poison) {
      seen.dlq++;
      console.log(`order ${order.id}: poison, dead-lettered`);
      ch.nack(msg, false, false);
    } else if (order.flaky) {
      seen.retry++;
      console.log(`order ${order.id}: failed, requeue (previous deliveries: ${attempt})`);
      ch.nack(msg, false, true);
    } else {
      seen.ack++;
      ch.ack(msg);
    }
  }, { noAck: false });

  console.log(`consuming orders.work with prefetch=${prefetch}; Ctrl+C to stop`);
  process.on('SIGINT', async () => {
    console.log('totals', seen);
    await conn.close();
    process.exit(0);
  });
})().catch((err) => { console.error(err); process.exit(1); });
