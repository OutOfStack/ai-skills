# Application data on Windows

Use only the sections that match the software and paths found in the scan. Verify the current installation and the user's request before acting.

## Package and installer paths

- **Package caches.** Check actual paths in the user's normal environment. For Go, compare `go env GOCACHE GOMODCACHE` with the helper's default `%LOCALAPPDATA%\go-build` target. Keep [module downloads](https://go.dev/ref/mod#module-cache) separate from [build artifacts](https://pkg.go.dev/cmd/go#hdr-Build_and_test_caching). For pnpm, verify `pnpm store path` on the target drive before [pruning unreferenced packages](https://pnpm.io/cli/store).
- **Installers and drivers.** Separate downloaded and unpacked bundles from installed components. Verify the active driver location and status before and after any authorized installer cleanup. [Visual Studio installation paths](https://learn.microsoft.com/en-us/visualstudio/install/change-installation-locations?view=visualstudio) can differ for the product, download cache and SDKs. Compare `vswhere.exe -all -products *`, `CachePath`, `SharedInstallationPath` and `KitsRoot10` with the setup logs.

## IDEs and agents

In-place updates can leave old directory names. Verify JetBrains versions using `product-info.json`, uninstall records, `.home` pointers and running processes. Versioned AppData profiles may hold [settings and local history](https://www.jetbrains.com/help/go/directories-used-by-the-ide-to-store-settings-caches-plugins-and-logs.html).

Before an authorized retirement, confirm which installation owns each profile. Skip active or ambiguous versions. Back up settings, history, scratches and other user data outside the removal tree and verify the backup before removing obsolete profiles. Check for shared runtimes and preserve standalone tools when removing an editor integration.

## Codex temporary files

Treat this as a read-only inventory. Resolve `CODEX_HOME` or use the default `%USERPROFILE%\.codex`. Both `tmp` and `.tmp` can contain live data. The Windows temporary attribute alone can match runtime executables.

Report candidate paths, sizes and last-write times for stale command wrappers, scratch repositories and plugin staging directories. Flag active processes, locks, linked paths and uncertain ownership. The helper has no tested Codex cleanup target. Leave the files in place and explain that limitation, including for an explicit cleanup request. Never improvise a deletion routine or add these files to another cache's plan.

## Codex chat history

Measure session files by size and last activity without reading conversations. Older `.jsonl.zst` files may already be compressed. The [history file limit](https://learn.chatgpt.com/docs/config-file/config-advanced#history-persistence) covers `history.jsonl` and does not establish a size limit for `sessions`.

[Permanent chat deletion](https://help.openai.com/en/articles/20001333-archiving-and-deleting-codex-chats-in-the-chatgpt-app) requires separate authorization and can affect side chats. Check thread activity against the user's cutoff in local time. Preserve parents with newer descendants. Use the app or a supported `codex delete` command with verified IDs, then verify that newer chats remain. Never rewrite indexed session files, delete them directly or edit chat databases.
