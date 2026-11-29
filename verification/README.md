# Scalar verification

`ScalarKernel.lean` proves `ComputeGenericDigits` from the released Base58Encoding 1.2.0 .NET 11 DLL, closed over `BitcoinAlphabet`, under LeanCIL's scalar profile.
`Base58/Arithmetic.lean` defines the independent positional-number specification.

The theorem covers arbitrary finite byte strings in valid, readable input spans and disjoint writable output spans with capacity `bytes.Length * 137 / 100 + 1`.
It proves successful termination, the exact numeric value, digits below 58, a canonical most-significant digit, the output-length bound, and preservation of caller memory outside the destination.
Digits are stored least-significant first; the scalar helper retains one zero digit for an empty or zero-valued input.
Alphabet mapping and preservation of leading zero bytes belong to the public encoder and are outside this theorem.

The DLL SHA-256 is `0b702000056244c350e76ae0d7d07aeb15d0b717c693836a5b1082407b174008`.
The proof depends only on Lean's standard axioms `propext`, `Classical.choice`, and `Quot.sound`.

## Reproduce

Use Lean 4.35.0 and the extractor at [LeanCIL commit e2f5f956](https://github.com/unsafePtr/LeanCIL/commit/e2f5f956d52558bd05bdda6bda631d7618d51c2d).
That commit includes the generic-span extraction fix proposed in [LeanCIL PR #692](https://github.com/NethermindEth/LeanCIL/pull/692).
The pinned framework dependency in `lakefile.toml` matches that extractor's bundled CIL sources.

From this directory, run `lake update` and `lake build Base58` to check the mathematical proofs.
From the repository root, extract the released DLL and check the compiled theorem:

```powershell
$extractor = 'path/to/LeanCIL/Extractor/bin/Nethermind.LeanCIL.dll'
$assembly = 'path/to/package/lib/net11.0/Base58Encoding.dll'
$runtime = 'path/to/dotnet/packs/Microsoft.NETCore.App.Ref/11.0.0/ref/net11.0/System.Runtime.dll'
$selector = 'Base58Encoding.Base58`1::ComputeGenericDigits(System.ReadOnlySpan`1<byte>,System.Span`1<byte>)'
dotnet $extractor extract $assembly $selector artifacts/ScalarKernel scalar --type-argument Base58Encoding.BitcoinAlphabet
$assembly, $runtime | ForEach-Object { $file = Get-FileHash -LiteralPath $_ -Algorithm SHA256; "$($file.Hash.ToLowerInvariant())  $($file.Path)" } | Set-Content artifacts/ScalarKernel/deep.sha256
dotnet $extractor verify artifacts/ScalarKernel --proof verification/ScalarKernel.lean --proof-root verification --theorem Base58Kernel.correctness --deep-checks artifacts/ScalarKernel/deep.sha256
```

The [workflow](../.github/workflows/formal-verification.yml) downloads the pinned release, checks its hash, builds the extractor, and runs deep certificate verification against the DLL and platform reference image.
Successful verification produces `artifacts/ScalarKernel/verified.json`, including the audited statement and source identities.
