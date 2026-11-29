<#
.SYNOPSIS
  Imagem forense (somente leitura) da área com dados do microSD do Raspberry Pi.

.DESCRIPTION
  Lê o disco físico byte a byte, sem montar nem alterar nada, e grava:
    - evidence\sd_inicio.img   -> MBR + bootfs (p1) + rootfs (p2) + 64 MiB iniciais da p3
    - evidence\sd_inicio.log   -> identificação do disco, SHA-256, setores ilegíveis, horários

  Setores que não puderem ser lidos são preenchidos com zeros e registrados no log
  (estratégia parecida com a do ddrescue: lê em blocos de 4 MiB e, se um bloco falhar,
  tenta de novo setor por setor).

.NOTES
  Rodar no PowerShell como Administrador:
    powershell -ExecutionPolicy Bypass -File .\scripts\01_imagem_forense.ps1
#>
#Requires -RunAsAdministrator
param(
    [int]   $DiskNumber   = 8,
    [long]  $ExpectedSize = 67108864000,        # tamanho informado pelo cartão
    [long]  $Length       = 3296722944,         # fim da p2 (3229614080) + 64 MiB da p3
    [string]$Name         = 'sd_inicio',        # nome base dos arquivos de saída
    [int]   $MaxFailChunks = 8,                 # para após N blocos de 4 MiB 100% ilegíveis seguidos
    [string]$OutDir       = (Join-Path $PSScriptRoot '..\evidence')
)
$ErrorActionPreference = 'Stop'
$SECTOR = 512
$CHUNK  = [long]4MB

# --- 1. Confirma que o disco é mesmo o microSD (evita ler o disco errado) ---
$disk = Get-Disk -Number $DiskNumber
if ($Length % $SECTOR -ne 0) { throw "Length precisa ser múltiplo de $SECTOR." }
$p1   = Get-Partition -DiskNumber $DiskNumber -PartitionNumber 1
if ($disk.Size -ne $ExpectedSize -or $disk.BusType -ne 'USB' -or $p1.DriveLetter -ne 'J') {
    throw "O disco $DiskNumber não corresponde ao microSD esperado (tamanho/BusType/letra J). Abortando sem ler nada."
}
if ($Length % $SECTOR -ne 0) { throw "Length precisa ser múltiplo de $SECTOR." }

New-Item -ItemType Directory -Force -Path $OutDir | Out-Null
$img = Join-Path $OutDir "$Name.img"
$log = Join-Path $OutDir "$Name.log"
if (Test-Path $img) { throw "$img já existe. Renomeie ou apague antes de gerar outra imagem." }

function Log($msg) { $line = "[{0:yyyy-MM-dd HH:mm:ss}] {1}" -f (Get-Date), $msg; Write-Host $line; Add-Content -Path $log -Value $line -Encoding UTF8 }

Log "=== Aquisição forense do microSD ==="
Log ("Disco {0}: {1} | Serial {2} | {3} bytes | {4} | Health={5}" -f $disk.Number, $disk.FriendlyName, $disk.SerialNumber, $disk.Size, $disk.PartitionStyle, $disk.HealthStatus)
Get-Partition -DiskNumber $DiskNumber | ForEach-Object {
    Log ("  Partição {0}: letra={1} offset={2} tamanho={3} MbrType={4}" -f $_.PartitionNumber, $_.DriveLetter, $_.Offset, $_.Size, $_.MbrType)
}
Log "Intervalo adquirido: bytes 0 a $($Length - 1) ($([math]::Round($Length/1GB,2)) GiB)"

# --- 2. Leitura bruta com fallback setor a setor ---
$src = New-Object System.IO.FileStream("\\.\PhysicalDrive$DiskNumber", [IO.FileMode]::Open, [IO.FileAccess]::Read, [IO.FileShare]::ReadWrite)
$dst = [IO.File]::Create($img)
$sha = [Security.Cryptography.SHA256]::Create()
$buf = New-Object byte[] ([int]$CHUNK)
$sec = New-Object byte[] $SECTOR
$badSectors = New-Object System.Collections.Generic.List[long]
$done = 0L
$deadChunks = 0
$aborted = $false
$sw = [Diagnostics.Stopwatch]::StartNew()

try {
    while ($done -lt $Length) {
        $want = [int][math]::Min([long]$CHUNK, [long]($Length - $done))
        $ok = $true
        try {
            $src.Position = $done
            $got = 0
            while ($got -lt $want) {
                $r = $src.Read($buf, $got, $want - $got)
                if ($r -le 0) { throw "EOF inesperado em $($done + $got)" }
                $got += $r
            }
        } catch { $ok = $false }

        if (-not $ok) {
            # Bloco falhou: tenta setor por setor
            $badBefore = $badSectors.Count
            for ($o = 0; $o -lt $want; $o += $SECTOR) {
                try {
                    $src.Position = $done + $o
                    $r = $src.Read($sec, 0, $SECTOR)
                    if ($r -ne $SECTOR) { throw 'leitura curta' }
                    [Array]::Copy($sec, 0, $buf, $o, $SECTOR)
                } catch {
                    [Array]::Clear($buf, $o, $SECTOR)
                    $badSectors.Add(($done + $o) / $SECTOR)
                }
            }
        }

        if (-not $ok -and ($badSectors.Count - $badBefore) -eq ($want / $SECTOR)) { $deadChunks++ } else { $deadChunks = 0 }
        if ($deadChunks -ge $MaxFailChunks) {
            Log "ABORTADO: $MaxFailChunks blocos seguidos totalmente ilegíveis em $done - o cartão provavelmente desconectou."
            $aborted = $true
        }
        $dst.Write($buf, 0, $want)
        [void]$sha.TransformBlock($buf, 0, $want, $null, 0)
        $done += $want

        $pct = [int](100 * $done / $Length)
        $mbs = if ($sw.Elapsed.TotalSeconds -gt 0) { [math]::Round(($done / 1MB) / $sw.Elapsed.TotalSeconds, 1) } else { 0 }
        if ($aborted) { break }
        Write-Progress -Activity 'Lendo microSD (somente leitura)' -Status "$pct% - $mbs MB/s - setores ruins: $($badSectors.Count)" -PercentComplete $pct
    }
    [void]$sha.TransformFinalBlock([byte[]]::new(0), 0, 0)
} finally {
    $src.Dispose(); $dst.Dispose()
}

$hash = ($sha.Hash | ForEach-Object { $_.ToString('x2') }) -join ''
if ($aborted) { Log "ATENÇÃO: imagem INCOMPLETA, só $done bytes foram adquiridos." }
Log "Concluído em $([math]::Round($sw.Elapsed.TotalSeconds)) s"
Log "SHA-256 ($([IO.Path]::GetFileName($img))): $hash"
Log "Setores ilegíveis: $($badSectors.Count)"
if ($badSectors.Count -gt 0) {
    # registra faixas contíguas em vez de cada LBA
    $ranges = @(); $a = $badSectors[0]; $p = $a
    foreach ($x in $badSectors | Select-Object -Skip 1) { if ($x -eq $p + 1) { $p = $x } else { $ranges += "$a-$p"; $a = $x; $p = $x } }
    $ranges += "$a-$p"
    Log ("  Faixas de LBA ilegíveis: " + ($ranges -join ', '))
}
"$hash  $Name.img" | Set-Content -Path (Join-Path $OutDir "$Name.img.sha256") -Encoding ASCII
Write-Host "`nPronto. Imagem: $img" -ForegroundColor Green
