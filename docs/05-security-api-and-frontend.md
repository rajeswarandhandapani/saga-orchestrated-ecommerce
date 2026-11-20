# 05 · Security, API Gateway, Tracing & Angular UI (Advanced → Hero)

This chapter explains how identity, authorization, distributed tracing, REST endpoints, and the Angular 22 frontend fit together.

---

## 1. Authentication & Authorization Flow

```mermaid
flowchart LR
    KC["Keycloak (:8180, realm: ecommerce)"] -. "1. Auth Code + PKCE (S256)" .- SPA["Angular SPA (:4300)"]
    SPA -->|"2. Authorization: Bearer JWT"| GW["API Gateway (:9000, WebFlux)"]
    GW -->|"JWT verified + Authorization forwarded"| ORD["order-service (:9001)"]
    GW -->|"GET /api/products/** permitAll"| INV["inventory-service (:9002)"]
    GW --> PAY["payment-service (:9003)"]
    GW --> SAGA["saga-orchestrator (:9004)"]
    ORD -->|"3. Sync GET /internal/products (JWT + X-Correlation-Id forwarded)"| INV
```

### Key Security Details in Code

- **Keycloak Client (`infra/keycloak/ecommerce-realm.json`):**
  - Public OIDC client `ecommerce-ui`, `pkce.code.challenge.method: S256`, 30-minute access token (`accessTokenLifespan: 1800`).
  - `directAccessGrantsEnabled: true` is enabled **only** so `scripts/smoke-test.sh` can fetch tokens via password grant; turn it off outside local learning.
- **API Gateway (`api-gateway`):**
  - Reactive WebFlux security (`api-gateway/.../SecurityConfig.java`): validates JWTs against Keycloak JWK set, permits `OPTIONS`, `/actuator/health/**`, `/actuator/info`, and `GET /api/products/**`, explicitly denies `/internal/**`, and requires authentication on everything else.
  - CORS allows `http://localhost:4300` and exposes `X-Correlation-Id` and `Location`.
- **Downstream Resource Servers (`platform-lib` + per-service `SecurityConfig`):**
  - `KeycloakJwt` maps Keycloak's `realm_access.roles` claim into Spring Security `ROLE_<role>` authorities and uses `preferred_username` as the principal name.
  - `CurrentUser` extracts `sub` (`id()`), `preferred_username`, `ROLE_ADMIN` (`isAdmin()`), and raw `bearerToken()` directly from the validated JWT—never trusting user IDs from request bodies.
- **Service-to-Service Auth (`order-service` → `inventory-service`):**
  - `InventoryClientConfig` creates a dedicated `@LoadBalanced RestClient.Builder` (`defaultCandidate = false`, 2s connect timeout, 3s read timeout) resolving `http://inventory-service` via Eureka, and forwards `Authorization: Bearer <token>` and `X-Correlation-Id` to `GET /internal/products?skus=...`.

---

## 2. Distributed Correlation Tracing (`X-Correlation-Id`)

1. `api-gateway` forwards and exposes `X-Correlation-Id` in CORS, while **`CorrelationIdFilter`** (`platform-lib`) runs in each servlet microservice.
2. When a request reaches `order-service` without an `X-Correlation-Id` header, `CorrelationIdFilter` generates a UUID, stores it in SLF4J `MDC` (`correlationId`), and echoes it on the HTTP response.
3. `InventoryClientConfig` propagates `X-Correlation-Id` on the synchronous HTTP call to `inventory-service`.
4. `OutboxPublisher` captures `MDC.get("correlationId")` into `outbox_message.correlation_id`.
5. `OutboxRelay` sends it in the Kafka `correlationId` header.
6. `IdempotentMessageHandler` restores `correlationId` into `MDC` for every consumer across `saga-orchestrator-service`, `inventory-service`, `payment-service`, and `order-service`.

Every service logs with `[%X{correlationId:-}]`, so one `grep` across `.local/logs/` shows the entire distributed trace for an order.

---

## 3. Complete REST API Reference (Through Gateway `:9000`)

| Method & Path | Service | Request Body / Params | Response & Status | Who / Authorization |
|---|---|---|---|---|
| `GET /api/products` | `inventory-service` | — | `200` `List<ProductView>` | Anyone (`permitAll`) |
| `GET /api/products/{sku}` | `inventory-service` | Path `sku` | `200` `ProductView` (`404` if missing) | Anyone (`permitAll`) |
| `GET /api/inventory` | `inventory-service` | — | `200` `List<StockView>` (`onHand`, `reserved`, `available`) | `ADMIN` |
| `POST /api/inventory/{sku}/restock` | `inventory-service` | `{ quantity > 0 }` | `200` `StockView` | `ADMIN` |
| `GET /internal/products?skus=...` | `inventory-service` | Query `skus` | `200` `List<PriceQuote>` | Service-to-service JWT only (blocked at gateway) |
| `POST /api/orders` | `order-service` | `{ lines: [{ sku, quantity (1..100) }] }` | `202 Accepted` + `Location` + `OrderView` (`PENDING`) | `CUSTOMER` or `ADMIN` |
| `GET /api/orders` | `order-service` | `?scope=mine\|all` | `200` `List<OrderView>` (`scope=all` honors `ADMIN` only) | `CUSTOMER` or `ADMIN` |
| `GET /api/orders/{orderId}` | `order-service` | Path `UUID` | `200` `OrderView` (`404` if not owner/admin) | Owner or `ADMIN` |
| `POST /api/orders/{orderId}/cancel` | `order-service` | Empty body | `202 Accepted` `OrderView` | **Buyer only** (`Order.requestCancellation` enforces `customerId == caller`, else `409 Conflict`) |
| `GET /api/payments` | `payment-service` | — | `200` `List<PaymentView>` (admin sees all; others see own) | Authenticated |
| `GET /api/payments/order/{orderId}` | `payment-service` | Path `UUID` | `200` `PaymentView` (`404` if not owner/admin) | Owner or `ADMIN` |
| `GET /api/sagas` | `saga-orchestrator-service` | — | `200` `List<SagaView>` (latest 100, `steps` omitted) | `ADMIN` |
| `GET /api/sagas/order/{orderId}` | `saga-orchestrator-service` | Path `UUID` | `200` `SagaView` (with full `steps` timeline) | Owner or `ADMIN` |
| `GET /api/sagas/config/delay` | `saga-orchestrator-service` | — | `200` `{ delaySeconds, stepDelaySeconds }` | Any authenticated user |
| `PUT /api/sagas/config/delay` | `saga-orchestrator-service` | `{ delaySeconds }` (`0..300`) | `200` `{ delaySeconds, stepDelaySeconds }` | Any authenticated user |

**Standard Error Mapping:**
- `DomainException` → **`409 Conflict`** (RFC 9457 `ProblemDetail` via `ApiExceptionHandler`)
- `NotFoundException` → **`404 Not Found`** (RFC 9457 `ProblemDetail`)
- `CatalogUnavailableException` (`order-service`) → **`503 Service Unavailable`** (when `inventory-service` is unreachable during checkout)

*(Note: `GET /api/payments` and `GET /api/payments/order/{orderId}` are implemented in `payment-service` and routed by `api-gateway`, though `ecommerce-ui` does not currently render a dedicated Payments page.)*

---

## 4. Angular 22 SPA (`ecommerce-ui`)

- **Architecture:** Standalone components, signals, `OnPush` change detection, **zoneless** (`provideBrowserGlobalErrorListeners()`, `withComponentInputBinding()`), Vitest unit tests.
- **Dev proxy (`proxy.conf.json`):** Forwards `/api/*` from `http://localhost:4300` to `http://localhost:9000`.
- **Auth & Token Handling:** Hand-rolled OIDC Auth Code + PKCE (`core/auth/auth.service.ts`) storing tokens in `sessionStorage`. `tokenInterceptor` attaches `Authorization: Bearer <token>` on `/api/*` calls and clears stored tokens on `401`.
- **Cart Persistence:** `CartStore` stores cart lines in `localStorage`.

### SPA Routes

| Route | Component | Guard | Behaviour |
|---|---|---|---|
| `/` | `CatalogPage` | Public | Fetches `GET /api/products`; intentionally allows adding out-of-stock SKUs so you can test `InventoryRejected` |
| `/cart` | `CartPage` | Public (login on checkout) | Warns when total `> $1,000`; displays `<app-saga-delay-control />` when authenticated; `POST /api/orders` → navigates to `/orders/:id` |
| `/orders` | `OrdersPage` | `authGuard` | Lists caller's orders (`scope=mine`) |
| `/orders/:id` | `OrderDetailPage` | `authGuard` | Side-by-side **Ordering context** (`Cancel order` button while `PENDING`) + **Saga orchestrator** (`<app-saga-delay-control />` + `<app-saga-timeline />`); polls every 1s via `forkJoin` until order, saga, and final informational steps settle |
| `/admin/sagas` | `SagaMonitorPage` | `adminGuard` | `<app-saga-delay-control />` + live table of latest 100 sagas polled every 3s |
| `/admin/stock` | `StockPage` | `adminGuard` | Displays `onHand`, `reserved`, `available` with `+5` and `+20` restock buttons |
| `/admin/orders` | `OrdersPage` | `adminGuard` | Lists all customers' orders (`scope=all`) |
| `/auth/callback` | `AuthCallback` | Public | Exchanges OIDC authorization code + PKCE verifier for tokens |

---

## 5. Ports & Configuration Cheatsheet

| Service | Port | Key Config / Env Vars & Defaults |
|---|---|---|
| `service-discovery` | `9761` | Self-preservation disabled, eviction interval `5000ms` |
| `api-gateway` | `9000` | `KEYCLOAK_JWK_SET_URI`, `EUREKA_URL`, `gateway.cors.allowed-origins: http://localhost:4300` |
| `order-service` | `9001` | `DB_URL` (`jdbc:postgresql://localhost:5433/orders`), `DB_USER` (`orders_user`), `DB_PASSWORD` (`orders_pw`) |
| `inventory-service` | `9002` | `DB_URL` (`.../inventory`), `DB_USER` (`inventory_user`), `DB_PASSWORD` (`inventory_pw`) |
| `payment-service` | `9003` | `DB_URL` (`.../payments`), `DB_USER` (`payments_user`), `DB_PASSWORD` (`payments_pw`), `payments.gateway.decline-above: 1000.00` |
| `saga-orchestrator-service` | `9004` | `DB_URL` (`.../sagas`), `DB_USER` (`sagas_user`), `DB_PASSWORD` (`sagas_pw`), `saga.step-timeout: 60s`, `SAGA_DELAY` / `saga.delay: 40s` |

Common across all 4 services: `KAFKA_BOOTSTRAP_SERVERS` (`localhost:9192`), `platform.outbox.poll-interval` (`500ms`).

---

[← Previous: 04 · Reliability & Messaging](04-reliability-and-messaging.md) | [Index](README.md) | [Next: 06 · Testing & Chaos Labs →](06-testing-and-chaos-labs.md)
