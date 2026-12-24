# Installs or updates Keep for the current Windows user. It runs on the Windows PowerShell 5.1
# that ships with Windows as well as PowerShell 7. Keep itself installs without administrator
# rights. Windows asks for permission once if Microsoft's Visual C++ runtime has to be added.
#
# Latest release, from any PowerShell window:
#   irm https://github.com/sanderstekpublic-lgtm/STEK-Keep/raw/main/Install-Windows.ps1 | iex
#
# From downloaded files, with the ZIP, its .p7s signature and release-receipt.json in one folder:
#   powershell -ExecutionPolicy Bypass -File .\Install-Windows.ps1 -Zip .\Keep-K-1.1.2-Windows-x64.zip
#
# A named release:
#   powershell -ExecutionPolicy Bypass -File .\Install-Windows.ps1 -Version 1.1.2
param([string]$Zip, [string]$Version)
# The inner block keeps these settings out of the caller's session when the text is piped to iex.
try { & {
    param([string]$Zip, [string]$Version)
    $ErrorActionPreference = 'Stop'
    Add-Type -AssemblyName System.Security, System.IO.Compression, System.IO.Compression.FileSystem
    $publisher = '8D76A544AD5D0B05E1F083FE02418F70DB0878B5'
    $releases = 'https://github.com/sanderstekpublic-lgtm/STEK-Keep/releases'
    if ($Zip -and $Version) { throw 'Give -Zip or -Version, not both.' }
    if ($Version -and $Version -notmatch '^\d+\.\d+\.\d+$') { throw 'Give the version as three numbers, such as 1.1.2.' }
    # 1 is Smart App Control enforcing. Keep's executables carry no signature it accepts,
    # so Windows would refuse to start them. Say so before downloading anything.
    $policy = Get-ItemProperty -LiteralPath 'HKLM:\SYSTEM\CurrentControlSet\Control\CI\Policy' -ErrorAction SilentlyContinue
    if ($policy -and $policy.VerifiedAndReputablePolicyState -eq 1) {
        throw "Smart App Control is on for this PC. It only starts apps signed through a certificate authority Microsoft trusts, and Keep's Windows build has no such signature, so Windows would block Keep. Nothing was installed. Keep runs here only with Smart App Control turned off, under Windows Security > App & browser control > Smart App Control settings."
    }

    function Read-Receipt([string]$Text) {
        $r = $Text | ConvertFrom-Json
        if ($r.sourceRevision -cnotmatch '^[a-f0-9]{40}$' -or $r.version -notmatch '^\d+\.\d+\.\d+$') { throw 'Invalid release identity.' }
        $r
    }
    # K1.1 is version 1.1.0 of stage K. Earlier stages show all three numbers.
    function Get-Name($r) { if ($r.stage -ceq 'K') { 'Keep K' + ($r.version -replace '^(\d+\.\d+)\.0$', '$1') } else { "Keep $($r.stage) $($r.version)" } }
    if ($Zip) {
        $archive = Get-Item -LiteralPath $Zip
        $receipt = Read-Receipt ([IO.File]::ReadAllText((Join-Path $archive.DirectoryName 'release-receipt.json')))
        $bytes = [IO.File]::ReadAllBytes($archive.FullName)
        $signature = [IO.File]::ReadAllBytes("$($archive.FullName).p7s")
    } else {
        # Windows PowerShell 5.1 can still default to TLS 1.0 and 1.1, which GitHub refuses.
        [Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12
        $web = New-Object Net.WebClient
        try {
            $from = if ($Version) { "$releases/download/v$Version" } else { "$releases/latest/download" }
            try { $text = $web.DownloadString("$from/release-receipt.json") } catch { throw "Could not read $from/release-receipt.json. $($_.Exception.InnerException.Message)" }
            $receipt = Read-Receipt $text
            if ($Version -and $receipt.version -ne $Version) { throw "Release v$Version describes version $($receipt.version)." }
            # Fetch the ZIP and its signature by tag. A release published between
            # the requests cannot mix two versions.
            $from = "$releases/download/v$($receipt.version)"
            # The stage is whatever word the release carries: Alpha, RC, K or a later one.
            $file = @($receipt.files | Where-Object { $_.file -cmatch '^Keep-[A-Za-z]+-\d+\.\d+\.\d+-Windows-x64\.zip$' })
            if ($file.Count -ne 1) { throw 'The release receipt names no single Windows ZIP.' }
            Write-Host "Downloading $(Get-Name $receipt), $([math]::Round($file[0].bytes / 1MB)) MB"
            $bytes = $web.DownloadData("$from/$($file[0].file)")
            $signature = $web.DownloadData("$from/$($file[0].file).p7s")
        } finally { $web.Dispose() }
    }

    # Verify and extract the same byte array. Reopening the ZIP by path after
    # checking its signature would let its contents change between those operations.
    $cms = New-Object Security.Cryptography.Pkcs.SignedCms (New-Object Security.Cryptography.Pkcs.ContentInfo (, $bytes)), $true
    $cms.Decode($signature)
    try { $cms.CheckSignature($true) } catch { throw "The ZIP does not match its publisher signature. Nothing was installed. ($($_.Exception.InnerException.Message))" }
    if ($cms.SignerInfos.Count -ne 1 -or $cms.SignerInfos[0].Certificate.Thumbprint -ne $publisher) { throw 'Unexpected Windows publisher.' }

    $packages = [IO.Path]::GetFullPath("$env:LOCALAPPDATA/Programs/SandersTek/Keep/packages")
    $root = Split-Path -Parent $packages
    $dir = Join-Path $packages "$($receipt.version)-$($receipt.sourceRevision.Substring(0,7))"
    # Stage on the installation volume. A failed extraction leaves the working shortcut intact.
    $stage = Join-Path $packages ('.install-' + [guid]::NewGuid())
    $temp = Join-Path $root ('.register-' + [guid]::NewGuid())
    New-Item -ItemType Directory -Path $packages -Force | Out-Null
    # One install at a time for this user. Windows closes this file, and with that deletes it,
    # even when the window is closed part-way.
    try { $lock = New-Object IO.FileStream (Join-Path $root '.installing'), ([IO.FileMode]::OpenOrCreate), ([IO.FileAccess]::ReadWrite), ([IO.FileShare]::None), 1, ([IO.FileOptions]::DeleteOnClose) }
    catch [IO.IOException] { throw 'Another Keep install is running for this user. Wait for it to finish, then run this again.' }
    try {
        # An install that was stopped part-way, or could not delete a folder it had set aside,
        # left that folder here. Nothing opens from these, and no other install is running.
        Get-ChildItem -LiteralPath $packages -Directory -Force |
            Where-Object { $_.Name -match '^\.(install|replaced|removed)-[0-9a-f-]{36}$' } |
            ForEach-Object { Remove-Item -LiteralPath $_.FullName -Recurse -Force -ErrorAction SilentlyContinue }
        New-Item -ItemType Directory -Path $stage -Force | Out-Null
        $stream = New-Object IO.MemoryStream (, $bytes)
        $unzip = New-Object IO.Compression.ZipArchive $stream, ([IO.Compression.ZipArchiveMode]::Read)
        try {
            foreach ($entry in $unzip.Entries) {
                $target = [IO.Path]::GetFullPath((Join-Path $stage $entry.FullName))
                if (!$target.StartsWith($stage + [IO.Path]::DirectorySeparatorChar, [StringComparison]::OrdinalIgnoreCase)) { throw 'The ZIP names a file outside the package.' }
                if ($entry.FullName -match '[\\/]$') { continue }
                New-Item -ItemType Directory -Path (Split-Path -Parent $target) -Force | Out-Null
                [IO.Compression.ZipFileExtensions]::ExtractToFile($entry, $target, $false)
            }
        } finally { $unzip.Dispose(); $stream.Dispose() }
        $built = (Get-Item -LiteralPath (Join-Path $stage 'Keep.exe')).VersionInfo.FileVersion
        if ($built -ne "$($receipt.version)+$($receipt.build)") { throw 'Signed application and receipt version differ.' }
        if (Test-Path -LiteralPath $dir) {
            # This version is already here. It has to be the signed release file for file.
            $staged = @(Get-ChildItem -LiteralPath $stage -File -Recurse)
            $same = $staged.Count -eq @(Get-ChildItem -LiteralPath $dir -File -Recurse).Count
            foreach ($item in $staged) {
                if (!$same) { break }
                $installed = Join-Path $dir $item.FullName.Substring($stage.Length + 1)
                $same = (Test-Path -LiteralPath $installed) -and (Get-FileHash -LiteralPath $item.FullName).Hash -eq (Get-FileHash -LiteralPath $installed).Hash
            }
            if (!$same) {
                # A file was changed, removed or added after the install: a damaged disk, an
                # antivirus quarantine, an edit. Put the verified copy in its place. Windows
                # refuses to move a folder that has a running program in it, so nothing
                # changes under an open Keep.
                $aside = Join-Path $packages ('.replaced-' + [guid]::NewGuid())
                try { [IO.Directory]::Move($dir, $aside) } catch { throw "The installed copy of $(Get-Name $receipt) differs from the signed release and has to be replaced. That cannot happen while Keep is open. Close Keep and run this again." }
                try { [IO.Directory]::Move($stage, $dir) } catch { [IO.Directory]::Move($aside, $dir); throw }
                # A file that is still in use stays. The next install removes the folder.
                Remove-Item -LiteralPath $aside -Recurse -Force -ErrorAction SilentlyContinue
                Write-Host "The installed copy of $(Get-Name $receipt) differed from the signed release. It was replaced."
            }
        } else {
            [IO.Directory]::Move($stage, $dir)
        }

        # Keep needs Microsoft's Visual C++ runtime, which Windows does not include. A release
        # that carries the three files beside Keep.exe needs nothing more. Otherwise they must
        # be in the system folder, where Microsoft's own installer puts them.
        $system = Join-Path $env:WINDIR 'Sysnative'
        if (!(Test-Path -LiteralPath $system)) { $system = Join-Path $env:WINDIR 'System32' }
        $absent = @('msvcp140.dll', 'vcruntime140.dll', 'vcruntime140_1.dll' | Where-Object {
            !(Test-Path -LiteralPath (Join-Path $dir $_)) -and !(Test-Path -LiteralPath (Join-Path $system $_)) })
        if ($absent) {
            Write-Host "This PC lacks Microsoft's Visual C++ runtime, which Keep needs. Windows will ask permission to install it."
            $setup = Join-Path ([IO.Path]::GetTempPath()) ("vc_redist.x64-" + [guid]::NewGuid() + '.exe')
            try {
                [Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12
                $web = New-Object Net.WebClient
                try { $web.DownloadFile('https://aka.ms/vc14/vc_redist.x64.exe', $setup) } finally { $web.Dispose() }
                $signed = Get-AuthenticodeSignature -LiteralPath $setup
                if ($signed.Status -ne 'Valid' -or $signed.SignerCertificate.Subject -notmatch '^CN=Microsoft Corporation, ') { throw "The Visual C++ runtime download is not signed by Microsoft." }
                $run = Start-Process -FilePath $setup -ArgumentList '/install', '/quiet', '/norestart' -Wait -PassThru
                # 3010 asks for a restart later. 1638 means a newer runtime is already present.
                if (0, 3010, 1638 -notcontains $run.ExitCode) { throw "Microsoft's Visual C++ runtime was not installed (setup exit $($run.ExitCode)). Keep cannot start without it. Run this installer again to retry." }
            } finally {
                if (Test-Path -LiteralPath $setup) { Remove-Item -LiteralPath $setup -Force }
            }
        }

        # Start, Startup and taskbar shortcuts open a launcher beside the packages. The
        # launcher follows active.lnk, so an upgrade only has to repoint that one file.
        $exe = Join-Path $dir 'Keep.exe'
        $shell = New-Object -ComObject WScript.Shell
        $launcher = Join-Path $root 'Keep.exe'
        $bundled = Join-Path $dir 'KeepLauncher.exe'
        $start = Join-Path ([Environment]::GetFolderPath('Programs')) 'Keep.lnk'
        $startup = Join-Path ([Environment]::GetFolderPath('Startup')) 'Keep.lnk'
        $taskbar = Join-Path ([Environment]::GetFolderPath('ApplicationData')) 'Microsoft/Internet Explorer/Quick Launch/User Pinned/TaskBar'
        function Write-ApplicationLink([string]$Path) {
            $link = $shell.CreateShortcut($Path)
            $link.TargetPath = $exe
            $link.WorkingDirectory = $dir
            $link.IconLocation = "$exe,0"
            $link.Save()
        }
        function Register-Link([string]$Path, [string]$Target) {
            # The pipe makes PowerShell wait for a program without a console.
            & $launcher --register-link $Path $Target | Out-Null
            # The launcher exits with the Windows error code of what failed.
            if ($LASTEXITCODE -ne 0) { throw "Could not write the Keep shortcut '$Path'. $([ComponentModel.Win32Exception]::new($LASTEXITCODE).Message)" }
        }
        function Move-Over([string]$From, [string]$To) {
            if (Test-Path -LiteralPath $To) { [IO.File]::Replace($From, $To, [NullString]::Value) } else { [IO.File]::Move($From, $To) }
        }
        function Test-PackagedTarget([string]$Target) {
            if (!$Target -or [IO.Path]::GetFileName($Target) -ine 'Keep.exe') { return $false }
            $parent = [IO.Path]::GetDirectoryName($Target)
            return $parent -and [IO.Path]::GetDirectoryName($parent) -ieq $packages
        }
        # The package Keep opened from before this install is the one to go back to.
        $before = $null
        foreach ($path in (Join-Path $root 'active.lnk'), $start) {
            if (!(Test-Path -LiteralPath $path)) { continue }
            $target = $shell.CreateShortcut($path).TargetPath
            if (Test-PackagedTarget $target) { $before = [IO.Path]::GetDirectoryName($target); break }
        }
        if (!(Test-Path -LiteralPath $bundled) -and !(Test-Path -LiteralPath $launcher)) {
            # Releases from before the launcher get a direct Start shortcut.
            Write-ApplicationLink $start
        } else {
            if ((Test-Path -LiteralPath $bundled) -and
                (!(Test-Path -LiteralPath $launcher) -or (Get-FileHash -LiteralPath $bundled).Hash -ne (Get-FileHash -LiteralPath $launcher).Hash)) {
                [IO.File]::Copy($bundled, "$temp.exe")
                Move-Over "$temp.exe" $launcher
            }
            # WScript.Shell cannot store a path with letters outside the system code page, such as
            # a Cyrillic user name on an English PC. The launcher can.
            Register-Link "$temp.lnk" $exe
            Move-Over "$temp.lnk" (Join-Path $root 'active.lnk')

            $links = @($start)
            $candidates = @(Get-Item -LiteralPath $startup -ErrorAction SilentlyContinue)
            if (Test-Path -LiteralPath $taskbar) { $candidates += @(Get-ChildItem -LiteralPath $taskbar -Filter '*.lnk' -File) }
            foreach ($item in $candidates) {
                try { $target = $shell.CreateShortcut($item.FullName).TargetPath } catch { continue }
                if (Test-PackagedTarget $target) { $links += $item.FullName }
            }
            foreach ($path in $links) {
                if ((Test-Path -LiteralPath $path) -and $shell.CreateShortcut($path).TargetPath -ieq $launcher) { continue }
                Register-Link $path $launcher
            }
        }

        # Two versions stay on disk: this one and one to go back to. That is the package Keep
        # opened from before this install or, when it was already this one, the package
        # installed last before it. Windows refuses to move a folder that has a running
        # program in it, so a version that is still open stays until the next install.
        $others = @(Get-ChildItem -LiteralPath $packages -Directory |
            Where-Object { $_.Name -match '^\d+\.\d+\.\d+-[0-9a-f]{7}$' -and $_.FullName -ine $dir } | Sort-Object CreationTimeUtc -Descending)
        $back = if ($before -and $before -ine $dir -and (Test-Path -LiteralPath $before)) { $before } elseif ($others) { $others[0].FullName }
        foreach ($old in $others) {
            if ($old.FullName -ieq $back) { continue }
            $gone = Join-Path $packages ('.removed-' + [guid]::NewGuid())
            try { [IO.Directory]::Move($old.FullName, $gone) } catch { continue }
            Remove-Item -LiteralPath $gone -Recurse -Force -ErrorAction SilentlyContinue
        }
        # An open Keep still runs from the package it was started in.
        $older = Get-Process -Name Keep -ErrorAction SilentlyContinue | Where-Object {
            $_.Path -and $_.Path -ine $exe -and $_.Path.StartsWith("$packages\", [StringComparison]::OrdinalIgnoreCase) }
        $next = if ($older) { 'Close Keep, then open it again from Start.' } else { 'Open Keep from Start.' }
        Write-Host "$(Get-Name $receipt) build $($receipt.build) is installed. $next"
    } finally {
        try {
            if (Test-Path -LiteralPath $stage) { Remove-Item -LiteralPath $stage -Recurse -Force -ErrorAction SilentlyContinue }
            foreach ($leftover in "$temp.exe", "$temp.lnk") {
                if (Test-Path -LiteralPath $leftover) { Remove-Item -LiteralPath $leftover }
            }
        } finally { $lock.Dispose() }
    }
} $Zip $Version } catch {
    # Left alone, PowerShell prints a thrown message three times inside an error record.
    # Say it once. The console breaks a long line in the middle of a word, so break it
    # between words here. The block keeps its variables out of a session that used iex.
    & {
        param([string]$Said)
        $width = try { [math]::Max(40, $Host.UI.RawUI.WindowSize.Width - 1) } catch { 80 }
        $line = ''
        foreach ($word in ($Said -split ' ')) {
            if ($line -and $line.Length + 1 + $word.Length -gt $width) {
                Write-Host $line -ForegroundColor Red -BackgroundColor Black
                $line = $word
            } elseif ($line) { $line = "$line $word" } else { $line = $word }
        }
        Write-Host $line -ForegroundColor Red -BackgroundColor Black
    } $_.Exception.Message
    # A script run as a file still ends with a failing exit code. Piped to iex, exit would
    # close the window the line was pasted into, so there the message is all that happens.
    if ($PSCommandPath) { exit 1 }
}
