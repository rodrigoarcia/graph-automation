<#
.SYNOPSIS
    Mover: moves a lab user to a new department and fixes the group membership.

.DESCRIPTION
    Part 6 of the IAM lab (Joiner / Mover / Leaver).
    - Lab tenant and test users only (the script refuses to run as any other account,
      and only accepts user names that start with "lab.").
    - Supports -WhatIf: shows what would happen without changing anything.
    - Adds the user to the NEW group first, then removes the user from the OLD group.
      If the removal fails the script says PARTIAL, because the user would keep old
      access (this is called privilege creep).
    - Writes a log line for every action (the log file is ignored by git).

.PARAMETER UserName
    The part of the sign-in name before the @, for example lab.ana.test

.PARAMETER NewDepartment
    Finance, HR or IT. The group has the same name in upper case.

.EXAMPLE
    .\Move-LabUser.ps1 -UserName lab.ana.test -NewDepartment HR -WhatIf

.EXAMPLE
    .\Move-LabUser.ps1 -UserName lab.ana.test -NewDepartment HR
#>
[CmdletBinding(SupportsShouldProcess = $true)]
param(
    [Parameter(Mandatory)]
    [ValidatePattern('^lab\.[a-z0-9.]+$')]
    [string]$UserName,

    [Parameter(Mandatory)]
    [ValidateSet('Finance', 'HR', 'IT')]
    [string]$NewDepartment,

    [string]$LogPath = (Join-Path (Join-Path $PSScriptRoot 'logs') 'mover.log')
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

function Get-DepartmentGroup {
    param([string]$Department)
    # The department comes from the directory, so check it before using it in a filter.
    if ($Department -notmatch '^[A-Za-z]+$') {
        throw "Unexpected department value: '$Department'"
    }
    $name  = $Department.ToUpper()
    $found = @(Get-MgGroup -Filter "displayName eq '$name'")
    if ($found.Count -ne 1) {
        throw "Expected exactly 1 group named $name, found $($found.Count)."
    }
    return $found[0]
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

# --- Find the user and read the current department ---------------------------
$domain = ($context.Account -split '@')[1]
$upn    = "$UserName@$domain"
$user   = Get-MgUser -Filter "userPrincipalName eq '$upn'" -Property Id, DisplayName, Department
if (-not $user) {
    throw "User not found: $UserName"
}

$oldDepartment = $user.Department
if ([string]::IsNullOrWhiteSpace($oldDepartment)) {
    throw "$UserName has no department, so the old group cannot be found. Fix the user first."
}
if ($oldDepartment -eq $NewDepartment) {
    Write-Log "SKIPPED  $upn is already in department $NewDepartment"
    return
}

# --- Find both groups and check the current membership -----------------------
$oldGroup = Get-DepartmentGroup -Department $oldDepartment
$newGroup = Get-DepartmentGroup -Department $NewDepartment

$inOldGroup = [bool](Get-MgGroupMember -GroupId $oldGroup.Id -All | Where-Object { $_.Id -eq $user.Id })
$inNewGroup = [bool](Get-MgGroupMember -GroupId $newGroup.Id -All | Where-Object { $_.Id -eq $user.Id })

# --- Move the user -----------------------------------------------------------
$action = "Move from $oldDepartment to $NewDepartment (add to $($newGroup.DisplayName), remove from $($oldGroup.DisplayName))"
if ($PSCmdlet.ShouldProcess($upn, $action)) {
    try {
        Update-MgUser -UserId $user.Id -Department $NewDepartment -ErrorAction Stop
        if (-not $inNewGroup) {
            New-MgGroupMember -GroupId $newGroup.Id -DirectoryObjectId $user.Id -ErrorAction Stop
        }
    }
    catch {
        Write-Log "FAILED   $upn could not be moved: $($_.Exception.Message)"
        throw
    }

    # Remove the old access only after the new access is in place.
    if ($inOldGroup) {
        try {
            Remove-MgGroupMemberByRef -GroupId $oldGroup.Id -DirectoryObjectId $user.Id -ErrorAction Stop
        }
        catch {
            Write-Log "PARTIAL  $upn moved to $NewDepartment but is STILL in group $($oldGroup.DisplayName)"
            Write-Error "Removal from $($oldGroup.DisplayName) failed. Remove the user manually."
            return
        }
    }
    else {
        Write-Log "NOTE     $upn was not in group $($oldGroup.DisplayName)"
    }

    Write-Log "MOVED    $upn $oldDepartment -> $NewDepartment"
}
else {
    Write-Log "NOTHING CHANGED (WhatIf or declined)  would move $upn $oldDepartment -> $NewDepartment"
}
