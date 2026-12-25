# graph-automation

PowerShell scripts that use **Microsoft Graph** to answer identity administration questions and to run the user lifecycle (Joiner, Mover, Leaver).

These scripts are part of my [IAM home lab](https://github.com/rodrigoarcia/iam-lab). They run against a separate lab tenant with synthetic data, never against a work tenant.

> **How this was built:** I drafted the first version of each script with an AI assistant (Claude), then read it, ran it against my own lab tenant, and checked the results by hand and in the Entra audit log. I use AI to write faster, and I validate what it produces.

## Scripts

| Script | What it does | Changes data? | Status |
|---|---|---|---|
| [`Get-ExpiringAppCredentials.ps1`](Get-ExpiringAppCredentials.ps1) | Lists app registration **secrets and certificates** that are expired or close to expiring | No, read-only | Tested in my lab tenant |
| [`New-LabUser.ps1`](New-LabUser.ps1) | **Joiner:** creates a user and adds the user to the department group | Yes | Tested in my lab tenant |
| [`Move-LabUser.ps1`](Move-LabUser.ps1) | **Mover:** changes the department and fixes the group membership | Yes | Tested in my lab tenant |
| [`Disable-LabUser.ps1`](Disable-LabUser.ps1) | **Leaver:** disables the user, resets the password, revokes sessions and removes the groups | Yes | Tested in my lab tenant |

Write-ups with screenshots: [Part 5](https://github.com/rodrigoarcia/iam-lab/blob/main/docs/02-powershell-graph-expiring-credentials.md) (expiring credentials) and [Part 6](https://github.com/rodrigoarcia/iam-lab/blob/main/docs/03-powershell-graph-joiner-mover-leaver.md) (Joiner, Mover, Leaver).

## Why this matters

When an app secret or certificate expires, the integration that uses it stops working, often without warning. A regular report of upcoming expirations lets an admin rotate credentials *before* something breaks.

User lifecycle work is the same kind of problem. Done by hand it is slow and easy to get wrong, and the riskiest part is the **Mover**: if the old access is not removed, the person collects permissions over time (privilege creep). A script does the steps in the same order every time, can be tested with `-WhatIf`, and leaves a log.

## Get-ExpiringAppCredentials.ps1

**What it checks:** every app registration in the tenant, both client secrets and certificates.

**Statuses** (thresholds can be changed with parameters):

| Status | Meaning |
|---|---|
| `Expired` | The credential has already expired |
| `Critical` | 30 days or fewer left (`-CriticalDays`) |
| `Warning` | 90 days or fewer left (`-WarningDays`) |
| `OK` | More than 90 days left |

**Requirements**

- PowerShell 7
- Microsoft Graph PowerShell modules: `Microsoft.Graph.Authentication` and `Microsoft.Graph.Applications`
- A sign-in with the **`Application.Read.All`** permission (delegated, read-only)

**Run it**

```powershell
Install-Module Microsoft.Graph.Authentication, Microsoft.Graph.Applications -Scope CurrentUser

Connect-MgGraph -TenantId "<your-tenant>.onmicrosoft.com" -Scopes "Application.Read.All" -NoWelcome
.\Get-ExpiringAppCredentials.ps1
```

**Example output** (lab tenant with three test apps, run on December 22, 2026):

```text
Checked 3 app registration(s).

App                     Type   Name                      EndsOn     DaysLeft Status
---                     ----   ----                      ------     -------- ------
lab-app-expiring-soon   Secret lab-test-secret           2027-01-01        9 Critical
lab-app-expiring-medium Secret lab-app-expiring-medium   2027-02-20       59 Warning
lab-app-healthy         Secret lab-app-healthy           2027-06-30      189 OK

Status   Count
------   -----
Critical     1
OK           1
Warning      1
```

## Joiner, Mover, Leaver scripts

These three scripts **change data**, so they have extra safety rules.

**Requirements**

- PowerShell 7
- Microsoft Graph PowerShell modules for users and groups: `Microsoft.Graph.Authentication`, `Microsoft.Graph.Users`, `Microsoft.Graph.Users.Actions` and `Microsoft.Graph.Groups`
- A sign-in as the lab admin with these delegated permissions:

| Permission | Used by |
|---|---|
| `User.ReadWrite.All` | Joiner, Mover, Leaver |
| `GroupMember.ReadWrite.All` | Joiner, Mover, Leaver |
| `Group.Read.All` | Joiner, Mover, Leaver |
| `User-PasswordProfile.ReadWrite.All` | Leaver only (needed for the password reset in my tenant) |

```powershell
Connect-MgGraph -TenantId "<your-tenant>.onmicrosoft.com" `
    -Scopes "User.ReadWrite.All","GroupMember.ReadWrite.All","Group.Read.All","User-PasswordProfile.ReadWrite.All" -NoWelcome
```

**How the scripts expect the tenant to look:** users have the `Department` field filled with `IT`, `HR` or `Finance`, and there is one group per department named in upper case (`IT`, `HR`, `FINANCE`).

### New-LabUser.ps1 (Joiner)

Creates `lab.<first>.<last>` with a random password that must be changed at first sign-in, then adds the user to the department group. It skips if the user already exists, and retries the group step because a new user can take a few seconds to be visible.

```powershell
.\New-LabUser.ps1 -FirstName Ana -LastName Test -Department IT -WhatIf   # test first
.\New-LabUser.ps1 -FirstName Ana -LastName Test -Department IT
```

### Move-LabUser.ps1 (Mover)

Changes the department and then fixes the groups **in this order**: update the department, add to the new group, remove from the old group. If the removal fails, the script reports `PARTIAL`, because the user would keep old access.

```powershell
.\Move-LabUser.ps1 -UserName lab.ana.test -NewDepartment HR -WhatIf
.\Move-LabUser.ps1 -UserName lab.ana.test -NewDepartment HR
```

### Disable-LabUser.ps1 (Leaver)

Turns off the access and **never deletes the user** (a deleted user stays 30 days in Deleted users, but deleting is a decision for whoever owns the retention rules).

Steps, in this order: disable the account, reset the password to a random value, revoke the sign-in sessions, remove the user from the groups.

- `-Ticket` is mandatory. It is the reference of the signed request that approves the offboarding, and it is written to the log.
- Before it changes anything, the script shows a warning, saves what the user had (ticket, enabled state, groups) in the log, and asks you to type `YES`. `-WhatIf` skips the question, and `-Force` skips it for automation.
- `-KeepAccountEnabled` is for the case where a manager needs the laptop or account for a while. The account stays enabled, the password is still reset, and the technician sets a temporary password by hand. Disable the account later.
- If the request is only for the mailbox, give delegated access in Exchange first (outside this script), then run the script normally.

```powershell
.\Disable-LabUser.ps1 -UserName lab.ana.test -Ticket LAB-0001 -WhatIf
.\Disable-LabUser.ps1 -UserName lab.ana.test -Ticket LAB-0001
.\Disable-LabUser.ps1 -UserName lab.ana.test -Ticket LAB-0001 -KeepAccountEnabled
```

### Example log lines

The scripts write one line per action to `logs\*.log` (git ignores the logs). The domain is replaced here by a placeholder.

```text
2026-12-23 20:43:39 CREATED  lab.ana.test@<lab-domain> department=IT group=IT
2026-12-23 21:19:55 MOVED    lab.ana.test@<lab-domain> IT -> HR
2026-12-23 21:55:03 BEFORE   lab.ana.test@<lab-domain> ticket=LAB-0001 enabled=False groups=
2026-12-23 21:55:06 DISABLED lab.ana.test@<lab-domain>
2026-12-23 21:55:07 PASSWORD lab.ana.test@<lab-domain> password reset to a random value
2026-12-23 21:55:07 REVOKED  lab.ana.test@<lab-domain> sign-in sessions
2026-12-23 21:55:07 LEAVER   lab.ana.test@<lab-domain> ticket=LAB-0001 offboarded (account kept, not deleted)
```

Possible results are `CREATED`, `MOVED`, `LEAVER`, `SKIPPED` (nothing to do), `FAILED`, `PARTIAL` (some steps failed, check the log) and `NOTHING CHANGED` (`-WhatIf` or declined).

### Known limits

- **The Leaver does not remove saved MFA methods yet.** It resets the password and revokes sessions. Removing registered MFA methods needs another module and the `UserAuthenticationMethod.ReadWrite.All` permission. It is on the roadmap.
- It only manages the directory: no mailbox, licenses, devices or manager notification.
- Members of dynamic groups are not changed, because their membership is rule based. The Leaver only logs a note.
- Tested on test users in a lab tenant, with one run per case. This is a learning project, not a production tool.

## Design and security choices

- **Least privilege:** the read-only script asks only for `Application.Read.All`. The lifecycle scripts ask only for the permissions listed above.
- **Lab only:** the Joiner, Mover and Leaver stop unless the signed-in account is the lab admin. The Mover and Leaver accept only user names that start with `lab.`.
- **`-WhatIf` on every script that changes data**, and the log is still written during `-WhatIf`.
- **No secrets stored:** the scripts sign in interactively. There is no client secret, certificate or token in the code or in this repository.
- **No domain in the code:** the domain is read from the signed-in account.
- **Passwords never printed or saved:** random passwords are generated in memory and discarded.
- **Sign-in is pinned to one tenant** with `-TenantId`, to avoid connecting to the wrong one by mistake.
- **Reads dates, not values:** Graph never returns secret values after creation, and the expiry report only reads the expiration dates.
- **No identifiers in reports:** the expiry report has no app IDs, tenant IDs or secret values, so it is safe to share.
- **UTC and whole days:** the expiry report compares dates in UTC, so the time of day does not change the result.

## Roadmap

- [x] Joiner / Mover / Leaver scripts for the lab tenant
- [x] Use `-WhatIf` on every script that changes something
- [ ] Leaver: list and remove saved MFA methods
- [ ] Option to save the expiry report as a Markdown file

## Notes

All data shown here comes from a lab tenant with synthetic test apps and users. Real tenant reports and logs should never be committed to this repository (see [`.gitignore`](.gitignore)).
