# graph-automation

PowerShell scripts that use **Microsoft Graph** to answer identity administration questions. Every script starts **read-only**: it reports, it does not change anything.

These scripts are part of my [IAM home lab](https://github.com/rodrigoarcia/iam-lab). They run against a separate lab tenant with synthetic data, never against a work tenant.

> **How this was built:** I drafted the first version with an AI assistant (Claude), then read it, ran it against my own lab tenant, and checked the results by hand. I use AI to write faster, and I validate what it produces.

## Scripts

| Script | What it does | Status |
|---|---|---|
| [`Get-ExpiringAppCredentials.ps1`](Get-ExpiringAppCredentials.ps1) | Lists app registration **secrets and certificates** that are expired or close to expiring | Tested in my lab tenant |

## Why this matters

When an app secret or certificate expires, the integration that uses it stops working, often without warning. Single sign-on, automation jobs and APIs are common victims. A regular report of upcoming expirations lets an admin rotate credentials *before* something breaks.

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

## Design and security choices

- **Read-only:** the script only asks for `Application.Read.All`. It cannot change apps, users or policies.
- **No secrets stored:** it signs in interactively. There is no client secret, certificate or token in the code or in this repository.
- **Reads dates, not values:** Graph never returns secret values after creation, and the script only reads the expiration dates.
- **No identifiers in the output:** the report has no app IDs, tenant IDs or secret values, so it is safe to share.
- **UTC and whole days:** the script compares dates in UTC, so the time of day does not change the result.
- **Sign-in is pinned to one tenant** with `-TenantId`, to avoid connecting to the wrong one by mistake.

## Roadmap

- [ ] Option to save the report as a Markdown file
- [ ] Joiner / Mover / Leaver script for the lab tenant (create, change and disable users)
- [ ] Use `-WhatIf` on every script that changes something

## Notes

All data shown here comes from a lab tenant with synthetic test apps. Real tenant reports should never be committed to this repository (see [`.gitignore`](.gitignore)).
