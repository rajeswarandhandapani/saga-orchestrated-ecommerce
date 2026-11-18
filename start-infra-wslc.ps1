<#
.SYNOPSIS
    Starts the ecommerce infrastructure using WSL native containers (wslc.exe) without Docker.
.DESCRIPTION
    Mirrors infra/compose.yml and start-infra.sh using wslc.exe.
#>
$ErrorActionPreference = "Stop"

$wslcCmd = Get-Command wslc.exe -ErrorAction SilentlyContinue
if (-not $wslcCmd) {
    throw "wslc.exe not found in PATH. Update WSL (wsl --update) and ensure wslc.exe is available."
}

$RepoRoot = $PSScriptRoot
$InitSqlPath = Join-Path $RepoRoot "infra\postgres\init.sql"
$RealmJsonPath = Join-Path $RepoRoot "infra\keycloak\ecommerce-realm.json"

if (-not (Test-Path $InitSqlPath)) {
    throw "Missing file: $InitSqlPath"
}
if (-not (Test-Path $RealmJsonPath)) {
    throw "Missing file: $RealmJsonPath"
}

$NetworkName = "ecommerce-infra"
$VolumeName = "ecommerce-pgdata"

function Invoke-WslcQuiet {
    param([string[]]$Arguments)
    $prev = $ErrorActionPreference
    $ErrorActionPreference = "Continue"
    try {
        & wslc.exe @Arguments *> $null
        return $LASTEXITCODE
    } finally {
        $ErrorActionPreference = $prev
    }
}

function Test-WslcListContains {
    param(
        [string[]]$Arguments,
        [string]$Pattern
    )
    $prev = $ErrorActionPreference
    $ErrorActionPreference = "Continue"
    try {
        $out = & wslc.exe @Arguments 2>$null
        if ($LASTEXITCODE -ne 0 -or -not $out) {
            return $false
        }
        return [bool]($out | Select-String -Pattern $Pattern -Quiet)
    } finally {
        $ErrorActionPreference = $prev
    }
}

function Invoke-Wslc {
    param([string[]]$Arguments)
    & wslc.exe @Arguments | Out-Null
    if ($LASTEXITCODE -ne 0) {
        throw "wslc.exe $($Arguments -join ' ') failed with exit code $LASTEXITCODE"
    }
}

if ((Invoke-WslcQuiet @("network", "inspect", $NetworkName)) -ne 0 -and
    -not (Test-WslcListContains @("network", "ls") "(^|\s)$([regex]::Escape($NetworkName))(\s|$)")) {
    Write-Host "Creating network: $NetworkName"
    Invoke-Wslc @("network", "create", $NetworkName)
}

if ((Invoke-WslcQuiet @("volume", "inspect", $VolumeName)) -ne 0 -and
    -not (Test-WslcListContains @("volume", "ls", "-q") "^$([regex]::Escape($VolumeName))$")) {
    Write-Host "Creating volume: $VolumeName"
    Invoke-Wslc @("volume", "create", $VolumeName)
}

foreach ($c in @("kafka-ui", "keycloak", "kafka", "postgres")) {
    $null = Invoke-WslcQuiet @("container", "rm", "-f", $c)
}

Write-Host "Starting postgres (postgres:18.6)..."
Invoke-Wslc @(
    "run", "-d",
    "--name", "postgres",
    "--network", $NetworkName,
    "-p", "5433:5432",
    "-e", "POSTGRES_USER=postgres",
    "-e", "POSTGRES_PASSWORD=postgres",
    "-v", "${InitSqlPath}:/docker-entrypoint-initdb.d/init.sql:ro",
    "-v", "${VolumeName}:/var/lib/postgresql",
    "postgres:18.6"
)

Write-Host "Starting kafka (apache/kafka:4.3.1)..."
Invoke-Wslc @(
    "run", "-d",
    "--name", "kafka",
    "--hostname", "kafka",
    "--network", $NetworkName,
    "-p", "9192:9192",
    "-e", "KAFKA_NODE_ID=1",
    "-e", "KAFKA_PROCESS_ROLES=broker,controller",
    "-e", "KAFKA_LISTENERS=INTERNAL://:19092,EXTERNAL://:9192,CONTROLLER://:9093",
    "-e", "KAFKA_ADVERTISED_LISTENERS=INTERNAL://kafka:19092,EXTERNAL://localhost:9192",
    "-e", "KAFKA_LISTENER_SECURITY_PROTOCOL_MAP=INTERNAL:PLAINTEXT,EXTERNAL:PLAINTEXT,CONTROLLER:PLAINTEXT",
    "-e", "KAFKA_INTER_BROKER_LISTENER_NAME=INTERNAL",
    "-e", "KAFKA_CONTROLLER_LISTENER_NAMES=CONTROLLER",
    "-e", "KAFKA_CONTROLLER_QUORUM_VOTERS=1@kafka:9093",
    "-e", "KAFKA_OFFSETS_TOPIC_REPLICATION_FACTOR=1",
    "-e", "KAFKA_TRANSACTION_STATE_LOG_REPLICATION_FACTOR=1",
    "-e", "KAFKA_TRANSACTION_STATE_LOG_MIN_ISR=1",
    "-e", "KAFKA_GROUP_INITIAL_REBALANCE_DELAY_MS=0",
    "-e", "KAFKA_NUM_PARTITIONS=3",
    "apache/kafka:4.3.1"
)

Write-Host "Starting keycloak (quay.io/keycloak/keycloak:26.8.0)..."
Invoke-Wslc @(
    "run", "-d",
    "--name", "keycloak",
    "--network", $NetworkName,
    "-p", "8180:8080",
    "-e", "KC_BOOTSTRAP_ADMIN_USERNAME=admin",
    "-e", "KC_BOOTSTRAP_ADMIN_PASSWORD=admin",
    "-v", "${RealmJsonPath}:/opt/keycloak/data/import/ecommerce-realm.json:ro",
    "quay.io/keycloak/keycloak:26.8.0",
    "start-dev", "--import-realm", "--health-enabled=true"
)

Write-Host -NoNewline "Waiting for postgres "
$pgReady = $false
for ($i = 0; $i -lt 75; $i++) {
    if ((Invoke-WslcQuiet @("exec", "postgres", "pg_isready", "-U", "postgres")) -eq 0) {
        Write-Host "UP"
        $pgReady = $true
        break
    }
    Write-Host -NoNewline "."
    Start-Sleep -Seconds 2
}
if (-not $pgReady) {
    Write-Host " FAILED"
    & wslc.exe container logs postgres
    throw "postgres failed to become ready."
}

Write-Host -NoNewline "Waiting for kafka "
$kafkaReady = $false
for ($i = 0; $i -lt 75; $i++) {
    if ((Invoke-WslcQuiet @("exec", "kafka", "/opt/kafka/bin/kafka-broker-api-versions.sh", "--bootstrap-server", "localhost:9192")) -eq 0) {
        Write-Host "UP"
        $kafkaReady = $true
        break
    }
    Write-Host -NoNewline "."
    Start-Sleep -Seconds 2
}
if (-not $kafkaReady) {
    Write-Host " FAILED"
    & wslc.exe container logs kafka
    throw "kafka failed to become ready."
}

Write-Host "Starting kafka-ui (kafbat/kafka-ui:v1.5.0)..."
Invoke-Wslc @(
    "run", "-d",
    "--name", "kafka-ui",
    "--network", $NetworkName,
    "-p", "8085:8080",
    "-e", "KAFKA_CLUSTERS_0_NAME=ecommerce",
    "-e", "KAFKA_CLUSTERS_0_BOOTSTRAPSERVERS=kafka:19092",
    "kafbat/kafka-ui:v1.5.0"
)

Write-Host -NoNewline "Waiting for keycloak "
$kcReady = $false
for ($i = 0; $i -lt 150; $i++) {
    try {
        $resp = Invoke-WebRequest -UseBasicParsing -Uri "http://localhost:8180/realms/ecommerce" -TimeoutSec 3
        if ($resp.StatusCode -eq 200) {
            Write-Host "UP"
            $kcReady = $true
            break
        }
    } catch {
        # Keep polling until Keycloak finishes importing the realm
    }
    Write-Host -NoNewline "."
    Start-Sleep -Seconds 2
}
if (-not $kcReady) {
    Write-Host " FAILED"
    & wslc.exe container logs keycloak
    throw "keycloak failed to become ready."
}

Write-Host ""
Write-Host "Postgres  : localhost:5433"
Write-Host "Kafka     : localhost:9192   (UI: http://localhost:8085)"
Write-Host "Keycloak  : http://localhost:8180  (admin/admin)"
