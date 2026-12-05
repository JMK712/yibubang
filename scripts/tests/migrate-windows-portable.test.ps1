#requires -Version 5.1
# Synthetic fixtures only; run in a PowerShell process from the repository.
$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest
Add-Type -AssemblyName System.IO.Compression
$migrator = Join-Path $PSScriptRoot '..\migrate-windows-portable.ps1'
$root = Join-Path ([IO.Path]::GetTempPath()) ('yibubang-migrator-fixture-' + [guid]::NewGuid().ToString('N'))
$encoding = [Text.UTF8Encoding]::new($false)
$manifest = '{"version":"2.2.6","build":216,"sha":"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa","platform":"windows"}'
$portable = '.dart_tool\sqflite_common_ffi\databases'
$source = Join-Path $root 'installed'
$archives = Join-Path $root 'custom'
$known = Join-Path $archives 'builds\dev\yibubang-windows-v2.2.6+216-aaaaaaaaaaaa-r1.zip'
$legacy = Join-Path $archives 'yibubang-dev-build-v2.2.5-46241937035.1-windows-x64.zip'
$unlabeled = Join-Path $archives 'old\yibubang-windows-c651674.zip'

function Assert($Condition, [string]$Message) {
    if (!$Condition) { throw "Assertion failed: $Message" }
}

function Assert-Throws([scriptblock]$Action, [string]$ExpectedMessage) {
    $message = $null
    try { & $Action | Out-Null } catch { $message = $_.Exception.Message }
    Assert ($message -like $ExpectedMessage) "expected '$ExpectedMessage' but got '$message'"
}

function Write-Text([string]$Path, [string]$Value) {
    [IO.Directory]::CreateDirectory([IO.Path]::GetDirectoryName($Path)) | Out-Null
    [IO.File]::WriteAllText($Path, $Value, $encoding)
}

function New-Zip([string]$Path, [string]$Prefix, [string]$Manifest, [hashtable]$Extras = @{}) {
    [IO.Directory]::CreateDirectory([IO.Path]::GetDirectoryName($Path)) | Out-Null
    $file = [IO.File]::Open($Path, 'CreateNew', 'ReadWrite', 'None')
    try {
        $archive = [IO.Compression.ZipArchive]::new($file, 'Create', $true)
        try {
            $entries = @{
                'yibubang.exe' = 'new fixture not executable'
                'flutter_windows.dll' = 'new fixture lib'
                'data/icudtl.dat' = 'new fixture data'
                'data/app.so' = 'new fixture app'
                'data/flutter_assets/assets/test.txt' = 'new fixture asset'
            }
            if ($Manifest) { $entries['yibubang-build.json'] = $Manifest }
            foreach ($extra in $Extras.Keys) { $entries[$extra] = $Extras[$extra] }
            foreach ($key in $entries.Keys) {
                $writer = [IO.StreamWriter]::new($archive.CreateEntry($Prefix + $key).Open(), $encoding)
                try { $writer.Write($entries[$key]) } finally { $writer.Dispose() }
            }
        } finally { $archive.Dispose() }
    } finally { $file.Dispose() }
}

try {
    New-Zip $known '' $manifest
    New-Zip $legacy 'legacy-root/' ''
    New-Zip $unlabeled '' ''
    $unsafe = Join-Path $archives 'unsafe.zip'
    New-Zip $unsafe '' '' @{'data/../outside.txt' = 'bad'}
    $poisoned = Join-Path $archives 'poisoned.zip'
    New-Zip $poisoned '' '' @{'.dart_tool/sqflite_common_ffi/databases/user_data.sqlite' = 'do not replace'}
    $notWindows = Join-Path $archives 'android.zip'
    New-Zip $notWindows '' '{"version":"2.2.8","build":218,"sha":"bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb","platform":"android"}'
    $collision = Join-Path $archives 'collision.zip'
    New-Zip $collision '' '' @{'data/asset' = 'file'; 'data/asset/thing.txt' = 'nested'}

    $found = (& $migrator -SearchDirectory $archives -Json) | ConvertFrom-Json
    Assert ($found.Count -eq 3) 'only valid packages should appear'
    Assert ($found[0].Version -eq '2.2.6' -and $found[0].Build -eq 216 -and $found[0].Path -eq $known) 'rank versioned package first and read build manifest'
    Assert ($found[1].Version -eq '2.2.5' -and $found[1].Path -eq $legacy) 'read legacy wrapper and versioned filename'
    Assert ($null -eq $found[2].Version -and $found[2].Path -eq $unlabeled) 'keep unversioned ZIP selectable without inventing its version'

    foreach ($name in @('yibubang.exe', 'flutter_windows.dll', 'data\icudtl.dat', 'data\app.so')) {
        Write-Text (Join-Path $source $name) 'old fixture'
    }
    $runtime = @{
        'user_data.sqlite' = 'mock activity, notes, spaced review, cloud outbox'
        'user_data.sqlite-wal' = 'mock uncheckpointed writes'
        'user_data.sqlite-shm' = 'mock sqlite shared memory'
        'QuestionBank\original.sqlite' = 'mock bank content'
        'migration_backup\user_data.sqlite.backup' = 'mock prior migration snapshot'
    }
    foreach ($name in $runtime.Keys) { Write-Text (Join-Path $source "$portable\$name") $runtime[$name] }
    Write-Text (Join-Path $source '.dart_tool\package_config.json') '{"fixture":"developer cache"}'

    $oldAppData = $env:APPDATA
    $env:APPDATA = Join-Path $root 'WindowsProfile'
    $sharedPref = Join-Path $env:APPDATA 'com.melonhu\yibubang\shared_preferences.json'
    Write-Text $sharedPref '{"cloud_sync_device_id":"fixture-device","cloud_sync_device_token":"fake-token","cloud_sync_last_sync_time":987}'
    $beforePrefs = (Get-FileHash -LiteralPath $sharedPref).Hash

    $preview = (& $migrator -Zip $known -InstallDirectory $source -Json) | ConvertFrom-Json
    Assert ($preview.PortableDatabaseRoot -eq (Join-Path $source $portable)) 'preview points at runtime SQLite, not developer cache'
    Assert ((Get-Content -LiteralPath (Join-Path $source 'yibubang.exe') -Raw) -eq 'old fixture') 'preview is read-only'
    Assert-Throws { & $migrator -Zip $known -InstallDirectory $source -Apply } '*trusted -ExpectedSha256*'
    Assert-Throws { & $migrator -Zip $unsafe } '*Unsafe or user-data ZIP path*'
    Assert-Throws { & $migrator -Zip $poisoned } '*Unsafe or user-data ZIP path*'
    Assert-Throws { & $migrator -Zip $collision } '*File and directory collision*'

    # Isolate the process check from any actual copy of yibubang open on this PC.
    function Get-Process { param($Name, $ErrorAction) if ($fixtureAppRunning) { return 'fixture' } }
    $fixtureAppRunning = $true
    $sha = (Get-FileHash -LiteralPath $known).Hash
    Assert-Throws { & $migrator -Zip $known -InstallDirectory $source -ExpectedSha256 $sha -Apply } '*Close all running yibubang*'
    $fixtureAppRunning = $false
    Assert-Throws { & $migrator -Zip $known -InstallDirectory $source -ExpectedSha256 ('0' * 64) -Apply } '*does not match*'
    Assert ((Get-Content -LiteralPath (Join-Path $source 'yibubang.exe') -Raw) -eq 'old fixture') 'invalid hash cannot replace source'

    $result = (& $migrator -Zip $known -InstallDirectory $source -ExpectedSha256 "sha256:$sha" -Apply -Confirm:$false -Json) | ConvertFrom-Json
    Assert ($result.PortableFilesVerified -eq $runtime.Count -and !$result.ApplicationStarted) 'migrate runtime SQLite only, and do not start'
    Assert ((Get-Content -LiteralPath (Join-Path $source 'yibubang.exe') -Raw) -eq 'new fixture not executable') 'application files updated in place'
    Assert ((Get-Content -LiteralPath (Join-Path $result.Backup 'yibubang.exe') -Raw) -eq 'old fixture') 'rollback holds prior install'
    foreach ($name in $runtime.Keys) {
        $old = Get-FileHash -LiteralPath (Join-Path $result.Backup "$portable\$name")
        $new = Get-FileHash -LiteralPath (Join-Path $source "$portable\$name")
        Assert ($old.Hash -eq $new.Hash) "portable component unchanged: $name"
    }
    Assert (!(Test-Path -LiteralPath (Join-Path $source '.dart_tool\package_config.json'))) 'do not migrate developer cache'
    Assert (Test-Path -LiteralPath (Join-Path $result.Backup '.dart_tool\package_config.json')) 'whole old tree remains in rollback'
    Assert ($beforePrefs -eq (Get-FileHash -LiteralPath $sharedPref).Hash) 'per-user sync settings unchanged'
    'Windows portable migration smoke tests passed (discovery, checksum, archive safety, backup, SQLite + WAL and sync preferences).'
} finally {
    if (Test-Path variable:oldAppData) { $env:APPDATA = $oldAppData }
    if (Test-Path -LiteralPath $root) {
        $item = Get-Item -LiteralPath $root
        if ($item.Parent.FullName -ieq [IO.Path]::GetFullPath([IO.Path]::GetTempPath()).TrimEnd('\') -and
            $item.Name -match '^yibubang-migrator-fixture-[a-f0-9]{32}$' -and
            !$item.Attributes.HasFlag([IO.FileAttributes]::ReparsePoint)) {
            Remove-Item -LiteralPath $item.FullName -Recurse -Force
        }
    }
}
