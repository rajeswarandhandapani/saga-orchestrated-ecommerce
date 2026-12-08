# 06 · Testing, Chaos Labs & Hero Challenges (Hero)

This chapter covers how the system is tested at every layer, hands-on failure-injection labs to run locally, and open extension challenges.

---

## 1. Automated Test Suite

### Unit Tests (No Docker / No Spring)

- `order-service`: `OrderTest` (aggregate invariants, transitions, buyer-only cancellation)
- `inventory-service`: `ReservationTest` (all-or-nothing stock reservation, commit, release)
- `payment-service`: `PaymentTest` (authorization, gateway threshold, idempotent refund & reannounce)
- `saga-orchestrator-service`: `PlaceOrderSagaTest` (full state machine spec) and `SagaDelaySettingsTest` (defaults, clamping, validation, outbox rescheduling)
- `ecommerce-ui`: `cart.store.spec.ts`, `app.spec.ts`

Run backend unit tests:

```bash
mvn test
# If your active JDK is 21 rather than 25:
mvn test "-Djava.version=21"
```

Run frontend unit tests & production build:

```bash
cd ecommerce-ui
npm test
npm run build
```

### Integration Tests (Real PostgreSQL `19.0` + Kafka `4.4.0` via Testcontainers)

Each service has a `*MessagingIntegrationTest` extending `platform-lib`'s `MessagingIntegrationTest` harness:
- `OrderMessagingIntegrationTest`
- `InventoryMessagingIntegrationTest`
- `PaymentMessagingIntegrationTest`
- `SagaMessagingIntegrationTest` (overrides `saga.delay=0s`)

They verify transactional outbox publishing, inbox deduplication on redelivered `messageId`s, and orchestrator command routing against real PostgreSQL and Kafka containers.

> **Important Build Detail:** The root `pom.xml` configures `maven-surefire-plugin` to exclude `**/*IntegrationTest.java` and does **not** configure `maven-failsafe-plugin`, so `mvn verify` currently runs unit tests only. To execute the Testcontainers integration tests explicitly (requires Docker), run:
>
> ```bash
> mvn test -Dtest=*MessagingIntegrationTest
> ```

### End-to-End Smoke Test

With the full stack running and the saga simulation delay set to `0s` (via UI or `SAGA_DELAY=0s`):

```bash
./scripts/smoke-test.sh
```

---

## 2. Hands-On Chaos & Deep-Dive Labs

### Lab A: Kill `payment-service` Mid-Saga (Timeout + Late Recovery)

Watch how Kafka buffering, outbox persistence, and `SagaTimeoutWatcher` handle a crashed downstream service:

1. Ensure the simulation delay is `0s` (or `10s`) so you don't wait longer than needed.
2. Stop `payment-service`:
   - **Linux / macOS / Git Bash:** `kill $(cat .local/pids/payment-service.pid)`
   - **Windows PowerShell:** `Stop-Process -Id (Get-Content .local\pids\payment-service.pid)`
3. Place an order for `KB-001`.
4. Watch the Order Detail page: inventory reserves stock (`InventoryReserved`), `AuthorizePayment` sits queued on `payment.commands`, and the saga stays in `AWAITING_PAYMENT`.
5. Wait until `SagaTimeoutWatcher` fires (every `10s`, checking `updatedAt < now() - (60s + stepDelay)` — i.e., **60s** at `0s` delay or **80s** at default `40s` delay). You will see `Abort requested: Timed out after ... in AWAITING_PAYMENT`.
6. Restart `payment-service`:
   - **Linux / macOS:** `./start-services.sh --skip-build`
   - **Windows PowerShell:** `.\start-all-wslc.ps1 -SkipBuild`
7. Watch `payment-service` consume the queued `AuthorizePayment` command and emit `PaymentAuthorized`. Because `abortRequested` is `true`, the orchestrator immediately compensates with `RefundPayment` → `ReleaseInventory` → `CancelOrder` (`CANCELLED`).

*(Note: After a restart, `api-gateway` may return `503` for up to ~30s until its Eureka client cache refreshes.)*

### Lab B: Kill `inventory-service` Before Checkout (Sync Dependency Trade-Off)

1. Stop `inventory-service` using its `.local/pids/inventory-service.pid`.
2. Add an item to cart and click **Place order**.
3. Result: **503 Service Unavailable** (`CatalogUnavailableException`). Because `order-service` makes a *synchronous* REST call to `GET /internal/products` to snapshot current prices, `order-service` loses availability for placing new orders whenever `inventory-service` is down. Compare this with Lab A, where `payment-service` is async and orders stay accepted!

### Lab C: Inspect Live Outbox & Inbox Tables in PostgreSQL

Connect to the orchestrator or orders database while an order is waiting in the 40-second simulation delay:

```bash
psql -h localhost -p 5433 -U sagas_user sagas       # password: sagas_pw
```

Query pending vs published messages:

```sql
SELECT id, topic, message_type, correlation_id, created_at, published_at, now()
FROM outbox_message
ORDER BY created_at DESC
LIMIT 10;
```

During the simulation delay, you will see `published_at IS NULL` and `created_at > now()`. Now click **`0s`** in the UI **Simulation delay** bar and re-run the SQL query: `OutboxPublisher.reschedulePending()` pulls `created_at` back to `now()`, and `OutboxRelay` dispatches the message within 500 ms.

You can inspect the inbox table in any service DB:

```sql
SELECT message_id, message_type, processed_at
FROM processed_message
ORDER BY processed_at DESC
LIMIT 10;
```

### Lab D: Trace One Order Across All Logs & Kafka UI

1. Place an order and grab its `correlationId` from `outbox_message` or `.local/logs/order-service.log`.
2. Grep that single correlation ID across every service log:
   - **Linux / macOS / Git Bash:** `grep "<correlation-id>" .local/logs/*.log`
   - **Windows PowerShell:** `Select-String -Path ".local\logs\*.log" -Pattern "<correlation-id>"`
3. Open **Kafka UI** (`http://localhost:8085`) → **Topics** → inspect `order.events`, `inventory.commands`, `inventory.events`, `payment.commands`, `payment.events`, and `order.commands` to view the raw JSON payloads and `messageId` / `messageType` / `correlationId` headers.

---

## 3. Hero Architecture Challenges (Extend the App)

Ready to build on top of the codebase? Try these challenges:

1. **Wire `maven-failsafe-plugin` into `pom.xml`:** Rename or configure `*MessagingIntegrationTest` under Failsafe so `mvn verify` executes both unit tests and Testcontainers integration tests cleanly.
2. **Add a Payments View in `ecommerce-ui`:** `payment-service` already exposes `GET /api/payments` and `GET /api/payments/order/{orderId}` through `api-gateway`. Display the payment authorization code, status (`AUTHORIZED` / `DECLINED` / `REFUNDED`), and detail on `OrderDetailPage` and add an `/admin/payments` view.
3. **Add a `shipping-service` Bounded Context:** Introduce a fourth bounded context (`shipping.commands` / `shipping.events`, DB `shipping`) where `PlaceOrderSaga` schedules shipment after `PaymentAuthorized` and compensates with `CancelShipment` on abort.
4. **Upgrade Passive Timeouts to Active Cancellation:** Today `SagaTimeoutWatcher` waits for a late reply before compensating. Change it so a timeout in `AWAITING_PAYMENT` immediately releases inventory and cancels the order, and teach `payment-service` to decline late `AuthorizePayment` commands for cancelled orders.
5. **Replace Polling `OutboxRelay` with Debezium CDC:** Stream `outbox_message` inserts from PostgreSQL's WAL into Kafka instead of polling every 500 ms.

---

[← Previous: 05 · Security, API & UI](05-security-api-and-frontend.md) | [Index](README.md)
