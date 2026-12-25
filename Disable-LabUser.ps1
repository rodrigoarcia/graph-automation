<#
.SYNOPSIS
    Leaver: turns off a lab user's access without deleting the user.

.DESCRIPTION
    Part 6 of the IAM lab (Joiner / Mover / Leaver).
    Steps, in this order:
      1. Disable the account, so no new sign-in is possible (skipped with -KeepAccountEnabled).
      2. Reset the password to a random value that nobody knows.
      3. Revoke the sign-in sessions, so tokens that already exist stop working.
      4. Remove the user from every group that allows manual removal.
    The user is NOT deleted. Deleting is a separate decision, made later by the
    people who own the retention rules.

    Before it changes anything, the script shows a warning and asks you to type YES.
    It also writes the current groups to the log, so the information is not lost.

    - Lab tenant and test users only (the script refuses to run as any other account,
      and only accepts user names that start with "lab.").
    - Supports -WhatIf: shows what would happen without changing anything.
    - Every step is logged (the log file is ignored by git).
    - The new password is generated in memory, never printed and never saved.

.PARAMETER UserName
    The part of the sign-in name before the @, for example lab.ana.test

.PARAMETER Ticket
    Reference of the signed request or ticket that approves this leaver, for example LAB-0001.
    It is written to the log, so every offboarding can be traced to an approval.

.PARAMETER KeepAccountEnabled
    Do not disable the account. Use it when the signed request says a manager needs the
    laptop or the account for a while. The password is still reset to a random value, so
    the old password stops working. The technician then sets a temporary password by hand
    (Entra portal, Reset password) and gives it to the manager. Disable the account later.
    If the request is only for the mailbox, do not use this switch: give the manager
    delegated access in Exchange instead (that part is outside this script).

.PARAMETER Force
    Skip the "type YES" question. For automation only.

.EXAMPLE
    .\Disable-LabUser.ps1 -UserName lab.ana.test -Ticket LAB-0001 -WhatIf

.EXAMPLE
    .\Disable-LabUser.ps1 -UserName lab.ana.test -Ticket LAB-0001

.EXAMPLE
    .\Disable-LabUser.ps1 -UserName lab.ana.test -Ticket LAB-0001 -KeepAccountEnabled
#>
[CmdletBinding(SupportsShouldProcess = $true)]
param(
    [Parameter(Mandatory)]
    [ValidatePattern('^lab\.[a-z0-9.]+$')]
    [string]$UserName,

    [Parameter(Mandatory)]
    [ValidatePattern('^[A-Za-z0-9-]{3,30}$')]
    [string]$Ticket,

    [switch]$KeepAccountEnabled,

    [switch]$Force,

    [string]$LogPath = (Join-Path (Join-Path $PSScriptRoot 'logs') 'leaver.log')
)

function Write-Log {
    param([string]$Message)
    $line = '{0} {1}' -f (Get-Date -Format 'yyyy-MM-dd HH:mm:ss'), $Message
    $logDir = Split-Path $LogPath
    # -WhatIf:$false so the log is still written when the script runs with -WhatIf
    if (-not (Test-Path $logDir)) {
        New-Item -ItemType Directory -Path $logDir -WhatIf:$false | Out-Null
    }
    Add-Content -Path $LogPath -Value $line -WhatIf:$false
    Write-Host $line
}

# --- Safety checks -----------------------------------------------------------
$context = Get-MgContext
if (-not $context) {
    throw 'Not connected. Run Connect-MgGraph first.'
}
if ($context.Account -notlike 'labadmin@*') {
    throw 'Safety check failed: this script only runs as the lab admin account.'
}
foreach ($scope in 'User.ReadWrite.All', 'GroupMember.ReadWrite.All', 'Group.Read.All', 'User-PasswordProfile.ReadWrite.All') {
    if ($context.Scopes -notcontains $scope) {
        throw "Missing permission (scope): $scope"
    }
}

# --- Find the user -----------------------------------------------------------
$domain = ($context.Account -split '@')[1]
$upn    = "$UserName@$domain"
$user   = Get-MgUser -Filter "userPrincipalName eq '$upn'" -Property Id, DisplayName, AccountEnabled
if (-not $user) {
    throw "User not found: $UserName"
}

# --- Find the groups the user belongs to (groups only, not roles) ------------
$groups = @(Get-MgUserMemberOf -UserId $user.Id -All |
    Where-Object { $_.AdditionalProperties['@odata.type'] -eq '#microsoft.graph.group' })

# No "already done" shortcut: every step is safe to repeat, so a second run
# can finish the steps that failed the first time.
$groupNames = ($groups | ForEach-Object { $_.AdditionalProperties['displayName'] }) -join ', '

# --- Warning: read this BEFORE the access is removed -------------------------
Write-Host ''
Write-Host "WARNING: this script removes access for $upn" -ForegroundColor Yellow
Write-Host 'Before you continue, check:' -ForegroundColor Yellow
Write-Host " 1. Check the signed request ($Ticket). What did the manager ask for?" -ForegroundColor Yellow
Write-Host '    - Laptop or account access: run again with -KeepAccountEnabled.' -ForegroundColor Yellow
Write-Host '    - Mailbox only: give delegated access in Exchange first, then run this script.' -ForegroundColor Yellow
Write-Host '    - Nothing: continue.' -ForegroundColor Yellow
Write-Host ' 2. Do you need to know which groups the user had? The groups are saved in the log' -ForegroundColor Yellow
Write-Host '    now, but the script cannot put them back.' -ForegroundColor Yellow
Write-Host ' 3. The password is reset to a random value that nobody knows.' -ForegroundColor Yellow
Write-Host ''

# Save what the user had BEFORE the change, so the information is not lost.
Write-Log "BEFORE   $upn ticket=$Ticket enabled=$($user.AccountEnabled) groups=$groupNames"

if (-not $WhatIfPreference -and -not $Force) {
    $answer = Read-Host 'Type YES to continue'
    if ($answer -cne 'YES') {
        Write-Log "CANCELLED $upn nothing was changed"
        return
    }
}

# --- Turn off the access -----------------------------------------------------
$disableText = if ($KeepAccountEnabled) { 'keep account enabled' } else { 'disable account' }
$action      = "$disableText, reset password, revoke sessions, remove from groups: $groupNames"

if ($PSCmdlet.ShouldProcess($upn, $action)) {
    $problems = 0

    # 1. Disable the account first: this stops new sign-ins right away.
    if ($KeepAccountEnabled) {
        Write-Log "KEPT     $upn ticket=$Ticket account left enabled on purpose. Disable it later."
    }
    else {
        try {
            Update-MgUser -UserId $user.Id -AccountEnabled:$false -ErrorAction Stop
            Write-Log "DISABLED $upn"
        }
        catch {
            Write-Log "FAILED   $upn could not be disabled: $($_.Exception.Message)"
            throw
        }
    }

    # 2. Reset the password to a random value that nobody knows.
    try {
        $bytes = [byte[]]::new(24)
        [System.Security.Cryptography.RandomNumberGenerator]::Fill($bytes)
        $chars = [char[]]'ABCDEFGHJKLMNPQRSTUVWXYZabcdefghijkmnopqrstuvwxyz23456789'
        $password = (-join ($bytes | ForEach-Object { $chars[$_ % $chars.Length] })) + 'a1!A'
        Update-MgUser -UserId $user.Id `
            -PasswordProfile @{ Password = $password; ForceChangePasswordNextSignIn = $true } `
            -ErrorAction Stop
        Remove-Variable password
        Write-Log "PASSWORD $upn password reset to a random value"
    }
    catch {
        $problems++
        Write-Log "PROBLEM  $upn password could not be reset: $($_.Exception.Message)"
    }

    # 3. Revoke the sessions: tokens that already exist stop working.
    try {
        Revoke-MgUserSignInSession -UserId $user.Id -ErrorAction Stop | Out-Null
        Write-Log "REVOKED  $upn sign-in sessions"
    }
    catch {
        $problems++
        Write-Log "PROBLEM  $upn sessions could not be revoked: $($_.Exception.Message)"
    }

    # 4. Remove the group memberships.
    foreach ($group in $groups) {
        $name  = $group.AdditionalProperties['displayName']
        $types = @($group.AdditionalProperties['groupTypes'])
        if ($types -contains 'DynamicMembership') {
            Write-Log "NOTE     $upn is in dynamic group $name (membership is rule based, not removed)"
            continue
        }
        try {
            Remove-MgGroupMemberByRef -GroupId $group.Id -DirectoryObjectId $user.Id -ErrorAction Stop
            Write-Log "REMOVED  $upn from group $name"
        }
        catch {
            $problems++
            Write-Log "PROBLEM  $upn could not be removed from group ${name}: $($_.Exception.Message)"
        }
    }

    if ($problems -eq 0) {
        Write-Log "LEAVER   $upn ticket=$Ticket offboarded (account kept, not deleted)"
    }
    else {
        Write-Log "PARTIAL  ${upn}: $problems step(s) failed. Check the log."
        Write-Error "Offboarding finished with $problems problem(s)."
    }
}
else {
    Write-Log "NOTHING CHANGED (WhatIf or declined)  would offboard $upn (groups: $groupNames)"
}
