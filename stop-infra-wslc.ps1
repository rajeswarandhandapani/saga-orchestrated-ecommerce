<#
.SYNOPSIS
    Stops and removes the wslc infrastructure containers created by start-infra-wslc.ps1.
.PARAMETER Volumes
    Also removes the ecommerce-pgdata volume (alias: -v).
#>
param(
    [Alias("v")]
    [switch]$Volumes
)

$ErrorActionPreference = "Stop"

$wslcCmd = Get-Command wslc.exe -ErrorAction SilentlyContinue
if (-not $wslcCmd) {
    throw "wslc.exe not found in PATH."
}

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

foreach ($c in @("kafka-ui", "keycloak", "kafka", "postgres")) {
    $null = Invoke-WslcQuiet @("container", "stop", $c)
    if ((Invoke-WslcQuiet @("container", "rm", "-f", $c)) -eq 0) {
        Write-Host "Removed $c"
    }
}

$null = Invoke-WslcQuiet @("network", "rm", "ecommerce-infra")

if ($Volumes) {
    if ((Invoke-WslcQuiet @("volume", "rm", "ecommerce-pgdata")) -eq 0) {
        Write-Host "Removed volume ecommerce-pgdata"
    }
}
