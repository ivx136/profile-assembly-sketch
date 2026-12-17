[CmdletBinding()]
param(
    [Parameter(Mandatory = $true)]
    [string]$Ticket,

    [string]$BaseBranch = 'main',

    [string]$CommitMessage = '',

    [switch]$NoAutoCommit,

    [switch]$AllowProtectedFiles
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$ProtectedFiles = @(
    'src/dev_profile_assembly/main.rb',
    'TASKS.md',
    'LESSONS.md',
    'DECISIONS.md',
    'tests/sketchup_smoke/run_all.rb'
)

function Invoke-GitStrict {
    param(
        [string[]]$GitArgs,
        [string]$WorkDir,
        [switch]$AllowFailure
    )
    $output = & git -C $WorkDir @GitArgs 2>&1
    $code = $LASTEXITCODE
    $text = ($output | ForEach-Object { $_.ToString() }) -join "`n"
    if (-not $AllowFailure -and $code -ne 0) {
        throw "git $($GitArgs -join ' ') gagal di '$WorkDir' (exit $code):`n$text"
    }
    return [pscustomobject]@{
        ExitCode = $code
        Output   = $text
    }
}

if ($Ticket -notmatch '^[A-Za-z0-9._-]+$' -or $Ticket -match '\.\.') {
    throw "Format -Ticket tidak valid: '$Ticket'."
}

$scriptRepoRoot = Split-Path -Path $PSScriptRoot -Parent
$topRes = Invoke-GitStrict -GitArgs @('rev-parse', '--show-toplevel') -WorkDir $scriptRepoRoot
$RepoRoot = [System.IO.Path]::GetFullPath($topRes.Output.Trim())

$BranchName = "worker/$Ticket"
$WorktreePath = Join-Path $RepoRoot ".worktrees\$Ticket"

# Pastikan branch worker ada
$refCheck = Invoke-GitStrict -GitArgs @('show-ref', '--verify', '--quiet', "refs/heads/$BranchName") -WorkDir $RepoRoot -AllowFailure
if ($refCheck.ExitCode -ne 0) {
    throw "Branch '$BranchName' tidak ditemukan."
}

# Pastikan repo utama sedang di BaseBranch
$currentBranch = (Invoke-GitStrict -GitArgs @('rev-parse', '--abbrev-ref', 'HEAD') -WorkDir $RepoRoot).Output.Trim()
if ($currentBranch -ne $BaseBranch) {
    throw "Repo utama harus berada di branch '$BaseBranch' sebelum merge (saat ini di '$currentBranch')."
}

# Pastikan tidak ada operasi merge yang sedang menggantung di repo utama
$gitDirRes = Invoke-GitStrict -GitArgs @('rev-parse', '--git-dir') -WorkDir $RepoRoot
$gitDir = $gitDirRes.Output.Trim()
if (-not [System.IO.Path]::IsPathRooted($gitDir)) {
    $gitDir = Join-Path $RepoRoot $gitDir
}
if (Test-Path -LiteralPath (Join-Path $gitDir 'MERGE_HEAD')) {
    throw "Ada merge yang belum selesai di repo utama. Selesaikan atau batalkan terlebih dahulu."
}

# Jika worktree masih ada dan ada perubahan belum ter-commit, tangani sebelum merge
if (Test-Path -LiteralPath $WorktreePath) {
    $wtStatus = (Invoke-GitStrict -GitArgs @('status', '--porcelain') -WorkDir $WorktreePath).Output.Trim()
    if ($wtStatus) {
        if ($NoAutoCommit) {
            throw "Worktree '$WorktreePath' masih memiliki perubahan belum di-commit (gunakan tanpa -NoAutoCommit atau commit manual dulu):`n$wtStatus"
        }
        Write-Output "[WORKTREE] Menemukan perubahan belum di-commit di $WorktreePath; membuat commit pada branch $BranchName ..."
        [void](Invoke-GitStrict -GitArgs @('add', '-A') -WorkDir $WorktreePath)
        [void](Invoke-GitStrict -GitArgs @('commit', '-m', "worker($Ticket): apply changes") -WorkDir $WorktreePath)
    }
}

# Guard file terlarang pada diff BaseBranch...BranchName
if (-not $AllowProtectedFiles) {
    $diffNamesRes = Invoke-GitStrict -GitArgs @('diff', '--name-only', "$BaseBranch...$BranchName") -WorkDir $RepoRoot
    $changedFiles = @($diffNamesRes.Output -split "`r?`n" | ForEach-Object { $_.Trim().Replace('\', '/') } | Where-Object { $_ })
    $violations = @($changedFiles | Where-Object { $ProtectedFiles -contains $_ })
    if ($violations.Count -gt 0) {
        throw "Merge dibatalkan! Branch '$BranchName' menyentuh file terlarang worker: $($violations -join ', '). Gunakan -AllowProtectedFiles hanya jika disengaja."
    }
}

# Cek apakah ada commit baru untuk di-merge
$aheadCount = [int]((Invoke-GitStrict -GitArgs @('rev-list', '--count', "$BaseBranch..$BranchName") -WorkDir $RepoRoot).Output.Trim())
$mergeMsg = if ($CommitMessage) { $CommitMessage } else { "Merge $BranchName into $BaseBranch" }

if ($aheadCount -eq 0) {
    Write-Output "[MERGE] Branch '$BranchName' tidak memiliki commit baru terhadap '$BaseBranch'; melewati git merge."
    $headSha = (Invoke-GitStrict -GitArgs @('rev-parse', '--short', 'HEAD') -WorkDir $RepoRoot).Output.Trim()
} else {
    Write-Output "[MERGE] Menggabungkan '$BranchName' ke '$BaseBranch' dengan --no-ff ($aheadCount commit) ..."
    $mergeRes = Invoke-GitStrict -GitArgs @('merge', '--no-ff', $BranchName, '-m', $mergeMsg) -WorkDir $RepoRoot -AllowFailure
    if ($mergeRes.ExitCode -ne 0) {
        Write-Warning "Merge konflik atau gagal. Menjalankan git merge --abort ..."
        [void](Invoke-GitStrict -GitArgs @('merge', '--abort') -WorkDir $RepoRoot -AllowFailure)
        throw "Gagal merge '$BranchName' ke '$BaseBranch':`n$($mergeRes.Output)"
    }
    $headSha = (Invoke-GitStrict -GitArgs @('rev-parse', '--short', 'HEAD') -WorkDir $RepoRoot).Output.Trim()
}

# Bersihkan worktree dan branch sementara
if (Test-Path -LiteralPath $WorktreePath) {
    Write-Output "[CLEAN] Menghapus worktree '$WorktreePath' ..."
    $rmWt = Invoke-GitStrict -GitArgs @('worktree', 'remove', '--force', $WorktreePath) -WorkDir $RepoRoot -AllowFailure
    if ($rmWt.ExitCode -ne 0 -and (Test-Path -LiteralPath $WorktreePath)) {
        Remove-Item -LiteralPath $WorktreePath -Recurse -Force
    }
}
[void](Invoke-GitStrict -GitArgs @('worktree', 'prune') -WorkDir $RepoRoot -AllowFailure)

Write-Output "[CLEAN] Menghapus branch sementara '$BranchName' ..."
$delBranch = Invoke-GitStrict -GitArgs @('branch', '-d', $BranchName) -WorkDir $RepoRoot -AllowFailure
if ($delBranch.ExitCode -ne 0) {
    throw "Gagal menghapus branch '$BranchName':`n$($delBranch.Output)"
}

Write-Output "=== MERGE & CLEAN SUMMARY ==="
Write-Output "Ticket     : $Ticket"
Write-Output "BaseBranch : $BaseBranch"
Write-Output "MergedFrom : $BranchName ($aheadCount commit)"
Write-Output "HeadCommit : $headSha"
Write-Output "Worktree   : REMOVED ($WorktreePath)"
Write-Output "Branch     : DELETED ($BranchName)"
exit 0
