<#
.SYNOPSIS
    Stops the Angular UI, all Spring Boot services, and the wslc infrastructure containers.
.PARAMETER Volumes
    Also removes the ecommerce-pgdata volume (alias: -v).
#>
param(
    [Alias("v")]
    [switch]$Volumes
)

$ErrorActionPreference = "Stop"

$RepoRoot = $PSScriptRoot
$PidDir = Join-Path $RepoRoot ".local\pids"

if (Test-Path $PidDir) {
    Get-ChildItem -Path $PidDir -Filter "*.pid" | ForEach-Object {
        $name = $_.BaseName
        $pidText = (Get-Content $_.FullName -Raw).Trim()
        if ($pidText -match '^\d+$') {
            $prev = $ErrorActionPreference
            $ErrorActionPreference = "Continue"
            try {
                & taskkill.exe /PID $pidText /T /F *> $null
                if ($LASTEXITCODE -eq 0) {
                    Write-Host "Stopped $name"
                }
            } finally {
                $ErrorActionPreference = $prev
            }
        }
        Remove-Item -Path $_.FullName -Force
    }
}

& (Join-Path $RepoRoot "stop-infra-wslc.ps1") -Volumes:$Volumes
