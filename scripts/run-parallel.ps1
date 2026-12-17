[CmdletBinding()]
param(
    [string]$JobsFile = '.tmp\jobs.json',

    [int]$MaxConcurrency = 0
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$Utf8NoBom = New-Object System.Text.UTF8Encoding($false)

function Format-WinArg {
    param([string]$Arg)
    if ($null -eq $Arg -or $Arg.Length -eq 0) { return '""' }
    if ($Arg -notmatch '[\s"]') { return $Arg }

    $sb = New-Object System.Text.StringBuilder
    [void]$sb.Append('"')
    $backslashes = 0
    for ($i = 0; $i -lt $Arg.Length; $i++) {
        $ch = $Arg[$i]
        if ($ch -eq '\') {
            $backslashes++
        } elseif ($ch -eq '"') {
            [void]$sb.Append(('\' * ($backslashes * 2 + 1)))
            [void]$sb.Append('"')
            $backslashes = 0
        } else {
            if ($backslashes -gt 0) {
                [void]$sb.Append(('\' * $backslashes))
                $backslashes = 0
            }
            [void]$sb.Append($ch)
        }
    }
    if ($backslashes -gt 0) {
        [void]$sb.Append(('\' * ($backslashes * 2)))
    }
    [void]$sb.Append('"')
    return $sb.ToString()
}

function Get-PropValue {
    param(
        [object]$Obj,
        [string]$Name,
        $Default = $null
    )
    if ($null -eq $Obj) { return $Default }
    $prop = $Obj.PSObject.Properties[$Name]
    if ($null -eq $prop -or $null -eq $prop.Value) { return $Default }
    return $prop.Value
}

$RepoRoot = Split-Path -Path $PSScriptRoot -Parent
$WorkerScript = Join-Path $PSScriptRoot 'run-worker.ps1'
if (-not (Test-Path -LiteralPath $WorkerScript)) {
    throw "Skrip worker tidak ditemukan: $WorkerScript"
}

$ResolvedJobsFile = if (Test-Path -LiteralPath $JobsFile) {
    (Resolve-Path -LiteralPath $JobsFile).Path
} else {
    $candidate = Join-Path $RepoRoot $JobsFile
    if (Test-Path -LiteralPath $candidate) {
        (Resolve-Path -LiteralPath $candidate).Path
    } else {
        throw "File jobs tidak ditemukan: '$JobsFile'"
    }
}

$rawJson = [System.IO.File]::ReadAllText($ResolvedJobsFile, [System.Text.Encoding]::UTF8)
$parsed = $rawJson | ConvertFrom-Json

$jobsList = @()
if ($parsed -is [System.Array]) {
    $jobsList = @($parsed)
} elseif ($null -ne $parsed.PSObject.Properties['jobs']) {
    $jobsList = @($parsed.jobs)
} else {
    $jobsList = @($parsed)
}

if ($jobsList.Count -eq 0) {
    throw "Daftar job kosong di '$ResolvedJobsFile'."
}

$psExe = (Get-Command powershell.exe -ErrorAction SilentlyContinue)
if ($psExe) {
    $shellExe = $psExe.Source
} else {
    $shellExe = (Get-Command pwsh -ErrorAction Stop).Source
}

$limit = if ($MaxConcurrency -gt 0) { $MaxConcurrency } else { $jobsList.Count }
$queue = New-Object 'System.Collections.Generic.Queue[object]'
foreach ($job in $jobsList) {
    $queue.Enqueue($job)
}

$running = New-Object 'System.Collections.Generic.List[object]'
$completed = New-Object 'System.Collections.Generic.List[object]'

function Start-WorkerJob {
    param([object]$Job)

    $ticket = [string](Get-PropValue $Job 'ticket' '')
    $agent = [string](Get-PropValue $Job 'agent' '')
    if (-not $ticket -or -not $agent) {
        throw "Setiap entry di jobs.json wajib memiliki 'ticket' dan 'agent'."
    }

    $mode = [string](Get-PropValue $Job 'mode' 'build')
    $promptFile = [string](Get-PropValue $Job 'promptFile' '')
    $profile = [string](Get-PropValue $Job 'profile' '')
    $model = [string](Get-PropValue $Job 'model' '')
    $thinking = [string](Get-PropValue $Job 'thinking' '')
    $timeoutSec = Get-PropValue $Job 'timeoutSec' $null
    $codexHome = [string](Get-PropValue $Job 'codexHome' '')
    $reuseWorktree = [bool](Get-PropValue $Job 'reuseWorktree' $false)

    $argsList = @(
        '-NoProfile',
        '-ExecutionPolicy', 'Bypass',
        '-File', $WorkerScript,
        '-Agent', $agent,
        '-Ticket', $ticket,
        '-Mode', $mode
    )
    if ($promptFile) { $argsList += @('-PromptFile', $promptFile) }
    if ($profile) { $argsList += @('-Profile', $profile) }
    if ($model) { $argsList += @('-Model', $model) }
    if ($thinking) { $argsList += @('-Thinking', $thinking) }
    if ($null -ne $timeoutSec) { $argsList += @('-TimeoutSec', [string]$timeoutSec) }
    if ($codexHome) { $argsList += @('-CodexHome', $codexHome) }
    if ($reuseWorktree) { $argsList += @('-ReuseWorktree') }

    $psi = New-Object System.Diagnostics.ProcessStartInfo
    $psi.FileName = $shellExe
    $psi.Arguments = (($argsList | ForEach-Object { Format-WinArg $_ }) -join ' ')
    $psi.WorkingDirectory = $RepoRoot
    $psi.UseShellExecute = $false
    $psi.CreateNoWindow = $true
    $psi.RedirectStandardOutput = $true
    $psi.RedirectStandardError = $true
    $psi.StandardOutputEncoding = [System.Text.Encoding]::UTF8
    $psi.StandardErrorEncoding = [System.Text.Encoding]::UTF8

    $proc = New-Object System.Diagnostics.Process
    $proc.StartInfo = $psi

    $sw = [System.Diagnostics.Stopwatch]::StartNew()
    if (-not $proc.Start()) {
        throw "Gagal meluncurkan worker untuk ticket '$ticket'."
    }

    $stdoutTask = $proc.StandardOutput.ReadToEndAsync()
    $stderrTask = $proc.StandardError.ReadToEndAsync()

    return [pscustomobject]@{
        Ticket     = $ticket
        Agent      = $agent
        Mode       = $mode
        Process    = $proc
        Stopwatch  = $sw
        StdOutTask = $stdoutTask
        StdErrTask = $stderrTask
        LogPath    = Join-Path $RepoRoot ".tmp\logs\$ticket-$agent.log"
    }
}

while ($queue.Count -gt 0 -or $running.Count -gt 0) {
    while ($queue.Count -gt 0 -and $running.Count -lt $limit) {
        $nextJob = $queue.Dequeue()
        $started = Start-WorkerJob -Job $nextJob
        Write-Output "[LAUNCH] Ticket=$($started.Ticket) Agent=$($started.Agent) Mode=$($started.Mode) PID=$($started.Process.Id)"
        $running.Add($started)
    }

    Start-Sleep -Milliseconds 250

    for ($i = $running.Count - 1; $i -ge 0; $i--) {
        $entry = $running[$i]
        if ($entry.Process.HasExited) {
            $entry.Stopwatch.Stop()
            $stdout = ''
            $stderr = ''
            try { if ($entry.StdOutTask.Wait(5000)) { $stdout = $entry.StdOutTask.Result } } catch {}
            try { if ($entry.StdErrTask.Wait(5000)) { $stderr = $entry.StdErrTask.Result } } catch {}
            $exitCode = $entry.Process.ExitCode
            $entry.Process.Dispose()

            $status = if ($exitCode -eq 0) { 'PASS' } else { 'FAIL' }
            $duration = [Math]::Round($entry.Stopwatch.Elapsed.TotalSeconds, 2)

            $resultObj = [pscustomobject]@{
                Ticket      = $entry.Ticket
                Agent       = $entry.Agent
                Mode        = $entry.Mode
                Status      = $status
                ExitCode    = $exitCode
                DurationSec = $duration
                LogFile     = $entry.LogPath
                Summary     = $stdout.Trim()
                ErrorOutput = $stderr.Trim()
            }
            $completed.Add($resultObj)
            $running.RemoveAt($i)

            Write-Output "[DONE]   Ticket=$($entry.Ticket) Agent=$($entry.Agent) Mode=$($entry.Mode) Status=$status ExitCode=$exitCode Duration=${duration}s"
        }
    }
}

$LogsRoot = Join-Path $RepoRoot '.tmp\logs'
New-Item -ItemType Directory -Force -Path $LogsRoot | Out-Null
$summaryJsonPath = Join-Path $LogsRoot 'parallel-summary.json'
$summaryJson = $completed | Select-Object Ticket, Agent, Mode, Status, ExitCode, DurationSec, LogFile | ConvertTo-Json -Depth 4
[System.IO.File]::WriteAllText($summaryJsonPath, $summaryJson + "`n", $Utf8NoBom)

Write-Output ""
Write-Output "=== PARALLEL DISPATCH SUMMARY ==="
foreach ($item in $completed) {
    Write-Output ("- {0} | agent={1} | mode={2} | status={3} | exit={4} | {5}s | log={6}" -f `
        $item.Ticket, $item.Agent, $item.Mode, $item.Status, $item.ExitCode, $item.DurationSec, $item.LogFile)
    if ($item.Status -ne 'PASS' -and $item.ErrorOutput) {
        Write-Output "  stderr: $($item.ErrorOutput)"
    }
}
Write-Output "SummaryJSON : $summaryJsonPath"

$failedCount = @($completed | Where-Object { $_.Status -ne 'PASS' }).Count
if ($failedCount -gt 0) {
    Write-Output "Overall     : FAIL ($failedCount/$($completed.Count) gagal)"
    exit 1
}

Write-Output "Overall     : PASS ($($completed.Count)/$($completed.Count) lulus)"
exit 0
