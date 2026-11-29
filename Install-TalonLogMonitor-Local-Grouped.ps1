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
    $newLines=@($newText -split '\r?\n')
    if($newLines.Count -eq 1 -and $newLines[0] -eq ''){$newLines=@()}
    $priorTail=@()
    if($null -ne $state -and $state.ContextTail){$priorTail=@($state.ContextTail)}
    $allLines=@($priorTail)+@($newLines)
    $priorCount=$priorTail.Count
    $pattern='(?i)\b(error|exception|traceback|failed|failure|critical|fatal|warning)\b|^\s*(ERROR|WARNING|CRITICAL)\s*[:\[]'
    $groups=@{}
    for($i=0;$i -lt $allLines.Count;$i++){
        $line=[string]$allLines[$i]
        if($i -lt $priorCount -or $line -notmatch $pattern){continue}
        if($line -match '(?i)\bwarning\b' -and $line -match '(?i)\b(swear(?:ing)?|profanity|profane|curse|cursing)\b'){continue}
        $key=$line.Trim()
        $key=[regex]::Replace($key,'^\[?\d{4}-\d{2}-\d{2}[ T]\d{2}:\d{2}:\d{2}(?:[.,]\d+)?(?:Z|[+-]\d{2}:?\d{2})?\]?\s*','')
        $key=[regex]::Replace($key,'^\[?\d{2}:\d{2}:\d{2}(?:[.,]\d+)?\]?\s*','')
        $key=$key.Trim()
        if([string]::IsNullOrWhiteSpace($key)){$key=$line.Trim()}
        $from=[Math]::Max(0,$i-8)
        $to=[Math]::Min($allLines.Count-1,$i+12)
        $context=@()
        for($j=$from;$j -le $to;$j++){
            $prefix=if($j -eq $i){'>> '}else{'   '}
            $context+=($prefix+[string]$allLines[$j])
        }
        $contextText=$context -join "`n"
        $source='Unclear — no identifying file path in the captured context'
        $sourceDetail='The report cannot identify the responsible component from this excerpt alone.'
        if($contextText -match '(?i)\\talon_my_stuff\\'){
            $source='Custom Talon code — talon_my_stuff'
            $sourceDetail='A path inside the talon_my_stuff repository appears in this error context.'
        }elseif($contextText -match '(?i)\\site-packages\\|\\dist-packages\\'){
            $source='Installed Python dependency'
            $sourceDetail='A Python package installation path appears in this error context.'
        }elseif($contextText -match '(?i)talon_script\.py|\\talon\\(scripting|engine|registry|grammar)\\'){
            $source='Talon runtime / scripting layer'
            $sourceDetail='A Talon runtime or scripting-layer path appears in this error context. This does not, by itself, prove the defect is in Talon rather than code calling it.'
        }elseif($contextText -match '(?i)\\([^\\\r\n]+\.py|\.NET|\.dll'){
            $source='Other code or dependency — inspect the paths below'
            $sourceDetail='A source or binary file path appears, but it does not match the known talon_my_stuff or Talon runtime patterns.'
        }
        if(!$groups.ContainsKey($key)){
            $groups[$key]=[pscustomobject]@{Message=$key;Count=0;Example=$line.Trim();Context=$context;Source=$source;SourceDetail=$sourceDetail}
        }
        $groups[$key].Count++
        if($context.Count -gt $groups[$key].Context.Count){
            $groups[$key].Context=$context
            $groups[$key].Source=$source
            $groups[$key].SourceDetail=$sourceDetail
        }
    }
    $orderedGroups=@($groups.Values | Sort-Object -Property @{Expression='Count';Descending=$true}, @{Expression='Message';Descending=$false})
    $displayDate=Get-Date -Format 'dddd, d MMMM yyyy HH:mm:ss'
    $stamp=Get-Date -Format 'yyyy-MM-dd_HH-mm-ss'
    $reportPath=Join-Path $ReportRoot "Talon-Log-Report-$stamp.html"
    $rows=New-Object 'System.Collections.Generic.List[string]'
    foreach($group in $orderedGroups){
        $message=[Net.WebUtility]::HtmlEncode([string]$group.Message)
        $source=[Net.WebUtility]::HtmlEncode([string]$group.Source)
        $sourceDetail=[Net.WebUtility]::HtmlEncode([string]$group.SourceDetail)
        $contextLines=@($group.Context | ForEach-Object {[Net.WebUtility]::HtmlEncode([string]$_)})
        $contextHtml=$contextLines -join "`r`n"
        $rows.Add("<tr><td class='count'>$($group.Count)</td><td><strong>$message</strong><div class='source'>$source</div><p class='source-detail'>$sourceDetail</p><details><summary>Show surrounding log lines and traceback</summary><pre>$contextHtml</pre><p class='note'>The error line is marked with &gt;&gt;. Context includes up to 8 preceding and 12 following lines.</p></details></td></tr>")
    }
    if($orderedGroups.Count -eq 0){
        $content="<p class='empty'>No actionable errors, exceptions, failures or warnings were found in the new log lines.</p>"
    }else{
        $content="<table><thead><tr><th>Occurrences</th><th>Error, likely source and surrounding context</th></tr></thead><tbody>$($rows -join "`r`n")</tbody></table>"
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
details{margin-top:8px;color:#bbc2cc}summary{cursor:pointer}pre{display:block;white-space:pre-wrap;overflow-wrap:anywhere;margin-top:8px;padding:12px;background:#111318;border-radius:6px;color:#d4d9e0;font:13px Consolas,monospace}.source{margin-top:8px;font-weight:700;color:#ffd18a}.source-detail{margin:4px 0;color:#bbc2cc;font-size:.92rem}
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
    $tail=@()
    if($allLines.Count -gt 0){
        $tailStart=[Math]::Max(0,$allLines.Count-8)
        $tail=@($allLines[$tailStart..($allLines.Count-1)])
    }
    [pscustomobject]@{Length=[long]$newLength;LastWriteUtc=(Get-Item -LiteralPath $LogPath).LastWriteTimeUtc.ToString('o');ContextTail=$tail} | ConvertTo-Json -Depth 4 | Set-Content -LiteralPath $StatePath -Encoding UTF8
    Get-ChildItem -LiteralPath $ReportRoot -Filter 'Talon-Log-Report-*.html' -File | Where-Object {$_.LastWriteTime -lt (Get-Date).AddDays(-60)} | Remove-Item -Force
    Write-Host "Report saved: $reportPath" -ForegroundColor Green
    $msg=if($totalOccurrences -gt 0){"$totalOccurrences matching error/warning entries across $($orderedGroups.Count) groups. Select the notification to open the report."}else{'No matching errors or warnings in new log entries. Select the notification to open the report.'}
    Show-ReportNotification -ReportPath $reportPath -Message $msg
}
if($Install){Install-Monitor}
elseif($UpdateTask){if(!(Test-Path -LiteralPath $Root)){throw 'Monitor folder not found. Run with -Install first.'};Set-MonitorTask}
else{Invoke-LogReport}
