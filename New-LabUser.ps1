<#
.SYNOPSIS
    Joiner: creates a lab user and adds the user to the department group.

.DESCRIPTION
    Part 6 of the IAM lab (Joiner / Mover / Leaver).
    - Lab tenant and test users only (the script refuses to run as any other account).
    - Supports -WhatIf: shows what would happen without changing anything.
    - Writes a log line for every action (the log file is ignored by git).
    - The temporary password is generated in memory, never printed and never saved.

.PARAMETER FirstName
    First name of the new user (letters only).

.PARAMETER LastName
    Last name of the new user (letters only).

.PARAMETER Department
    Finance, HR or IT. The group has the same name in upper case.

.EXAMPLE
    .\New-LabUser.ps1 -FirstName Ana -LastName Test -Department IT -WhatIf

.EXAMPLE
    .\New-LabUser.ps1 -FirstName Ana -LastName Test -Department IT
#>
[CmdletBinding(SupportsShouldProcess = $true)]
param(
    [Parameter(Mandatory)]
    [ValidatePattern('^[A-Za-z]+$')]
    [string]$FirstName,

    [Parameter(Mandatory)]
    [ValidatePattern('^[A-Za-z]+$')]
    [string]$LastName,

    [Parameter(Mandatory)]
    [ValidateSet('Finance', 'HR', 'IT')]
    [string]$Department,

    [string]$LogPath = (Join-Path (Join-Path $PSScriptRoot 'logs') 'joiner.log')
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
foreach ($scope in 'User.ReadWrite.All', 'GroupMember.ReadWrite.All', 'Group.Read.All') {
    if ($context.Scopes -notcontains $scope) {
        throw "Missing permission (scope): $scope"
    }
}

# --- Build the names ---------------------------------------------------------
$domain    = ($context.Account -split '@')[1]
$nickname  = ('lab.{0}.{1}' -f $FirstName, $LastName).ToLower()
$upn       = "$nickname@$domain"
$display   = "$FirstName $LastName"
$groupName = $Department.ToUpper()

# --- Find the group (must be exactly one) ------------------------------------
$group = @(Get-MgGroup -Filter "displayName eq '$groupName'")
if ($group.Count -ne 1) {
    throw "Expected exactly 1 group named $groupName, found $($group.Count)."
}

# --- Do not create the same user twice ---------------------------------------
if (Get-MgUser -Filter "userPrincipalName eq '$upn'" -ErrorAction SilentlyContinue) {
    Write-Log "SKIPPED  $upn already exists"
    return
}

# --- Create the user and add to the group ------------------------------------
if ($PSCmdlet.ShouldProcess($upn, "Create user in $Department and add to group $groupName")) {
    try {
        # Random password: 20 random characters plus a fixed tail that meets complexity rules.
        $bytes = [byte[]]::new(20)
        [System.Security.Cryptography.RandomNumberGenerator]::Fill($bytes)
        $chars = [char[]]'ABCDEFGHJKLMNPQRSTUVWXYZabcdefghijkmnopqrstuvwxyz23456789'
        $password = (-join ($bytes | ForEach-Object { $chars[$_ % $chars.Length] })) + 'a1!A'

        $newUser = New-MgUser -DisplayName $display `
            -UserPrincipalName $upn `
            -MailNickname $nickname `
            -Department $Department `
            -AccountEnabled `
            -PasswordProfile @{ Password = $password; ForceChangePasswordNextSignIn = $true } `
            -ErrorAction Stop
        Remove-Variable password
    }
    catch {
        Write-Log "FAILED   $upn could not be created: $($_.Exception.Message)"
        throw
    }

    # A new user can take a few seconds to be visible, so retry the group add.
    $added = $false
    foreach ($try in 1..5) {
        try {
            New-MgGroupMember -GroupId $group[0].Id -DirectoryObjectId $newUser.Id -ErrorAction Stop
            $added = $true
            break
        }
        catch {
            Start-Sleep -Seconds 3
        }
    }

    if ($added) {
        Write-Log "CREATED  $upn department=$Department group=$groupName"
    }
    else {
        Write-Log "PARTIAL  $upn was created but could not be added to group $groupName"
        Write-Error "User created, but adding to group $groupName failed. Add the user manually."
    }
}
else {
    Write-Log "NOTHING CHANGED (WhatIf or declined)  would create $upn department=$Department group=$groupName"
}
