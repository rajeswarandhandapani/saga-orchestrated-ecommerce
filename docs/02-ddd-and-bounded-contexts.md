# 02 · DDD, Bounded Contexts & Ubiquitous Language (Beginner → Intermediate)

This chapter explains why the system is split into four independent services, how those contexts talk to each other, and what terms mean inside each boundary.

---

## 1. Why Split by Bounded Context?

A common microservice anti-pattern is sharing one giant `Order` or `Product` entity across every service and database. Instead, this project models **three bounded contexts** plus **one process manager (orchestrator)**. Each owns its own domain model **and its own PostgreSQL database**.

Notice how the **same word means something completely different** in each context:

| Concept | Ordering (`order-service`) | Inventory (`inventory-service`) | Payments (`payment-service`) | Orchestration (`saga-orchestrator-service`) |
|---|---|---|---|---|
| **Product** | Doesn't exist as an entity: only `sku`, `productName`, and a **unit price snapshot** on `OrderLine` | `Product` (catalogue, description, list `Price`) and `StockItem` (`onHand` / `reserved`) | Doesn't exist | Doesn't exist (copies `sku` + `quantity` lines for reservation) |
| **Order** | `Order` aggregate root (`lines`, `total`, `status`, `cancellationRequested`) | `Reservation` keyed by `orderId`: "units held for one order" | `Payment` keyed by `orderId`: "one charge attempt for an amount" | `SagaInstance` keyed by `orderId`: progress & audit trail of `PlaceOrder` |
| **Customer** | `CustomerId` value object (Keycloak `sub`) | Doesn't exist | `customerId` string recorded on the `Payment` | Copied from `OrderPlaced` to forward to `AuthorizePayment` |
| **Money** | `order.domain.Money` (adds, multiplies by quantity, currency match) | `inventory.domain.Price` (non-negative price) | `payment.domain.Money` (must be strictly `> 0`) | Plain `BigDecimal total` + `String currency` |

The **only code shared** across services is:
- `messaging-contracts/`: the **Published Language** (command/event Java records and topic names).
- `platform-lib/`: pure technical plumbing (outbox, inbox, correlation ID, Keycloak JWT conversion, error handling).

---

## 2. Context Map

```mermaid
flowchart LR
    UI["Angular SPA (:4300)"] -->|JWT| GW["API Gateway (:9000)"]
    GW --> ORD
    GW --> INV
    GW --> PAY
    GW --> SAGA

    subgraph ORD["Ordering context (order-service, db: orders)"]
        O1["Order aggregate, OrderLine, Money, CustomerId"]
    end
    subgraph INV["Inventory context (inventory-service, db: inventory)"]
        I1["Product, StockItem, Reservation"]
    end
    subgraph PAY["Payments context (payment-service, db: payments)"]
        P1["Payment aggregate, PaymentGateway port"]
    end
    subgraph SAGA["Orchestration (saga-orchestrator-service, db: sagas)"]
        S1["PlaceOrderSaga, SagaInstance"]
    end

    ORD -- "sync REST (Customer/Supplier + ACL -> OHS /internal/products)" --> INV
    ORD -. "order.events (OrderPlaced, ...)" .-> SAGA
    SAGA -. "inventory.commands" .-> INV
    INV -. "inventory.events" .-> SAGA
    SAGA -. "payment.commands" .-> PAY
    PAY -. "payment.events" .-> SAGA
    SAGA -. "order.commands" .-> ORD
```

- **Solid line:** synchronous HTTP (`order-service` → `inventory-service` price lookup before creating an order).
- **Dotted lines:** asynchronous Kafka commands and events written via the transactional outbox.

### Context Relationships in Code

| Upstream → Downstream | DDD Pattern | Where in Code |
|---|---|---|
| Inventory → Ordering | **Customer / Supplier** + **Open Host Service (OHS)** on Inventory, **Anti-Corruption Layer (ACL)** on Ordering | `inventory-service/.../interfaces/rest/InternalProductController.java`, `order-service/.../infrastructure/catalog/InventoryPriceCatalog.java` |
| All contexts ↔ Orchestrator | **Published Language** (logical `messageType` headers + immutable JSON records) | `messaging-contracts/` (`Topics.java`, `MessageTypes.java`) |
| Keycloak → Every service | **Conformist** (we adopt Keycloak's `sub` as `CustomerId` and `realm_access.roles` as `ROLE_*` as-is) | `platform-lib/.../security/KeycloakJwt.java`, `platform-lib/.../security/CurrentUser.java` |

---

## 3. Ubiquitous Language

Terms are scoped **per context**. If a term isn't listed for a context, that context does not use it.

### Ordering (`order-service`)
- **Order**: A customer's request to buy lines. The aggregate root.
- **Order line**: `sku`, `productName`, `quantity`, and **unit price snapshot** (`Money`). Immutable once the order is placed.
- **Place order**: Fetches current prices synchronously from Inventory (`PriceCatalog`), validates invariants, creates a `PENDING` order, and writes `OrderPlaced` to the outbox.
- **PENDING / CONFIRMED / REJECTED / CANCELLED**: The `OrderStatus` lifecycle. Only `PENDING` can transition; repeating the same final transition is an idempotent no-op.
- **Request cancellation**: Captures the buyer's *intent* to cancel (`cancellationRequested = true`, emits `OrderCancellationRequested`). The order remains `PENDING` until the saga finishes unwinding.

### Inventory (`inventory-service`)
- **SKU**: Identity value object of a sellable item (`Sku`).
- **On hand**: Physical units in the warehouse (`StockItem.onHand`).
- **Reserved**: Units currently promised to in-flight orders (`StockItem.reserved`).
- **Available**: `onHand - reserved`.
- **Reservation**: Units held for one `orderId`, **all lines or none**. Lifecycle: `RESERVED` → `COMMITTED` (deducts `onHand` and `reserved`) or `RELEASED` (reduces `reserved` back to available).
- **Restock**: Admin action adding positive units to `onHand`.

### Payments (`payment-service`)
- **Payment**: One attempt to charge an order's total. Lifecycle: `AUTHORIZED` → `REFUNDED`, or `DECLINED`.
- **Payment gateway**: External PSP port (`PaymentGateway`), implemented here by `FakePaymentGateway`, which declines any amount strictly greater than `payments.gateway.decline-above` (`1000.00` by default).
- **Refund**: Semantic compensation for an `AUTHORIZED` payment.

### Orchestration (`saga-orchestrator-service`)
- **Saga**: A long-running `PlaceOrder` process coordinated across contexts without a distributed transaction (`SagaInstance`).
- **Command**: Imperative instruction sent to one owning context (`ReserveInventory`, `AuthorizePayment`, `ConfirmOrder`, ...).
- **Event**: Fact published by the context that owns it (`OrderPlaced`, `InventoryReserved`, `PaymentDeclined`, ...).
- **Compensation**: Semantic undo of a previously committed step (`ReleaseInventory`, `RefundPayment`).
- **Abort**: Flag (`abortRequested`) meaning "unwind at the next reply". Set by customer cancellation or step timeout (`SagaTimeoutWatcher`).
- **Simulation delay**: Configurable learning delay (`saga.delay`, 40s default) applied between non-final saga transitions via delayed outbox timestamps.
- **COMPLETED / REJECTED / COMPENSATED / CANCELLED**: The saga's final states (detailed in [03 · Saga Orchestration](03-saga-orchestration.md)).

### Platform (Technical, Not Domain)
- **Outbox**: `outbox_message` table written inside the same transaction as domain state changes; `OutboxRelay` publishes ready rows to Kafka.
- **Inbox**: `processed_message` table storing handled `messageId`s in the same transaction as processing so Kafka redeliveries are skipped.
- **Correlation id**: Single trace UUID (`X-Correlation-Id` / MDC `correlationId` / Kafka header) that follows one HTTP request across sync REST calls and every Kafka hop.

---

## 4. Hexagonal Architecture & Aggregate Invariants

### Package Structure

Every **domain service** (`order-service`, `inventory-service`, `payment-service`) follows the same four-layer hexagonal package layout:

```text
domain/          aggregates, value objects, domain events, repository ports (plain Java, no Spring/JPA)
application/     use cases & command handlers; translates domain events <-> integration events (outbox)
infrastructure/  JPA entities/adapters, REST clients (ACL), payment gateway adapter
interfaces/      REST controllers, Spring Security config, Kafka listeners
```

`saga-orchestrator-service` follows the same separation of concerns, except it intentionally names its core package **`model/`** instead of `domain/`—because `PlaceOrderSaga` and `SagaInstance` form a **process manager**, not a business domain aggregate.

### Core Domain Rules Enforced in Code

- **`Order` (`order-service/.../domain/Order.java`):**
  - Requires at least 1 line, each SKU at most once per order, and all lines in the same currency.
  - **Buyer-only cancellation:** `requestCancellation(requester)` verifies `customerId.equals(requester)`. Even an `ADMIN` cannot cancel someone else's order via this endpoint (throws `DomainException` → `409 Conflict`).
- **`StockItem` & `Reservation` (`inventory-service/.../domain/`):**
  - `StockItem` enforces `0 <= reserved <= onHand`. `StockItemEntity` uses `@Version` for optimistic locking when concurrent orders race for the same SKU.
  - `Reservation.place(...)` checks all requested SKUs first and reserves **all lines or none**. Modifying multiple `StockItem` rows in one local transaction is a conscious design choice because they share the Inventory context and database.
- **`Payment` (`payment-service/.../domain/Payment.java`):**
  - `Money` must be strictly positive (`> 0`).
  - `Payment.reannounce()` re-emits `PaymentAuthorized` or `PaymentDeclined` if `AuthorizePayment` is redelivered (or `PaymentDeclined("Payment already refunded")` if already refunded).
  - `Payment.refund(...)` transitions `AUTHORIZED` → `REFUNDED` and always emits `PaymentRefunded` (even if the payment was declined or already refunded, keeping compensation idempotent).

---

## 5. How This Project Evolved From a Monolithic-Shared-DB Style

| Classic Shared-Model Banking Style | This Project |
|---|---|
| JPA entities shared by every service via a common entity library | Each context owns its own domain model and JPA entities; only `messaging-contracts` records are shared |
| One database shared by all services | Four isolated PostgreSQL databases (`orders`, `inventory`, `payments`, `sagas`) with separate credentials |
| `ddl-auto: update` | Versioned Flyway SQL migrations (`V1__outbox_and_inbox.sql`, `V2__...`, `V3__...`) with `hibernate.ddl-auto: validate` |
| Direct broker send right after DB commit (dual write) | Transactional outbox + idempotent inbox |
| Saga state scattered across listener classes | One pure explicit transition machine (`PlaceOrderSaga`), unit-tested without Spring |

---

[← Previous: 01 · Getting Started](01-getting-started.md) | [Index](README.md) | [Next: 03 · Saga Orchestration →](03-saga-orchestration.md)
