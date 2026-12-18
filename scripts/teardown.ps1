# teardown.ps1
# Destroys every phase in REVERSE order (6 -> 1), skips phases with nothing deployed,
# then runs check_running.ps1 to prove nothing billable is left.
#
# Why reverse order: later phases depend on earlier ones (Phase 3 reads Phase 1's buckets and KMS key).
# Destroying Phase 1 first would pull the foundation out from under resources that still use it.
#
# Usage (from the repo root):  .\scripts\teardown.ps1
# Skip the confirmation:       .\scripts\teardown.ps1 -Force

param([switch]$Force)

$ErrorActionPreference = "Stop"
$root   = Split-Path $PSScriptRoot -Parent
$phases = "phase6-observability", "phase5-ai", "phase4-querying",
          "phase3-orchestration", "phase2-ingestion", "phase1-foundation"

Write-Host "`nThis DESTROYS all lab resources, in this order:" -ForegroundColor Yellow
$phases | ForEach-Object { Write-Host "  $_" }

if (-not $Force) {
    if ((Read-Host "`nType DESTROY to continue") -ne "DESTROY") { Write-Host "Cancelled. Nothing was changed."; return }
}

foreach ($phase in $phases) {
    Push-Location (Join-Path $root $phase)
    try {
        $count = (terraform state list 2>$null | Measure-Object).Count
        if ($count -eq 0) {
            Write-Host "[$phase] nothing deployed, skipping" -ForegroundColor DarkGray
            continue
        }

        Write-Host "`n[$phase] destroying $count resources..." -ForegroundColor Cyan
        $extraArgs = @()
        if ($phase -eq "phase1-foundation" -and -not $env:TF_VAR_db_password) {
            # Destroying a database never uses its password, but Terraform still requires
            # every variable to have a value, so pass a placeholder instead of prompting.
            $extraArgs = @("-var", "db_password=not-used-on-destroy")
        }

        terraform destroy -auto-approve -input=false @extraArgs
        if ($LASTEXITCODE -ne 0) {
            throw "[$phase] destroy failed. Fix the error above, then run this script again (finished phases are skipped)."
        }
    }
    finally { Pop-Location }
}

# Prove it: list anything that could still cost money
& (Join-Path $PSScriptRoot "check_running.ps1")
