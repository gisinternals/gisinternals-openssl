# gisinternals-openssl

Automated OpenSSL builds, SDK packaging and verification for GISInternals on Windows, Linux and macOS.

The [Windows integration workflow](.github/workflows/verify.yml) builds OpenSSL with the [GISInternals zlib SDK](https://github.com/gisinternals/gisinternals-zlib). It tests the resulting libraries on the runner. No OpenSSL binaries are published.

## Windows integration test

The MSVC builds use [OpenSSL 3.5.10](openssl-source.json) and the [pinned zlib 1.4 revision 1 SDKs](zlib-candidate.json) from [run 49801081032, attempt 2](https://github.com/gisinternals/gisinternals-zlib/actions/runs/49801081032/attempts/2). The temporary candidate expires on **30 December 2026 at 12:56:38 UTC**. After expiry, review a new candidate and update the full set of pins together. Verification rejects expired or mixed inputs.

| Target | OpenSSL configuration | zlib SDK |
| --- | --- | --- |
| Windows x86 | `VC-WIN32` | `win-x86` |
| Windows x64 | `VC-WIN64A` | `win-x64` |

The integration test checks that OpenSSL uses the intended zlib build, even when another copy is available on the machine.

1. Verify the [zlib candidate](https://github.com/gisinternals/gisinternals-zlib#temporary-windows-sdk-candidates) against the reviewed recipe commit, run ID, attempt and independent `candidate.json` SHA-256 digest. Check the target ZIP and its CycloneDX SBOM before using the SDK.
2. Configure OpenSSL with the SDK's `include` directory and `lib/libz.lib` import library. Run `nmake` and `nmake test` in a clean build directory for each target.
3. Check the architecture of `libcrypto` and its imports from `libz.dll`. Link a small test program only to `libcrypto`, compress and decompress a buffer, and compare the result with the original bytes.
4. Record the paths and SHA-256 digests of the loaded DLLs. Reject a mismatched architecture, a modified archive or an unexpected DLL on `PATH`.

The [consumer](tests/openssl-zlib-probe.c) calls `COMP_zlib_oneshot()`. A second process loads a byte-identical copy of `libz.dll` earlier on its isolated search path. The path check must reject it even though the digest matches.

## Run locally

Use PowerShell 7.4 or newer, Git with SHA-256 support and an authenticated GitHub CLI with read access to the zlib Actions artifact. Start at the repository root. Download into a fresh directory, then run the input and PE fixture tests.

```powershell
$inputs = ./scripts/Get-ZlibCandidate.ps1 -Destination ./artifacts/inputs
$validator = & "$inputs/recipe/scripts/Get-CycloneDxValidator.ps1" -OutputDirectory ./artifacts/tools
./tests/Test-OpenSslImports.ps1
./tests/Test-ZlibSdkInput.ps1 -CandidateDirectory "$inputs/candidate" -ZlibRecipe "$inputs/recipe" -ValidatorPath $validator
```

For the build, use a Visual Studio 2022 developer shell targeting x64 with Strawberry Perl and NASM on `PATH`. Run the following in PowerShell 7.4 or newer, using the inputs downloaded above.

```powershell
$validator = ./artifacts/inputs/recipe/scripts/Get-CycloneDxValidator.ps1 -OutputDirectory ./artifacts/tools
$report = ./scripts/Build-OpenSsl.ps1 -Target win-x64 -InputRoot ./artifacts/inputs `
    -ValidatorPath $validator -OutputRoot ./artifacts/win-x64
Get-Content -LiteralPath $report -Raw
```

Repeat with `win-x86` and a fresh output directory from the x86 developer shell. Each successful build writes `integration-report.json` with the source commit, zlib pins, PE imports, loaded module paths and hashes, probe results and upstream test status. The output directory also contains `nmake-test.log`. CI prints the report in the job log and summary.

See the upstream [Windows build notes](https://github.com/openssl/openssl/blob/openssl-3.5.10/NOTES-WINDOWS.md) and [zlib configuration options](https://github.com/openssl/openssl/blob/openssl-3.5.10/INSTALL.md#with-zlib-lib).

## SDK and platform plans

The planned SDKs will include headers, libraries, license notices and a build report. Each archive will have a SHA-256 digest and a separate CycloneDX software bill of materials (SBOM). Linux and macOS builds will follow the Windows integration tests.

The [Windows runtime investigation](https://github.com/gisinternals/gisinternals-msvc-runtime/issues/1) tracks the minimum supported VC14 runtime. That requirement remains open for the Windows SDKs.

## Development

Use [GitHub Issues](https://github.com/gisinternals/gisinternals-openssl/issues) for public requests, bug reports and discussion. Maintainers track implementation work in a [local CaseThread project](eng/ticketing/README.md).

## License

The GISInternals build recipes and scripts are covered by the [MIT license](LICENSE). Upstream [OpenSSL](https://github.com/openssl/openssl/blob/openssl-3.5.10/LICENSE.txt) and [zlib](https://github.com/madler/zlib/blob/99623ef7097352da7993ba614161fd6a311e046e/LICENSE) retain their own licenses.
