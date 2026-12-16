#Requires -Version 7.4
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
$verify = Join-Path (Split-Path -Parent $PSScriptRoot) 'scripts/Test-OpenSslImports.ps1'
$path = [IO.Path]::GetTempFileName()
$symbols = 'compress', 'uncompress', 'deflate', 'deflateEnd', 'deflateInit_', 'inflate', 'inflateEnd', 'inflateInit_', 'zError'

# Minimal synthetic PE images for reading, never executed. One section maps file
# offset 0x200 to RVA 0x1000. A separate DLL also supplies the name "compress".
function New-Fixture([bool] $X64) {
    $data = [byte[]]::new(0x600)
    function Put16([int] $At, [uint16] $Value) { [BitConverter]::GetBytes($Value).CopyTo($data, $At) }
    function Put32([int] $At, [uint32] $Value) { [BitConverter]::GetBytes($Value).CopyTo($data, $At) }
    function PutString([int] $At, [string] $Value) { [Text.Encoding]::ASCII.GetBytes($Value).CopyTo($data, $At) }
    PutString 0 'MZ'
    Put32 0x3c 0x80
    PutString 0x80 'PE'
    Put16 0x86 1
    Put16 0x96 0x2002
    if ($X64) {
        Put16 0x84 0x8664
        Put16 0x98 0x20b
        $optional = 240
        $stride = 8
    } else {
        Put16 0x84 0x14c
        Put16 0x98 0x10b
        $optional = 224
        $stride = 4
    }
    Put16 0x94 $optional
    $section = 0x98 + $optional
    Put32 ($section - 132) 16
    Put32 ($section - 120) 0x1000
    Put32 ($section - 116) 60
    PutString $section '.rdata'
    Put32 ($section + 8) 0x400
    Put32 ($section + 12) 0x1000
    Put32 ($section + 16) 0x400
    Put32 ($section + 20) 0x200
    Put32 0x200 0x1060
    Put32 0x20c 0x1040
    Put32 0x210 0x1060
    Put32 0x214 0x1080
    Put32 0x220 0x1050
    Put32 0x224 0x1080
    PutString 0x240 'other.dll'
    PutString 0x250 'LIBZ.dll'
    Put32 0x260 0x1100
    for ($i = 0; $i -lt $symbols.Count; $i++) {
        Put32 (0x280 + $i * $stride) (0x1100 + $i * 32)
        PutString (0x302 + $i * 32) $symbols[$i]
    }
    return ,$data
}

function Assert-Rejected([byte[]] $Bytes, [string] $Reason) {
    [IO.File]::WriteAllBytes($path, $Bytes)
    try { $null = & $verify -CryptoDll $path -Target win-x64 }
    catch {
        if ($_.Exception.Message -notlike "*$Reason*") { throw }
        return
    }
    throw "Invalid import fixture accepted. Expected '$Reason'."
}

try {
    foreach ($rid in 'win-x86', 'win-x64') {
        $image = New-Fixture ($rid -eq 'win-x64')
        [IO.File]::WriteAllBytes($path, $image)
        $result = & $verify -CryptoDll $path -Target $rid
        $expected = if ($rid -eq 'win-x64') { 'AMD64' } else { 'I386' }
        if ($result.peMachine -cne $expected -or $result.dllName -cne 'libz.dll' -or
            ($result.symbols -join ',') -cne ($symbols -join ',')) { throw "Bad import evidence for $rid." }
    }
    Assert-Rejected (New-Fixture $false) 'machine type AMD64'
    $image[0x97] = 0
    Assert-Rejected $image 'machine type AMD64'
    $image = New-Fixture $true
    $image[0x110] = 0
    $image[0x111] = 0
    Assert-Rejected $image 'Missing PE import directory'
    $image = New-Fixture $true
    $image[0x250] = 88
    Assert-Rejected $image 'Missing libz.dll import'
    $image = New-Fixture $true
    $image[0x280] = 32
    Assert-Rejected $image 'Missing libz.dll import in libcrypto. compress'
    $image = New-Fixture $true
    $image[0x322] = 85
    Assert-Rejected $image 'Missing libz.dll import in libcrypto. uncompress'
    $image = New-Fixture $true
    $image[0x287] = 128
    Assert-Rejected $image 'Expected named libz.dll imports'
    Write-Host 'Verified ordinary libz.dll imports for both targets and rejected invalid PE fixtures.'
} finally {
    [IO.File]::Delete($path)
}
