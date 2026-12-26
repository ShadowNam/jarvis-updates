# Jarvis one-line installer for Windows 10 and 11 (stock Windows PowerShell 5.1 and the built-in curl.exe).
#
#   curl.exe -fsSL https://raw.githubusercontent.com/ShadowNam/jarvis-updates/main/get.ps1 | powershell -NoProfile -ExecutionPolicy Bypass -Command -
#
# Downloads the latest release's installer, runs it silently (per user, no admin prompt) and opens Jarvis.
# When the newest release has no Windows installer (Windows builds can be paused while macOS is released), it
# installs the newest release that has one instead, and says so.
# Use curl.exe, not curl: in Windows PowerShell 5.1, curl is an alias for Invoke-WebRequest.
#
# Environment:
#   JARVIS_VERSION   install that release (for example v0.2.0) instead of the latest
#   JARVIS_REPO      GitHub owner/repo to download from (default ShadowNam/jarvis-updates, the public copy of this build's releases)
#   JARVIS_URL       exact installer URL to use instead (file:/// works; used for testing). It's checked the same way,
#                    against a SHA256SUMS in the same folder; with none there, it's installed with a warning
#   JARVIS_NO_OPEN   set to 1 to install without starting Jarvis
#
# The check: every release lists its files' SHA-256 checksums in SHA256SUMS, and a download that doesn't match is not
# run. That catches a damaged, cut off or mixed up download. It's no proof of who made it: the list sits beside the
# files, so someone able to change the release (or this script) could change both. Releases before 0.2.13 have no
# list: they're installed with a warning. From 0.2.13 on, a missing list stops the install.
#
# Read from stdin, PowerShell runs each complete statement as soon as it has it, so everything sits in one
# script block that closes on the last line: a download cut off halfway through runs nothing. Keep this file
# ASCII; Windows PowerShell reads piped text in the console code page.

& {
  $ErrorActionPreference = 'Stop'
  $ProgressPreference = 'SilentlyContinue'

  # Keep in step with the "Attach to a draft release" step in .github/workflows/release.yml.
  $name = 'Jarvis-windows-x64-setup.exe'
  $repo = if ($env:JARVIS_REPO) { $env:JARVIS_REPO } else { 'ShadowNam/jarvis-updates' }
  $url = $env:JARVIS_URL
  if (-not $url) {
    # Releases are tagged v0.2.36; the number alone will do.
    if ($env:JARVIS_VERSION) { $url = "https://github.com/$repo/releases/download/$($env:JARVIS_VERSION -replace '^(?=\d)', 'v')/$name" }
    else { $url = "https://github.com/$repo/releases/latest/download/$name" }
  }

  if (-not [Environment]::Is64BitOperatingSystem) {
    Write-Host 'error: Jarvis needs 64-bit Windows.' -ForegroundColor Red
    exit 1
  }
  # Talking uses DirectML, which older Windows 10 (and LTSC 2019) lacks.
  if ([Environment]::OSVersion.Version.Build -lt 19041) {
    Write-Host 'error: Jarvis needs Windows 10 version 2004 or newer.' -ForegroundColor Red
    exit 1
  }

  # The first release that comes with SHA256SUMS. Keep in step with get.sh.
  $firstSums = [version]'0.2.13'
  $curl = Get-Command curl.exe -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1
  [Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12

  # Whether a release of this tag has to have SHA256SUMS. A tag that isn't a version has to.
  function Test-NeedsSums($tag) {
    if ($tag -notmatch '^v?(\d+(?:\.\d+){1,3})(?:[-+].*)?$') { return $true }
    return ([version]$Matches[1]) -ge $firstSums
  }

  # releases/latest/download/<file> -> releases/download/<tag>/<file>, so the file and its checksum always come from
  # the same release, even when a new one is published in between. Nothing when it can't be worked out.
  function Resolve-Latest($u) {
    for ($i = 0; $i -lt 4; $i++) {
      if ($curl) {
        $next = & $curl.Source -s --retry 2 -o (Join-Path $tmp 'redirect') -w '%{redirect_url}' $u
        if ($LASTEXITCODE -ne 0) { return }
      } else {
        $req = [Net.WebRequest]::Create($u)
        $req.AllowAutoRedirect = $false
        try { $res = $req.GetResponse(); $next = $res.Headers['Location']; $res.Close() } catch { return }
      }
      if ($next -match '/releases/download/[^/]+/[^/]+$') { return $next }
      if ($next -notmatch '/releases/latest/download/') { return }
      $u = $next # the repository was renamed
    }
  }

  # The newest published release of $repo that has the installer, as its download URL; nothing when it can't be
  # worked out. Only asked when the newest release has none, so a normal install makes no API call. GitHub's API
  # answers 60 anonymous requests an hour, plenty for an installer.
  function Find-WithInstaller {
    $api = "https://api.github.com/repos/$repo/releases?per_page=30"
    $out = Join-Path $tmp 'releases.json'
    if ($curl) {
      & $curl.Source -fsSL --retry 2 -H 'Accept: application/vnd.github+json' -o $out $api
      if ($LASTEXITCODE -ne 0) { return }
    } else {
      try { Invoke-WebRequest -Uri $api -OutFile $out -UseBasicParsing -Headers @{ Accept = 'application/vnd.github+json' } } catch { return }
    }
    try { $releases = [IO.File]::ReadAllText($out) | ConvertFrom-Json } catch { return }
    foreach ($r in $releases) {
      if ($r.draft -or $r.prerelease) { continue }
      if ($r.assets | Where-Object { $_.name -eq $name }) { return "https://github.com/$repo/releases/download/$($r.tag_name)/$name" }
    }
  }

  # Downloads SHA256SUMS: ok, none (it isn't there: HTTP 404, or no such file) or failed (anything else).
  function Get-Sums($u, $out) {
    if ($curl) {
      $code = & $curl.Source -sL --retry 2 -o $out -w '%{http_code}' $u
      $rc = $LASTEXITCODE
      if ($u -like 'file:*') {
        if ($rc -eq 37) { return 'none' }
        if ($rc -eq 0) { return 'ok' }
      } elseif ($rc -eq 0) {
        if ($code -eq '200') { return 'ok' }
        if ($code -eq '404') { return 'none' }
      }
      return 'failed'
    }
    try { Invoke-WebRequest -Uri $u -OutFile $out -UseBasicParsing; return 'ok' } catch {
      $res = $_.Exception.Response
      if ($res -and ($res.PSObject.Properties.Name -contains 'StatusCode') -and [int]$res.StatusCode -eq 404) { return 'none' }
      return 'failed'
    }
  }

  function Get-Sha256($file) {
    try { return (Get-FileHash -Algorithm SHA256 -LiteralPath $file).Hash } catch {
      # Get-FileHash can fail to load when PowerShell 7 started this: the same hash straight from .NET.
      $in = [IO.File]::OpenRead($file)
      try { return [BitConverter]::ToString([Security.Cryptography.SHA256]::Create().ComputeHash($in)).Replace('-', '') } finally { $in.Close() }
    }
  }

  $tmp = Join-Path ([IO.Path]::GetTempPath()) ('jarvis-' + [Guid]::NewGuid().ToString('N'))
  New-Item -ItemType Directory -Force -Path $tmp | Out-Null
  $setup = Join-Path $tmp $name

  try {
    Write-Host 'Jarvis installer'
    $fromLatest = $url -match '^https://github\.com/.+/releases/latest/download/'
    if ($fromLatest) {
      $latest = Resolve-Latest $url
      if (-not $latest) { throw "couldn't find the latest release at $url. Check your internet connection, or that the release exists." }
      $url = $latest
    }

    # The checksum first: it's tiny, and without it there's no point in the big download. (See the top of this file.)
    # A second pass only when the newest release turns out to have no Windows installer (see the top of this file).
    $sums = Join-Path $tmp 'SHA256SUMS'
    $fellBack = $false
    while ($true) {
      $base = $url -replace '[?#].*$', ''
      $file = $base.Substring($base.LastIndexOf('/') + 1)
      $sumsUrl = $base.Substring(0, $base.LastIndexOf('/') + 1) + 'SHA256SUMS'
      $want = ''
      $tag = ''
      if ($base -match '^https://github\.com/.+/releases/download/([^/]+)/[^/]+$') { $tag = $Matches[1] }
      $got = Get-Sums $sumsUrl $sums
      if ($got -eq 'ok') {
        foreach ($line in [IO.File]::ReadAllLines($sums)) {
          if ($line -match '^([0-9a-fA-F]{64}) [ *](.+?)\s*$' -and $Matches[2] -eq $file) { $want = $Matches[1]; break }
        }
        if ($want) { break }
        if ($fromLatest -and -not $fellBack) {
          $older = Find-WithInstaller
          if ($older -and $older -ne $url) {
            $fellBack = $true
            $olderTag = ($older -split '/')[-2]
            Write-Host "-> $tag has no Windows installer yet, so this installs $olderTag, the newest release that has one."
            $url = $older
            continue
          }
        }
        throw "$sumsUrl has no checksum for $file, so nothing was installed. Please try again later."
      }
      if ($got -eq 'none') {
        if ($tag -and (Test-NeedsSums $tag)) { throw "there's no list of checksums at $sumsUrl, so the download can't be checked and nothing was installed. Check that the release exists, or try again later." }
        Write-Host "warning: this download has no published checksum, so it can't be checked." -ForegroundColor Yellow
        break
      }
      throw "couldn't download the checksum: $sumsUrl. Check your internet connection and run this again. Nothing was installed."
    }

    Write-Host "-> downloading $url (about 55 MB, a minute or two)"
    if ($curl) {
      & $curl.Source -fL --progress-bar $url -o $setup
      if ($LASTEXITCODE -ne 0) { throw "download failed: $url (curl exit code $LASTEXITCODE)" }
    } else {
      Invoke-WebRequest -Uri $url -OutFile $setup -UseBasicParsing
    }
    if (-not (Test-Path $setup) -or (Get-Item $setup).Length -lt 1MB) { throw "download failed: $url" }
    if ($want) {
      if ((Get-Sha256 $setup) -ne $want) { throw "the download doesn't match its published checksum, so nothing was installed. It may be damaged: run this again. If it keeps happening, please report it: https://github.com/$repo/issues" }
      Write-Host '-> checksum OK'
    }

    # Close a running copy so the installer can replace it (roamies: its program name before the rename). Its helpers
    # end by themselves once it's gone, after saving; one still running would keep its old file, and the silent
    # installer says nothing about that.
    $dirs = @((Join-Path $env:LOCALAPPDATA 'Jarvis'), (Join-Path $env:ProgramFiles 'Jarvis'))
    $had = @($dirs | Where-Object { Test-Path (Join-Path $_ 'jarvis.exe') }).Count -gt 0
    $mine = {
      Get-Process -Name jarvis, roamies, jarvis-node, jarvis-voice, jarvis-hands -ErrorAction SilentlyContinue | Where-Object {
        $p = $_.Path; $p -and ($dirs | Where-Object { $p.StartsWith("$_\", [StringComparison]::OrdinalIgnoreCase) })
      }
    }
    & $mine | Where-Object { $_.Name -in 'jarvis', 'roamies' } | Stop-Process -Force -ErrorAction SilentlyContinue
    for ($i = 0; $i -lt 20 -and (& $mine); $i++) { Start-Sleep -Milliseconds 250 }
    & $mine | Stop-Process -Force -ErrorAction SilentlyContinue
    for ($i = 0; $i -lt 8 -and (& $mine); $i++) { Start-Sleep -Milliseconds 250 }
    if (& $mine) { throw "Jarvis is still running and couldn't be closed, so nothing was installed. Quit it from its icon by the clock, or restart the computer, and run this again." }

    Write-Host '-> installing'
    # /NS: no new desktop icon on a computer that already had Jarvis (they may have deleted it).
    $setupArgs = if ($had) { '/S', '/NS' } else { '/S' }
    $proc = Start-Process -FilePath $setup -ArgumentList $setupArgs -Wait -PassThru
    if ($proc.ExitCode -ne 0) { throw "the installer failed (exit code $($proc.ExitCode))" }

    $app = $dirs | ForEach-Object { Join-Path $_ 'jarvis.exe' } | Where-Object { Test-Path $_ } | Select-Object -First 1
    if (-not $app) { throw 'the installer finished, but Jarvis is not where it should be' }
    # The programs an install from before the rename left beside it (roamies.exe and its helpers): unused now.
    Get-ChildItem (Split-Path $app) -Filter 'roamies*.exe' -ErrorAction SilentlyContinue | Remove-Item -Force -ErrorAction SilentlyContinue

    Write-Host "Jarvis is installed in $(Split-Path $app)" -ForegroundColor Green
    if ($env:JARVIS_NO_OPEN -ne '1') { Start-Process -FilePath $app; Write-Host 'It opens by itself now. The first time, it takes you through a short setup.' }
  } catch {
    Write-Host "error: $($_.Exception.Message)" -ForegroundColor Red
    exit 1
  } finally {
    Remove-Item -Recurse -Force $tmp -ErrorAction SilentlyContinue
  }
}

