---
name: win-safe-disk-cleanup
description: >-
  Investigate Windows disk usage and clean disposable caches and installer downloads on request.
  Use when a Windows user says "C: is full", asks "what's eating my disk space?" or "how can I free up space?",
  or they want to compare scans, analyze a WinDirStat export, check Codex temporary files and chat storage,
  or safely retire an old JetBrains IDE version on Windows.
metadata:
  version: "0.1.4"
---

# Safe disk cleanup on Windows

A scan or estimate leaves the scanned files untouched. Run a single on-demand scan and wait for its result. A request to run in the background does not authorize recurring jobs or automatic cleanup.

Run commands from this skill's directory. The scanner needs Python 3 (try `py -3` if `python` is missing). The cleanup helper needs PowerShell 7 (`pwsh`). If a prerequisite is missing, skip that helper and use an existing report or Windows Storage settings for read-only analysis. Don't install software or improvise deletions.

Keep baselines, reports and machine-specific findings in a local state directory outside the skill and synced folders. If a sandbox redirects Local AppData, use the user's verified state path for `$state`. This changes where reports go, not which caches the helper checks.

## Scan and compare

Use the Windows system drive by default. For another drive or folder, pass `--root` and use a separate state directory for that root. Reuse the same directory on subsequent scans.

```powershell
$state = Join-Path $env:LOCALAPPDATA 'win-safe-disk-cleanup'
python scripts/scan_disk.py --state-dir $state
```

| Agent | Long scan | When a write is blocked |
| --- | --- | --- |
| Claude Code | Use `run_in_background: true` and wait for notification. | Use the command's permission prompt. Report Windows access denials as skipped. |
| Codex | Check the background execution session until it exits. | For a sandbox restriction, request escalation for the same authorized command and paths. Respect denials. |

The first scan establishes a baseline. Later scans compare with the previous completed scan. Report measured free space separately from logical file sizes, which can double-count hard links. Note inaccessible paths and skipped links or cloud placeholders. File timestamps alone cannot establish net growth.

The scanner flags new files or file growth of at least 1 GiB, folder growth of at least 2 GiB, a free-space drop of at least 5 GiB, or a crossing below 20 GiB free. A flagged file can hide its parent folder's growth in the alert list. Compare sibling folders in `previous.json` and `latest.json` before another scan rotates them.

For gaps between scans or large WinDirStat exports, see [Investigating recent growth](references/recent-growth.md). For an unfamiliar cache, SDK or driver location, check [package and installer paths](references/application-data.md#package-and-installer-paths).

## Clean only when requested

Only an explicit request to clean authorizes deletion. Review the plan yourself against the user's requested categories, locations and exclusions. Ask before expanding that scope. A request to identify candidates or estimate savings is read-only.

The helper uses Windows profile and ProgramData locations independently of the scan root. Select the authorized categories at plan time. For [Codex temporary files](references/application-data.md#codex-temporary-files), report candidates only.

| `-Category` | Eligible data |
| --- | --- |
| `GoBuild` | Go build artifacts under the default local cache |
| `VSCode` | Downloaded extension packages |
| `NvidiaShader` | NVIDIA shader caches |
| `NvidiaDriver` | Older NVIDIA driver installer bundles |
| `Logitech` | G Hub package downloads |
| `JetBrainsPatch` | IDE patch downloads |

1. Generate a fresh plan. Both examples below use `GoBuild`. Substitute the same selection in both calls. Combine names without spaces, as in `-Category 'GoBuild,VSCode'`. Omitting `-Category` selects `All`. Use that scope only for a request covering all supported caches.

   ```powershell
   $state = Join-Path $env:LOCALAPPDATA 'win-safe-disk-cleanup'
   $report = Join-Path $state ("cleanup-" + [guid]::NewGuid().ToString('N'))
   pwsh -NoProfile -File scripts/clean_caches.ps1 -ReportDir $report -Category GoBuild
   ```

2. Record the printed `ReportDir` and `Category` across shell calls. Even for an empty plan, compare all three `BaseRoots` with Local AppData, Roaming AppData and ProgramData in the intended user's normal Windows context. If redirected or unverifiable, report incomplete coverage. Use the host's approval flow to repeat the preview in the correct context. Never apply the mismatched plan.
3. Check `cleanup-plan.json`, volumes, category totals, skipped paths and running installers. If the selection is too broad, generate a fresh, narrower plan. If any entry remains outside the request, stop and report it. Do not edit the JSON by hand.
4. If nothing qualifies, stop before `-Apply`. Report the largest measured candidates and suggest reviewing the Recycle Bin and Windows Settings → System → Storage → Temporary files. Leave those selections to the user.
5. Apply only the authorized, reviewed plan. Substitute the recorded absolute directory below. Never select a report by recency. A changed category selection or profile requires a new preview.

   ```powershell
   pwsh -NoProfile -File scripts/clean_caches.ps1 -ReportDir '<recorded absolute report directory>' -Category GoBuild -Apply
   ```

The helper rechecks eligibility and preserves the newest driver bundle, files created or modified within 72 hours, reparse points, locked or changed files, and directory containers. Leave permissions and running processes alone.

Preserve installed software, extensions, projects, personal files, saved games, browser profiles, chats, credentials, databases, local history, virtual disks, restore points, Windows Installer, WinSxS and Go module downloads. Uninstalling software, deleting history or changing cache settings requires a separate request.

Before retiring an old JetBrains version or editor integration, follow [version checks and backups](references/application-data.md#ides-and-agents). For Codex conversations, see [chat history](references/application-data.md#codex-chat-history).

Report before/after free space for each affected drive from `Volumes`, amounts removed by category, skipped files and backups. Flag unavailable measurements, account for unrelated disk activity and explain rebuild or download costs. After cleanup, rescan the same root to establish the next baseline.

## Checks

Run `python -B scripts/test_scan_disk.py` after scanner changes and `pwsh -NoProfile -File scripts/clean_caches.ps1 -SelfTest` after cleanup changes. Both use disposable fixtures. For discovery changes, give Claude Code and Codex the [test queries](evals/trigger_queries.json) without the expected labels. Compare their skill selections with `should_trigger` without executing the requests.
