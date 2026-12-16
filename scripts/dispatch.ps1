param(
    [Parameter(Mandatory = $true)]
    [ValidateSet("build", "math3d", "review", "fix", "lint")]
    [string]$Mode,

    [string]$Task = ""
)

$ErrorActionPreference = "Continue"
New-Item -ItemType Directory -Force -Path ".tmp" | Out-Null

$trigger = "Baca file .tmp/task_prompt.md lalu jalankan seluruh instruksinya."

function Write-TaskPrompt([string]$Content) {
    Set-Content -Path ".tmp/task_prompt.md" -Value $Content -Encoding UTF8
}

function Run-Lint {
    Write-Host "`n[GATE] Menjalankan bundle exec rubocop src/ ..." -ForegroundColor Cyan
    bundle exec rubocop src/
    return $LASTEXITCODE
}

switch ($Mode) {
    "lint" {
        exit (Run-Lint)
    }

    "build" {
        if (-not $Task) { Write-Error "Parameter -Task wajib diisi."; exit 1 }
        $prompt = "Baca AGENTS.md, SPEC.md, .agents/skills/sketchup-ruby-api-guard/SKILL.md, dan .agents/skills/sketchup-ew-compliance/SKILL.md.`n`nKerjakan tugas ini:`n$Task`n`nSetelah mengedit src/, jalankan 'bundle exec rubocop src/' hingga 0 offense dan ringkas file yang diubah."
        Write-TaskPrompt $prompt
        Write-Host "[PI-BUILDER] DeepSeek 4.1 Flash (Medium)" -ForegroundColor Yellow
        "" | kenari pi --approve --thinking medium --print $trigger
        if ($LASTEXITCODE -ne 0) { exit $LASTEXITCODE }
        exit (Run-Lint)
    }

    "math3d" {
        if (-not $Task) { Write-Error "Parameter -Task wajib diisi."; exit 1 }
        $prompt = "Baca AGENTS.md, SPEC.md, dan .agents/skills/sketchup-ruby-api-guard/SKILL.md.`n`nImplementasikan modul geometri 3D ini:`n$Task`n`nWajib presisi Geom::Transformation, konversi inci/mm eksplisit, normal face konsisten, dan start_operation/abort_operation. Jalankan 'bundle exec rubocop src/' sebelum selesai."
        Write-TaskPrompt $prompt
        Write-Host "[CODEX-3D] GPT 6.3 Astra (planner3d / XHigh)" -ForegroundColor Magenta
        "" | codex exec -p planner3d --json $trigger | Tee-Object -FilePath ".tmp/last-math3d.jsonl"
        if ($LASTEXITCODE -ne 0) { exit $LASTEXITCODE }
        exit (Run-Lint)
    }

    "review" {
        $prompt = "Jalankan 'git diff' dan audit perubahan di src/ terhadap AGENTS.md, SPEC.md, .agents/skills/sketchup-ruby-api-guard/SKILL.md, dan .agents/skills/sketchup-ew-compliance/SKILL.md. Cek ketat: konversi inci vs mm, normal face, undo safety, namespace isolation, dan Sketchup.require tanpa .rb. Akhiri dengan verdict APPROVED atau CHANGES_REQUESTED beserta daftar perbaikan per file."
        Write-TaskPrompt $prompt
        Write-Host "[CODEX-REVIEW] GPT 6.3 Astra (reviewer / High)" -ForegroundColor Green
        "" | codex exec -p reviewer --json $trigger | Tee-Object -FilePath ".tmp/last-review.jsonl"
        exit $LASTEXITCODE
    }

    "fix" {
        $note = if ($Task) { "Instruksi tambahan: $Task." } else { "Baca daftar temuan di .tmp/last-review.jsonl." }
        $prompt = "Baca AGENTS.md. $note Terapkan perbaikan tersebut di src/ tanpa merusak arsitektur lain. Jalankan 'bundle exec rubocop src/' hingga exit code 0."
        Write-TaskPrompt $prompt
        Write-Host "[PI-FIX] DeepSeek 4.1 Flash (Low)" -ForegroundColor Yellow
        "" | kenari pi --approve --thinking low --print $trigger
        if ($LASTEXITCODE -ne 0) { exit $LASTEXITCODE }
        exit (Run-Lint)
    }
}