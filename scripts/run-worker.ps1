[CmdletBinding()]
param(
    [Parameter(Mandatory = $true)]
    [ValidateSet('codex', 'pi')]
    [string]$Agent,

    [Parameter(Mandatory = $true)]
    [string]$Ticket,

    [string]$PromptFile = '',

    [ValidateSet('build', 'review')]
    [string]$Mode = 'build',

    [string]$Profile = '',

    [string]$Model = 'kenari/deepseek-v4-1-flash-1214',

    [ValidateSet('off', 'minimal', 'low', 'medium', 'high', 'xhigh', 'max')]
    [string]$Thinking = 'max',

    [int]$TimeoutSec = 1200,

    [string]$CodexHome = '',

    [switch]$ReuseWorktree
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$Utf8NoBom = New-Object System.Text.UTF8Encoding($false)
$ProtectedFiles = @(
    'src/dev_profile_assembly/main.rb',
    'TASKS.md',
    'LESSONS.md',
    'DECISIONS.md',
    'tests/sketchup_smoke/run_all.rb'
)

function Write-Utf8File {
    param(
        [string]$Path,
        [string]$Content
    )
    $parent = Split-Path -Path $Path -Parent
    if ($parent -and -not (Test-Path -LiteralPath $parent)) {
        New-Item -ItemType Directory -Force -Path $parent | Out-Null
    }
    [System.IO.File]::WriteAllText($Path, $Content, $Utf8NoBom)
}

function Append-Utf8File {
    param(
        [string]$Path,
        [string]$Content
    )
    $parent = Split-Path -Path $Path -Parent
    if ($parent -and -not (Test-Path -LiteralPath $parent)) {
        New-Item -ItemType Directory -Force -Path $parent | Out-Null
    }
    [System.IO.File]::AppendAllText($Path, $Content, $Utf8NoBom)
}

function Format-WinArg {
    param([string]$Arg)
    if ($null -eq $Arg) { return '""' }
    if ($Arg.Length -eq 0) { return '""' }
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

function Invoke-ExternalProcess {
    param(
        [Parameter(Mandatory = $true)]
        [string]$FilePath,

        [string[]]$Arguments = @(),

        [Parameter(Mandatory = $true)]
        [string]$WorkingDirectory,

        [string]$StdinText = '',

        [int]$TimeoutSeconds = 1200,

        [hashtable]$EnvOverrides = @{}
    )

    $psi = New-Object System.Diagnostics.ProcessStartInfo
    $psi.FileName = $FilePath
    $psi.Arguments = (($Arguments | ForEach-Object { Format-WinArg $_ }) -join ' ')
    $psi.WorkingDirectory = $WorkingDirectory
    $psi.UseShellExecute = $false
    $psi.CreateNoWindow = $true
    $psi.RedirectStandardOutput = $true
    $psi.RedirectStandardError = $true
    $psi.RedirectStandardInput = $true
    $psi.StandardOutputEncoding = [System.Text.Encoding]::UTF8
    $psi.StandardErrorEncoding = [System.Text.Encoding]::UTF8

    foreach ($key in $EnvOverrides.Keys) {
        $psi.EnvironmentVariables[$key] = [string]$EnvOverrides[$key]
    }

    $proc = New-Object System.Diagnostics.Process
    $proc.StartInfo = $psi

    $sw = [System.Diagnostics.Stopwatch]::StartNew()
    if (-not $proc.Start()) {
        throw "Gagal menjalankan proses: $FilePath"
    }

    $stdoutTask = $proc.StandardOutput.ReadToEndAsync()
    $stderrTask = $proc.StandardError.ReadToEndAsync()

    try {
        if ($StdinText.Length -gt 0) {
            $bytes = $Utf8NoBom.GetBytes($StdinText)
            $proc.StandardInput.BaseStream.Write($bytes, 0, $bytes.Length)
            $proc.StandardInput.BaseStream.Flush()
        }
        $proc.StandardInput.Close()
    } catch {
        # Abaikan jika proses menutup stdin lebih awal
    }

    $timedOut = $false
    $timeoutMs = if ($TimeoutSeconds -gt 0) { [int][Math]::Min([long]$TimeoutSeconds * 1000L, [long][int]::MaxValue) } else { [int]::MaxValue }
    if (-not $proc.WaitForExit($timeoutMs)) {
        $timedOut = $true
        try {
            & taskkill /PID $proc.Id /T /F 2>&1 | Out-Null
        } catch {
            try { $proc.Kill() } catch {}
        }
        try { $proc.WaitForExit(5000) | Out-Null } catch {}
    }

    $sw.Stop()

    $stdout = ''
    $stderr = ''
    try {
        if ($stdoutTask.Wait(5000)) { $stdout = $stdoutTask.Result }
    } catch {}
    try {
        if ($stderrTask.Wait(5000)) { $stderr = $stderrTask.Result }
    } catch {}

    $exitCode = if ($timedOut) { 124 } else { $proc.ExitCode }
    $proc.Dispose()

    return [pscustomobject]@{
        ExitCode    = $exitCode
        TimedOut    = $timedOut
        StdOut      = $stdout
        StdErr      = $stderr
        DurationSec = [Math]::Round($sw.Elapsed.TotalSeconds, 2)
        CommandLine = "$FilePath $($psi.Arguments)"
    }
}

function Invoke-Git {
    param(
        [string[]]$GitArgs,
        [string]$WorkDir
    )
    $gitCmd = (Get-Command git -ErrorAction Stop).Source
    return Invoke-ExternalProcess -FilePath $gitCmd -Arguments $GitArgs -WorkingDirectory $WorkDir -TimeoutSeconds 120
}

function Resolve-PiCommand {
    $piCmd = Get-Command pi -ErrorAction Stop
    $piDir = Split-Path -Path $piCmd.Source -Parent
    $launcher = Join-Path $piDir 'pi-launcher.js'
    if (Test-Path -LiteralPath $launcher) {
        $nodeCmd = (Get-Command node -ErrorAction Stop).Source
        return [pscustomobject]@{
            FilePath   = $nodeCmd
            PrefixArgs = @($launcher)
        }
    }
    return [pscustomobject]@{
        FilePath   = $piCmd.Source
        PrefixArgs = @()
    }
}

function Get-TouchedFiles {
    param([string]$WorktreeDir)

    $touched = New-Object 'System.Collections.Generic.HashSet[string]' ([System.StringComparer]::OrdinalIgnoreCase)

    $diffCommits = Invoke-Git -GitArgs @('diff', '--name-only', 'main...HEAD') -WorkDir $WorktreeDir
    if ($diffCommits.ExitCode -eq 0 -and $diffCommits.StdOut) {
        foreach ($line in ($diffCommits.StdOut -split "`r?`n")) {
            $trimmed = $line.Trim()
            if ($trimmed) { [void]$touched.Add($trimmed.Replace('\', '/')) }
        }
    }

    $statusRes = Invoke-Git -GitArgs @('status', '--porcelain') -WorkDir $WorktreeDir
    if ($statusRes.ExitCode -eq 0 -and $statusRes.StdOut) {
        foreach ($line in ($statusRes.StdOut -split "`r?`n")) {
            if ($line.Length -lt 4) { continue }
            $pathPart = $line.Substring(3).Trim()
            if ($pathPart -match ' -> ') {
                $parts = $pathPart -split ' -> '
                foreach ($p in $parts) {
                    $clean = $p.Trim().Trim('"').Replace('\', '/')
                    if ($clean) { [void]$touched.Add($clean) }
                }
            } else {
                $clean = $pathPart.Trim('"').Replace('\', '/')
                if ($clean) { [void]$touched.Add($clean) }
            }
        }
    }

    return @($touched)
}

# --- 1. Validasi Input & Resolusi Repo ---
if ($Ticket -notmatch '^[A-Za-z0-9._-]+$' -or $Ticket -match '\.\.') {
    throw "Format -Ticket tidak valid: '$Ticket'. Gunakan hanya huruf, angka, '-', '_', atau '.'."
}

$scriptRepoRoot = Split-Path -Path $PSScriptRoot -Parent
$gitTop = Invoke-Git -GitArgs @('rev-parse', '--show-toplevel') -WorkDir $scriptRepoRoot
if ($gitTop.ExitCode -ne 0) {
    throw "Direktori bukan repository Git yang valid: $($gitTop.StdErr)"
}
$RepoRoot = [System.IO.Path]::GetFullPath($gitTop.StdOut.Trim())

$TmpRoot = Join-Path $RepoRoot '.tmp'
$LogsRoot = Join-Path $TmpRoot 'logs'
$WorktreesRoot = Join-Path $RepoRoot '.worktrees'
New-Item -ItemType Directory -Force -Path $TmpRoot, $LogsRoot, $WorktreesRoot | Out-Null

$LogPath = Join-Path $LogsRoot "$Ticket-$Agent.log"
$ReviewPath = Join-Path $TmpRoot "review-$Ticket.md"
$WorktreePath = Join-Path $WorktreesRoot $Ticket
$BranchName = "worker/$Ticket"

$ResolvedPromptFile = ''
if ($PromptFile) {
    if (Test-Path -LiteralPath $PromptFile) {
        $ResolvedPromptFile = (Resolve-Path -LiteralPath $PromptFile).Path
    } else {
        $candidate = Join-Path $RepoRoot $PromptFile
        if (Test-Path -LiteralPath $candidate) {
            $ResolvedPromptFile = (Resolve-Path -LiteralPath $candidate).Path
        } else {
            throw "PromptFile tidak ditemukan: '$PromptFile'"
        }
    }
} elseif ($Mode -eq 'build') {
    throw "Parameter -PromptFile wajib diisi pada mode 'build'."
}

if ($CodexHome) {
    $CodexHome = [Environment]::ExpandEnvironmentVariables($CodexHome)
    if ($CodexHome.StartsWith('~')) {
        $CodexHome = Join-Path $HOME $CodexHome.Substring(1).TrimStart('\', '/')
    }
}

# --- 2. Setup / Reuse Git Worktree ---
$branchCheck = Invoke-Git -GitArgs @('show-ref', '--verify', '--quiet', "refs/heads/$BranchName") -WorkDir $RepoRoot
$branchExists = ($branchCheck.ExitCode -eq 0)
$worktreeExists = (Test-Path -LiteralPath $WorktreePath)

$shouldReuse = $ReuseWorktree.IsPresent -or ($Mode -eq 'review' -and ($worktreeExists -or $branchExists))

if ($shouldReuse) {
    if ($worktreeExists -and (Test-Path -LiteralPath (Join-Path $WorktreePath '.git'))) {
        # Pakai ulang worktree yang sudah ada
    } elseif ($branchExists) {
        if ($worktreeExists) {
            Remove-Item -LiteralPath $WorktreePath -Recurse -Force
        }
        $addRes = Invoke-Git -GitArgs @('worktree', 'add', $WorktreePath, $BranchName) -WorkDir $RepoRoot
        if ($addRes.ExitCode -ne 0) {
            throw "Gagal memasang ulang worktree untuk branch '$BranchName': $($addRes.StdErr)"
        }
    } else {
        $addRes = Invoke-Git -GitArgs @('worktree', 'add', '-b', $BranchName, $WorktreePath, 'main') -WorkDir $RepoRoot
        if ($addRes.ExitCode -ne 0) {
            throw "Gagal membuat worktree baru '$WorktreePath': $($addRes.StdErr)"
        }
    }
} else {
    if ($worktreeExists) {
        $rmRes = Invoke-Git -GitArgs @('worktree', 'remove', '--force', $WorktreePath) -WorkDir $RepoRoot
        if ($rmRes.ExitCode -ne 0 -and (Test-Path -LiteralPath $WorktreePath)) {
            Remove-Item -LiteralPath $WorktreePath -Recurse -Force
        }
        [void](Invoke-Git -GitArgs @('worktree', 'prune') -WorkDir $RepoRoot)
    }
    if ($branchExists) {
        $delRes = Invoke-Git -GitArgs @('branch', '-D', $BranchName) -WorkDir $RepoRoot
        if ($delRes.ExitCode -ne 0) {
            throw "Gagal menghapus branch lama '$BranchName': $($delRes.StdErr)"
        }
    }
    $addRes = Invoke-Git -GitArgs @('worktree', 'add', '-b', $BranchName, $WorktreePath, 'main') -WorkDir $RepoRoot
    if ($addRes.ExitCode -ne 0) {
        throw "Gagal membuat worktree '$WorktreePath' pada branch '$BranchName': $($addRes.StdErr)"
    }
}

# --- 3. Salin PromptFile ke .tmp/ Worktree ---
$WorktreeTmp = Join-Path $WorktreePath '.tmp'
New-Item -ItemType Directory -Force -Path $WorktreeTmp | Out-Null

$promptRelPath = '.tmp/handoff.md'
if ($ResolvedPromptFile) {
    $promptLeaf = Split-Path -Path $ResolvedPromptFile -Leaf
    $destPrompt = Join-Path $WorktreeTmp $promptLeaf
    Copy-Item -LiteralPath $ResolvedPromptFile -Destination $destPrompt -Force
    $destHandoff = Join-Path $WorktreeTmp 'handoff.md'
    if ($destPrompt -ne $destHandoff) {
        Copy-Item -LiteralPath $ResolvedPromptFile -Destination $destHandoff -Force
    }
    $promptRelPath = ".tmp/$promptLeaf"
} else {
    $defaultReviewBrief = @"
# Review Brief - $Ticket

Audit perubahan pada branch ``$BranchName`` terhadap ``main`` dengan menjalankan ``git diff main...HEAD`` (dan cek ``git status`` bila ada perubahan belum ter-commit).

Periksa kepatuhan terhadap:
1. ``AGENTS.md`` (namespace ``DevName::ProfileAssembly``, tanpa gem eksternal di ``src/``, ``Sketchup.require`` tanpa ``.rb``, konversi eksplisit inci/mm, undo atomik ``start_operation``/``commit_operation``/``abort_operation``).
2. ``LESSONS.md``, ``DECISIONS.md``, dan ``SKILL.md`` terkait di ``.agents/skills/``.
3. File terlarang worker: ``src/dev_profile_assembly/main.rb``, ``TASKS.md``, ``LESSONS.md``, ``DECISIONS.md``, ``tests/sketchup_smoke/run_all.rb`` tidak boleh disentuh.

Jangan mengubah file apa pun. Akhiri laporan dengan verdict tegas ``APPROVED`` atau ``CHANGES_REQUESTED`` diikuti daftar temuan per file dan baris.
"@
    $destReviewBrief = Join-Path $WorktreeTmp "review-brief-$Ticket.md"
    Write-Utf8File -Path $destReviewBrief -Content $defaultReviewBrief
    Write-Utf8File -Path (Join-Path $WorktreeTmp 'handoff.md') -Content $defaultReviewBrief
    $promptRelPath = ".tmp/review-brief-$Ticket.md"
}

if ($Mode -eq 'review') {
    $diffMainHead = Invoke-Git -GitArgs @('diff', 'main...HEAD') -WorkDir $WorktreePath
    Write-Utf8File -Path (Join-Path $WorktreeTmp 'diff-main-head.patch') -Content $diffMainHead.StdOut

    $diffWorking = Invoke-Git -GitArgs @('diff', 'main') -WorkDir $WorktreePath
    if ($diffWorking.StdOut -and ($diffWorking.StdOut -ne $diffMainHead.StdOut)) {
        Write-Utf8File -Path (Join-Path $WorktreeTmp 'diff-working-vs-main.patch') -Content $diffWorking.StdOut
    }
}

# --- 4. Susun Prompt & Eksekusi Agen Non-Interaktif ---
if ($Mode -eq 'build') {
    $AgentPrompt = @"
Baca file $promptRelPath (salinan juga tersedia di .tmp/handoff.md), lalu baca AGENTS.md, LESSONS.md, DECISIONS.md, dan seluruh SKILL.md yang tercantum di header brief.
Kerjakan seluruh instruksi dalam brief hanya di dalam worktree ini.
ATURAN KERAS WORKTREE: DILARANG menyentuh src/dev_profile_assembly/main.rb, TASKS.md, LESSONS.md, DECISIONS.md, atau tests/sketchup_smoke/run_all.rb.
Setelah selesai, ringkas file yang diubah dan hasil verifikasi.
"@
} else {
    $AgentPrompt = @"
Baca file $promptRelPath (salinan juga tersedia di .tmp/handoff.md), AGENTS.md, LESSONS.md, dan DECISIONS.md.
Jalankan ``git diff main...HEAD`` (dan cek ``.tmp/diff-main-head.patch`` serta ``git status`` bila ada perubahan belum ter-commit) lalu lakukan audit menyeluruh terhadap perubahan di worktree ini.
Mode ini HANYA READ-ONLY: dilarang mengubah file repositori.
Tuliskan laporan audit terstruktur dan akhiri dengan verdict tegas: APPROVED atau CHANGES_REQUESTED beserta daftar temuan per file.
"@
}

$EnvOverrides = @{}
$effectiveModel = ''
$effectiveThinking = ''

if ($Agent -eq 'pi') {
    $piInfo = Resolve-PiCommand
    $exePath = $piInfo.FilePath
    $effectiveModel = $Model
    $effectiveThinking = $Thinking

    $cliArgs = @()
    $cliArgs += $piInfo.PrefixArgs
    $cliArgs += @('--model', $effectiveModel, '--thinking', $effectiveThinking, '--no-session', '--approve')
    if ($Mode -eq 'review') {
        $cliArgs += @('--tools', 'read,grep,find,ls,bash,powershell')
    }
    $cliArgs += @('--print', '--', $AgentPrompt)
    $stdinPayload = ''
} else {
    $exePath = (Get-Command codex -ErrorAction Stop).Source
    $cliArgs = @('exec', '-C', $WorktreePath, '--ephemeral', '--color', 'never')
    if ($Mode -eq 'review') {
        $cliArgs += @('--sandbox', 'read-only', '-o', $ReviewPath)
    } else {
        $cliArgs += @('--sandbox', 'workspace-write')
    }
    if ($Profile) {
        $cliArgs += @('-p', $Profile)
    }
    if ($PSBoundParameters.ContainsKey('Model') -and $Model) {
        $effectiveModel = $Model
        $cliArgs += @('-m', $Model)
    }
    $cliArgs += @('-')
    $stdinPayload = $AgentPrompt

    if ($CodexHome) {
        $EnvOverrides['CODEX_HOME'] = $CodexHome
    }
}

$startTimestamp = (Get-Date).ToString('yyyy-MM-dd HH:mm:ss zzz')
$logHeader = @"
================================================================================
WORKER DISPATCH LOG
Timestamp  : $startTimestamp
Ticket     : $Ticket
Agent      : $Agent
Mode       : $Mode
Branch     : $BranchName
Worktree   : $WorktreePath
PromptFile : $promptRelPath
Profile    : $(if ($Profile) { $Profile } else { '(default)' })
Model      : $(if ($effectiveModel) { $effectiveModel } else { '(config default)' })
Thinking   : $(if ($effectiveThinking) { $effectiveThinking } else { '(n/a)' })
CodexHome  : $(if ($CodexHome) { $CodexHome } else { '(default)' })
TimeoutSec : $TimeoutSec
ReuseWT    : $($shouldReuse)
================================================================================

"@
Write-Utf8File -Path $LogPath -Content $logHeader

$agentResult = Invoke-ExternalProcess `
    -FilePath $exePath `
    -Arguments $cliArgs `
    -WorkingDirectory $WorktreePath `
    -StdinText $stdinPayload `
    -TimeoutSeconds $TimeoutSec `
    -EnvOverrides $EnvOverrides

$agentLogSection = @"
[COMMAND]
$($agentResult.CommandLine)

[AGENT EXIT]
ExitCode    : $($agentResult.ExitCode)
TimedOut    : $($agentResult.TimedOut)
DurationSec : $($agentResult.DurationSec)

[STDOUT]
$($agentResult.StdOut)

[STDERR]
$($agentResult.StdErr)
"@
Append-Utf8File -Path $LogPath -Content $agentLogSection

# --- 5. Post-Processing Berdasarkan Mode ---
$forbiddenViolations = @()
$rubocopStatus = 'SKIPPED'
$rubocopExit = 0
$unitTestsStatus = 'SKIPPED'
$unitTestsExit = 0
$overallSuccess = ($agentResult.ExitCode -eq 0 -and -not $agentResult.TimedOut)

if ($Mode -eq 'review') {
    if ($Agent -eq 'pi') {
        $reviewBody = if ($agentResult.StdOut) { $agentResult.StdOut.Trim() } else { "(Output review kosong. Lihat log: $LogPath)" }
        Write-Utf8File -Path $ReviewPath -Content ($reviewBody + "`n")
    } else {
        if (-not (Test-Path -LiteralPath $ReviewPath) -or (Get-Item -LiteralPath $ReviewPath).Length -eq 0) {
            $fallbackReview = if ($agentResult.StdOut) { $agentResult.StdOut.Trim() } else { "(Output review kosong. Lihat log: $LogPath)" }
            Write-Utf8File -Path $ReviewPath -Content ($fallbackReview + "`n")
        }
    }
    Append-Utf8File -Path $LogPath -Content "`n[REVIEW SAVED]`n$ReviewPath`n"
} else {
    # Cek file terlarang
    $touchedFiles = Get-TouchedFiles -WorktreeDir $WorktreePath
    foreach ($tf in $touchedFiles) {
        if ($ProtectedFiles -contains $tf) {
            $forbiddenViolations += $tf
        }
    }

    if ($forbiddenViolations.Count -gt 0) {
        $overallSuccess = $false
        Append-Utf8File -Path $LogPath -Content "`n[FORBIDDEN FILES TOUCHED]`n$($forbiddenViolations -join "`n")`n"
    }

    # Gate 1: RuboCop
    $bundleCmd = (Get-Command bundle -ErrorAction Stop).Source
    $bundleExt = [System.IO.Path]::GetExtension($bundleCmd).ToLowerInvariant()
    if ($bundleExt -eq '.bat' -or $bundleExt -eq '.cmd') {
        $ruboRes = Invoke-ExternalProcess `
            -FilePath $env:ComSpec `
            -Arguments @('/d', '/s', '/c', 'bundle exec rubocop -c .rubocop.yml src/') `
            -WorkingDirectory $WorktreePath `
            -TimeoutSeconds 300
    } else {
        $ruboRes = Invoke-ExternalProcess `
            -FilePath $bundleCmd `
            -Arguments @('exec', 'rubocop', '-c', '.rubocop.yml', 'src/') `
            -WorkingDirectory $WorktreePath `
            -TimeoutSeconds 300
    }

    $rubocopExit = $ruboRes.ExitCode
    $rubocopStatus = if ($rubocopExit -eq 0) { 'PASS' } else { 'FAIL' }
    if ($rubocopExit -ne 0) { $overallSuccess = $false }

    Append-Utf8File -Path $LogPath -Content @"

================================================================================
[GATE: RUBOCOP]
ExitCode    : $($ruboRes.ExitCode)
DurationSec : $($ruboRes.DurationSec)
[STDOUT]
$($ruboRes.StdOut)
[STDERR]
$($ruboRes.StdErr)
"@

    # Gate 2: Unit Tests (tests/unit/*_test.rb)
    $unitDir = Join-Path $WorktreePath 'tests\unit'
    $unitFiles = @()
    if (Test-Path -LiteralPath $unitDir) {
        $unitFiles = @(Get-ChildItem -LiteralPath $unitDir -Filter '*_test.rb' -File | Sort-Object Name)
    }

    if ($unitFiles.Count -eq 0) {
        $unitTestsStatus = 'NO_TESTS'
        $unitTestsExit = 0
        Append-Utf8File -Path $LogPath -Content "`n[GATE: UNIT TESTS]`nTidak ada file tests/unit/*_test.rb.`n"
    } else {
        $rubyCmd = (Get-Command ruby -ErrorAction Stop).Source
        $allUnitPass = $true
        $unitLogSb = New-Object System.Text.StringBuilder
        [void]$unitLogSb.AppendLine('')
        [void]$unitLogSb.AppendLine('================================================================================')
        [void]$unitLogSb.AppendLine('[GATE: UNIT TESTS]')

        foreach ($tf in $unitFiles) {
            $uRes = Invoke-ExternalProcess `
                -FilePath $rubyCmd `
                -Arguments @($tf.FullName) `
                -WorkingDirectory $WorktreePath `
                -TimeoutSeconds 300
            [void]$unitLogSb.AppendLine("--- $($tf.Name) (ExitCode=$($uRes.ExitCode), Duration=$($uRes.DurationSec)s) ---")
            [void]$unitLogSb.AppendLine($uRes.StdOut)
            if ($uRes.StdErr) { [void]$unitLogSb.AppendLine("[STDERR]`n$($uRes.StdErr)") }
            if ($uRes.ExitCode -ne 0) {
                $allUnitPass = $false
                $unitTestsExit = $uRes.ExitCode
            }
        }
        Append-Utf8File -Path $LogPath -Content $unitLogSb.ToString()
        $unitTestsStatus = if ($allUnitPass) { 'PASS' } else { 'FAIL' }
        if (-not $allUnitPass) { $overallSuccess = $false }
    }
}

# --- 6. Ringkasan Status ---
$overallLabel = if ($overallSuccess) { 'PASS' } else { 'FAIL' }
$forbiddenLabel = if ($forbiddenViolations.Count -eq 0) { 'CLEAN' } else { "VIOLATION ($($forbiddenViolations -join ', '))" }

Write-Output "=== WORKER SUMMARY ==="
Write-Output "Ticket      : $Ticket"
Write-Output "Agent       : $Agent"
Write-Output "Mode        : $Mode"
Write-Output "Branch      : $BranchName"
Write-Output "Worktree    : $WorktreePath"
Write-Output "AgentExit   : $($agentResult.ExitCode) (TimedOut=$($agentResult.TimedOut), Duration=$($agentResult.DurationSec)s)"
if ($Mode -eq 'build') {
    Write-Output "Protected   : $forbiddenLabel"
    Write-Output "RuboCop     : $rubocopStatus (ExitCode=$rubocopExit)"
    Write-Output "UnitTests   : $unitTestsStatus (ExitCode=$unitTestsExit)"
} else {
    Write-Output "ReviewFile  : $ReviewPath"
}
Write-Output "LogFile     : $LogPath"
Write-Output "Overall     : $overallLabel"

if ($overallSuccess) {
    exit 0
} else {
    if ($agentResult.TimedOut) { exit 124 }
    exit 1
}
