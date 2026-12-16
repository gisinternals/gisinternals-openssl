#Requires -Version 7.4
[CmdletBinding()]
param(
    [Parameter(Mandatory)] [string] $CandidateDirectory,
    [Parameter(Mandatory)] [string] $ZlibRecipe,
    [Parameter(Mandatory)] [string] $ValidatorPath
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
$repo = Split-Path -Parent $PSScriptRoot
$expand = Join-Path $repo 'scripts/Expand-VerifiedZlibSdk.ps1'
$pin = Get-Content -LiteralPath (Join-Path $repo 'zlib-candidate.json') -Raw | ConvertFrom-Json
$work = Join-Path ([IO.Path]::GetTempPath()) ('zlib input ' + [guid]::NewGuid().ToString('N'))
$copy = Join-Path $work 'candidate'
$inputs = @{ CandidateDirectory = $CandidateDirectory; ZlibRecipe = $ZlibRecipe; ValidatorPath = $ValidatorPath }

function Assert-Rejected([string] $Reason) {
    $out = Join-Path $work 'rejected'
    try {
        $null = & $expand @inputs -Target win-x86 -Destination $out
    } catch {
        if ($_.Exception.Message -notlike "*$Reason*") { throw }
        if (Test-Path -LiteralPath $out) { throw 'A rejected candidate left an SDK behind.' }
        return
    }
    throw "Accepted an invalid SDK input. Expected '$Reason'."
}

try {
    foreach ($rid in @('win-x86', 'win-x64')) {
        $sdk = & $expand @inputs -Target $rid -Destination (Join-Path $work $rid)
        $dll = Join-Path $sdk.sdkRoot 'bin/libz.dll'
        if ($sdk.target -cne $rid -or $sdk.profile -cne $pin.profile -or
            $sdk.archiveSha256 -cne $pin.targets.$rid.archiveSha256 -or $sdk.sbomSha256 -cne $pin.targets.$rid.sbomSha256 -or
            $sdk.dllSha256 -cne $pin.targets.$rid.dllSha256 -or (Get-FileHash -LiteralPath $dll).Hash -ine $sdk.dllSha256) {
            throw "Unexpected zlib SDK selection for $rid."
        }
    }

    $inputs.ZlibRecipe = $repo
    Assert-Rejected 'Wrong zlib recipe commit'
    $inputs.ZlibRecipe = Join-Path $ZlibRecipe 'scripts'
    Assert-Rejected 'Expected the root of the zlib recipe checkout'
    $inputs.ZlibRecipe = $ZlibRecipe

    # Work on copies only. Never change the pinned download or the original recipe.
    Copy-Item -LiteralPath $CandidateDirectory -Destination $copy -Recurse
    $inputs.CandidateDirectory = $copy
    $index = Join-Path $copy 'candidate.json'
    $candidate = Get-Content -LiteralPath $index -Raw | ConvertFrom-Json
    $x86 = Join-Path $copy $candidate.targets.'win-x86'.archive.name
    $x64 = Join-Path $copy $candidate.targets.'win-x64'.archive.name
    $sbom = Join-Path $copy $candidate.targets.'win-x86'.sbom.name
    Copy-Item -LiteralPath $x64 -Destination $x86 -Force
    Assert-Rejected 'Archive SHA-256 mismatch'
    Copy-Item -LiteralPath (Join-Path $CandidateDirectory (Split-Path -Leaf $x86)) -Destination $x86 -Force
    foreach ($file in @($x86, $sbom, $index)) {
        [IO.File]::AppendAllText($file, ' ')
        Assert-Rejected "SHA-256 mismatch for $(Split-Path -Leaf $file)"
        Copy-Item -LiteralPath (Join-Path $CandidateDirectory (Split-Path -Leaf $file)) -Destination $file -Force
    }
    Write-Host 'Verified both SDKs and rejected wrong recipes, swapped targets and modified ZIP, SBOM and index bytes.'
} finally {
    if ([IO.Directory]::Exists($work)) { [IO.Directory]::Delete($work, $true) }
}
