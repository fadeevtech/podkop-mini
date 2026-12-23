[CmdletBinding()]
param(
    [ValidatePattern('^[a-zA-Z0-9][a-zA-Z0-9.-]*$')][string]$Router='192.168.1.1',
    [ValidateRange(1,65535)][int]$Port=22,
    [string]$BackupTo=(Join-Path $env:LOCALAPPDATA 'Podkop-Backups'),
    [string]$IdentityFile,
    [string]$KnownHostsFile,
    [ValidatePattern('^/[a-zA-Z0-9_./-]+$')][string]$PackageDir
)
$ErrorActionPreference='Stop'
$installer=Join-Path $PSScriptRoot 'podkop-openwrt-install.sh'
$hash=(Get-FileHash -LiteralPath $installer -Algorithm SHA256).Hash.ToLowerInvariant()
if ($hash -cne (Get-Content -LiteralPath "$installer.sha256" -Raw).Trim()) { throw 'Installer SHA256 mismatch' }
$tar=(Get-Command tar.exe -CommandType Application).Source
$ssh=(Get-Command ssh.exe -CommandType Application).Source
$base=$ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($BackupTo)
[IO.Directory]::CreateDirectory($base) | Out-Null
$folder=Join-Path $base ("{0}-{1}-{2}" -f $Router,(Get-Date -Format yyyyMMdd-HHmmss),[guid]::NewGuid().ToString('N').Substring(0,8))
New-Item -Path $folder -ItemType Directory -ErrorAction Stop | Out-Null
$sid=[Security.Principal.WindowsIdentity]::GetCurrent().User.Value
icacls.exe $folder /inheritance:r /grant:r "*${sid}:(OI)(CI)F" | Out-Null
if ($LASTEXITCODE) {throw 'Cannot restrict access to backup folder'}
Write-Host "Private backup folder: $folder"
$opts="-T -p $Port -o ConnectTimeout=15 -o ServerAliveInterval=15 -o ServerAliveCountMax=3 -o StrictHostKeyChecking=ask"
if ($IdentityFile) { $opts+=' -o IdentitiesOnly=yes -i "'+(Get-Item -LiteralPath $IdentityFile).FullName+'"' }
if ($KnownHostsFile) { $opts+=' -o "UserKnownHostsFile='+(Get-Item -LiteralPath $KnownHostsFile).FullName+'"' }
$bytes=[IO.File]::ReadAllBytes($installer)
$remote='set -eu; umask 077; f=$(mktemp /tmp/pke.XXXXXX); trap ''rm -f $f'' EXIT; head -c '+$bytes.Length+' >$f; echo '+$hash+' $f | sha256sum -c - >&2; '
if ($PackageDir) { $remote+="export PODKOP_PACKAGE_DIR=$PackageDir; " }
$remote+='sh $f --backup-to-pc'
$start=New-Object Diagnostics.ProcessStartInfo
$start.FileName=$ssh
$start.Arguments="$opts root@$Router "+'"'+$remote+'"'
$start.UseShellExecute=$false
$start.RedirectStandardInput=$true
$start.RedirectStandardOutput=$true
$proc=[Diagnostics.Process]::Start($start)
$inputPipe=$proc.StandardInput.BaseStream
$outputPipe=$proc.StandardOutput.BaseStream
function Receive-Snapshot([string]$kind) {
    $line=''
    do {
        $b=$outputPipe.ReadByte()
        if ($b -lt 0 -or $line.Length -gt 160) {throw "Missing SSH backup header for $kind"}
        if ($b -ne 10) {$line+=[char]$b}
    } while ($b -ne 10)
    if ($line -cnotmatch "^PKE1 $kind +([0-9]+) ([a-f0-9]{64})$") {throw 'Unexpected SSH backup header'}
    $left=[long]$Matches[1]
    $expected=$Matches[2]
    if ($left -le 0 -or $left -gt 512MB) {throw 'Invalid backup size'}
    $target=Join-Path $folder "$kind.tar.gz"
    $part="$target.partial"
    $file=[IO.File]::Open($part,'CreateNew','Write','None')
    try {
        $buf=New-Object byte[] 65536
        while ($left -gt 0) {
            $count=$outputPipe.Read($buf,0,[int][Math]::Min([long]$buf.Length,$left))
            if ($count -eq 0) {throw 'Incomplete download'}
            $file.Write($buf,0,$count)
            $left-=$count
        }
        $file.Flush($true)
    } finally { $file.Dispose() }
    if ((Get-FileHash -LiteralPath $part -Algorithm SHA256).Hash -ne $expected) {throw 'Backup SHA256 mismatch'}
    $entries=& $tar -tzf $part
    if ($LASTEXITCODE) {throw 'Invalid backup archive'}
    foreach ($item in 'etc/config/system','etc/config/network') {
        if ($entries -cnotcontains $item) {throw "Missing $item in $kind"}
    }
    if ($kind -eq 'openwrt' -and $entries -cnotcontains 'etc/backup/installed_packages.txt') {throw 'Missing package list'}
    [IO.File]::Move($part,$target)
    [IO.File]::WriteAllText("$target.sha256","$expected  $kind.tar.gz`n",[Text.Encoding]::ASCII)
    Write-Host "Saved and verified: $target"
    $ack=[Text.Encoding]::ASCII.GetBytes("SAVED $expected`n")
    $inputPipe.Write($ack,0,$ack.Length)
    $inputPipe.Flush()
}
try {
    $inputPipe.Write($bytes,0,$bytes.Length)
    $inputPipe.Flush()
    Receive-Snapshot openwrt
    Receive-Snapshot settings
    $inputPipe.Close()
    $reader=New-Object IO.StreamReader($outputPipe,[Text.Encoding]::UTF8)
    while ($null -ne ($line=$reader.ReadLine())) {Write-Host $line}
    $proc.WaitForExit()
    if ($proc.ExitCode -ne 0) {throw "SSH or installer failed ($($proc.ExitCode)). Backups: $folder"}
    Write-Host 'Podkop Mini installed.'
} finally {
    try {$inputPipe.Close()} catch {}
    if (!$proc.HasExited -and !$proc.WaitForExit(5000)) {$proc.Kill()}
    $proc.Dispose()
}
