#Requires -Version 7.4
[CmdletBinding()]
param(
    [Parameter(Mandatory)] [string] $CryptoDll,
    [Parameter(Mandatory)] [ValidateSet('win-x86', 'win-x64')] [string] $Target
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

function Read-ImportName([int] $Rva, [int] $Skip = 0) {
    $reader = $pe.GetSectionData($Rva).GetReader()
    $reader.Offset = $Skip
    $length = $reader.IndexOf(0)
    if ($length -le 0) { throw 'Empty or unterminated PE import name.' }
    $reader.ReadUTF8($length)
}

# Read only the ordinary import directory. A delay-load entry or a string in
# another section cannot establish that libcrypto links to the SDK.
$pe = $null
$stream = [IO.File]::OpenRead((Get-Item -LiteralPath $CryptoDll).FullName)
try {
    $pe = [Reflection.PortableExecutable.PEReader]::new($stream)
    $headers = $pe.PEHeaders
    $x64 = $Target -eq 'win-x64'
    $machine = if ($x64) { 'AMD64' } else { 'I386' }
    $magic = if ($x64) { 'PE32Plus' } else { 'PE32' }
    if (-not $headers.IsDll -or $headers.CoffHeader.Machine.ToString() -ine $machine -or
        $headers.PEHeader.Magic.ToString() -cne $magic) {
        throw "Expected libcrypto.dll with machine type $machine."
    }

    $directory = $headers.PEHeader.ImportTableDirectory
    if (-not $directory.RelativeVirtualAddress) { throw 'Missing PE import directory.' }
    $table = $pe.GetSectionData($directory.RelativeVirtualAddress).GetReader(0, $directory.Size)
    $symbols = [Collections.Generic.List[string]]::new()
    while ($true) {
        # IMAGE_IMPORT_DESCRIPTOR contains five DWORDs regardless of target bitness.
        $lookup = $table.ReadUInt32()
        $table.Offset += 8
        $name = $table.ReadUInt32()
        $address = $table.ReadUInt32()
        if (-not ($lookup -or $name -or $address)) { break }
        if ((Read-ImportName $name) -ine 'libz.dll') { continue }
        if ($symbols.Count) { throw 'Duplicate libz.dll import descriptor.' }
        if (-not $address) { throw 'Missing libz.dll import address table.' }
        if (-not $lookup) { $lookup = $address }
        $thunks = $pe.GetSectionData([int]$lookup).GetReader()
        while ($true) {
            $rva = if ($x64) { $thunks.ReadUInt64() } else { $thunks.ReadUInt32() }
            if (-not $rva) { break }
            if ($rva -gt [int]::MaxValue) { throw 'Expected named libz.dll imports.' }
            # Skip the two-byte hint preceding each imported function name.
            $symbols.Add((Read-ImportName $rva 2))
        }
        if (-not $symbols.Count) { throw 'Empty libz.dll import descriptor.' }
    }

    # OpenSSL 3.5.10 crypto/comp/c_zlib.c uses one-shot, stream and BIO functions.
    foreach ($symbol in 'compress', 'uncompress', 'deflate', 'deflateEnd', 'deflateInit_',
                         'inflate', 'inflateEnd', 'inflateInit_', 'zError') {
        if (-not $symbols.Contains($symbol)) { throw "Missing libz.dll import in libcrypto. $symbol" }
    }
    [pscustomobject]@{ peMachine = $machine; dllName = 'libz.dll'; symbols = $symbols.ToArray() }
} finally {
    if ($null -ne $pe) { $pe.Dispose() }
    $stream.Dispose()
}
