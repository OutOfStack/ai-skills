$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'clean_caches.ps1')
$temp = [IO.Path]::GetTempPath()
$fixture = Join-Path $temp ('cleanup-check-' + [guid]::NewGuid().ToString('N'))
$settings = @{
    LocalRoot = Join-Path $fixture 'Local'
    RoamingRoot = Join-Path $fixture 'Roaming'
    DataRoot = Join-Path $fixture 'ProgramData'
    ReportDir = Join-Path $fixture 'reviewed plan'
}
$cache = Join-Path $settings.LocalRoot 'NVIDIA\DXCache'
$personal = Join-Path $fixture 'personal'
$link = Join-Path $cache 'linked'
$drivers = Join-Path $settings.DataRoot 'NVIDIA Corporation\NVIDIA App\UpdateFramework\ota-artifacts\grd'
# The newest must sort last by name so a missing creation-time sort is detected.
$newBundle = Join-Path $drivers ('b' * 32)
$oldBundle = Join-Path $drivers ('a' * 32)
$now = [DateTime]::UtcNow

function New-FixtureFile($Directory, $Name, $CreatedHours = 73, $WrittenHours = 73) {
    $path = Join-Path $Directory $Name
    if (-not (Test-PlainPath $path $fixture)) { throw "Unsafe fixture path $path" }
    [void][IO.Directory]::CreateDirectory($Directory)
    [IO.File]::WriteAllText($path, 'fixture')
    [IO.File]::SetCreationTimeUtc($path, $now.AddHours(-$CreatedHours))
    [IO.File]::SetLastWriteTimeUtc($path, $now.AddHours(-$WrittenHours))
    return $path
}

function Assert-Rejected([scriptblock]$Action, [string]$Expected) {
    try { $null = & $Action }
    catch {
        if ($_.Exception.Message -like $Expected) { return }
        throw
    }
    throw "Expected rejection matching '$Expected'"
}

[void](New-Item -ItemType Directory -Path $fixture)
try {
    foreach ($invalid in @('', 'Unknown', 'GoBuild,', 'All,VSCode', 'GoBuild,Typo')) {
        Assert-Rejected { Invoke-CacheCleanup @settings -Category $invalid } 'Invalid category*'
    }
    $empty = Invoke-CacheCleanup @settings
    if ($empty.PlannedFiles -or $empty.Volumes.Count) { throw 'Empty plan reported a target' }
    $saved = Get-Content -LiteralPath (Join-Path $empty.ReportDir 'cleanup-summary.json') -Raw | ConvertFrom-Json
    if ($saved.BaseRoots.LocalAppData -ne $settings.LocalRoot -or
        $saved.BaseRoots.RoamingAppData -ne $settings.RoamingRoot -or
        $saved.BaseRoots.ProgramData -ne $settings.DataRoot) { throw 'Empty plan hid its profile roots' }
    $changes = @(Get-VolumeChanges @{'X:\'=2GB; 'Y:\'=3GB; 'Z:\'=$null} @{'X:\'=3GB; 'Y:\'=2GB; 'Z:\'=1GB})
    if ($changes.Count -ne 3 -or $changes[0].ActualFreeGainGiB -ne 1 -or
        $changes[1].ActualFreeGainGiB -ne -1 -or $null -ne $changes[2].ActualFreeGainGiB) {
        throw 'Multiple or unmeasurable volumes reported incorrectly'
    }

    foreach ($outside in @($cache, "$cache-other\item", "$cache\..\personal.txt")) {
        if (Test-Contained $outside $cache) { throw "Unsafe path accepted: $outside" }
    }
    $remove = New-FixtureFile $cache 'delete.bin'
    $trimmed = New-FixtureFile $cache 'unselected.bin'
    $changed = New-FixtureFile $cache 'changed.bin'
    $locked = New-FixtureFile $cache 'locked.bin'
    $recentCreate = New-FixtureFile $cache 'recent-create.bin' 71 80
    $recentWrite = New-FixtureFile $cache 'recent-write.bin' 80 71
    $userFile = New-FixtureFile $personal 'keep.txt'
    $oldDriver = New-FixtureFile $oldBundle 'driver.exe'
    $newDriver = New-FixtureFile $newBundle 'driver.exe'
    $codexTemp = New-FixtureFile (Join-Path $fixture '.codex\tmp') 'wrapper.cmd'
    [IO.Directory]::SetCreationTimeUtc($newBundle, $now.AddDays(-4))
    [IO.Directory]::SetCreationTimeUtc($oldBundle, $now.AddDays(-5))
    [void](New-Item -ItemType Junction -Path $link -Target $personal)
    if (Test-PlainPath (Join-Path $link 'keep.txt') $cache) { throw 'Junction escape accepted' }

    $preview = Invoke-CacheCleanup @settings
    $planFile = Join-Path $preview.ReportDir 'cleanup-plan.json'
    $plan = @(Get-Content -LiteralPath $planFile -Raw | ConvertFrom-Json)
    $expected = @($remove, $trimmed, $changed, $locked, $oldDriver)
    if ($preview.RemovedFiles -or $preview.PlannedFiles -ne $expected.Count -or
        (Compare-Object $expected $plan.Path) -or $preview.Preserved -notcontains $newBundle) {
        throw 'Plan failed age, junction or newest-driver checks'
    }
    foreach ($path in $expected) {
        if (-not [IO.File]::Exists($path)) { throw "Preview deleted $path" }
    }

    # A running installer invalidates a previously eligible bundle, even in a one-entry plan.
    ConvertTo-Json -InputObject @($plan | Where-Object Path -eq $oldDriver) | Set-Content -LiteralPath $planFile
    $blocked = Invoke-CacheCleanup @settings -Apply -InstallerActive $true
    if ($blocked.RemovedFiles -or -not [IO.File]::Exists($oldDriver)) { throw 'Installer protection failed' }

    # Trim the reviewed plan, then simulate an invalid entry with matching metadata.
    $reviewed = @($plan | Where-Object Path -ne $trimmed)
    foreach ($path in @($recentCreate, $userFile)) {
        $file = Get-Item -LiteralPath $path
        $reviewed += [pscustomobject]@{
            Root=$cache;Category='NVIDIA shader cache';Path=$path;Bytes=$file.Length
            WrittenTicks=$file.LastWriteTimeUtc.Ticks;CreatedTicks=$file.CreationTimeUtc.Ticks
        }
    }
    ConvertTo-Json -InputObject $reviewed | Set-Content -LiteralPath $planFile
    $late = New-FixtureFile $cache 'not-in-plan.bin'
    $record = $plan | Where-Object Path -eq $changed
    Assert-ReviewedFile $record
    [IO.File]::SetLastWriteTimeUtc($changed, $now.AddHours(-74))
    Assert-Rejected { Assert-ReviewedFile $record } 'File changed since plan'
    $handle = [IO.File]::Open($locked, 'Open', 'Read', 'None')
    try { $result = Invoke-CacheCleanup @settings -Apply }
    finally { $handle.Dispose() }

    if ($result.RemovedFiles -ne 2 -or [IO.File]::Exists($remove) -or [IO.File]::Exists($oldDriver)) {
        throw 'Apply failed to remove exactly the eligible, reviewed files'
    }
    foreach ($path in @($userFile, $trimmed, $changed, $locked, $recentCreate, $recentWrite, $late, $newDriver, $codexTemp)) {
        if ([IO.File]::ReadAllText($path) -ne 'fixture') { throw "Protected fixture changed: $path" }
    }
    if ($result.Volumes.Count -ne 1 -or $result.Volumes[0].Volume -ne [IO.Path]::GetPathRoot($fixture) -or
        $null -eq $result.BeforeFreeGiB -or $null -eq $result.AfterFreeGiB) { throw 'Wrong target volume' }
    '[]' | Set-Content -LiteralPath $planFile
    $nothing = Invoke-CacheCleanup @settings -Apply
    if ($nothing.RemovedFiles -or -not [IO.File]::Exists($trimmed)) { throw 'Empty reviewed plan deleted files' }

    $goRoot = Join-Path $settings.LocalRoot 'go-build\ab'
    $go = New-FixtureFile $goRoot (('a' * 64) + '-d')
    $other = New-FixtureFile $goRoot 'keep.txt'
    $vsix = New-FixtureFile (Join-Path $settings.RoamingRoot 'Code\CachedExtensionVSIXs') 'download.vsix'
    $onlyGo = Invoke-CacheCleanup @settings -Category GoBuild
    $entries = @(Get-Content -LiteralPath $planFile -Raw | ConvertFrom-Json)
    if ($onlyGo.Category -ne 'GoBuild' -or $entries.Count -ne 1 -or $entries[0].Path -ne $go) {
        throw 'Go-only preview included unrelated files'
    }
    Assert-Rejected { Invoke-CacheCleanup @settings -Apply } 'Category selection differs*'
    Assert-Rejected { Invoke-CacheCleanup @settings -Category VSCode -Apply } 'Category selection differs*'
    foreach ($rootName in @('LocalRoot','RoamingRoot','DataRoot')) {
        $redirected = $settings.Clone()
        $redirected[$rootName] = Join-Path $fixture 'redirected'
        Assert-Rejected { Invoke-CacheCleanup @redirected -Category GoBuild -Apply } '*changed. Generate*'
    }
    # Even a valid, eligible entry copied from the original all-categories plan is out of scope.
    $entries += $plan | Where-Object Path -eq $trimmed
    ConvertTo-Json -InputObject $entries | Set-Content -LiteralPath $planFile
    $applied = Invoke-CacheCleanup @settings -Category GoBuild -Apply
    if ($applied.RemovedFiles -ne 1 -or [IO.File]::Exists($go) -or -not [IO.File]::Exists($vsix) -or
        -not [IO.File]::Exists($trimmed) -or -not [IO.File]::Exists($other)) { throw 'Go-only Apply failed' }

    $secondGo = New-FixtureFile $goRoot (('b' * 64) + '-a')
    $pair = Invoke-CacheCleanup @settings -Category 'GoBuild,VSCode'
    $both = Invoke-CacheCleanup @settings -Category 'GoBuild,VSCode' -Apply
    if ($pair.PlannedFiles -ne 2 -or $both.RemovedFiles -ne 2 -or [IO.File]::Exists($secondGo) -or
        [IO.File]::Exists($vsix) -or -not [IO.File]::Exists($trimmed)) { throw 'Multi-category selection failed' }
    'Cleanup fixture checks passed.'
} finally {
    if ([IO.Directory]::Exists($link) -and (Test-Contained $link $fixture)) { [IO.Directory]::Delete($link) }
    $resolved = (Resolve-Path -LiteralPath $fixture).ProviderPath
    if ($resolved -cne $fixture -or -not (Test-PlainPath $resolved $temp)) { throw 'Unsafe test directory' }
    Remove-Item -LiteralPath $resolved -Recurse -Force
}
