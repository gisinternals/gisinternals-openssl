#Requires -Version 7.4
[CmdletBinding()]
param(
    [Parameter(Mandatory)] [ValidateSet('win-x86', 'win-x64')] [string] $Target,
    [Parameter(Mandatory)] [string] $CandidateDirectory,
    [Parameter(Mandatory)] [string] $ZlibRecipe,
    [Parameter(Mandatory)] [string] $ValidatorPath,
    [Parameter(Mandatory)] [string] $Destination
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
$Target = $Target.ToLowerInvariant()
$pin = Get-Content -LiteralPath (Join-Path $PSScriptRoot '../zlib-candidate.json') -Raw | ConvertFrom-Json
if ($pin.schemaVersion -ne 1 -or $pin.repository -cne 'gisinternals/gisinternals-zlib' -or
    $pin.recipeCommit -cnotmatch '\A[0-9a-f]{64}\z') { throw 'Invalid zlib candidate lock.' }
$output = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($Destination)
if (Test-Path -LiteralPath $output) { throw "SDK destination already exists. $output" }

# Check the verifier before executing it. Local documentation and artifacts may coexist with the recipe.
$root = (Get-Item -LiteralPath $ZlibRecipe).FullName
$head = git -C $root rev-parse --verify HEAD
if ($LASTEXITCODE -ne 0 -or $head -cne $pin.recipeCommit) { throw 'Wrong zlib recipe commit.' }
$prefix = git -C $root rev-parse --show-prefix
if ($LASTEXITCODE -ne 0 -or $prefix) { throw 'Expected the root of the zlib recipe checkout.' }
$changes = git --no-optional-locks -C $root status --porcelain --untracked-files=all -- `
    scripts zlib-source.json release-profile.json cyclonedx-cli.json
if ($LASTEXITCODE -ne 0 -or $changes) { throw 'The pinned zlib verification inputs must be clean.' }

$scripts = Join-Path $root 'scripts'
$verified = & (Join-Path $scripts 'Test-ZlibCandidate.ps1') -Directory $CandidateDirectory `
    -CandidateSha256 $pin.candidateSha256 -RecipeCommit $pin.recipeCommit -RunId $pin.runId `
    -RunAttempt $pin.runAttempt -ValidatorPath $ValidatorPath
foreach ($rid in @('win-x86', 'win-x64')) {
    foreach ($field in @('archiveSha256', 'sbomSha256', 'dllSha256')) {
        if ($verified.targets[$rid].$field -cne $pin.targets.$rid.$field) {
            throw "Candidate digest mismatch for $rid $field."
        }
    }
}

. (Join-Path $scripts 'ZlibSdkReport.ps1')
$id = Get-ZlibSdkIdentity -Target $Target
if ($id.profile -cne $pin.profile -or $id.revision -ne $pin.revision -or $id.source.version -cne $pin.version) {
    throw 'The zlib SDK identity does not match the candidate lock.'
}

# Expand into a private sibling first. Only expose the selected SDK after checking the actual PE and COFF bytes.
$pair = $verified.targets[$Target]
$temp = Join-Path (Split-Path -Parent $output) ('.zlib-' + [guid]::NewGuid().ToString('N'))
try {
    $sdk = & (Join-Path $scripts 'Expand-ZlibSdk.ps1') -Path (Join-Path $CandidateDirectory $id.archive) `
        -Target $Target -Sha256 $pair.archiveSha256 -Destination $temp
    $machine = if ($Target -eq 'win-x86') { 0x014C } else { 0x8664 }
    $dll = Join-Path $sdk 'bin/libz.dll'
    if ((Get-FileHash -LiteralPath $dll -Algorithm SHA256).Hash -ine $pair.dllSha256 -or
        (& (Join-Path $scripts 'Get-ZlibDllMachine.ps1') -Path $dll) -ne $machine) {
        throw "The zlib DLL does not match the verified $Target candidate."
    }
    $null = & (Join-Path $scripts 'Get-ZlibImportLibrary.ps1') -Path (Join-Path $sdk 'lib/libz.lib') -ExpectedMachine $machine
    [IO.Directory]::Move($temp, $output)
} finally {
    if ([IO.Directory]::Exists($temp)) { [IO.Directory]::Delete($temp, $true) }
}

[pscustomobject]@{
    sdkRoot = $output
    target = $Target
    profile = $id.profile
    archiveSha256 = $pair.archiveSha256
    sbomSha256 = $pair.sbomSha256
    dllSha256 = $pair.dllSha256
    requiredMinimum = $pair.requiredMinimum
}
