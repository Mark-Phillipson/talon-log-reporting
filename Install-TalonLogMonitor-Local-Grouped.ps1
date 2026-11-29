#requires -Version 5.1
[CmdletBinding()]
param([switch]$Install,[switch]$RunNow,[switch]$UpdateTask)
$ErrorActionPreference='Stop'
$LogPath=Join-Path $env:APPDATA 'talon\talon.log'
$Root=Join-Path $env:LOCALAPPDATA 'TalonLogMonitor'
$StatePath=Join-Path $Root 'state.json'
$ReportRoot=Join-Path $Root 'Reports'
$TaskName='Talon Daily Log Report'

function Set-MonitorTask {
    $engine=Join-Path $PSHOME 'pwsh.exe'
    if(!(Test-Path -LiteralPath $engine)){$engine=Join-Path $PSHOME 'powershell.exe'}
    if(!(Test-Path -LiteralPath $engine)){throw "PowerShell executable not found under $PSHOME"}
    $action=New-ScheduledTaskAction -Execute $engine -Argument "-NoProfile -WindowStyle Hidden -ExecutionPolicy Bypass -File `"$PSCommandPath`""
    $trigger=New-ScheduledTaskTrigger -Daily -At '7:30 AM'
    $settings=New-ScheduledTaskSettingsSet -StartWhenAvailable -ExecutionTimeLimit (New-TimeSpan -Minutes 5)
    $principal=New-ScheduledTaskPrincipal -UserId ([System.Security.Principal.WindowsIdentity]::GetCurrent().Name) -LogonType Interactive -RunLevel Limited
    Register-ScheduledTask -TaskName $TaskName -Action $action -Trigger $trigger -Settings $settings -Principal $principal -Description 'Create a local Talon log HTML report and Windows notification.' -Force -ErrorAction Stop | Out-Null
    Write-Host "Scheduled task set for 7:30 AM: $TaskName" -ForegroundColor Green
}
function Install-Monitor {
    if(!(Test-Path -LiteralPath $LogPath)){throw "Talon log not found: $LogPath"}
    New-Item -ItemType Directory -Path $Root,$ReportRoot -Force | Out-Null
    # Preserve the old byte offset. Only seed it if this is a genuinely fresh installation.
    if(!(Test-Path -LiteralPath $StatePath)){
        $f=Get-Item -LiteralPath $LogPath
        [pscustomobject]@{Length=[long]$f.Length;LastWriteUtc=$f.LastWriteTimeUtc.ToString('o')} | ConvertTo-Json | Set-Content -LiteralPath $StatePath -Encoding UTF8
    }
    Set-MonitorTask
    foreach($old in @((Join-Path $Root 'config.json'),(Join-Path $Root 'gmail-credential.xml'))){
        if(Test-Path -LiteralPath $old){Remove-Item -LiteralPath $old -Force}
    }
    Write-Host "Reports folder: $ReportRoot"
    Write-Host 'Old Gmail configuration and credential removed.' -ForegroundColor Green
}
function Show-ReportNotification([string]$ReportPath,[string]$Message) {
    try {
        Add-Type -AssemblyName System.Windows.Forms
        Add-Type -AssemblyName System.Drawing
        $notify=New-Object System.Windows.Forms.NotifyIcon
        $notify.Icon=[System.Drawing.SystemIcons]::Information
        $notify.Visible=$true
        $notify.BalloonTipTitle='Talon log report ready'
        $notify.BalloonTipText=$Message
        $notify.BalloonTipIcon=[System.Windows.Forms.ToolTipIcon]::Info
        $openReport={if(Test-Path -LiteralPath $ReportPath){Start-Process -FilePath $ReportPath}}.GetNewClosure()
        $notify.add_BalloonTipClicked($openReport)
        $notify.add_DoubleClick($openReport)
        $notify.ShowBalloonTip(10000)
        $until=[DateTime]::UtcNow.AddSeconds(15)
        while([DateTime]::UtcNow -lt $until){[System.Windows.Forms.Application]::DoEvents();Start-Sleep -Milliseconds 200}
        $notify.Visible=$false
        $notify.Dispose()
    } catch {Write-Warning "Report saved, but notification failed: $($_.Exception.Message)"}
}
function Invoke-LogReport {
    if(!(Test-Path -LiteralPath $LogPath)){throw "Talon log not found: $LogPath"}
    New-Item -ItemType Directory -Path $ReportRoot -Force | Out-Null
    $state=$null
    if(Test-Path -LiteralPath $StatePath){$state=Get-Content -LiteralPath $StatePath -Raw | ConvertFrom-Json}
    $stream=[IO.File]::Open($LogPath,[IO.FileMode]::Open,[IO.FileAccess]::Read,([IO.FileShare]::ReadWrite -bor [IO.FileShare]::Delete))
    try {
        $offset=0L
        if($null -ne $state -and $null -ne $state.Length -and $stream.Length -ge [long]$state.Length){$offset=[long]$state.Length}
        [void]$stream.Seek($offset,[IO.SeekOrigin]::Begin)
        $reader=[IO.StreamReader]::new($stream,[Text.Encoding]::UTF8,$true,4096,$true)
        try {$newText=$reader.ReadToEnd();$newLength=[long]$stream.Position} finally {$reader.Dispose()}
    } finally {$stream.Dispose()}
    $lines=@($newText -split "`r?`n")
    if($lines.Count -eq 1 -and $lines[0] -eq ''){$lines=@()}

    # Keep only actionable log entries. Profanity-related warnings are noise.
    $pattern='(?i)\b(error|exception|traceback|failed|failure|critical|fatal|warning)\b|^\s*(ERROR|WARNING|CRITICAL)\s*[:\[]'
    $groups=@{}
    foreach($rawLine in $lines){
        $line=[string]$rawLine
        if($line -notmatch $pattern){continue}
        if($line -match '(?i)\bwarning\b' -and $line -match '(?i)\b(swear(?:ing)?|profanity|profane|curse|cursing)\b'){continue}

        # Remove common timestamp prefixes so otherwise-identical entries group together.
        $key=$line.Trim()
        $key=[regex]::Replace($key,'^\[?\d{4}-\d{2}-\d{2}[ T]\d{2}:\d{2}:\d{2}(?:[.,]\d+)?(?:Z|[+-]\d{2}:?\d{2})?\]?\s*','')
        $key=[regex]::Replace($key,'^\[?\d{2}:\d{2}:\d{2}(?:[.,]\d+)?\]?\s*','')
        $key=$key.Trim()
        if([string]::IsNullOrWhiteSpace($key)){$key=$line.Trim()}
        if(!$groups.ContainsKey($key)){
            $groups[$key]=[pscustomobject]@{Message=$key;Count=0;Example=$line.Trim()}
        }
        $groups[$key].Count++
    }

    $orderedGroups=@($groups.Values | Sort-Object -Property @{Expression='Count';Descending=$true}, @{Expression='Message';Descending=$false})
    $displayDate=Get-Date -Format 'dddd, d MMMM yyyy HH:mm:ss'
    $stamp=Get-Date -Format 'yyyy-MM-dd_HH-mm-ss'
    $reportPath=Join-Path $ReportRoot "Talon-Log-Report-$stamp.html"
    $rows=New-Object 'System.Collections.Generic.List[string]'
    foreach($group in $orderedGroups){
        $message=[Net.WebUtility]::HtmlEncode([string]$group.Message)
        $example=[Net.WebUtility]::HtmlEncode([string]$group.Example)
        $rows.Add("<tr><td class='count'>$($group.Count)</td><td><strong>$message</strong><details><summary>Example log line</summary><code>$example</code></details></td></tr>")
    }
    if($orderedGroups.Count -eq 0){
        $content="<p class='empty'>No actionable errors, exceptions, failures or warnings were found in the new log lines.</p>"
    }else{
        $content="<table><thead><tr><th>Occurrences</th><th>Error or warning</th></tr></thead><tbody>$($rows -join "`r`n")</tbody></table>"
    }
    $safeLog=[Net.WebUtility]::HtmlEncode($LogPath)
    $totalOccurrences=($orderedGroups | Measure-Object -Property Count -Sum).Sum
    if($null -eq $totalOccurrences){$totalOccurrences=0}
    $html=@"
<!doctype html><html lang="en"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1">
<title>Talon log report</title><style>
body{font:16px Segoe UI,Arial;margin:2rem;background:#17191d;color:#eee}main{max-width:1100px;margin:auto}
.meta{color:#bbc2cc;line-height:1.7}table{width:100%;border-collapse:collapse;margin-top:1rem;background:#22262d}
th,td{text-align:left;padding:12px;border-bottom:1px solid #414751;vertical-align:top}
th{color:#bbc2cc}.count{font-size:1.25rem;font-weight:700;color:#ffb4a9;width:110px;white-space:nowrap}
details{margin-top:8px;color:#bbc2cc}summary{cursor:pointer}code{display:block;white-space:pre-wrap;overflow-wrap:anywhere;margin-top:6px;color:#d4d9e0}
.empty{padding:1rem;background:#243b2d;border-radius:8px}.note{color:#bbc2cc}
</style></head><body><main><h1>Talon log report</h1><div class="meta">
<strong>Generated:</strong> $displayDate<br><strong>Log:</strong> $safeLog<br>
<strong>New lines collected:</strong> $($lines.Count)<br><strong>Distinct entries:</strong> $($orderedGroups.Count)<br>
<strong>Total occurrences:</strong> $totalOccurrences
</div>$content
<p class="note">Identical entries are grouped together. Timestamp prefixes are ignored when grouping. Profanity-related warnings are excluded.</p>
<p class="note">Upload this report to ChatGPT for review. Related repository: Mark-Phillipson/talon_my_stuff.</p></main></body></html>
"@
    # Save the report before advancing the saved offset, to avoid losing unread log data.
    Set-Content -LiteralPath $reportPath -Value $html -Encoding UTF8
    [pscustomobject]@{Length=[long]$newLength;LastWriteUtc=(Get-Item -LiteralPath $LogPath).LastWriteTimeUtc.ToString('o')} | ConvertTo-Json | Set-Content -LiteralPath $StatePath -Encoding UTF8
    Get-ChildItem -LiteralPath $ReportRoot -Filter 'Talon-Log-Report-*.html' -File | Where-Object {$_.LastWriteTime -lt (Get-Date).AddDays(-60)} | Remove-Item -Force
    Write-Host "Report saved: $reportPath" -ForegroundColor Green
    $msg=if($matchIndexes.Count -gt 0){"$($matchIndexes.Count) matching error/warning entries. Select the notification to open the report."}else{'No matching errors or warnings in new log entries. Select the notification to open the report.'}
    Show-ReportNotification -ReportPath $reportPath -Message $msg
}
if($Install){Install-Monitor}
elseif($UpdateTask){if(!(Test-Path -LiteralPath $Root)){throw 'Monitor folder not found. Run with -Install first.'};Set-MonitorTask}
else{Invoke-LogReport}
