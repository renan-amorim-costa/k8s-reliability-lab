// Declares the topology every script relies on. Idempotent: asserting what
// already exists with the same arguments is a no-op, so any script can call it.
//
//   orders (direct) --order--> orders.work (quorum)
//        rejected without requeue, or failed more than 3 times
//                     |
//                     v
//   orders.dlx (fanout) -----> orders.dlq   (parked for a human to look at)
const DLX = 'orders.dlx';

async function declare(ch) {
  await ch.assertExchange('orders', 'direct', { durable: true });
  await ch.assertExchange(DLX, 'fanout', { durable: true });

  await ch.assertQueue('orders.dlq', { durable: true, arguments: { 'x-queue-type': 'quorum' } });
  await ch.bindQueue('orders.dlq', DLX, '');

  await ch.assertQueue('orders.work', {
    durable: true,
    arguments: {
      'x-queue-type': 'quorum',          // replicated, the RabbitMQ 4 default for durable work
      'x-dead-letter-exchange': DLX,     // where rejected messages go instead of vanishing
      'x-delivery-limit': 3,             // counts FAILED deliveries (basic.reject, crash), not basic.nack - see consumer.js
    },
  });
  await ch.bindQueue('orders.work', 'orders', 'order');
}

module.exports = { declare };
