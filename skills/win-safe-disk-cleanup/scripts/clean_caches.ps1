#Requires -Version 7.0
[CmdletBinding()]
param([switch]$Apply, [switch]$SelfTest, [string]$ReportDir, [string]$Category = 'All')
$ErrorActionPreference = 'Stop'

function Test-Contained([string]$Path, [string]$Root) {
    $full = [IO.Path]::GetFullPath($Path)
    $base = [IO.Path]::GetFullPath($Root).TrimEnd('\')
    return $full.StartsWith($base + '\', [StringComparison]::OrdinalIgnoreCase)
}

function Test-PlainPath([string]$Path, [string]$Root) {
    if (-not (Test-Contained $Path $Root)) { return $false }
    $cursor = [IO.Path]::GetFullPath($Path)
    while ($cursor) {
        try {
            if ([IO.File]::GetAttributes($cursor) -band [IO.FileAttributes]::ReparsePoint) { return $false }
        } catch [IO.FileNotFoundException] {
            # The directory-walk boundary probe deliberately uses a nonexistent child.
        } catch [IO.DirectoryNotFoundException] { }
        $parent = [IO.Path]::GetDirectoryName($cursor)
        if ($parent -eq $cursor) { break }
        $cursor = $parent
    }
    return $true
}

function Get-ReviewedPlan($File, $Eligible, $Skipped) {
    # Apply the intersection. A trimmed or edited plan cannot override age, pattern or installer checks.
    $current = [Collections.Generic.Dictionary[string,object]]::new([StringComparer]::Ordinal)
    foreach ($entry in $Eligible) { $current[$entry.Path] = $entry }
    $loaded = Get-Content -LiteralPath $File -Raw | ConvertFrom-Json
    foreach ($entry in $loaded) {
        $path = [string]$entry.Path
        $candidate = $current[$path]
        if ($candidate -and $candidate.Root -ceq $entry.Root -and $candidate.Category -ceq $entry.Category -and
            $candidate.Bytes -eq $entry.Bytes -and $candidate.WrittenTicks -eq $entry.WrittenTicks -and
            $candidate.CreatedTicks -eq $entry.CreatedTicks) {
            $candidate
            [void]$current.Remove($path)
        } else {
            $Skipped.Add([pscustomobject]@{Path=$path;Reason='Changed, duplicate or no longer eligible'})
        }
    }
}

function Assert-ReviewedFile($Entry) {
    if (-not (Test-PlainPath $Entry.Path $Entry.Root)) { throw 'Path changed or links detected' }
    $current = Get-Item -LiteralPath $Entry.Path -Force
    if ($current.PSIsContainer -or $current.Length -ne $Entry.Bytes -or
        $current.LastWriteTimeUtc.Ticks -ne $Entry.WrittenTicks -or
        $current.CreationTimeUtc.Ticks -ne $Entry.CreatedTicks) { throw 'File changed since plan' }
}

function Get-FreeSpace($Plan) {
    $free = @{}
    foreach ($entry in $Plan) {
        $root = [IO.Path]::GetPathRoot($entry.Path)
        if ($free.ContainsKey($root)) { continue }
        try { $free[$root] = [IO.DriveInfo]::new($root).AvailableFreeSpace }
        catch {
            $free[$root] = $null
            Write-Warning "Cannot measure free space on $root. $($_.Exception.Message)"
        }
    }
    return $free
}

function Get-VolumeChanges($Before, $After) {
    foreach ($root in ($Before.Keys | Sort-Object)) {
        $measured = $null -ne $Before[$root] -and $null -ne $After[$root]
        [pscustomobject]@{
            Volume = $root
            BeforeFreeGiB = if ($null -ne $Before[$root]) { [math]::Round($Before[$root]/1GB,3) }
            AfterFreeGiB = if ($null -ne $After[$root]) { [math]::Round($After[$root]/1GB,3) }
            ActualFreeGainGiB = if ($measured) { [math]::Round(($After[$root]-$Before[$root])/1GB,3) }
        }
    }
}

function Invoke-CacheCleanup {
    param([string]$LocalRoot, [string]$RoamingRoot, [string]$DataRoot,
          [bool]$InstallerActive, [string]$ReportDir, [switch]$Apply, [string]$Category = 'All')

    $labels = @{
        NvidiaShader = 'NVIDIA shader cache'
        VSCode = 'VS Code downloaded extension packages'
        Logitech = 'Logitech downloaded packages'
        GoBuild = 'Go compiled build cache'
        JetBrainsPatch = 'JetBrains old patch downloads'
        NvidiaDriver = 'NVIDIA older driver installer'
    }
    $selected = if ($Category -eq 'All') { $labels.Keys } else { $Category.Split(',') }
    foreach ($id in $selected) {
        if (-not $labels.ContainsKey($id)) { throw "Invalid category '$id'. Choose All or comma-separated names from $($labels.Keys -join ', ')." }
    }
    if (-not $ReportDir) { throw 'ReportDir is required.' }
    $ReportDir = [IO.Path]::GetFullPath($ReportDir)
    $summaryFile = Join-Path $ReportDir 'cleanup-summary.json'
    $baseRoots = [ordered]@{LocalAppData=$LocalRoot;RoamingAppData=$RoamingRoot;ProgramData=$DataRoot}
    foreach ($name in $baseRoots.Keys) {
        if (-not [IO.Path]::IsPathFullyQualified($baseRoots[$name])) { throw "Could not resolve $name." }
    }
    if ($Apply) {
        $review = Get-Content -LiteralPath $summaryFile -Raw | ConvertFrom-Json
        if ($review.Category -ne $Category) { throw 'Category selection differs from the reviewed plan.' }
        foreach ($name in $baseRoots.Keys) {
            if ($review.BaseRoots.$name -ne $baseRoots[$name]) { throw "$name changed. Generate and review a new plan." }
        }
    } else {
        [void][IO.Directory]::CreateDirectory($ReportDir)
    }
    $cutoff = [DateTime]::UtcNow.AddHours(-72)
    $targets = [Collections.Generic.List[object]]::new()
    $plan = [Collections.Generic.List[object]]::new()
    $skipped = [Collections.Generic.List[object]]::new()
    $preserved = [Collections.Generic.List[string]]::new()

    function Add-Target([string]$Id, [string]$Root, [string]$Pattern = '*') {
        if ($Id -in $selected -and (Test-Path -LiteralPath $Root -PathType Container)) {
            $targets.Add([pscustomobject]@{Category=$labels[$Id];Root=[IO.Path]::GetFullPath($Root);Pattern=$Pattern})
        }
    }

    Add-Target NvidiaShader (Join-Path $localRoot 'NVIDIA\DXCache')
    Add-Target NvidiaShader (Join-Path $localRoot 'NVIDIA\GLCache')
    Add-Target NvidiaShader (Join-Path $localRoot 'NVIDIA Corporation\NV_Cache')
    Add-Target VSCode (Join-Path $roamingRoot 'Code\CachedExtensionVSIXs')
    Add-Target Logitech (Join-Path $dataRoot 'LGHUB\cache') '^[0-9a-f]{64}$'
    Add-Target GoBuild (Join-Path $localRoot 'go-build') '^[0-9a-f]{64}-[ad]$'

    if (-not $installerActive) {
        $jetbrains = Join-Path $localRoot 'JetBrains'
        if ('JetBrainsPatch' -in $selected -and (Test-Path -LiteralPath $jetbrains)) {
            foreach ($ide in Get-ChildItem -LiteralPath $jetbrains -Directory) {
                if ($ide.Name -match '^(GoLand|IntelliJIdea|Rider|WebStorm|PyCharm)\d{4}\.\d+$') {
                    Add-Target JetBrainsPatch (Join-Path $ide.FullName 'tmp\patch-update')
                }
            }
        }
        $drivers = Join-Path $dataRoot 'NVIDIA Corporation\NVIDIA App\UpdateFramework\ota-artifacts\grd'
        if ('NvidiaDriver' -in $selected -and (Test-Path -LiteralPath $drivers)) {
            $bundles = @(Get-ChildItem -LiteralPath $drivers -Directory | Where-Object { $_.Name -match '^[0-9a-f]{32}$' } | Sort-Object CreationTimeUtc -Descending)
            if ($bundles.Count) { $preserved.Add($bundles[0].FullName) }
            foreach ($bundle in ($bundles | Select-Object -Skip 1)) {
                Add-Target NvidiaDriver $bundle.FullName
                Add-Target NvidiaDriver (Join-Path $drivers ('post-processing\' + $bundle.Name))
            }
        }
    } elseif ('JetBrainsPatch' -in $selected -or 'NvidiaDriver' -in $selected) {
        $preserved.Add('Installer caches skipped because an installer is running.')
    }

    foreach ($target in $targets) {
        $stack = [Collections.Generic.Stack[string]]::new()
        $stack.Push($target.Root)
        while ($stack.Count) {
            $directory = $stack.Pop()
            if (-not (Test-PlainPath (Join-Path $directory '__boundary_check__') $target.Root)) {
                $skipped.Add([pscustomobject]@{Path=$directory;Reason='Linked or unsafe path'})
                continue
            }
            try { $entries = @(Get-ChildItem -LiteralPath $directory -Force) }
            catch { $skipped.Add([pscustomobject]@{Path=$directory;Reason=$_.Exception.Message}); continue }
            foreach ($file in $entries) {
                if ($file.Attributes -band [IO.FileAttributes]::ReparsePoint) {
                    $skipped.Add([pscustomobject]@{Path=$file.FullName;Reason='Reparse point'})
                } elseif ($file.PSIsContainer) {
                    $stack.Push($file.FullName)
                } elseif (($target.Pattern -eq '*' -or $file.Name -match $target.Pattern) -and
                          $file.CreationTimeUtc -lt $cutoff -and $file.LastWriteTimeUtc -lt $cutoff) {
                    $plan.Add([pscustomobject]@{Category=$target.Category;Root=$target.Root;Path=$file.FullName;
                        Bytes=$file.Length;WrittenTicks=$file.LastWriteTimeUtc.Ticks;CreatedTicks=$file.CreationTimeUtc.Ticks})
                }
            }
        }
    }
    $planFile = Join-Path $ReportDir 'cleanup-plan.json'
    if ($Apply) {
        # Delete only what the user reviewed, not a fresh plan that may include newly aged files.
        if (-not (Test-Path -LiteralPath $planFile)) { throw 'No reviewed plan; run without -Apply first.' }
        $plan = @(Get-ReviewedPlan $planFile $plan $skipped)
    } else {
        ConvertTo-Json -InputObject @($plan) -Depth 4 | Set-Content -LiteralPath $planFile -Encoding utf8
    }
    $before = Get-FreeSpace $plan
    $removed = [Collections.Generic.List[object]]::new()
    if ($Apply) {
        foreach ($entry in $plan) {
            try {
                Assert-ReviewedFile $entry
                # Do not clear caches currently held open by an app or driver.
                $handle = [IO.File]::Open($entry.Path, [IO.FileMode]::Open, [IO.FileAccess]::Read, [IO.FileShare]::None)
                $handle.Dispose()
                Remove-Item -LiteralPath $entry.Path -Force
                $removed.Add($entry)
            } catch { $skipped.Add([pscustomobject]@{Path=$entry.Path;Reason=$_.Exception.Message}) }
        }
    }
    $volumes = @(Get-VolumeChanges $before (Get-FreeSpace $plan))
    # Preserve the original scalar fields only when they identify a single volume.
    $single = if ($volumes.Count -eq 1) { $volumes[0] }
    $summary = [pscustomobject]@{
        Mode=$(if ($Apply) {'Applied'} else {'Plan only'});Time=[DateTime]::Now.ToString('o');
        ReportDir=$ReportDir;Category=$Category;BaseRoots=$baseRoots;Volumes=$volumes
        BeforeFreeGiB=$single.BeforeFreeGiB;AfterFreeGiB=$single.AfterFreeGiB;ActualFreeGainGiB=$single.ActualFreeGainGiB
        PlannedFiles=$plan.Count;RemovedFiles=$removed.Count;SkippedCount=$skipped.Count;
        PlannedCategories=@($plan | Group-Object Category | ForEach-Object {
            [pscustomobject]@{Category=$_.Name;Files=$_.Count;GiB=[math]::Round(($_.Group | Measure-Object Bytes -Sum).Sum/1GB,3)} });
        RemovedCategories=@($removed | Group-Object Category | ForEach-Object {
            [pscustomobject]@{Category=$_.Name;Files=$_.Count;GiB=[math]::Round(($_.Group | Measure-Object Bytes -Sum).Sum/1GB,3)} });
        Preserved=$preserved.ToArray();SkippedExamples=@($skipped | Select-Object -First 20)
    }
    $summary | ConvertTo-Json -Depth 6 | Set-Content -LiteralPath $summaryFile -Encoding utf8
    ConvertTo-Json -InputObject @($skipped) -Depth 4 | Set-Content -LiteralPath (Join-Path $ReportDir 'cleanup-skipped.json') -Encoding utf8
    return $summary
}

if ($MyInvocation.InvocationName -eq '.') { return }
if ($SelfTest) {
    & (Join-Path $PSScriptRoot 'test_clean_caches.ps1')
    return
}

$settings = @{
    LocalRoot = [Environment]::GetFolderPath('LocalApplicationData')
    RoamingRoot = [Environment]::GetFolderPath('ApplicationData')
    DataRoot = [Environment]::GetFolderPath('CommonApplicationData')
    InstallerActive = @(Get-Process | Where-Object { $_.ProcessName -match '^(setup|msiexec|NVIDIAInstaller|NVI2|installer)$' }).Count -gt 0
    ReportDir = $ReportDir
    Category = $Category
    Apply = $Apply
}
Invoke-CacheCleanup @settings | ConvertTo-Json -Depth 6
