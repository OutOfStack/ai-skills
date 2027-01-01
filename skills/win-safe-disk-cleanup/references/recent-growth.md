# Investigating recent growth

## Gaps between scans

Use measured free space at each scan as the endpoints. Compare folder totals one level at a time and include decreases. A folder missing from a snapshot may have been inaccessible or below the scanner's 64 MiB threshold. A file may have been below 256 MiB.

When available, NTFS event 142 gives free-space ranges between samples. In PowerShell 7, set `$volume` to the drive letter with its colon and `$start` to the start of the requested interval as a `DateTime`.

```powershell
$filter = @{
    LogName = 'Microsoft-Windows-Ntfs/Operational'
    Id = 142
    VolumeName = $volume
    StartTime = $start
}
Get-WinEvent -FilterHashtable $filter -Oldest | ForEach-Object {
    $data = @{}
    foreach ($field in ([xml]$_.ToXml()).Event.EventData.Data) {
        $data[$field.Name] = $field.InnerText
    }
    if ($data.ClusterSize -and $data.AvailableClustersMin -and $data.AvailableClustersMax) {
        [pscustomobject]@{
            IntervalEnd = $_.TimeCreated
            LowGiB = [math]::Round([double]$data.AvailableClustersMin * $data.ClusterSize / 1GB, 2)
            HighGiB = [math]::Round([double]$data.AvailableClustersMax * $data.ClusterSize / 1GB, 2)
            PagefileGiB = if ($data.PageFileSizeInBytes) {
                [math]::Round([double]$data.PageFileSizeInBytes / 1GB, 2)
            }
        }
    }
}
```

Compare adjacent intervals and pagefile size before treating a reboot peak or installation dip as sustained. Correlate changes with installer events and file timestamps. Report gaps in coverage. A single snapshot cannot establish which files grew.

## Large WinDirStat CSV exports

Stream rows locally with a CSV reader in bounded batches. Check the header, row counts, totals and source timestamp. Sum file rows only. Folder rows already include their descendants.

For valid nonzero `Index` values, group by volume and file ID across all batches. Check that repeated IDs agree on physical size. Count each allocation once and show shared data separately. Extra paths inflate the raw total. Removing one path does not free data still referenced elsewhere. If IDs are missing or inconsistent, qualify the estimate.

Recheck live free space, the pagefile and the Recycle Bin before estimating savings. Keep full exports local and save only the relevant summary in the state directory.
