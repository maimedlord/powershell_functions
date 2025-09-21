# ad-hoc full backup for socraites
function a_Backup-WslSocraitesFolderTarGz {
    <#
      Creates a full backup of a WSL directory by invoking Linux `tar` inside the distro.
      The archive is written directly to a Windows path as a timestamped .tar.gz.

      Why this approach?
      - Preserves Linux metadata (modes, symlinks, mtimes)
      - Faster and more robust than Compress-Archive over \\wsl$
    #>

    # -------------------- CONFIG (edit these) --------------------
    $DistroName   = "soc-wsl"                   # name shown by `wsl -l -v`
    $LinuxSource  = "/home/adog/socraites"     # absolute path inside the distro
    $BackupRoot   = "E:\backups\soc-wsl_socraites"     # Windows path where archives are stored
    $ArchivePref  = "WSL_socraites"            # filename prefix for archives
    $RetainDays   = 0                         # delete *.tar.gz older than this (set 0 to disable)

    # Exclusions (optional). Examples:
    # "node_modules", ".venv", "*.log", ".cache", "tmp", "dist"
    $Excludes     = @("*.pyc", ".mypy_cache", ".pytest_cache") # add/remove as you like
    # -------------------------------------------------------------

    # Convert a Windows path (e.g., E:\backups\soc-wsl_socraites) to a WSL path (/mnt/d/backups/socraites)
    function Convert-WinPathToWsl([string]$winPath) {
        if ([string]::IsNullOrWhiteSpace($winPath)) { throw "BackupRoot is empty." }
        if ($winPath -match "^[A-Za-z]:\\") {
            $drive = $winPath.Substring(0,1).ToLower()
            $rest  = $winPath.Substring(2) -replace "\\","/"
            return "/mnt/$drive/$rest"
        } else {
            throw "BackupRoot must be a local drive path like E:\Something (got: $winPath)"
        }
    }

    # Ensure the Windows destination exists
    if (-not (Test-Path $BackupRoot)) {
        New-Item -ItemType Directory -Path $BackupRoot | Out-Null
    }

    # Timestamped names
    $ts        = Get-Date -Format "yyyyMMdd_HHmmss"
    $fileName  = "$ArchivePref-$ts.tar.gz"
    $winArchive = Join-Path $BackupRoot $fileName
    $wslBackupRoot = Convert-WinPathToWsl $BackupRoot
    $wslArchive    = "$wslBackupRoot/$fileName"

    # Build the tar exclusion flags: --exclude='pattern'
    $excludeArgs = ""
    if ($Excludes -and $Excludes.Count -gt 0) {
        $quoted = $Excludes | ForEach-Object { "--exclude='$($_)'" }
        $excludeArgs = $quoted -join " "
    }

    Write-Host "Backing up (inside $DistroName) '$LinuxSource' -> (Windows) '$winArchive'"
    try {
        # Compose one bash -lc string to:
        # 1) ensure the /mnt/... backup directory exists
        # 2) cd to source
        # 3) run tar with excludes
        $bashCmd = "set -euo pipefail; mkdir -p '$wslBackupRoot'; cd '$LinuxSource'; tar -czf '$wslArchive' $excludeArgs ."

        # Execute in WSL
        wsl.exe -d $DistroName -- bash -lc $bashCmd

        # Quick verification from Windows side
        if (-not (Test-Path $winArchive)) {
            throw "Archive not found after tar: $winArchive"
        }

        # Produce a SHA256 for integrity tracking
        $hash = (Get-FileHash -Path $winArchive -Algorithm SHA256).Hash
        Write-Host "OK: $winArchive" -ForegroundColor Green
        Write-Host "SHA256: $hash"

        # Optional retention (delete older archives)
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
