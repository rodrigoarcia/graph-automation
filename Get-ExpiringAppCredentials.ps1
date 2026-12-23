<#
.SYNOPSIS
    Reports app registration secrets and certificates that are expired or close to expiring.

.DESCRIPTION
    Read-only. Needs the Microsoft Graph PowerShell SDK and the Application.Read.All scope.
    The output has no app IDs and no secret values, so it is safe to share.

.PARAMETER CriticalDays
    Credentials that end in this many days or fewer are marked Critical. Default: 30.

.PARAMETER WarningDays
    Credentials that end in this many days or fewer are marked Warning. Default: 90.

.EXAMPLE
    Connect-MgGraph -TenantId "<your-tenant>.onmicrosoft.com" -Scopes "Application.Read.All" -NoWelcome
    .\Get-ExpiringAppCredentials.ps1
#>
[CmdletBinding()]
param(
    [int]$CriticalDays = 30,
    [int]$WarningDays  = 90
)

# 1. Make sure we are connected, and with the right permission.
$context = Get-MgContext
if (-not $context) {
    throw "Not connected. Run Connect-MgGraph first (scope: Application.Read.All)."
}
if ($context.Scopes -notcontains 'Application.Read.All') {
    throw "Missing scope Application.Read.All."
}

# 2. Get all app registrations in the tenant.
$apps = Get-MgApplication -All
$now  = (Get-Date).ToUniversalTime()

# 3. Look at every secret and every certificate of every app.
$results = foreach ($app in $apps) {

    # Put secrets and certificates in one list, so we treat them the same way.
    $credentials = @()
    foreach ($secret in $app.PasswordCredentials) {
        $credentials += [pscustomobject]@{ Type = 'Secret';      Name = $secret.DisplayName; End = $secret.EndDateTime }
    }
    foreach ($cert in $app.KeyCredentials) {
        $credentials += [pscustomobject]@{ Type = 'Certificate'; Name = $cert.DisplayName;   End = $cert.EndDateTime }
    }

    foreach ($cred in $credentials) {
        if (-not $cred.End) { continue }

        # Work in UTC and count whole days, so the time of day does not matter.
        $endUtc   = $cred.End.ToUniversalTime()
        $daysLeft = [int][math]::Floor(($endUtc - $now).TotalDays)

        $status = if     ($daysLeft -lt 0)             { 'Expired'  }
                  elseif ($daysLeft -le $CriticalDays) { 'Critical' }
                  elseif ($daysLeft -le $WarningDays)  { 'Warning'  }
                  else                                 { 'OK'       }

        [pscustomobject]@{
            App      = $app.DisplayName
            Type     = $cred.Type
            Name     = $cred.Name
            EndsOn   = $endUtc.ToString('yyyy-MM-dd')
            DaysLeft = $daysLeft
            Status   = $status
        }
    }
}

# 4. Show the result, most urgent first.
Write-Host ""
Write-Host "Checked $(@($apps).Count) app registration(s)." -ForegroundColor Cyan

if (-not $results) {
    Write-Host "No secrets or certificates found." -ForegroundColor Yellow
    return
}

$results | Sort-Object DaysLeft | Format-Table -AutoSize

# 5. Short summary by status.
$results | Group-Object Status | Select-Object @{n = 'Status'; e = { $_.Name }}, Count | Format-Table -AutoSize
