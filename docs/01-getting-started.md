# 01 · Getting Started (Beginner)

This chapter gets the full e-commerce platform running on your machine so you can watch a distributed saga execute step by step before diving into the code.

---

## 1. What Problem Is This App Solving?

When a customer clicks **Place order**, three separate business capabilities must cooperate:

1. **Ordering** records the customer's order (`PENDING`).
2. **Inventory** checks and holds stock for every SKU.
3. **Payments** charges the customer's card.

In a single monolith with one database, you might wrap all three in one database transaction. Here, **each capability is its own microservice with its own PostgreSQL database**, so there is no distributed ACID transaction. Instead, a **saga orchestrator** (`saga-orchestrator-service`) sends asynchronous commands over Kafka and runs **compensating actions** (like releasing held stock or refunding a payment) if a later step fails or the customer cancels.

---

## 2. Tech Stack

| Component | Version / Details |
|---|---|
| **Java** | 25 configured in `pom.xml` (WSLc scripts auto-detect JDK 25 or fall back to `-Djava.version=<active>`, e.g. JDK 21) |
| **Spring Boot / Spring Cloud** | `4.1.1` / `2025.1.3` (Spring Cloud Gateway WebFlux, Eureka, LoadBalancer) |
| **Apache Kafka** | `apache/kafka:4.3.1` (KRaft mode, 3 partitions) + `kafbat/kafka-ui:v1.5.0` |
| **PostgreSQL** | `postgres:18.6` (port `5433`, four isolated databases: `orders`, `inventory`, `payments`, `sagas`) |
| **Keycloak** | `quay.io/keycloak/keycloak:26.8.0` (realm `ecommerce` auto-imported from `infra/keycloak/ecommerce-realm.json`) |
| **Angular UI** | `22.2` (standalone components, signals, zoneless, Vitest) |

---

## 3. Prerequisites & Starting the Stack

You need **Java 25** (or JDK 17–21), **Maven 3.9+**, **Node 24+**, and one container runtime (`docker`, `podman`, or `wslc.exe` on Windows).

### Option A: One-Command Start (Windows WSLc / Podman / Docker)

**Windows (PowerShell, using `wslc.exe`):**

```powershell
.\start-all-wslc.ps1                # builds Maven modules, starts infra, 6 Spring apps, and Angular UI (:4300)
.\start-all-wslc.ps1 -SkipBuild     # reuse existing target JARs
```

Stop everything:

```powershell
.\stop-all-wslc.ps1                 # stops UI, Spring services, and infra containers
.\stop-all-wslc.ps1 -Volumes        # also wipes the ecommerce-pgdata Postgres volume (alias: -v)
```

**macOS / Linux / Git Bash (`wslc.exe` → `podman` → `docker` auto-detected):**

```bash
./start-all-wslc.sh                 # builds and starts infra, Spring services, and Angular UI (:4300)
./start-all-wslc.sh --skip-build    # skip Maven build
```

Stop everything:

```bash
./stop-all-wslc.sh                  # stops UI, Spring services, and infra containers
./stop-all-wslc.sh --volumes        # also removes ecommerce-pgdata volume (alias: -v)
```

> **Note:** You can also manage infra alone with `start-infra-wslc.sh` / `stop-infra-wslc.sh` (or `.ps1` equivalents).

### Option B: Classic Docker Compose + Manual UI

```bash
./start-infra.sh                    # docker compose -f infra/compose.yml up -d --wait
./start-services.sh                 # builds and starts the 6 Spring apps in dependency order
cd ecommerce-ui && npm install && npm start
```

Stop with:

```bash
./stop-services.sh
docker compose -f infra/compose.yml down        # add -v to wipe Postgres data
```

### Startup Order & Local Runtime Files

All service startup scripts launch the 6 Spring Boot apps in strict dependency order, waiting for `/actuator/health` (`200 OK`) before moving to the next:

1. `service-discovery` (`:9761`)
2. `inventory-service` (`:9002`) — or domain services (`inventory-service`, `payment-service`, `order-service`)
3. `payment-service` (`:9003`)
4. `order-service` (`:9001`)
5. `saga-orchestrator-service` (`:9004`)
6. `api-gateway` (`:9000`)

Runtime artifacts live under `.local/`:
- `.local/pids/*.pid` — process IDs
- `.local/run/*.jar` — copied JARs so rebuilds don't overwrite running files
- `.local/logs/*.log` — service logs (plus `*.err.log` on Windows PowerShell)

---

## 4. Service URLs & Demo Accounts

| URL | What it is |
|---|---|
| http://localhost:4300 | **Shop UI** (`ecommerce-ui`) |
| http://localhost:9000 | **API Gateway** (JWT edge + routing) |
| http://localhost:9761 | **Eureka** service registry dashboard |
| http://localhost:8085 | **Kafka UI** (inspect `*.commands` / `*.events` topics and messages) |
| http://localhost:8180 | **Keycloak Admin Console** (`admin` / `admin`) |
| `localhost:5433` | **PostgreSQL** (`orders`, `inventory`, `payments`, `sagas`) |

### Demo Users (Keycloak realm `ecommerce`)

| Username | Password | Roles | What they can do |
|---|---|---|---|
| `alice` | `alice` | `CUSTOMER` | Shop, place orders, cancel her own pending orders, view her order/saga timelines, adjust saga delay |
| `bob` | `bob` | `CUSTOMER` | Same as `alice`, isolated to Bob's own orders |
| `admin` | `admin` | `ADMIN`, `CUSTOMER` | Everything a customer can do + view **Sagas**, **Stock** (restock), and **All orders** |

---

## 5. Seeded Product Catalogue (`V3__seed_products.sql`)

When `inventory-service` starts for the first time, Flyway seeds 8 products designed to demonstrate different saga outcomes:

| SKU | Product | Price (USD) | Initial `on_hand` | Designed Scenario |
|---|---|---:|---:|---|
| `KB-001` | Mechanical Keyboard | `89.00` | `25` | Happy path |
| `MS-001` | Wireless Mouse | `39.00` | `50` | Happy path |
| `HD-001` | Noise-Cancelling Headphones | `249.00` | `10` | Happy path |
| `MN-001` | 27" 4K Monitor | `399.00` | `8` | Happy path |
| `CB-001` | USB-C Cable | `12.00` | `200` | Happy path |
| `LT-001` | Ultrabook Laptop | `1299.00` | `5` | **Payment declined** (total `> 1000.00`) → triggers `ReleaseInventory` compensation |
| `WC-001` | HD Webcam | `69.00` | `3` | **Insufficient stock** when ordering 4+ units → `REJECTED` |
| `DK-001` | Laptop Dock | `159.00` | `0` | **Out of stock** immediately until an admin restocks it → `REJECTED` |

---

## 6. Hands-On Lab: Watch Your First Sagas in the UI

### Understanding the 40-Second Simulation Delay

Without a delay, Kafka + outbox completes an entire saga in ~400–1500 ms—too fast to watch steps happen or click **Cancel order** mid-flight.

By default, `saga-orchestrator-service` configures a **40-second total simulation delay** (`saga.delay: ${SAGA_DELAY:40s}`), which adds **20 seconds per in-flight step** (configurable between `0` and `300` seconds):

- **Startup configuration:** Set `SAGA_DELAY=0s` (or `-Dsaga.delay=10s`) when starting `saga-orchestrator-service`.
- **Live UI configuration:** Use the **Simulation delay** bar (`0s`, `10s`, `20s`, `40s`, `60s`, or a custom value up to `300s`) right on the **Cart**, **Order detail**, or **Admin → Sagas** page. Lowering the delay while an order is waiting immediately pulls forward its pending outbox commands!

### Five Scenarios to Try

1. **Happy Path (`COMPLETED` / `CONFIRMED`)**
   - Sign in as `alice` / `alice`.
   - Add **Mechanical Keyboard** (`KB-001`, 89.00 USD) and **USB-C Cable** (`CB-001`, 12.00 USD), go to **Cart**, and click **Place order**.
   - On the Order Detail page, watch the right-hand **Saga orchestrator** panel progress step by step:
     `OrderPlaced` → `ReserveInventory` → `InventoryReserved` → `AuthorizePayment` → `PaymentAuthorized` → `CommitReservation` + `ConfirmOrder` → `OrderConfirmed` & `ReservationCommitted`.
   - With the default 40s delay, you'll see the saga pause for ~20s in `AWAITING_RESERVATION` and ~20s in `AWAITING_PAYMENT` before finalizing immediately once `PaymentAuthorized` arrives.

2. **Out of Stock (`REJECTED` / `REJECTED`)**
   - Order `5 × HD Webcam` (`WC-001`, only 3 in stock) or `1 × Laptop Dock` (`DK-001`, 0 in stock).
   - Expected: `ReserveInventory` fails with `InventoryRejected` → saga sends `RejectOrder` → state `REJECTED`. No payment is attempted.

3. **Payment Declined + Compensation (`COMPENSATED` / `REJECTED`)**
   - Order the **Ultrabook Laptop** (`LT-001`, 1,299.00 USD). The cart shows a warning because totals strictly above 1,000.00 USD are declined by `FakePaymentGateway`.
   - Expected: Inventory reserves 1 laptop (`InventoryReserved`), payment declines (`PaymentDeclined`), and the saga issues a red **compensation** command `ReleaseInventory` (`InventoryReleased` → `RejectOrder`). Stock returns to `5` available.

4. **Cancel Order Mid-Flight (`CANCELLED` / `CANCELLED`)**
   - Set delay to `40s` (or `60s`), place an order for `KB-001`, and immediately click **Cancel order** on the Order Detail page while the order is `PENDING`.
   - Observe the **Abort requested** note in the timeline:
     - If you cancel during `AWAITING_RESERVATION`, once `InventoryReserved` arrives, the saga compensates with `ReleaseInventory` → `CancelOrder`.
     - If you cancel during `AWAITING_PAYMENT`, once `PaymentAuthorized` arrives, the saga compensates with `RefundPayment` → `ReleaseInventory` → `CancelOrder`.

5. **Inspect Reserved Stock & Restock (`admin` / `admin`)**
   - Place an order as `alice` with a 40s delay, or open a second browser profile as `admin` / `admin`.
   - Open **Stock** (`/admin/stock`) while the saga is in `AWAITING_PAYMENT`: you will see **Reserved** jump up while **On hand** stays unchanged until `CommitReservation` deducts both, or `ReleaseInventory` returns **Reserved** to **Available**.
   - Click **+5** or **+20** next to `DK-001` (Laptop Dock), then return to **Shop** and order it successfully.

### Running the End-to-End Smoke Script

You can verify the 3 core outcomes from the command line using `scripts/smoke-test.sh` (requires `curl` and `python3`).

> **Important:** `scripts/smoke-test.sh` polls each order for at most **30 seconds**. With the default `40s` simulation delay, the happy path (~40s) and payment-declined (~60s) scenarios will time out. Set the simulation delay to **`0s`** in the UI (or start `saga-orchestrator-service` with `SAGA_DELAY=0s`) before running:
>
> ```bash
> ./scripts/smoke-test.sh
> ```

---

[Index](README.md) | [Next: 02 · DDD & Bounded Contexts →](02-ddd-and-bounded-contexts.md)
