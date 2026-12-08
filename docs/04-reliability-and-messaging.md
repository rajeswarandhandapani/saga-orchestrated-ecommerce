# 04 · Reliability, Messaging & Data Isolation (Advanced)

This chapter explains the technical patterns in `platform-lib` and `infra/` that keep four separate databases and Kafka consistent without distributed (2PC) transactions.

---

## 1. Solving Dual Writes: The Transactional Outbox

If a service commits a database change and then calls `kafkaTemplate.send(...)`, two failure modes break consistency:
- DB commit succeeds, then the process crashes before Kafka send completes → **lost message**.
- Kafka send succeeds, then DB transaction rolls back → **phantom message** for something that never happened.

### How `OutboxPublisher` & `OutboxRelay` Solve This

1. **Same-transaction write (`OutboxPublisher`):**
   - Annotated with `@Transactional(propagation = Propagation.MANDATORY)` so it **cannot** be called outside an active business transaction.
   - Inserts a row into `outbox_message` in the service's own PostgreSQL database in the exact same transaction as the aggregate (`Order`, `Reservation`, `Payment`, or `SagaInstance`).
   - `append(topic, message, delay)` sets `created_at = now() + (? * interval '1 millisecond')`, enabling non-blocking delayed publishing for the saga simulation delay.
2. **Polling relay (`OutboxRelay`):**
   - Runs every `${platform.outbox.poll-interval:500ms}` (`@Scheduled`).
   - Selects up to 100 ready rows:
     ```sql
     SELECT id, topic, message_key, message_type, payload, correlation_id
     FROM outbox_message
     WHERE published_at IS NULL AND created_at <= now()
     ORDER BY created_at LIMIT 100
     FOR UPDATE SKIP LOCKED
     ```
   - `FOR UPDATE SKIP LOCKED` allows multiple replicas of a service to run relays concurrently without publishing the same row twice.
   - Publishes synchronously (`kafka.send(record).get(10, TimeUnit.SECONDS)`) with headers `messageId`, `messageType`, and `correlationId`, then stamps `published_at = now()`.
   - Stops the batch on the first send error so later messages for the same order aren't published out of order.
3. **Housekeeping:** `OutboxRelay.purgePublished()` runs hourly and deletes published rows older than 1 day.

---

## 2. Handling Duplicates: Two-Layer Idempotency

Because the outbox relay commits `published_at` *after* sending to Kafka, a crash in between causes **at-least-once delivery** (the same message can arrive twice). Every listener handles this at two levels:

### Layer 1: Technical Inbox (`IdempotentMessageHandler` + `InboxGuard`)
Every `@KafkaListener` delegates directly to `IdempotentMessageHandler.handle(record, handler)`:
1. `MessageCodec` decodes the JSON payload using `messageType` from `MessageTypes` and extracts `messageId` and `correlationId`.
2. Sets `MDC` `correlationId` for logging.
3. Opens one `TransactionTemplate` transaction and calls `InboxGuard.firstTime(messageId, messageType)`:
   ```sql
   INSERT INTO processed_message (message_id, message_type) VALUES (?, ?)
   ON CONFLICT (message_id) DO NOTHING
   ```
4. If `0` rows were inserted, the message was already processed—the handler logs and skips it.
5. If `1` row was inserted, the business handler runs and appends any reply commands/events to `outbox_message` inside **the same database transaction**. If anything throws, the inbox insert, domain update, and outbox insert all roll back together.

### Layer 2: Business-Level Idempotency
Even if a new message ID arrives for an already-completed operation (such as a retried command), the domain handlers stay safe:
- `OrderingService` / `Order.transitionTo`: repeating `confirm()`, `reject()`, or `cancel()` to the same final state is a no-op (`false`, no duplicate event).
- `InventoryCommandHandler.reserve`: if a `Reservation` for `orderId` already exists, re-emits `InventoryReserved` (or `InventoryRejected` if already `RELEASED`).
- `InventoryCommandHandler.release` & `PaymentCommandHandler.refund`: compensating for a missing reservation or missing/declined payment still publishes `InventoryReleased` / `PaymentRefunded` so a saga waiting on compensation never stalls.
- `SagaCoordinator`: ignores duplicate `OrderPlaced` if a `SagaInstance` for `orderId` already exists.

---

## 3. Kafka Partitioning, Ordering, Locking & Dead-Letter Topics

| Concern | Solution in Code |
|---|---|
| **Per-order ordering** | Every outbox message uses `message.orderId().toString()` as the Kafka record key. All 6 topics (`Topics.ALL`) are created by `PlatformAutoConfiguration.ecommerceTopics()` with **3 partitions** and **1 replica**, so all messages for a single `orderId` land on the same partition in order. |
| **Broker durability** | All services configure `spring.kafka.producer.acks: all` and consumers start at `auto-offset-reset: earliest`. |
| **Concurrent stock races** | `StockItemEntity` (as well as `OrderEntity`, `ReservationEntity`, `PaymentEntity`, `SagaInstance`) uses JPA `@Version` optimistic locking. If two orders race for the last unit of a SKU, the losing transaction rolls back and Kafka retries it. |
| **Poison messages** | `PlatformAutoConfiguration.kafkaErrorHandler` configures `DefaultErrorHandler` with `FixedBackOff(1000L, 3)` (3 retries, 1s apart) and a `DeadLetterPublishingRecoverer` that routes permanently failing records to `<topic>-dlt` instead of wedging the partition. |

---

## 4. Database-per-Service & Flyway Schema Ownership

All 4 databases live in one PostgreSQL `19.0` instance (port `5433`, initialized by `infra/postgres/init.sql`), each with its own schema, database user, and `hibernate.ddl-auto: validate`:

| Service | Database | Credentials | Flyway Locations | Domain Tables (plus `outbox_message` & `processed_message` from `platform`) |
|---|---|---|---|---|
| `order-service` | `orders` | `orders_user` / `orders_pw` | `platform`, `orders` | `orders`, `order_line` |
| `inventory-service` | `inventory` | `inventory_user` / `inventory_pw` | `platform`, `inventory` | `product`, `stock_item`, `reservation`, `reservation_line` |
| `payment-service` | `payments` | `payments_user` / `payments_pw` | `platform`, `payments` | `payment` |
| `saga-orchestrator-service` | `sagas` | `sagas_user` / `sagas_pw` | `platform`, `sagas` | `saga_instance`, `saga_line`, `saga_step` |

Key constraints enforced at the SQL level:
- `stock_item` checks `on_hand >= 0` and `reserved >= 0 AND reserved <= on_hand` (`inventory/.../V2__inventory_schema.sql`).
- `payment` enforces `UNIQUE (order_id)` (`payments/.../V2__payment_schema.sql`) — at most one payment per order.
- `outbox_message` uses partial index `ix_outbox_unpublished ON outbox_message (created_at) WHERE published_at IS NULL` (`platform/.../V1__outbox_and_inbox.sql`), keeping scheduled-delay polling fast.

---

## 5. Known Simplifications & Production Trade-Offs

This project deliberately simplifies a few production concerns to keep the code readable:
- **One payment per order, authorize-only:** No partial captures, split tenders, or separate `Authorize` → `Capture` / `Void` steps.
- **Passive timeout flagging:** `SagaTimeoutWatcher` flags `abortRequested = true` and compensates only when the late reply arrives. A production orchestrator might emit active compensations immediately while teaching participants to reject late commands.
- **Polling outbox relay (500 ms):** Log-based CDC (such as Debezium reading the Postgres WAL) avoids polling overhead and reduces latency at high throughput.
- **Single-node infra:** Kafka runs with 1 broker (`replicas(1)`) and Postgres runs as one instance with 4 logical databases; in production, each context would own a separate database cluster/instance.

---

[← Previous: 03 · Saga Orchestration](03-saga-orchestration.md) | [Index](README.md) | [Next: 05 · Security, API & UI →](05-security-api-and-frontend.md)
