# Saga-Orchestrated E-Commerce

A learning project for **Domain-Driven Design**, **bounded contexts** and the **orchestrated saga** pattern.
Three contexts (Ordering, Inventory, Payments) each own their model and database. A saga orchestrator coordinates the "place order" process over Kafka, compensating when something fails.

| | Version |
|---|---|
| Java | 25 |
| Spring Boot / Spring Cloud | 4.2.0 / 2026.0.0 (Gateway, Eureka, LoadBalancer) |
| Kafka (KRaft) | `apache/kafka:4.4.0` + `kafbat/kafka-ui:v1.5.1` |
| Keycloak | `quay.io/keycloak/keycloak:26.8.2` |
| PostgreSQL | `postgres:19.0` (one database per context) |
| Angular | 22.3 (standalone, signals, zoneless, Vitest) |

## Read these first
Start with the **Beginner-to-Hero learning guide** in [docs/README.md](docs/README.md):
1. [docs/01-getting-started.md](docs/01-getting-started.md): startup scripts, demo accounts, seeded catalogue, simulation delay, and hands-on UI scenarios.
2. [docs/02-ddd-and-bounded-contexts.md](docs/02-ddd-and-bounded-contexts.md): bounded contexts, Context Map, ubiquitous language, and aggregates.
3. [docs/03-saga-orchestration.md](docs/03-saga-orchestration.md): the `PlaceOrderSaga` state machine, message sequence, compensations, timeouts, and delay control.
4. [docs/04-reliability-and-messaging.md](docs/04-reliability-and-messaging.md): transactional outbox, idempotent inbox, Kafka ordering, `@Version` locking, and DLT.
5. [docs/05-security-api-and-frontend.md](docs/05-security-api-and-frontend.md): Keycloak PKCE, API gateway, correlation IDs, REST API reference, and Angular SPA.
6. [docs/06-testing-and-chaos-labs.md](docs/06-testing-and-chaos-labs.md): tests, chaos labs, SQL/log inspection, and hero challenges.

## Architecture

```
Angular :4300 ──/api proxy──► API Gateway :9000 (JWT check, routing via Eureka :9761)
                                 │
     ┌───────────────────────────┼──────────────────────────┬──────────────────────────┐
order-service :9001      inventory-service :9002     payment-service :9003    saga-orchestrator :9004
  Ordering context  ─sync─►  Inventory context           Payments context         PlaceOrderSaga
   db: orders                 db: inventory               db: payments             db: sagas
     └────────── outbox ──► Kafka topics  <context>.commands / <context>.events ◄── outbox ─┘
```

| Interaction | Style | Why |
|---|---|---|
| UI → services | sync REST through the gateway | the user is waiting |
| Ordering → Inventory price lookup | **sync** REST (`@LoadBalanced RestClient` + HTTP interface, behind an ACL) | an order can't be built without current prices |
| Reserve stock, take payment, confirm/reject | **async** Kafka commands and events | spans 3 contexts; needs retries, compensation, and no distributed transaction |

### Module layout
Every bounded-context domain service (`order-service`, `inventory-service`, `payment-service`) uses the same hexagonal layout (`saga-orchestrator-service` uses `model/` instead of `domain/` since it is a process manager):
```
domain/ (or model/)  aggregates / saga state, value objects, domain events, repository ports
application/         use cases; translates domain events <-> integration events (outbox)
infrastructure/      JPA adapters + mappers, REST clients (ACL), gateways
interfaces/          REST controllers, security config, Kafka listeners
```
| Module | What it is |
|---|---|
| `messaging-contracts` | Published Language: command/event records + topic names. **The only shared model.** |
| `platform-lib` | Technical building blocks only: outbox, inbox, correlation id, Keycloak role mapping, error mapping. Its test-jar holds the Testcontainers harness. |
| `service-discovery` | Eureka server |
| `api-gateway` | Spring Cloud Gateway (WebFlux), OAuth2 resource server, CORS, blocks `/internal/**` |
| `order-service`, `inventory-service`, `payment-service` | The three bounded contexts |
| `saga-orchestrator-service` | The PlaceOrder process manager |
| `ecommerce-ui` | Angular SPA with hand-rolled OIDC Auth Code + PKCE against Keycloak |

## Run it

Prerequisites: Docker (or Podman / `wslc.exe` on Windows), Java 25 (or JDK 17–21), Maven 3.9+, Node 24+.

**One-command full stack (WSLc / Podman / Docker, starts infra + 6 Spring apps + Angular UI):**

```powershell
.\start-all-wslc.ps1                # Windows PowerShell (use -SkipBuild to reuse JARs; stop with .\stop-all-wslc.ps1 [-Volumes])
```

```bash
./start-all-wslc.sh                 # Bash (use --skip-build to reuse JARs; stop with ./stop-all-wslc.sh [--volumes])
```

**Or start components individually with Docker Compose:**

```bash
./start-infra.sh                    # Postgres, Kafka, Kafka UI, Keycloak (realm auto-imported)
./start-services.sh                 # builds and starts the 6 Spring apps, waiting for each to be healthy
cd ecommerce-ui && npm install && npm start    # http://localhost:4300
```

Stop with `./stop-services.sh` and `docker compose -f infra/compose.yml down` (add `-v` to wipe data).

> **Note on `scripts/smoke-test.sh`:** The saga runs with a **40s simulation delay** (`saga.delay` / `SAGA_DELAY`, 20s per step) by default so you can watch and cancel orders in the UI. Since `scripts/smoke-test.sh` polls for at most 30s, set the simulation delay to **`0s`** in the UI (or start with `SAGA_DELAY=0s`) before running `./scripts/smoke-test.sh`.

| URL | |
|---|---|
| http://localhost:4300 | Shop UI |
| http://localhost:9000 | API gateway |
| http://localhost:9761 | Eureka dashboard |
| http://localhost:8085 | Kafka UI: watch `*.commands` / `*.events` |
| http://localhost:8180 | Keycloak admin (admin/admin) |

**Users** (realm `ecommerce`): `alice/alice` and `bob/bob` are customers; `admin/admin` has ADMIN + CUSTOMER.
Service logs are in `.local/logs/`. Every line carries the correlation id, so you can grep one order across all services.

## Try these scenarios in the UI

| Do this | Expected saga | Expected order |
|---|---|---|
| Buy a keyboard and a cable | `COMPLETED` (reserve → pay → commit + confirm) | CONFIRMED, stock goes down |
| Buy 5 × HD Webcam (only 3 in stock), or the Laptop Dock (0) | `REJECTED`; no payment attempted | REJECTED: "Insufficient stock…" |
| Buy the Ultrabook Laptop ($1,299) | `COMPENSATED`: payment declined → **ReleaseInventory** | REJECTED: "Card limit exceeded…", stock restored |
| Place any order and click **Cancel order** immediately | `CANCELLED` (release, plus a refund if already paid) | CANCELLED |

The order page shows the order (from order-service) next to the saga timeline (from the orchestrator), with red rows for compensations and a **Simulation delay** bar (default `40s`, configurable `0–300s` via UI or `SAGA_DELAY`) on the Cart, Order, and Admin Sagas pages.
As admin, use **Sagas** to watch every saga, and **Stock** to see *reserved* units move and to restock.

Things to try while learning:
- Stop `payment-service` (`kill $(cat .local/pids/payment-service.pid)` on Unix or `Stop-Process -Id (Get-Content .local\pids\payment-service.pid)` on Windows) and place an order. The saga waits in `AWAITING_PAYMENT`, and after `saga.step-timeout + stepDelay` (80s with default 40s delay, 60s when delay is 0s) it is flagged to abort. Start the service again (`./start-services.sh --skip-build` or `.\start-all-wslc.ps1 -SkipBuild`): the queued command is processed, and the saga compensates and ends `CANCELLED`.
  (After a restart, the gateway may return 503 for that service for up to ~30s until its Eureka cache refreshes.)
- Stop `inventory-service` and try to place an order. You get a 503, because the *synchronous* dependency is the price lookup. This is the trade-off of sync calls.
- Look at the `outbox_message` and `processed_message` tables in any database (`psql -h localhost -p 5433 -U orders_user orders`, password `orders_pw`).

## Tests

```bash
mvn test                                   # domain + saga unit tests (add "-Djava.version=21" if using JDK 21)
mvn test -Dtest=*MessagingIntegrationTest  # Testcontainers Postgres + Kafka integration tests (needs Docker)
cd ecommerce-ui && npm test                # Vitest
```
- **Unit (no Spring):** `OrderTest`, `ReservationTest`, `PaymentTest`, `PlaceOrderSagaTest`, `SagaDelaySettingsTest`.
- **Integration (real Postgres + Kafka):** `*MessagingIntegrationTest` in each service (excluded from default `mvn test` / `mvn verify` by `pom.xml`; run with `-Dtest=*MessagingIntegrationTest`). They prove outbox publication, that a redelivered message is processed once, and the orchestrator's command routing.

## API summary (through the gateway)

| Method & path | Context | Who |
|---|---|---|
| `GET /api/products`, `GET /api/products/{sku}` | Inventory | anyone |
| `POST /api/orders` `{lines:[{sku,quantity}]}` → 202 | Ordering | customer / admin |
| `GET /api/orders[?scope=all]`, `GET /api/orders/{id}` | Ordering | owner / admin |
| `POST /api/orders/{id}/cancel` | Ordering | buyer only |
| `GET /api/sagas/order/{orderId}` | Orchestrator | owner / admin |
| `GET /api/sagas` | Orchestrator | admin |
| `GET /api/sagas/config/delay`, `PUT /api/sagas/config/delay` | Orchestrator | authenticated |
| `GET /api/inventory`, `POST /api/inventory/{sku}/restock` `{quantity}` | Inventory | admin |
| `GET /api/payments`, `GET /api/payments/order/{orderId}` | Payments | owner / admin |
| `GET /internal/products?skus=` | Inventory | service-to-service only (blocked at the gateway) |

> The Keycloak client has the *direct access (password) grant* enabled only so that `scripts/smoke-test.sh` can get tokens. The SPA uses Authorization Code + PKCE. Turn the password grant off for anything beyond local learning.
