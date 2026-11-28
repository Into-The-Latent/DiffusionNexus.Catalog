<#
.SYNOPSIS
Ordering gate: refuses a packed catalog whose schema the shipped installer cannot read.

.DESCRIPTION
A catalog published with a schemaVersion the installer cannot read leaves every user on
"This catalog update needs a newer version of the installer" while the app updater says
"up to date". This script compares the packed manifest's schemaVersion with the catalogSchema
in the build-info.json of an installer release and fails when the catalog is ahead.

  Stable   compares with the installer's Latest release.
  Preview  compares with the newest installer release, pre-releases included, because a
           Preview installer may read a newer schema before Stable does.

Only the schema is gated, never content. A check that cannot run is not a pass: a missing
release, a failed download or an unreadable file all refuse.

.PARAMETER Manifest
The manifest.json that `dn-catalog pack` wrote.

.PARAMETER Channel
Stable or Preview: which installer release the catalog has to be readable by.

.PARAMETER BuildInfo
A local build-info.json to compare with instead of downloading one. Only for trying the gate
by hand; the workflows never pass it.

.EXAMPLE
pwsh .github/scripts/Test-InstallerSchema.ps1 -Manifest ../dist/manifest.json -Channel Stable
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory)] [string] $Manifest,
    [Parameter(Mandatory)] [ValidateSet('Stable', 'Preview')] [string] $Channel,
    [string] $BuildInfo
)

$ErrorActionPreference = 'Stop'
$PSNativeCommandUseErrorActionPreference = $false

$installerRepo = 'Into-The-Latent/DiffusionNexus.Installer'

# Prints the whole reason on one line (an uncaught throw is shortened in the log) and fails the step.
function Stop-Gate([string] $Reason) {
    Write-Host "::error title=Schema gate::$Reason"
    exit 1
}

function Read-Schema([string] $Text, [string] $Property, [string] $What) {
    try { $document = $Text | ConvertFrom-Json }
    catch { Stop-Gate "$What is not valid JSON ($($_.Exception.Message)). Refusing: a check that cannot run is not a pass." }
    $value = $document.$Property
    if ($value -isnot [int] -and $value -isnot [long]) {
        Stop-Gate "$What has no whole-number '$Property'. Refusing: a check that cannot run is not a pass."
    }
    return [long] $value
}

function Get-Text([string] $Url, [string] $What) {
    try {
        # A release asset is served as application/octet-stream, so Content is a byte array, not text.
        $content = (Invoke-WebRequest -Uri $Url -MaximumRetryCount 3 -RetryIntervalSec 5).Content
        if ($content -is [byte[]]) { return [System.Text.Encoding]::UTF8.GetString($content) }
        return [string] $content
    }
    catch { Stop-Gate "could not download $What from $Url ($($_.Exception.Message)). Refusing: a check that cannot run is not a pass." }
}

if (-not (Test-Path -LiteralPath $Manifest -PathType Leaf)) {
    Stop-Gate "the packed manifest '$Manifest' does not exist."
}
$needs = Read-Schema (Get-Content -LiteralPath $Manifest -Raw) 'schemaVersion' "the packed manifest '$Manifest'"

if ($BuildInfo) {
    if (-not (Test-Path -LiteralPath $BuildInfo -PathType Leaf)) {
        Stop-Gate "the build-info file '$BuildInfo' does not exist."
    }
    $installer = "the installer described by '$BuildInfo'"
    $text = Get-Content -LiteralPath $BuildInfo -Raw
}
elseif ($Channel -eq 'Stable') {
    $installer = 'the Stable installer'
    $text = Get-Text "https://github.com/$installerRepo/releases/latest/download/build-info.json" "the Stable installer's build-info.json"
}
else {
    # Newest release of any kind. gh lists newest first; drafts are not published, so they do not count.
    $tag = gh release list --repo $installerRepo --limit 1 --exclude-drafts --json tagName --jq '.[0].tagName'
    if ($LASTEXITCODE -ne 0 -or [string]::IsNullOrWhiteSpace($tag)) {
        Stop-Gate "could not find the newest release of $installerRepo (gh exit code $LASTEXITCODE). Refusing: a check that cannot run is not a pass."
    }
    $tag = "$tag".Trim()
    $installer = "the newest installer ($tag)"
    $text = Get-Text "https://github.com/$installerRepo/releases/download/$tag/build-info.json" "build-info.json of installer release $tag"
}

$reads = Read-Schema $text 'catalogSchema' "the build-info.json of $installer"

if ($needs -gt $reads) {
    Stop-Gate "$installer reads catalog schema $reads; this catalog needs $needs. Ship an installer that reads $needs first."
}

Write-Host "Schema gate passed: $installer reads catalog schema $reads; this catalog needs $needs."
