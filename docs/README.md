# Learning Path: Saga-Orchestrated E-Commerce (Beginner to Hero)

Welcome to the **Saga-Orchestrated E-Commerce** guide. This repository is a hands-on learning project for **Domain-Driven Design (DDD)**, **bounded contexts**, and the **orchestrated saga** pattern across independent microservices and databases.

Instead of jumping straight into distributed-systems internals, these docs are organized as a progressive **6-level path**—from running the store in your browser to injecting failures and modifying the architecture.

```mermaid
flowchart LR
    L1["01 Getting Started (Beginner)"] --> L2["02 DDD & Bounded Contexts (Beginner-Int)"]
    L2 --> L3["03 Saga Orchestration (Intermediate)"]
    L3 --> L4["04 Reliability & Messaging (Advanced)"]
    L4 --> L5["05 Security, API & UI (Adv-Hero)"]
    L5 --> L6["06 Testing & Chaos Labs (Hero)"]
```

## Roadmap

| Level | Chapter | What you will learn | Hands-on goal |
|---|---|---|---|
| **1 · Beginner** | [01-getting-started.md](01-getting-started.md) | Why orders need sagas, full tech stack, demo accounts, seeded catalogue | Start the stack, adjust the 40s simulation delay, trigger all 5 UI scenarios |
| **2 · Beginner → Intermediate** | [02-ddd-and-bounded-contexts.md](02-ddd-and-bounded-contexts.md) | Bounded contexts, ubiquitous language, Context Map (OHS, ACL, Published Language, Conformist), hexagonal structure | Read `Order`, `StockItem`, `Reservation`, and `Payment` aggregates |
| **3 · Intermediate** | [03-saga-orchestration.md](03-saga-orchestration.md) | Orchestration vs choreography, `PlaceOrderSaga` state machine, compensations, aborts, step timeouts, simulation delay | Trace every command and event in the saga timeline and Kafka UI |
| **4 · Advanced** | [04-reliability-and-messaging.md](04-reliability-and-messaging.md) | Dual-write problem, Transactional Outbox, Idempotent Inbox, business idempotency, partitioning, `@Version` locking, DLT | Inspect `outbox_message` and `processed_message` across all 4 databases |
| **5 · Advanced → Hero** | [05-security-api-and-frontend.md](05-security-api-and-frontend.md) | Keycloak OIDC Auth Code + PKCE, API Gateway, JWT forwarding, correlation IDs, full REST reference, Angular 22 SPA | Follow a single `X-Correlation-Id` from browser to HTTP to Kafka to logs |
| **6 · Hero** | [06-testing-and-chaos-labs.md](06-testing-and-chaos-labs.md) | Unit tests, Testcontainers integration tests, chaos labs, architecture extension challenges | Kill services mid-saga, trigger timeouts, inspect live outbox scheduling |

## How to Navigate the Codebase

The repository has **8 Maven modules**, an **Angular SPA**, and **local infra definitions**:

| Path | Role | Key Entry Points |
|---|---|---|
| `messaging-contracts/` | **Published Language**: shared command/event records, topic names, logical `messageType` registry | `Topics.java`, `MessageTypes.java` |
| `platform-lib/` | **Technical building blocks**: outbox, inbox, correlation ID filter, Keycloak JWT mapping, error handling, Testcontainers base class | `PlatformAutoConfiguration.java`, `OutboxPublisher.java`, `OutboxRelay.java`, `IdempotentMessageHandler.java` |
| `service-discovery/` | Eureka registry (`:9761`) | `ServiceDiscoveryApplication.java` |
| `api-gateway/` | Spring Cloud Gateway WebFlux edge (`:9000`), JWT validation, CORS, `/internal/**` block | `application.yml`, `SecurityConfig.java` |
| `order-service/` | **Ordering context** (`:9001`, DB `orders`) | `Order.java`, `OrderingService.java`, `OrderController.java` |
| `inventory-service/` | **Inventory context** (`:9002`, DB `inventory`) | `StockItem.java`, `Reservation.java`, `InventoryCommandHandler.java`, `ProductController.java`, `StockAdminController.java` |
| `payment-service/` | **Payments context** (`:9003`, DB `payments`) | `Payment.java`, `PaymentCommandHandler.java`, `FakePaymentGateway.java`, `PaymentController.java` |
| `saga-orchestrator-service/` | **PlaceOrder process manager** (`:9004`, DB `sagas`) | `PlaceOrderSaga.java`, `SagaCoordinator.java`, `SagaDelaySettings.java`, `SagaTimeoutWatcher.java` |
| `ecommerce-ui/` | Angular 22.3 SPA (`:4300`, standalone, signals, zoneless, Vitest) | `src/app/app.routes.ts`, `src/app/features/` |
| `infra/` | Docker Compose, PostgreSQL init SQL, Keycloak `ecommerce` realm export | `infra/compose.yml`, `infra/postgres/init.sql`, `infra/keycloak/ecommerce-realm.json` |

---

Start here → [01 · Getting Started](01-getting-started.md)
