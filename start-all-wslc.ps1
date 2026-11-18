<#
.SYNOPSIS
    Starts the full stack in strict dependency order without Docker:
      1. Infra via wslc.exe (postgres, kafka, keycloak, kafka-ui)
      2. Spring Boot services (discovery -> domain services -> orchestrator -> gateway)
      3. Angular UI (ecommerce-ui on :4300)
.PARAMETER SkipBuild
    Skip `mvn package -DskipTests` and reuse existing target JARs.
#>
param(
    [switch]$SkipBuild
)

$ErrorActionPreference = "Stop"

$RepoRoot = $PSScriptRoot
$LogDir = Join-Path $RepoRoot ".local\logs"
$PidDir = Join-Path $RepoRoot ".local\pids"
$RunDir = Join-Path $RepoRoot ".local\run"
$UiDir = Join-Path $RepoRoot "ecommerce-ui"

foreach ($tool in @("java", "npm.cmd")) {
    if (-not (Get-Command $tool -ErrorAction SilentlyContinue)) {
        throw "$tool not found in PATH."
    }
}
if (-not $SkipBuild -and -not (Get-Command "mvn" -ErrorAction SilentlyContinue)) {
    throw "mvn not found in PATH."
}

function Get-JavacMajorVersion {
    $javacExe = $null
    if ($env:JAVA_HOME) {
        $candidate = Join-Path $env:JAVA_HOME "bin\javac.exe"
        if (Test-Path $candidate) {
            $javacExe = $candidate
        }
    }
    if (-not $javacExe) {
        $cmd = Get-Command "javac" -ErrorAction SilentlyContinue
        if ($cmd) {
            $javacExe = $cmd.Source
        }
    }
    if (-not $javacExe) {
        return $null
    }
    $prev = $ErrorActionPreference
    $ErrorActionPreference = "Continue"
    try {
        $verOut = (& $javacExe -version 2>&1) -join " "
    } finally {
        $ErrorActionPreference = $prev
    }
    if ($verOut -match 'javac\s+(?:1\.)?(\d+)') {
        return [int]$Matches[1]
    }
    return $null
}

$javaMajor = Get-JavacMajorVersion
if ($null -eq $javaMajor -or $javaMajor -lt 25) {
    $jdkPatterns = @(
        (Join-Path $env:ProgramFiles "Java\jdk-25*"),
        (Join-Path $env:ProgramFiles "Eclipse Adoptium\jdk-25*"),
        (Join-Path $env:ProgramFiles "Microsoft\jdk-25*"),
        (Join-Path $env:ProgramFiles "Zulu\zulu-25*"),
        (Join-Path $env:ProgramFiles "Amazon Corretto\jdk25*"),
        (Join-Path $env:ProgramFiles "BellSoft\*25*"),
        (Join-Path $env:USERPROFILE ".jdks\*25*"),
        (Join-Path $env:LOCALAPPDATA "Programs\Eclipse Adoptium\jdk-25*")
    )
    foreach ($pattern in $jdkPatterns) {
        $found = Get-Item -Path $pattern -ErrorAction SilentlyContinue |
            Where-Object { Test-Path (Join-Path $_.FullName "bin\javac.exe") } |
            Sort-Object Name -Descending |
            Select-Object -First 1
        if ($found) {
            $env:JAVA_HOME = $found.FullName
            $env:PATH = "$(Join-Path $found.FullName 'bin');$env:PATH"
            Write-Host "Using JDK 25 at $($env:JAVA_HOME)"
            $javaMajor = Get-JavacMajorVersion
            break
        }
    }
}

function Test-HttpReady {
    param([string]$Uri)
    try {
        $resp = Invoke-WebRequest -UseBasicParsing -Uri $Uri -TimeoutSec 3
        return ($resp.StatusCode -eq 200)
    } catch {
        return $false
    }
}

Write-Host "=== [1/3] Starting infrastructure via wslc ==="
& (Join-Path $RepoRoot "start-infra-wslc.ps1")

Write-Host ""
Write-Host "=== [2/3] Starting Spring Boot services ==="
New-Item -ItemType Directory -Force -Path $LogDir, $PidDir, $RunDir | Out-Null

if (-not $SkipBuild) {
    if ($null -eq $javaMajor) {
        throw "javac not found in JAVA_HOME or PATH. Install JDK 25 (or JDK 17+) and ensure JAVA_HOME/PATH are set."
    }
    $targetRelease = [Math]::Min($javaMajor, 25)
    if ($targetRelease -lt 25) {
        Write-Host "JDK 25 not found (active JDK is $javaMajor); building with -Djava.version=$targetRelease..."
    } else {
        Write-Host "Building Maven modules (skipping tests)..."
    }
    Push-Location $RepoRoot
    try {
        & mvn -B -ntp -q package -DskipTests "-Djava.version=$targetRelease"
        if ($LASTEXITCODE -ne 0) {
            throw "Maven build failed with exit code $LASTEXITCODE"
        }
    } finally {
        Pop-Location
    }
}

# Order matches start-services.sh: discovery first, domain services, orchestrator, gateway last
$services = @(
    @{ Name = "service-discovery";         Port = 9761 },
    @{ Name = "inventory-service";         Port = 9002 },
    @{ Name = "payment-service";           Port = 9003 },
    @{ Name = "order-service";             Port = 9001 },
    @{ Name = "saga-orchestrator-service"; Port = 9004 },
    @{ Name = "api-gateway";               Port = 9000 }
)

foreach ($svc in $services) {
    $module = $svc.Name
    $port = $svc.Port
    $pidFile = Join-Path $PidDir "$module.pid"

    if (Test-Path $pidFile) {
        $existingPid = (Get-Content $pidFile -Raw).Trim()
        $existingProc = $null
        if ($existingPid -match '^\d+$') {
            $existingProc = Get-Process -Id ([int]$existingPid) -ErrorAction SilentlyContinue
        }
        if ($existingProc -and -not $existingProc.HasExited) {
            Write-Host "$module already running (pid $existingPid)"
            continue
        }
    }

    $jarSrc = Join-Path $RepoRoot "$module\target\$module-1.0-SNAPSHOT.jar"
    if (-not (Test-Path $jarSrc)) {
        throw "Missing JAR: $jarSrc (run without -SkipBuild first)."
    }
    $jarRun = Join-Path $RunDir "$module.jar"
    Copy-Item -Path $jarSrc -Destination $jarRun -Force

    $stdoutLog = Join-Path $LogDir "$module.log"
    $stderrLog = Join-Path $LogDir "$module.err.log"

    $proc = Start-Process -FilePath "java" `
        -ArgumentList @("-Xms64m", "-Xmx256m", "-jar", $jarRun) `
        -WorkingDirectory $RepoRoot `
        -WindowStyle Hidden `
        -PassThru `
        -RedirectStandardOutput $stdoutLog `
        -RedirectStandardError $stderrLog

    [System.IO.File]::WriteAllText($pidFile, "$($proc.Id)")

    Write-Host -NoNewline ("Starting {0,-26} :{1} " -f $module, $port)
    $up = $false
    $healthUri = "http://localhost:$port/actuator/health"
    for ($i = 0; $i -lt 90; $i++) {
        if (Test-HttpReady $healthUri) {
            Write-Host "UP"
            $up = $true
            break
        }
        $proc.Refresh()
        if ($proc.HasExited) {
            break
        }
        Start-Sleep -Seconds 2
    }
    if (-not $up) {
        Write-Host "FAILED - see $stdoutLog and $stderrLog"
        throw "$module failed to become healthy."
    }
}

Write-Host ""
Write-Host "=== [3/3] Starting Angular UI (ecommerce-ui) ==="
if (-not (Test-Path (Join-Path $UiDir "node_modules"))) {
    Write-Host "Installing ecommerce-ui npm dependencies..."
    Push-Location $UiDir
    try {
        & npm.cmd install
        if ($LASTEXITCODE -ne 0) {
            throw "npm install failed with exit code $LASTEXITCODE"
        }
    } finally {
        Pop-Location
    }
}

$uiPidFile = Join-Path $PidDir "ecommerce-ui.pid"
$uiAlreadyRunning = $false
if (Test-Path $uiPidFile) {
    $existingUiPid = (Get-Content $uiPidFile -Raw).Trim()
    $existingUiProc = $null
    if ($existingUiPid -match '^\d+$') {
        $existingUiProc = Get-Process -Id ([int]$existingUiPid) -ErrorAction SilentlyContinue
    }
    if ($existingUiProc -and -not $existingUiProc.HasExited) {
        Write-Host "ecommerce-ui already running (pid $existingUiPid)"
        $uiAlreadyRunning = $true
    }
}

if (-not $uiAlreadyRunning) {
    $uiStdout = Join-Path $LogDir "ecommerce-ui.log"
    $uiStderr = Join-Path $LogDir "ecommerce-ui.err.log"

    $uiProc = Start-Process -FilePath "npm.cmd" `
        -ArgumentList @("start") `
        -WorkingDirectory $UiDir `
        -WindowStyle Hidden `
        -PassThru `
        -RedirectStandardOutput $uiStdout `
        -RedirectStandardError $uiStderr

    [System.IO.File]::WriteAllText($uiPidFile, "$($uiProc.Id)")

    Write-Host -NoNewline ("Starting {0,-26} :4300 " -f "ecommerce-ui")
    $uiUp = $false
    for ($i = 0; $i -lt 90; $i++) {
        if (Test-HttpReady "http://localhost:4300") {
            Write-Host "UP"
            $uiUp = $true
            break
        }
        $uiProc.Refresh()
        if ($uiProc.HasExited) {
            break
        }
        Start-Sleep -Seconds 2
    }
    if (-not $uiUp) {
        Write-Host "FAILED - see $uiStdout and $uiStderr"
        throw "ecommerce-ui failed to start."
    }
}

Write-Host ""
Write-Host "All services UP:"
Write-Host "  Shop UI   : http://localhost:4300"
Write-Host "  Gateway   : http://localhost:9000"
Write-Host "  Eureka    : http://localhost:9761"
Write-Host "  Kafka UI  : http://localhost:8085"
Write-Host "  Keycloak  : http://localhost:8180  (admin/admin)"
Write-Host "  Postgres  : localhost:5433"
Write-Host "Logs        : .local\logs\"
