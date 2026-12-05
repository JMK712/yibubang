#requires -Version 5.1
[CmdletBinding(SupportsShouldProcess)]
param(
    [string]$SearchDirectory,
    [string]$Zip,
    [string]$InstallDirectory,
    [ValidatePattern('^(?:sha256:)?[A-Fa-f0-9]{64}$')]
    [string]$ExpectedSha256,
    [switch]$Apply,
    [switch]$Json
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName System.IO.Compression

$required = @('yibubang.exe', 'flutter_windows.dll', 'data/icudtl.dat', 'data/app.so')
$portableDb = '.dart_tool\sqflite_common_ffi\databases'
$metadataName = 'yibubang-build.json'
$maxZipBytes = 1GB
$maxExpandedBytes = 4GB

function Get-DownloadsDirectory {
    try {
        $key = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Explorer\User Shell Folders'
        $value = Get-ItemPropertyValue -LiteralPath $key -Name '{374DE290-123F-4565-9164-39C4925E467B}'
        $folder = [Environment]::ExpandEnvironmentVariables($value)
        if (Test-Path -LiteralPath $folder -PathType Container) { return $folder }
    } catch {
        # Portable or managed Windows installs may not have the shell value.
    }
    return (Join-Path $env:USERPROFILE 'Downloads')
}

function Get-NormalPath([string]$Path) {
    $full = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($Path)
    if ($full -notmatch '^[A-Za-z]:\\') { throw "Not a local Windows drive path: $Path" }
    $normal = [IO.Path]::GetFullPath($full)
    if ($normal -eq [IO.Path]::GetPathRoot($normal)) { return $normal }
    return $normal.TrimEnd('\')
}

function Assert-OrdinaryPath([string]$Path) {
    $current = Get-Item -LiteralPath $Path -Force
    while ($null -ne $current) {
        if ($current.Attributes.HasFlag([IO.FileAttributes]::ReparsePoint)) {
            throw "Symbolic links and junctions are not supported: $($current.FullName)"
        }
        $current = if ($current -is [IO.FileInfo]) { $current.Directory } else { $current.Parent }
    }
}

function Get-VersionParts([string]$Value) {
    if ($Value -match '^(?<v>[0-9]+\.[0-9]+\.[0-9]+)(?<pre>-[0-9A-Za-z]+(?:[.\-][0-9A-Za-z]+)*)?(?:\+(?<b>[0-9]+))?$') {
        return [pscustomobject]@{
            Version = $Matches['v'] + $Matches['pre']
            Number = [version]$Matches.v
            Stable = !$Matches['pre']
            Build = if ($Matches.ContainsKey('b')) { [long]$Matches['b'] } else { $null }
        }
    }
    return $null
}

function Copy-ZipEntry($Entry, [IO.Stream]$Output) {
    $inputStream = $Entry.Open()
    try {
        $buffer = [byte[]]::new(64KB)
        $written = 0L
        while (($bytes = $inputStream.Read($buffer, 0, $buffer.Length)) -gt 0) {
            $written += $bytes
            if ($written -gt $Entry.Length) { throw "ZIP entry exceeds its declared size: $($Entry.FullName)" }
            $Output.Write($buffer, 0, $bytes)
        }
        if ($written -ne $Entry.Length) { throw "Truncated ZIP entry: $($Entry.FullName)" }
    } finally { $inputStream.Dispose() }
}

function Read-Archive($Archive, [IO.FileInfo]$File) {
    if ($Archive.Entries.Count -gt 20000) { throw 'ZIP contains too many entries.' }
    $entries = @{}
    $expanded = 0L
    foreach ($entry in $Archive.Entries) {
        $name = $entry.FullName.Replace('\', '/')
        $isDirectory = $name.EndsWith('/')
        if ($isDirectory) { $name = $name.Substring(0, $name.Length - 1) }
        $unixKind = ($entry.ExternalAttributes -shr 16) -band 0xF000
        if ($name.Length -gt 1024 -or
            ($entry.ExternalAttributes -band 0x400) -or
            $unixKind -notin @(0, 0x4000, 0x8000) -or
            $entries.ContainsKey($name)) {
            throw "Unsafe or duplicate ZIP entry: $name"
        }
        foreach ($part in $name.Split('/')) {
            if ($part -eq '' -or $part -match '[\x00-\x1F<>:"|?*]|[ .]$' -or
                $part -match '^(CON|PRN|AUX|NUL|COM[1-9¹²³]|LPT[1-9¹²³])(\.|$)' -or
                $part -in @('.dart_tool', 'QuestionBank') -or
                $part -match '\.(sqlite3?|db)(-(wal|shm|journal))?$') {
                throw "Unsafe or user-data ZIP path: $name"
            }
        }
        $entries[$name] = [pscustomobject]@{ ZipEntry = $entry; IsDirectory = $isDirectory }
        $expanded += $entry.Length
        if ($expanded -gt $maxExpandedBytes) { throw 'ZIP expands beyond 4 GiB.' }
        if ($isDirectory -and $entry.Length -ne 0) { throw "Invalid directory entry: $name" }
    }

    $roots = @($entries.Keys | Where-Object { $_ -match '^(?:[^/]+/)?yibubang\.exe$' })
    if ($roots.Count -ne 1) { throw 'Expected exactly one yibubang.exe, at ZIP root or in one wrapper directory.' }
    $exePath = $roots[0]
    $prefix = $exePath.Substring(0, $exePath.Length - 'yibubang.exe'.Length)
    $files = @{}
    foreach ($name in $entries.Keys) {
        $node = $entries[$name]
        if ($prefix -and $name -ieq $prefix.TrimEnd('/')) {
            if (!$node.IsDirectory) { throw 'ZIP wrapper is not a directory.' }
            continue
        }
        if (!$name.StartsWith($prefix, [StringComparison]::OrdinalIgnoreCase)) {
            throw "Extra file outside the application package: $name"
        }
        $relative = $name.Substring($prefix.Length)
        if ($relative -notmatch '^data(?:/|$)' -and
            ($node.IsDirectory -or $relative -notmatch '^(?:yibubang\.exe|[^/]+\.dll|yibubang-build\.json)$')) {
            throw "Not an application payload entry: $name"
        }
        if ($relative -ieq 'data' -and !$node.IsDirectory) { throw 'Expected a data directory.' }
        if (!$node.IsDirectory) { $files[$relative] = $node.ZipEntry }
    }
    foreach ($name in $files.Keys) {
        $parent = $name
        while (($last = $parent.LastIndexOf('/')) -ge 0) {
            $parent = $parent.Substring(0, $last)
            if ($files.ContainsKey($parent)) { throw "File and directory collision: $parent" }
        }
    }
    foreach ($path in $required) {
        if (!$files.ContainsKey($path) -or $files[$path].Length -le 0) { throw "Incomplete Windows ZIP; missing $path." }
    }

    $version = $null
    $sha = $null
    if ($files.ContainsKey($metadataName)) {
        $entry = $files[$metadataName]
        if ($entry.Length -le 0 -or $entry.Length -gt 16KB) { throw 'Invalid build manifest size.' }
        $bytes = [IO.MemoryStream]::new()
        try {
            Copy-ZipEntry $entry $bytes
            $manifest = [Text.Encoding]::UTF8.GetString($bytes.ToArray()).TrimStart([char]0xFEFF)
            $data = $manifest | ConvertFrom-Json
        } finally { $bytes.Dispose() }
        $version = Get-VersionParts "$($data.version)+$($data.build)"
        if ($data.platform -cne 'windows' -or !$version -or [string]$data.sha -notmatch '^[a-f0-9]{40}$') {
            throw 'Invalid Windows build manifest.'
        }
        $sha = [string]$data.sha
    } elseif ($File.BaseName -match '(?:^|[-_])v?(?<v>[0-9]+\.[0-9]+\.[0-9]+)(?:\+(?<b>[0-9]+))?(?=$|[-_.])') {
        $text = [string]$Matches.v
        if ($Matches.ContainsKey('b')) { $text += '+' + $Matches.b }
        $version = Get-VersionParts $text
    }

    [pscustomobject]@{
        Path = $File.FullName
        Version = if ($version) { $version.Version } else { $null }
        Build = if ($version) { $version.Build } else { $null }
        VersionNumber = if ($version) { $version.Number } else { $null }
        Stable = if ($version) { $version.Stable } else { $false }
        Commit = $sha
        UpdatedUtc = $File.LastWriteTimeUtc
        Files = $files
    }
}

function Read-Zip([string]$Path, [scriptblock]$Read) {
    $file = Get-Item -LiteralPath $Path -Force
    if ($file -isnot [IO.FileInfo] -or $file.Extension -ine '.zip' -or $file.Length -le 0 -or $file.Length -gt $maxZipBytes) {
        throw "Not a Windows build ZIP under 1 GiB: $Path"
    }
    Assert-OrdinaryPath $Path
    # Prevent replacement while verifying/extracting by pinning one read-only handle.
    $stream = [IO.File]::Open($file.FullName, 'Open', 'Read', 'Read')
    try {
        $archive = [IO.Compression.ZipArchive]::new($stream, 'Read', $true)
        try { & $Read (Read-Archive $archive $file) $stream } finally { $archive.Dispose() }
    } finally { $stream.Dispose() }
}

function Find-Builds([string]$Folder) {
    Assert-OrdinaryPath $Folder
    if (!(Test-Path -LiteralPath $Folder -PathType Container)) { throw "Not a search folder: $Folder" }
    $queue = [Collections.Generic.Queue[object]]::new()
    $queue.Enqueue(@{ Folder = $Folder; Depth = 0 })
    $dirs = 0
    $examined = 0
    while ($queue.Count -and $dirs++ -lt 250 -and $examined -lt 500) {
        $current = $queue.Dequeue()
        foreach ($entry in (Get-ChildItem -LiteralPath $current.Folder -Force -ErrorAction SilentlyContinue)) {
            if ($entry.Attributes.HasFlag([IO.FileAttributes]::ReparsePoint)) { continue }
            if ($entry.PSIsContainer) {
                if ($current.Depth -lt 2) { $queue.Enqueue(@{ Folder = $entry.FullName; Depth = $current.Depth + 1 }) }
                continue
            }
            if ($entry.Extension -ine '.zip') { continue }
            if ($examined++ -ge 500) { break }
            try {
                Read-Zip $entry.FullName { param($candidate, $stream) $candidate }
            } catch {
                Write-Verbose "Skipped $($entry.FullName): $($_.Exception.Message)"
            }
        }
    }
    if ($queue.Count -or $examined -ge 500) { Write-Warning 'Search limit reached (250 folders / 500 ZIPs); choose a narrower folder.' }
}

function Expand-Application($Info, [string]$Staged) {
    foreach ($name in $Info.Files.Keys) {
        $entry = $Info.Files[$name]
        $relative = $name.Replace('/', '\')
        $destination = Join-Path $Staged $relative
        [IO.Directory]::CreateDirectory([IO.Path]::GetDirectoryName($destination)) | Out-Null
        $output = [IO.File]::Open($destination, 'CreateNew', 'Write', 'None')
        try { Copy-ZipEntry $entry $output } finally { $output.Dispose() }
    }
}

function Copy-DatabaseTree([string]$From, [string]$To) {
    if (!(Test-Path -LiteralPath $From -PathType Container)) { return 0 }
    Assert-OrdinaryPath $From
    [IO.Directory]::CreateDirectory($To) | Out-Null
    $copied = 0
    foreach ($entry in (Get-ChildItem -LiteralPath $From -Force)) {
        if ($entry.Attributes.HasFlag([IO.FileAttributes]::ReparsePoint)) { throw "Unexpected link in portable data: $($entry.FullName)" }
        $destination = Join-Path $To $entry.Name
        if ($entry.PSIsContainer) {
            $copied += Copy-DatabaseTree $entry.FullName $destination
        } else {
            [IO.File]::Copy($entry.FullName, $destination, $false)
            if ((Get-FileHash -LiteralPath $entry.FullName).Hash -ne (Get-FileHash -LiteralPath $destination).Hash) {
                throw "Portable data changed or could not be copied: $($entry.Name)"
            }
            $copied++
        }
    }
    return $copied
}

function Assert-AppStopped {
    if (Get-Process -Name yibubang -ErrorAction SilentlyContinue) {
        throw 'Close all running yibubang windows before migrating. No application will be force-closed.'
    }
}

function Assert-InstallDirectory([string]$Path) {
    Assert-OrdinaryPath $Path
    $parent = [IO.Path]::GetDirectoryName($Path)
    if (!$parent -or $Path -eq [IO.Path]::GetPathRoot($Path) -or $Path -in @($env:USERPROFILE, $env:WINDIR, $env:APPDATA, $env:LOCALAPPDATA,
            $env:ProgramFiles, [Environment]::GetFolderPath('Desktop'), [Environment]::GetFolderPath('MyDocuments'), (Get-DownloadsDirectory))) {
        throw 'Use the dedicated directory of an already-extracted yibubang build.'
    }
    $workingDirectory = Get-NormalPath (Get-Location).Path
    if ($workingDirectory -ieq $Path -or $workingDirectory.StartsWith($Path + '\', [StringComparison]::OrdinalIgnoreCase)) {
        throw 'Run the migrator from outside the installation directory.'
    }
    if (Test-Path -LiteralPath (Join-Path $Path 'pubspec.yaml')) { throw 'The target is a source checkout, not an extracted install.' }
    foreach ($pathInBundle in $required) {
        $asset = Join-Path $Path $pathInBundle.Replace('/', '\')
        if (!(Test-Path -LiteralPath $asset -PathType Leaf)) { throw "The target is not an extracted yibubang install: missing $pathInBundle." }
        Assert-OrdinaryPath $asset
    }
}

function Assert-NotOlder($Previous, $Selected) {
    if ($Previous -and $Selected -and
        ($Selected.Number -lt $Previous.Number -or
        ($Selected.Number -eq $Previous.Number -and
            (($Previous.Stable -and !$Selected.Stable) -or
            ($null -ne $Previous.Build -and $null -ne $Selected.Build -and $Selected.Build -lt $Previous.Build))))) {
        throw 'The selected Windows build is older. Do not open a newer database with an older app.'
    }
}

function Invoke-Migration($Info, [IO.Stream]$Stream, [string]$Target, [string]$Expected) {
    Assert-AppStopped
    $previous = Get-VersionParts ([Diagnostics.FileVersionInfo]::GetVersionInfo((Join-Path $Target 'yibubang.exe')).ProductVersion)
    $listedVersion = if ($Info.VersionNumber) {
        [pscustomobject]@{ Number = $Info.VersionNumber; Stable = $Info.Stable; Build = $Info.Build }
    }
    Assert-NotOlder $previous $listedVersion
    $Stream.Position = 0
    $hash = [Security.Cryptography.SHA256]::Create()
    try { $actual = [BitConverter]::ToString($hash.ComputeHash($Stream)).Replace('-', '') } finally { $hash.Dispose() }
    if ($actual -ine ($Expected -replace '^sha256:', '')) { throw 'ZIP SHA-256 does not match the expected trusted checksum.' }

    # Match the installed app updater's mutex convention for the same install.
    $hash = [Security.Cryptography.SHA256]::Create()
    try { $lock = [BitConverter]::ToString($hash.ComputeHash([Text.Encoding]::UTF8.GetBytes($Target.ToLowerInvariant()))).Replace('-', '').ToLowerInvariant() }
    finally { $hash.Dispose() }
    $mutex = [Threading.Mutex]::new($false, 'Local\YibubangUpdater-' + $lock)
    $locked = $false
    $backedUp = $false
    $installed = $false
    $stage = $null
    try {
        try { $locked = $mutex.WaitOne(0) } catch [Threading.AbandonedMutexException] { $locked = $true }
        if (!$locked) { throw 'Another yibubang update is already running.' }
        $parent = [IO.Path]::GetDirectoryName($Target)
        $id = (Get-Date -Format 'yyyyMMdd-HHmmss') + '-' + [guid]::NewGuid().ToString('N').Substring(0, 8)
        $stage = Join-Path $parent ('.yibubang-stage-' + $id)
        $backup = Join-Path $parent ((Split-Path -Leaf $Target) + '.backup-' + $id)
        if ((Test-Path -LiteralPath $stage) -or (Test-Path -LiteralPath $backup)) { throw 'Staging or backup already exists.' }
        [IO.Directory]::CreateDirectory($stage) | Out-Null
        Expand-Application $Info $stage
        $binaryVersion = Get-VersionParts ([Diagnostics.FileVersionInfo]::GetVersionInfo((Join-Path $stage 'yibubang.exe')).ProductVersion)
        if ($Info.Commit -and $binaryVersion -and ($binaryVersion.Version -ne $Info.Version -or $binaryVersion.Build -ne $Info.Build)) {
            throw 'ZIP manifest and executable version disagree.'
        }
        if ($previous -and !$listedVersion -and !$binaryVersion) { throw 'Cannot verify that the selected package is not a downgrade.' }
        Assert-NotOlder $previous $binaryVersion
        Assert-AppStopped
        $copied = Copy-DatabaseTree (Join-Path $Target $portableDb) (Join-Path $stage $portableDb)
        Assert-AppStopped
        Assert-InstallDirectory $Target
        [IO.Directory]::Move($Target, $backup)
        $backedUp = $true
        try {
            [IO.Directory]::Move($stage, $Target)
            $installed = $true
        } catch {
            try {
                [IO.Directory]::Move($backup, $Target)
                $backedUp = $false
            } catch {
                throw "Replacement and automatic rollback failed. Original data is in: $backup"
            }
            throw
        }
        [pscustomobject]@{
            Install = $Target
            Version = if ($binaryVersion) { $binaryVersion.Version } else { $Info.Version }
            Build = if ($binaryVersion) { $binaryVersion.Build } else { $Info.Build }
            Commit = $Info.Commit
            Sha256 = $actual.ToLowerInvariant()
            PortableFilesVerified = $copied
            Backup = $backup
            WindowsProfile = 'Unchanged; not exported or copied'
            ApplicationStarted = $false
        }
    } finally {
        if (!$installed -and !$backedUp -and $stage -and (Test-Path -LiteralPath $stage -PathType Container)) {
            # Only remove the unique staging directory created by this invocation.
            if ([IO.Path]::GetDirectoryName($stage) -ieq [IO.Path]::GetDirectoryName($Target) -and
                (Split-Path -Leaf $stage) -match '^\.yibubang-stage-[0-9]{8}-[0-9]{6}-[a-f0-9]{8}$') {
                Assert-OrdinaryPath $stage
                Remove-Item -LiteralPath $stage -Recurse -Force
            }
        }
        if ($locked) { $mutex.ReleaseMutex() }
        $mutex.Dispose()
    }
}

if (!$Zip) {
    if ($Apply -or $InstallDirectory -or $ExpectedSha256) { throw 'Select an exact ZIP first using -Zip.' }
    if (!$SearchDirectory) { $SearchDirectory = Get-DownloadsDirectory }
    $found = @(Find-Builds (Get-NormalPath $SearchDirectory) |
        Sort-Object VersionNumber, Stable, Build, UpdatedUtc -Descending |
        Select-Object Version, Build, Commit, UpdatedUtc, Path)
    if ($Json) { ConvertTo-Json -InputObject $found -Depth 3 }
    else { $found | Format-Table -AutoSize -Wrap }
    return
}

if ($SearchDirectory) { throw 'Use either -SearchDirectory for discovery or -Zip to select a build.' }
if ($Apply -and (!$InstallDirectory -or !$ExpectedSha256)) {
    throw '-Apply needs -InstallDirectory and a trusted -ExpectedSha256.'
}
$zipPath = Get-NormalPath $Zip
$targetPath = if ($InstallDirectory) { Get-NormalPath $InstallDirectory } else { $null }
if ($targetPath) { Assert-InstallDirectory $targetPath }
if ($Apply -and $zipPath.StartsWith($targetPath + '\', [StringComparison]::OrdinalIgnoreCase)) {
    throw 'Move the selected ZIP outside the installation directory first.'
}
if ($Apply -and $PSCmdlet.ShouldProcess($targetPath, 'Replace application files and keep a full rollback copy')) {
    $result = Read-Zip $zipPath { param($candidate, $stream) Invoke-Migration $candidate $stream $targetPath $ExpectedSha256 }
} else {
    $result = Read-Zip $zipPath {
        param($candidate, $stream)
        $candidate | Select-Object Version, Build, Commit, Path, @{ Name = 'WouldReplace'; Expression = { $targetPath } },
            @{ Name = 'PortableDatabaseRoot'; Expression = { if ($targetPath) { Join-Path $targetPath $portableDb } } }
    }
}
if ($Json) { $result | ConvertTo-Json -Depth 3 } else { $result }
