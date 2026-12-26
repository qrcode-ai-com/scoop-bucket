param([switch] $UsePublicBucket)

$ErrorActionPreference = 'Stop'
$PSNativeCommandUseErrorActionPreference = $true
if ([Runtime.InteropServices.RuntimeInformation]::OSArchitecture -ne 'X64') {
    throw 'This consumer requires a Windows x64 runner.'
}

$package = 'qrcode-barcode-scanner'
$scoopCommit = 'e6aa3b366bdee8ed138c1e0f7b85192ebdd35d0f' # Scoop v0.6.0
$scannerCommit = 'a807a04f8dd7b46db7147f2306fa51e2ee81ce3a' # Scanner v0.15.0
# The engine commit that supplies the destination acceptance driver and its truth case.
$contractCommit = 'fd5df49c1a10168c867a337c5834b57b718274f0'
$fixtureHash = 'c636e8d56df483ff1ec06dbe9b5bcba226c579f8fc1c3d10c4ccf4e100762ec8'
# The photos of the README, at a commit of the scanner repository that holds them.
$photoCommit = '3afc022f735a65b6e09a0715da98b2a68b74b597'
$parcelHash = 'a249b539957cd94385bb4e6d8ad1213590dc89d7964a4047801fe5ee90e59072'
$marketHash = '25454e8bcda64ee018c14d00f3bc64f20448bcfd85d5044c3c6774666042c5b6'
$root = (Resolve-Path (Join-Path $PSScriptRoot '..')).Path
$manifestPath = "bucket/$package.json"
$manifestFile = Join-Path $root $manifestPath
$manifest = Get-Content -LiteralPath $manifestFile -Raw | ConvertFrom-Json
$version = $manifest.version
$work = Join-Path $env:RUNNER_TEMP 'Scoop consumer test'
$env:SCOOP = Join-Path $work 'scoop'
$env:SCOOP_CACHE = Join-Path $work 'cache'
$env:SCOOP_GLOBAL = Join-Path $work 'global'
$env:XDG_CONFIG_HOME = Join-Path $work 'config'
$shims = Join-Path $env:SCOOP 'shims'
$buckets = Join-Path $env:SCOOP 'buckets'
$env:PATH = "$shims;$env:PATH"

# Create the directories Scoop enumerates before the first bucket is installed.
$core = Join-Path $env:SCOOP 'apps/scoop/current'
New-Item -ItemType Directory -Path $core, $shims, $buckets -Force | Out-Null
git -C $core init --quiet
git -C $core fetch --quiet --depth=1 https://github.com/ScoopInstaller/Scoop.git $scoopCommit
git -C $core checkout --quiet --detach FETCH_HEAD
$scoop = Join-Path $core 'bin/scoop.ps1'
& $scoop config aria2-enabled false

$bucketUrl = if ($UsePublicBucket) {
    'https://github.com/qrcode-ai-com/scoop-bucket.git'
} else {
    ([uri] $root).AbsoluteUri
}
& $scoop bucket add qrcode-ai $bucketUrl
if ($LASTEXITCODE -ne 0) { throw 'Scoop could not add the bucket.' }
$bucketPath = Join-Path $buckets 'qrcode-ai'
$bucketCommit = git -C $bucketPath rev-parse HEAD
$candidateCommit = git -C $root rev-parse HEAD
if ($bucketCommit -cne $candidateCommit) {
    throw "Tested bucket commit $bucketCommit differs from candidate $candidateCommit."
}
$manifestHash = (Get-FileHash -LiteralPath $manifestFile -Algorithm SHA256).Hash
$bucketManifestHash = (Get-FileHash -LiteralPath (Join-Path $bucketPath $manifestPath) -Algorithm SHA256).Hash
if ($manifestHash -cne $bucketManifestHash) { throw 'The installed bucket manifest differs from the candidate.' }

& $scoop install "qrcode-ai/$package" --no-update-scoop
if ($LASTEXITCODE -ne 0) { throw 'Scoop installation failed.' }
$installed = Join-Path $env:SCOOP "apps/$package/$version"
if (!(Test-Path -LiteralPath (Join-Path $installed 'qrscan.exe') -PathType Leaf)) {
    throw "Scoop did not install qrscan.exe into $installed."
}
$shim = (Get-Command qrscan -CommandType Application).Source
if ($shim -ine (Join-Path $shims 'qrscan.exe')) { throw "Unexpected qrscan shim $shim." }

Push-Location $work
try {
    $banner = ((& qrscan --version) -join "`n").TrimEnd()
    if ($banner -cne "qrscan $version") { throw "Unexpected version banner $banner." }

    $fixture = 'mixed codes.png'
    Invoke-WebRequest -Uri "https://raw.githubusercontent.com/qrcode-ai-com/qrcode-barcode-scanner-rust/$scannerCommit/fixtures/symbology/mixed-code128-qr.png" -OutFile $fixture
    if ((Get-FileHash -LiteralPath $fixture -Algorithm SHA256).Hash -ine $fixtureHash) {
        throw 'Mixed-symbol fixture SHA-256 mismatch.'
    }
    $profiles = foreach ($profile in 'fast', 'frame', 'full') {
        $report = (& qrscan $fixture --profile $profile --budget-ms 0) | ConvertFrom-Json
        $found = @($report.detections | ForEach-Object { "$($_.symbology):$($_.content.text)" })
        if ($report.versions.scanner -cne $version -or $report.trace.engine_panics -ne 0 -or
            $report.trace.budget_exhausted -cne $false -or $found.Count -ne 2 -or
            $found -cnotcontains 'code128:STOCK-4827' -or $found -cnotcontains 'qr_code:https://qrc-ai.com/76xMa') {
            throw "Unexpected $profile report: $($report | ConvertTo-Json -Depth 20 -Compress)."
        }
        [ordered]@{ profile = $profile; detections = $found }
    }

    # The two commands of the README, on the photos they download, with the output it shows. Scoop runs
    # in PowerShell 7 and in Windows PowerShell 5.1, so both print it.
    $list = ' | ConvertFrom-Json).detections | ForEach-Object { ConvertTo-Json -Compress @($_.symbology, $_.content.text) }'
    $examples = @(
        @{ photo = 'market.jpg'; hash = $marketHash; command = '(qrscan --budget-ms 0 market.jpg' + $list
            expected = '["qr_code","https://qrcode-ai.com"]', '["data_matrix","CRATE-07"]', '["aztec","PAID 14.50"]', '["ean13","2400612002405"]', '["code128","48120612"]' },
        @{ photo = 'parcel.jpg'; hash = $parcelHash; command = '(qrscan parcel.jpg' + $list
            expected = '["qr_code","https://qrc-ai.com/76xMa"]', '["code128","STOCK-4827"]' })
    $readme = Get-Content -LiteralPath (Join-Path $root 'README.md') -Raw
    foreach ($example in $examples) {
        $photo = $example.photo
        Invoke-WebRequest -Uri "https://raw.githubusercontent.com/qrcode-ai-com/qrcode-barcode-scanner-rust/$photoCommit/docs/assets/scenes/$photo" -OutFile $photo
        if ((Get-FileHash -LiteralPath $photo -Algorithm SHA256).Hash -ine $example.hash) { throw "$photo SHA-256 mismatch." }
        if (!$readme.Contains($example.command)) { throw "The README shows another command for $photo." }
        foreach ($shell in 'pwsh', 'powershell') {
            $shown = @(& $shell -NoProfile -NonInteractive -Command $example.command)
            if (($shown -join "`n") -cne ($example.expected -join "`n")) { throw "The README command printed $($shown -join ', ') in $shell." }
        }
    }

    # The acceptance check every destination shares (engine repository,
    # distribution/acceptance/README.md): the same fixture and profiles, judged by the engine's
    # driver, written as one receipt in the common format.
    $contract = Join-Path $work 'contract'
    New-Item -ItemType Directory -Path $contract -Force | Out-Null
    git -C $contract init --quiet
    git -C $contract fetch --quiet --depth=1 https://github.com/qrcode-ai-com/qrcode-barcode-scanner.git $contractCommit
    git -C $contract checkout --quiet --detach FETCH_HEAD
    if ((git -C $contract rev-parse HEAD) -cne $contractCommit) { throw 'Unexpected acceptance contract commit.' }
    $driver = Join-Path $contract 'scripts/destination-acceptance.py'
    $acceptance = Join-Path $env:RUNNER_TEMP 'scoop-acceptance-receipt.json'
    $acceptanceArguments = @(
        'cli', '--qrscan', 'qrscan', '--destination', 'Scoop bucket',
        '--identifier', "qrcode-ai/$package", '--version', $version,
        '--url', 'https://github.com/qrcode-ai-com/scoop-bucket',
        '--install', "scoop install qrcode-ai/$package", '--receipt', $acceptance
    )
    if ($env:GITHUB_RUN_ID) {
        $acceptanceArguments += @('--run-url', "$env:GITHUB_SERVER_URL/$env:GITHUB_REPOSITORY/actions/runs/$env:GITHUB_RUN_ID")
    }
    & python $driver @acceptanceArguments | Out-Null
} finally {
    Pop-Location
}

# Scoop's own updater must write the newest release into a copy of the manifest, with the hash
# that the release publishes.
$updated = Join-Path $work 'updated'
New-Item -ItemType Directory -Path $updated -Force | Out-Null
Copy-Item -LiteralPath $manifestFile -Destination $updated
& (Join-Path $core 'bin/checkver.ps1') -App $package -Dir $updated -ForceUpdate -ThrowError
$next = Get-Content -LiteralPath (Join-Path $updated "$package.json") -Raw | ConvertFrom-Json
$latest = (Invoke-WebRequest -Uri 'https://github.com/qrcode-ai-com/qrcode-barcode-scanner-rust/releases/latest' -Method Head).BaseResponse.RequestMessage.RequestUri.Segments[-1]
if ("v$($next.version)" -cne $latest) { throw "The updater wrote $($next.version), and the newest release is $latest." }
$archive = "qrcode-barcode-scanner-cli-$($next.version)-x86_64-pc-windows-msvc"
$sums = Join-Path $work 'SHA256SUMS'
Invoke-WebRequest -Uri "https://github.com/qrcode-ai-com/qrcode-barcode-scanner-rust/releases/download/$latest/qrcode-barcode-scanner-cli-$($next.version)-SHA256SUMS" -OutFile $sums
$target = $next.architecture.'64bit'
if ($target.url -cnotlike "*/$latest/$archive.zip" -or $target.extract_dir -cne $archive -or
    (Get-Content -LiteralPath $sums) -cnotcontains "$($target.hash)  $archive.zip") {
    throw "The updater wrote $($target | ConvertTo-Json -Compress)."
}

& $scoop uninstall $package
if ($LASTEXITCODE -ne 0 -or (Test-Path -LiteralPath $shim) -or
    (Test-Path -LiteralPath $installed) -or (Get-Command qrscan -ErrorAction SilentlyContinue)) {
    throw 'Uninstall did not remove the app and its PATH entry.'
}
if ((git -C $core rev-parse HEAD) -cne $scoopCommit) { throw 'Scoop core changed during the consumer run.' }
# Close the acceptance receipt: the command must be gone from PATH.
& python $driver removed --qrscan qrscan --uninstall "scoop uninstall $package" --receipt $acceptance | Out-Null
& python $driver check $acceptance

[ordered]@{
    version = $version
    platform = 'windows-x64'
    public_bucket = $UsePublicBucket.IsPresent
    bucket_commit = $bucketCommit
    scoop_commit = $scoopCommit
    scanner_commit = $scannerCommit
    acceptance_contract_commit = $contractCommit
    manifest_sha256 = $manifestHash.ToLowerInvariant()
    archive_url = $manifest.architecture.'64bit'.url
    archive_sha256 = $manifest.architecture.'64bit'.hash
    fixture_sha256 = $fixtureHash
    version_banner = $banner
    scan_profiles = @($profiles)
    uninstalled = $true
} | ConvertTo-Json -Depth 8 | Set-Content -LiteralPath (Join-Path $env:RUNNER_TEMP 'scoop-consumer-receipt.json') -Encoding utf8
