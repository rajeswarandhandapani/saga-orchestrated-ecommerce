# 03 · Saga Orchestration: The `PlaceOrder` State Machine (Intermediate)

This chapter covers how `saga-orchestrator-service` coordinates the multi-service `PlaceOrder` workflow, handles failures and cancellations, manages timeouts, and schedules the configurable simulation delay.

---

## 1. Why Orchestration & Pure State Machine Design

In **choreography**, services react directly to each other's events without a central coordinator—great for simple flows, harder to reason about once compensations, cancellations, and timeouts enter the picture.

In **orchestration**, one component (`saga-orchestrator-service`) owns the end-to-end process state:
- Participants (`order-service`, `inventory-service`, `payment-service`) know nothing about the saga or about each other's async steps. They simply execute commands on `*.commands` and announce facts on `*.events`.
- Inside `saga-orchestrator-service`, all transition rules live in one pure, framework-free class: `PlaceOrderSaga` (`saga-orchestrator-service/.../model/PlaceOrderSaga.java`).
- `SagaCoordinator` (`.../application/SagaCoordinator.java`) is the thin imperative shell: load `SagaInstance` → call `PlaceOrderSaga.start` / `PlaceOrderSaga.on` → save state → append commands to the outbox.

Because `PlaceOrderSaga` has no Spring, Kafka, or JPA dependencies, `PlaceOrderSagaTest` tests every transition in milliseconds.

---

## 2. Complete State Machine

```mermaid
stateDiagram-v2
    [*] --> AWAITING_RESERVATION: "OrderPlaced / ReserveInventory"
    AWAITING_RESERVATION --> AWAITING_PAYMENT: "InventoryReserved / AuthorizePayment"
    AWAITING_RESERVATION --> REJECTED: "InventoryRejected / RejectOrder"
    AWAITING_RESERVATION --> CANCELLED: "InventoryRejected [abort] / CancelOrder"

    AWAITING_PAYMENT --> COMPLETED: "PaymentAuthorized / CommitReservation + ConfirmOrder"
    AWAITING_PAYMENT --> AWAITING_RELEASE: "PaymentDeclined / ReleaseInventory (comp)"
    AWAITING_RELEASE --> COMPENSATED: "InventoryReleased / RejectOrder"

    AWAITING_RESERVATION --> AWAITING_RELEASE: "InventoryReserved [abort] / ReleaseInventory (comp)"
    AWAITING_PAYMENT --> AWAITING_REFUND: "PaymentAuthorized [abort] / RefundPayment (comp)"
    AWAITING_REFUND --> AWAITING_RELEASE: "PaymentRefunded / ReleaseInventory (comp)"
    AWAITING_RELEASE --> CANCELLED: "InventoryReleased [abort] / CancelOrder"
```

- `(comp)` = compensating command (`SagaStep.compensation = true`, highlighted in red in the UI).
- `[abort]` = `saga.abortRequested == true`, set either when the customer sends `OrderCancellationRequested` or when `SagaTimeoutWatcher` flags a timed-out waiting saga.
- **Non-final states:** `AWAITING_RESERVATION`, `AWAITING_PAYMENT`, `AWAITING_REFUND`, `AWAITING_RELEASE`.
- **Final states (`SagaState.isFinal() == true`):** `COMPLETED`, `REJECTED`, `COMPENSATED`, `CANCELLED`.
- Any informational event (`OrderConfirmed`, `OrderRejected`, `OrderCancelled`, `ReservationCommitted`, `OrderPlaced`) or any event arriving after a final state is logged in the timeline with detail `"no action"`.

---

## 3. Happy Path, Message by Message

```mermaid
sequenceDiagram
    autonumber
    participant UI as "Angular UI"
    participant O as "order-service"
    participant S as "saga-orchestrator"
    participant I as "inventory-service"
    participant P as "payment-service"

    UI->>O: "POST /api/orders (JWT)"
    O->>I: "GET /internal/products?skus=... (sync REST + JWT)"
    I-->>O: "Price quotes"
    O-->>UI: "202 Accepted (Order status: PENDING)"
    O--)S: "OrderPlaced (order.events)"
    Note over S: "Wait stepDelay (20s default)"
    S--)I: "ReserveInventory (inventory.commands)"
    I--)S: "InventoryReserved (inventory.events)"
    Note over S: "Wait stepDelay (20s default)"
    S--)P: "AuthorizePayment (payment.commands)"
    P--)S: "PaymentAuthorized (payment.events)"
    S--)I: "CommitReservation (inventory.commands, immediate)"
    S--)O: "ConfirmOrder (order.commands, immediate)"
    I--)S: "ReservationCommitted (logged: no action)"
    O--)S: "OrderConfirmed (logged: no action)"
    UI->>O: "GET /api/orders/{id} (1s polling) -> CONFIRMED"
```

Notice that `OrderDetailPage` in `ecommerce-ui` polls both `/api/orders/{id}` and `/api/sagas/order/{id}` every 1 second until the order is non-`PENDING`, the saga reaches a final state, **and** the final informational steps (`OrderConfirmed` + `ReservationCommitted` for `COMPLETED`, `OrderRejected` for `REJECTED`/`COMPENSATED`, or `OrderCancelled` for `CANCELLED`) appear in `saga.steps`.

---

## 4. Failure, Cancellation & Timeout Flows

### Scenario A: Insufficient Stock (`REJECTED`)
1. `OrderPlaced` → `ReserveInventory`.
2. `inventory-service` finds insufficient stock for at least one SKU and emits `InventoryRejected(orderId, reason)`.
3. Since no reservation was created, no compensation is needed: `PlaceOrderSaga` moves straight to `REJECTED` and sends `RejectOrder(orderId, reason)`.

### Scenario B: Payment Declined (`COMPENSATED`)
1. Inventory already succeeded (`InventoryReserved` → stock is now **reserved**).
2. `FakePaymentGateway` declines any order total strictly above `1000.00` (`PaymentDeclined`).
3. `PlaceOrderSaga` enters `AWAITING_RELEASE` and emits the compensating command `ReleaseInventory(orderId, reason)`.
4. Once `InventoryReleased` returns, stock is freed and the saga moves to `COMPENSATED`, sending `RejectOrder(orderId, failureReason)`.

### Scenario C: Customer Cancellation (`CANCELLED` or Ignored)
`order-service` only accepts `POST /api/orders/{id}/cancel` from the buyer while `Order.status == PENDING`, emitting `OrderCancellationRequested`. What happens next depends on where the saga is:
- **During `AWAITING_RESERVATION` or `AWAITING_PAYMENT`:** `PlaceOrderSaga.abort` sets `abortRequested = true` and records a `NOTE` step (`"Abort requested: Cancelled by customer - will unwind at next reply"`). The saga does **not** interrupt an in-flight command; instead, when the reply arrives:
  - If `InventoryRejected` arrives → moves straight to `CANCELLED` + `CancelOrder`.
  - If `InventoryReserved` arrives → compensates via `ReleaseInventory` (`AWAITING_RELEASE`) → `CancelOrder`.
  - If `PaymentAuthorized` arrives → compensates in reverse order: `RefundPayment` (`AWAITING_REFUND`) → `ReleaseInventory` (`AWAITING_RELEASE`) → `CancelOrder`.
- **After a final state (e.g., `COMPLETED`):** `PlaceOrderSaga.abort` records a `NOTE` (`"Abort ignored: Cancelled by customer - saga already COMPLETED"`). Because `Order` and `SagaInstance` are eventually consistent, a customer can occasionally click Cancel during the brief milliseconds after `PaymentAuthorized` was processed by the orchestrator but before `ConfirmOrder` is processed by `order-service`.

### Scenario D: Step Timeout (`SagaTimeoutWatcher`)
`SagaTimeoutWatcher` (`saga-orchestrator-service/.../application/SagaTimeoutWatcher.java`) runs every **10 seconds** (`@Scheduled(fixedDelay = 10_000)`):
- It only inspects sagas in `AWAITING_RESERVATION` or `AWAITING_PAYMENT` where `abortRequested == false`.
- The effective deadline is:
  $$\text{effectiveTimeout} = \text{saga.step-timeout (60s)} + \text{delaySettings.stepDelay()}$$
  With the default `saga.delay=40s` (`stepDelay = 20s`), a saga times out after **80 seconds** without a reply.
- When triggered, it calls `PlaceOrderSaga.abort(saga, "Timed out after ...")`. Compensation executes automatically when the late reply eventually arrives (for example, after a crashed participant restarts).

---

## 5. How the Configurable Simulation Delay Works

To make the asynchronous workflow easy to observe and cancel during learning:

1. **Startup default (`application.yml`):** `saga.delay: ${SAGA_DELAY:40s}` sets the initial total delay (clamped to `0–300` seconds by `SagaDelaySettings`).
2. **Step split:** `SagaDelaySettings.stepDelay()` divides the total delay across `MAIN_STEPS = 2` (`40s` total → `20s` per step).
3. **Non-blocking scheduling (`SagaCoordinator.dispatch`):**
   - For **non-final** saga states (`AWAITING_RESERVATION`, `AWAITING_PAYMENT`, `AWAITING_REFUND`, `AWAITING_RELEASE`), commands are appended to the outbox with `delaySettings.stepDelay()`.
   - For **final** saga states (`COMPLETED`, `REJECTED`, `COMPENSATED`, `CANCELLED`), commands (`CommitReservation`, `ConfirmOrder`, `RejectOrder`, `CancelOrder`) are dispatched with `Duration.ZERO` so the final status lands right away.
4. **Live UI adjustment (`GET` / `PUT /api/sagas/config/delay`):**
   - Any authenticated user can change `delaySeconds` (`0..300`) via `<app-saga-delay-control />` in the UI.
   - `SagaDelaySettings.updateDelaySeconds` updates the in-memory `AtomicInteger` and calls `OutboxPublisher.reschedulePending(stepDelay)` so any unpublished commands already waiting in `outbox_message` have their `created_at` pulled forward immediately if you lowered the delay.

---

## 6. Published Language (`messaging-contracts`)

All 20 messages extend `Message` (`UUID orderId()`), partitioned into `Command` and `Event`. The wire header `messageType` uses the Java simple class name registered in `MessageTypes.java`:

| Topic | Commands (`→`) | Events (`←`) |
|---|---|---|
| `order.commands` | `ConfirmOrder(orderId)`, `RejectOrder(orderId, reason)`, `CancelOrder(orderId, reason)` | — |
| `order.events` | — | `OrderPlaced(orderId, customerId, lines, total, currency)`, `OrderCancellationRequested(orderId)`, `OrderConfirmed(orderId)`, `OrderRejected(orderId, reason)`, `OrderCancelled(orderId, reason)` |
| `inventory.commands` | `ReserveInventory(orderId, lines)`, `CommitReservation(orderId)`, `ReleaseInventory(orderId, reason)` | — |
| `inventory.events` | — | `InventoryReserved(orderId)`, `InventoryRejected(orderId, reason)`, `ReservationCommitted(orderId)`, `InventoryReleased(orderId)` |
| `payment.commands` | `AuthorizePayment(orderId, customerId, amount, currency)`, `RefundPayment(orderId, reason)` | — |
| `payment.events` | — | `PaymentAuthorized(orderId, paymentId)`, `PaymentDeclined(orderId, reason)`, `PaymentRefunded(orderId)` |

---

[← Previous: 02 · DDD & Bounded Contexts](02-ddd-and-bounded-contexts.md) | [Index](README.md) | [Next: 04 · Reliability & Messaging →](04-reliability-and-messaging.md)
