#Requires -Version 7.4
[CmdletBinding()]
param([Parameter(Mandatory)] [string] $Destination)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
$pin = Get-Content -LiteralPath (Join-Path $PSScriptRoot '../zlib-candidate.json') -Raw | ConvertFrom-Json
if ($pin.schemaVersion -ne 1 -or $pin.repository -cne 'gisinternals/gisinternals-zlib' -or
    $pin.recipeCommit -cnotmatch '\A[0-9a-f]{64}\z' -or $pin.artifactSha256 -cnotmatch '\A[0-9a-f]{64}\z') {
    throw 'Invalid zlib candidate lock.'
}

$root = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($Destination)
if (Test-Path -LiteralPath $root) { throw "Input directory already exists. $root" }
$api = "repos/$($pin.repository)/actions"
$run = gh api --hostname github.com "$api/runs/$($pin.runId)/attempts/$($pin.runAttempt)" | ConvertFrom-Json
if ($LASTEXITCODE -ne 0 -or $run.id -ne $pin.runId -or $run.run_attempt -ne $pin.runAttempt -or
    $run.path -cne '.github/workflows/candidate.yml' -or $run.event -cne 'workflow_dispatch' -or
    $run.head_branch -cne 'main' -or $run.head_sha -cne $pin.recipeCommit -or $run.conclusion -cne 'success') {
    throw 'Expected a successful pinned zlib candidate workflow on main.'
}
$artifact = gh api --hostname github.com "$api/artifacts/$($pin.artifactId)" | ConvertFrom-Json
if ($LASTEXITCODE -ne 0 -or $artifact.expired -or $artifact.workflow_run.id -ne $pin.runId -or
    $artifact.workflow_run.head_sha -cne $pin.recipeCommit -or $artifact.digest -cne "sha256:$($pin.artifactSha256)" -or
    $artifact.name -cne "gisinternals-zlib-candidate-$($pin.runId)-$($pin.runAttempt)") {
    throw 'Missing, expired or mismatched zlib candidate artifact.'
}

$temp = Join-Path (Split-Path -Parent $root) ('.inputs-' + [guid]::NewGuid().ToString('N'))
[void][IO.Directory]::CreateDirectory($temp)
try {
    # PowerShell 7.4 preserves native stdout bytes on redirection.
    $zip = Join-Path $temp 'transport.zip'
    gh api --hostname github.com "$api/artifacts/$($pin.artifactId)/zip" > $zip
    if ($LASTEXITCODE -ne 0 -or (Get-FileHash -LiteralPath $zip -Algorithm SHA256).Hash -ine $pin.artifactSha256) {
        throw 'Failed to retrieve the pinned transport archive. Check GitHub Actions read access and retention.'
    }
    [IO.Compression.ZipFile]::ExtractToDirectory($zip, (Join-Path $temp 'candidate'))
    [IO.File]::Delete($zip)

    $recipe = Join-Path $temp 'recipe'
    git init --quiet --object-format=sha256 $recipe
    if ($LASTEXITCODE) { throw 'Git with SHA-256 support is required.' }
    git -C $recipe fetch --quiet --no-tags --depth=1 "https://github.com/$($pin.repository).git" $pin.recipeCommit
    if ($LASTEXITCODE) { throw 'Could not fetch the pinned zlib recipe.' }
    git -C $recipe checkout --quiet --detach FETCH_HEAD
    if ($LASTEXITCODE -or (git -C $recipe rev-parse --verify HEAD) -cne $pin.recipeCommit) {
        throw 'Unexpected zlib recipe checkout.'
    }
    [IO.Directory]::Move($temp, $root)
} finally {
    if ([IO.Directory]::Exists($temp)) { [IO.Directory]::Delete($temp, $true) }
}
Write-Output $root
