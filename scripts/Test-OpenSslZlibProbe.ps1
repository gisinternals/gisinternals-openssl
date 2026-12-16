#Requires -Version 7.4
[CmdletBinding()]
param(
    [Parameter(Mandatory)] [string] $BuildRoot,
    [Parameter(Mandatory)] [string] $CryptoDll,
    [Parameter(Mandatory)] [string] $SdkRoot,
    [Parameter(Mandatory)] [ValidatePattern('\A[0-9a-f]{64}\z')] [string] $ZlibSha256,
    [Parameter(Mandatory)] [ValidateSet('win-x86', 'win-x64')] [string] $Target,
    [Parameter(Mandatory)] [string] $OutputRoot
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
$PSNativeCommandUseErrorActionPreference = $false

function Get-Digest([string] $Path) {
    (Get-FileHash -LiteralPath $Path -Algorithm SHA256).Hash.ToLowerInvariant()
}

$build = (Get-Item -LiteralPath $BuildRoot).FullName
$crypto = Get-Item -LiteralPath $CryptoDll
$zlib = Get-Item -LiteralPath (Join-Path $SdkRoot 'bin/libz.dll')
$cryptoHash = Get-Digest $crypto.FullName
if ((Get-Digest $zlib.FullName) -ine $ZlibSha256) { throw 'SDK DLL SHA-256 mismatch before launch.' }
$work = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($OutputRoot)
if (Test-Path -LiteralPath $work) { throw "Probe output already exists. $work" }
[void][IO.Directory]::CreateDirectory($work)
$probe = Join-Path $work 'openssl-zlib-probe.exe'
$source = Join-Path $PSScriptRoot '../tests/openssl-zlib-probe.c'
$bits = if ($Target -eq 'win-x86') { 32 } else { 64 }
Push-Location -LiteralPath $work
try {
    # Deliberately omit the zlib include path and import library.
    & cl.exe /nologo /O2 /MD /DNDEBUG /W4 "/DPROBE_BITS=$bits" "/I$build\include" `
        $source "/Fe$probe" (Join-Path $build 'libcrypto.lib') | Out-Host
    if ($LASTEXITCODE -ne 0) { throw "Failed to build the $Target libcrypto consumer." }
} finally { Pop-Location }

function Invoke-RoundTrip([string[]] $Directories) {
    # Keep both the executable directory and the working directory free of DLLs.
    $start = [Diagnostics.ProcessStartInfo]::new($probe)
    $start.UseShellExecute = $false
    $start.WorkingDirectory = $work
    $start.ArgumentList.Add($crypto.Name)
    $start.Environment['PATH'] = $Directories -join ';'
    $start.RedirectStandardOutput = $true
    $start.StandardOutputEncoding = [Text.UTF8Encoding]::new($false, $true)
    $child = [Diagnostics.Process]::Start($start)
    try {
        $output = $child.StandardOutput.ReadToEndAsync()
        if (-not $child.WaitForExit(30000)) {
            $child.Kill($true)
            throw 'OpenSSL compression probe timed out.'
        }
        if ($child.ExitCode -ne 0) { throw "OpenSSL compression probe failed with exit code $($child.ExitCode)." }
        $paths = $output.GetAwaiter().GetResult().TrimEnd([char[]]"`r`n") -split '\r?\n'
    } finally { $child.Dispose() }

    if ($paths.Count -ne 2 -or -not [IO.Path]::IsPathFullyQualified($paths[0]) -or
        -not [IO.Path]::IsPathFullyQualified($paths[1])) { throw 'Expected two absolute loaded module paths.' }
    $actualCrypto = [IO.Path]::GetFullPath($paths[0])
    $actualZlib = [IO.Path]::GetFullPath($paths[1])
    if (-not [StringComparer]::OrdinalIgnoreCase.Equals($actualCrypto, $crypto.FullName) -or
        (Get-Digest $actualCrypto) -cne $cryptoHash) { throw 'Loaded libcrypto path or SHA-256 mismatch.' }
    $hash = Get-Digest $actualZlib
    if ($hash -ine $ZlibSha256) { throw 'Loaded zlib SHA-256 mismatch.' }
    [pscustomobject]@{
        cryptoPath = $actualCrypto
        cryptoSha256 = $cryptoHash
        zlibPath = $actualZlib
        zlibSha256 = $hash
        matchesSdk = [StringComparer]::OrdinalIgnoreCase.Equals($actualZlib, $zlib.FullName)
    }
}

$search = @($crypto.DirectoryName, $zlib.DirectoryName)
$result = Invoke-RoundTrip $search
if (-not $result.matchesSdk) { throw "Unexpected zlib DLL loaded from $($result.zlibPath)." }

# An identical copy must fail the same location check even though its hash and round trip pass.
$other = Join-Path $work 'alternate'
[void][IO.Directory]::CreateDirectory($other)
$copy = Join-Path $other 'libz.dll'
[IO.File]::Copy($zlib.FullName, $copy)
$negative = Invoke-RoundTrip (@($other) + $search)
if ($negative.matchesSdk -or -not [StringComparer]::OrdinalIgnoreCase.Equals($negative.zlibPath, $copy)) {
    throw 'The substitute DLL on PATH was not observed and rejected.'
}
[pscustomobject]@{
    cryptoPath = $result.cryptoPath
    cryptoSha256 = $result.cryptoSha256
    zlibPath = $result.zlibPath
    zlibSha256 = $result.zlibSha256
    roundTrip = $true
    substituteRejected = $true
}
