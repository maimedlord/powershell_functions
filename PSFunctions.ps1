# replace '...' with whatever works best for you (program name, etc.)
function a_Backup-Wsl...FolderTarGz {
    <#
      Creates a full backup of a WSL directory by invoking Linux `tar` inside the distro.
      The archive is written directly to a Windows path as a timestamped .tar.gz.
    #>

    param(
        [Parameter(
            Mandatory = $false,
            HelpMessage = "This message is appended to the end of the file name after a '.'. Use safe chars..."
        )]
        [string]$fileNameMessage = ""
    )

    # -------------------- CONFIG (edit these) --------------------
    $DistroName = "...-wsl"                             # name shown by `wsl -l -v`
    $LinuxSource = "/home/.../..."               # absolute path inside the distro
    $BackupRoot = "E:\backups\...-wsl_..."       # Windows path where archives are stored
    $ArchivePref = "WSL_..."                      # filename prefix for archives
    $RetainDays = 0                                    # delete *.tar.gz older than this (set 0 to disable)

    # Exclusions (relative to $LinuxSource): dirs and wildcard patterns
    $Excludes = @(
        "*.pyc",
        ".mypy_cache",
        ".pytest_cache",
        "__pycache__",
        "venv",
        "node_modules",
        ".next"
    )
    # -------------------------------------------------------------

    function Convert-WinPathToWsl([string]$winPath) {
        if ([string]::IsNullOrWhiteSpace($winPath)) { throw "BackupRoot is empty." }
        if ($winPath -match "^[A-Za-z]:\\") {
            $drive = $winPath.Substring(0, 1).ToLower()
            $rest = $winPath.Substring(2) -replace "\\", "/"
            return "/mnt/$drive/$rest"
        }
        else {
            throw "BackupRoot must be a local drive path like E:\Something (got: $winPath)"
        }
    }

    if (-not (Test-Path $BackupRoot)) {
        New-Item -ItemType Directory -Path $BackupRoot | Out-Null
    }

    $ts = Get-Date -Format "yyyyMMdd_HHmmss"
    [string]$fileName = "$ArchivePref-$ts"
    #20250923
    # append input parameter to filename if exists
    if ($fileNameMessage -ne "") {
        $fileName += "." + $fileNameMessage.Replace(' ', '_')
    }
    $fileName += ".tar.gz"

    $winArchive = Join-Path $BackupRoot $fileName
    $wslBackupRoot = Convert-WinPathToWsl $BackupRoot
    $wslArchive = "$wslBackupRoot/$fileName"

    # Build tar --exclude flags (these are bash args, not PS—no backticks needed)
    $excludeArgs = ""
    if ($Excludes -and $Excludes.Count -gt 0) {
        $quoted = $Excludes | ForEach-Object { "--exclude='$($_)'" }
        $excludeArgs = $quoted -join " "
    }

        # ---- PRECHECK: skip archive if no files changed since last backup ----
    $lastBackup = Get-ChildItem -Path $BackupRoot -Filter "$ArchivePref-*.tar.gz" -File |
                  Sort-Object LastWriteTime -Descending | Select-Object -First 1
    if ($lastBackup) {
        # Baseline = last archive write time in UTC, minus a small skew to handle rounding/drift
        $SkewSeconds = 120
        $baselineUtc = $lastBackup.LastWriteTimeUtc.AddSeconds(-$SkewSeconds)
        $sinceIso    = $baselineUtc.ToString("yyyy-MM-dd HH:mm:ss 'UTC'")

        # Split excludes: plain dirs (no wildcards) vs wildcard patterns
        $dirExcludes      = $Excludes | Where-Object { $_ -notmatch '[*?\[]' }
        $wildcardExcludes = $Excludes | Where-Object { $_ -match     '[*?\[]' }

        # Build a prune expression for directory excludes as a flat chain:
        #   -path './dir' -prune -o -path '*/dir/*' -prune -o ...
        $pruneClauses = @()
        foreach ($d in $dirExcludes) {
            # make pattern safe for bash single quotes: '  ->  '"'"'
            $q = $d -replace "'", '''"''"''' 
            $pruneClauses += ("-path './{0}' -prune -o -path '*/{0}/*' -prune -o" -f $q)
        }
        # Join and trim trailing " -o", then add one " -o " to separate from the positive branch
        $pruneExpr = ""
        if ($pruneClauses.Count -gt 0) {
            $joined = ($pruneClauses -join " ")
            if ($joined.EndsWith(" -o")) { $joined = $joined.Substring(0, $joined.Length - 3) }
            $pruneExpr = "$joined -o "
        }

        # Build negative match filters for wildcard excludes (files/dirs), applied anywhere in the tree
        $wildParts = @()
        foreach ($p in $wildcardExcludes) {
            $q = $p -replace "'", '''"''"''' 
            $wildParts += ("-not -name '{0}' -not -path './{0}' -not -path '*/{0}/*'" -f $q)
        }
        $wildExpr = ($wildParts -join " ")

        # Ask find: any file newer than baseline after excludes?
        # Order matters: prunes first, then -type f, then wildcard negations, then -newermt.
        $precheckCmd = "set -eu; cd '$LinuxSource'; find . $pruneExpr -type f $wildExpr -newermt '$sinceIso' -print -quit"
        $changed = wsl.exe -d $DistroName -- bash -lc $precheckCmd

        if (-not $changed) {
            Write-Host "No changes detected since $($baselineUtc.ToString('u')) (with $SkewSeconds s skew). Skipping archive." -ForegroundColor Yellow
            return
        }
    }
    # ---------------------------------------------------------------------


    Write-Host "Backing up (inside $DistroName) '$LinuxSource' -> (Windows) '$winArchive'"
    try {
        $bashCmd = "set -euo pipefail; mkdir -p '$wslBackupRoot'; cd '$LinuxSource'; tar -czf '$wslArchive' $excludeArgs ."
        wsl.exe -d $DistroName -- bash -lc $bashCmd

        if (-not (Test-Path $winArchive)) {
            throw "Archive not found after tar: $winArchive"
        }

        $hash = (Get-FileHash -Path $winArchive -Algorithm SHA256).Hash
        Write-Host "OK: $winArchive" -ForegroundColor Green
        Write-Host "SHA256: $hash"

        if ($RetainDays -gt 0) {
            $cutoff = (Get-Date).AddDays(-$RetainDays)
            Get-ChildItem -Path $BackupRoot -Filter "$ArchivePref-*.tar.gz" -File |
            Where-Object { $_.LastWriteTime -lt $cutoff } |
            ForEach-Object {
                Write-Host "Removing old archive: $($_.FullName)"
                Remove-Item $_.FullName -Force
            }
        }
    }
    catch {
        Write-Error $_.Exception.Message
        Write-Host "Failed backup from '$LinuxSource' to '$winArchive'"
        exit 1
    }
}
