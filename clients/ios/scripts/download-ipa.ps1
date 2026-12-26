param(
    [Parameter(Mandatory = $true)][long]$RunId,
    [string]$Repository = 'yansuui/jizhang',
    [string]$OutputDirectory = (Join-Path $PSScriptRoot '../build/downloads'),
    [switch]$Widgets
)

$ErrorActionPreference = 'Stop'
$runJson = & gh run view $RunId --repo $Repository --json conclusion,headSha,number,status,url
if ($LASTEXITCODE -ne 0) { throw 'Unable to read the requested GitHub run.' }
$run = $runJson | ConvertFrom-Json
if ($run.status -ne 'completed' -or $run.conclusion -ne 'success') {
    throw 'The requested iOS run has not completed successfully.'
}

$destination = Join-Path $OutputDirectory ([string]$RunId)
New-Item -ItemType Directory -Path $destination -Force | Out-Null
$destination = (Resolve-Path -LiteralPath $destination).Path
& gh run download $RunId --repo $Repository --name "Jizhang-ios-$($run.number)" --dir $destination
if ($LASTEXITCODE -ne 0) { throw 'GitHub artifact download failed.' }

$ipaDirectory = if ($Widgets) { Join-Path $destination 'widgets' } else { $destination }
$ipaName = if ($Widgets) { 'Jizhang-widgets.ipa' } else { 'Jizhang-unsigned.ipa' }
$ipa = Join-Path $ipaDirectory $ipaName
$checksumFile = Join-Path $ipaDirectory 'SHA256SUMS.txt'
$metadataFile = Join-Path $destination 'build-metadata.json'
if (-not (Test-Path -LiteralPath $ipa) -or -not (Test-Path -LiteralPath $checksumFile)) {
    throw "The artifact is missing $ipaName or its checksum."
}
$checksum = (Get-Content -LiteralPath $checksumFile -Raw).Trim()
$pattern = '^([0-9a-fA-F]{64})\s+\*?' + [regex]::Escape($ipaName) + '$'
if ($checksum -notmatch $pattern) {
    throw 'Unexpected checksum manifest.'
}
$expected = $Matches[1]
$actual = (Get-FileHash -LiteralPath $ipa -Algorithm SHA256).Hash
if ($expected -ne $actual) { throw 'IPA SHA-256 does not match the build artifact.' }
$metadata = Get-Content -LiteralPath $metadataFile -Raw | ConvertFrom-Json
if ($metadata.commit -ne $run.headSha) { throw 'Artifact commit does not match the requested build.' }

[PSCustomObject]@{
    IPA = $ipa
    SHA256 = $actual.ToLowerInvariant()
    Commit = $run.headSha
    BuildURL = $run.url
    Signing = if ($Widgets) {
        'Re-sign both the app and widget with the same App Group before installing.'
    } else {
        'Unsigned; use local Sideloadly to sign and install.'
    }
}
