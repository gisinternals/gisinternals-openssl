#Requires -Version 7.4
[CmdletBinding()]
param(
    [Parameter(Mandatory)] [ValidateSet('win-x86', 'win-x64')] [string] $Target,
    [Parameter(Mandatory)] [string] $InputRoot,
    [Parameter(Mandatory)] [string] $ValidatorPath,
    [Parameter(Mandatory)] [string] $OutputRoot
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
$PSNativeCommandUseErrorActionPreference = $false
$Target = $Target.ToLowerInvariant()
$arch = $Target.Substring(4)
$config = if ($arch -eq 'x86') { 'VC-WIN32' } else { 'VC-WIN64A' }
if (-not $IsWindows -or $env:VSCMD_ARG_TGT_ARCH -ine $arch) {
    throw "Run from a Visual Studio developer shell targeting $arch."
}
foreach ($tool in 'git.exe', 'cl.exe', 'nmake.exe', 'perl.exe', 'nasm.exe') {
    $null = Get-Command $tool -CommandType Application
}

$repo = Split-Path -Parent $PSScriptRoot
$source = Get-Content -LiteralPath (Join-Path $repo 'openssl-source.json') -Raw | ConvertFrom-Json
$zlib = Get-Content -LiteralPath (Join-Path $repo 'zlib-candidate.json') -Raw | ConvertFrom-Json
if ($source.schemaVersion -ne 1 -or $source.repository -cne 'https://github.com/openssl/openssl.git' -or
    $source.version -cnotmatch '\A\d+\.\d+\.\d+\z' -or $source.tag -cne "openssl-$($source.version)" -or
    $source.objectFormat -cne 'sha1' -or $source.commit -cnotmatch '\A[0-9a-f]{40}\z') {
    throw 'Invalid OpenSSL source lock.'
}
$root = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($OutputRoot)
if (Test-Path -LiteralPath $root) { throw "Use a fresh build directory. $root" }
[void][IO.Directory]::CreateDirectory($root)
$build = Join-Path $root 'openssl'
$sdk = & (Join-Path $PSScriptRoot 'Expand-VerifiedZlibSdk.ps1') -Target $Target `
    -CandidateDirectory (Join-Path $InputRoot 'candidate') -ZlibRecipe (Join-Path $InputRoot 'recipe') `
    -ValidatorPath $ValidatorPath -Destination (Join-Path $root 'sdk')
Write-Host "Verified $Target zlib ZIP $($sdk.archiveSha256) and SBOM $($sdk.sbomSha256)."

git clone --quiet --depth 1 --no-tags --branch $source.tag -- $source.repository $build
if ($LASTEXITCODE -ne 0 -or (git -C $build rev-parse --verify HEAD) -cne $source.commit) {
    throw 'The fetched OpenSSL commit does not match the source lock.'
}

$oldPath = $env:PATH
Push-Location -LiteralPath $build
try {
    # Use the verified headers and import library for linking and the same SDK for the upstream tests.
    $env:PATH = "$(Join-Path $sdk.sdkRoot 'bin');$oldPath"
    Write-Host "Configuring OpenSSL $($source.version) ($($source.commit)) for $config."
    & perl.exe Configure $config shared zlib no-makedepend no-docs `
        "--with-zlib-include=$($sdk.sdkRoot)\include" "--with-zlib-lib=$($sdk.sdkRoot)\lib\libz.lib" | Out-Host
    if ($LASTEXITCODE -ne 0) { throw 'OpenSSL Configure failed.' }
    & nmake.exe /S | Out-Host
    if ($LASTEXITCODE -ne 0) { throw "OpenSSL build failed for $Target." }

    $dlls = @(Get-ChildItem -LiteralPath $build -File -Filter 'libcrypto-*.dll')
    if ($dlls.Count -ne 1) { throw 'Expected exactly one built libcrypto DLL.' }
    $crypto = $dlls[0].FullName
    $imports = & (Join-Path $PSScriptRoot 'Test-OpenSslImports.ps1') -CryptoDll $crypto -Target $Target
    $probe = & (Join-Path $PSScriptRoot 'Test-OpenSslZlibProbe.ps1') -BuildRoot $build -CryptoDll $crypto `
        -SdkRoot $sdk.sdkRoot -ZlibSha256 $sdk.dllSha256 -Target $Target -OutputRoot (Join-Path $root 'probe')
    Write-Host "Verified $($imports.peMachine) libcrypto, libz.dll imports, compression round trip and PATH rejection."

    # Require the upstream harness to actually run and report success, even if nmake exits zero.
    & nmake.exe /S test 'TESTS=' HARNESS_JOBS=4 VERBOSE_FAILURE=yes 2>&1 |
        Tee-Object -FilePath (Join-Path $root 'nmake-test.log') | Out-Host
    if ($LASTEXITCODE -ne 0 -or -not (Select-String -LiteralPath (Join-Path $root 'nmake-test.log') `
            -Pattern '^\s*Result:\s+PASS\s*$' -Quiet)) { throw "OpenSSL tests did not pass for $Target." }
} finally {
    $env:PATH = $oldPath
    Pop-Location
}

$report = [ordered]@{
    schemaVersion = 1
    target = $Target
    configuration = $config
    source = $source
    zlib = [ordered]@{
        repository = $zlib.repository
        recipeCommit = $zlib.recipeCommit
        runId = $zlib.runId
        runAttempt = $zlib.runAttempt
        artifactId = $zlib.artifactId
        candidateSha256 = $zlib.candidateSha256
        version = $zlib.version
        revision = $zlib.revision
        profile = $sdk.profile
        archiveSha256 = $sdk.archiveSha256
        sbomSha256 = $sdk.sbomSha256
        dllSha256 = $sdk.dllSha256
        requiredMinimum = $sdk.requiredMinimum
    }
    imports = $imports
    probe = $probe
    upstreamTests = 'PASS'
}
$path = Join-Path $root 'integration-report.json'
[IO.File]::WriteAllText($path, ($report | ConvertTo-Json -Depth 8) + [char]10)
Write-Output $path
