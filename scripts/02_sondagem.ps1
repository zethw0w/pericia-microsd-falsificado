<#
.SYNOPSIS
  Sondagem somente-leitura do microSD: lê amostras de 64 KiB em pontos estratégicos.

.DESCRIPTION
  A aquisição 01 perdeu o cartão exatamente em 96 MiB (byte 100663296) e tudo depois
  voltou ilegível. Este script responde três perguntas sem gravar nada no cartão:
    1. A rootfs (ext4, partição 2) e a partição 3 são legíveis?
    2. A região de 96 MiB derruba o cartão de forma reproduzível?
    3. Teste de espelhamento (cartão falsificado): dados lidos em X e em X + 8/16/32 GiB
       são idênticos? Cartões falsos costumam "dar a volta" no endereço real.
  As leituras de maior risco (perto de 96 MiB) ficam por último.
  Resultado em evidence\sondagem.log.

.NOTES
  powershell -ExecutionPolicy Bypass -File .\scripts\02_sondagem.ps1
#>
#Requires -RunAsAdministrator
param(
    [long]  $ExpectedSize = 67108864000,
    [string]$OutDir       = (Join-Path $PSScriptRoot '..\evidence')
)
$ErrorActionPreference = 'Stop'
$N = 65536

# Localiza o disco pelo tamanho (o número pode mudar depois de reconectar)
$disk = Get-Disk | Where-Object { $_.Size -eq $ExpectedSize -and $_.BusType -eq 'USB' }
if (@($disk).Count -ne 1) { throw "Não encontrei exatamente um disco USB de $ExpectedSize bytes. Reconecte o cartão e confira com Get-Disk." }
$DiskNumber = $disk.Number

New-Item -ItemType Directory -Force -Path $OutDir | Out-Null
$log = Join-Path $OutDir 'sondagem.log'
function Log($msg) { $l = "[{0:yyyy-MM-dd HH:mm:ss}] {1}" -f (Get-Date), $msg; Write-Host $l; Add-Content -Path $log -Value $l -Encoding UTF8 }

Log "=== Sondagem do microSD ==="
Log ("Disco {0}: {1} | {2} bytes | Health={3} | Status={4}" -f $disk.Number, $disk.FriendlyName, $disk.Size, $disk.HealthStatus, $disk.OperationalStatus)

$src = New-Object System.IO.FileStream("\\.\PhysicalDrive$DiskNumber", [IO.FileMode]::Open, [IO.FileAccess]::Read, [IO.FileShare]::ReadWrite)
$sha = [Security.Cryptography.SHA256]::Create()
$results = @{}
$nonzero = @{}

function Probe([string]$name, [long]$offset) {
    $buf = New-Object byte[] $N
    $t = [Diagnostics.Stopwatch]::StartNew()
    try {
        $src.Position = $offset
        $got = 0
        while ($got -lt $N) { $r = $src.Read($buf, $got, $N - $got); if ($r -le 0) { throw 'EOF' }; $got += $r }
        $nz = 0; foreach ($b in $buf) { if ($b -ne 0) { $nz++ } }
        $ff = 0; foreach ($b in $buf) { if ($b -eq 255) { $ff++ } }
        $h = (($sha.ComputeHash($buf) | ForEach-Object { $_.ToString('x2') }) -join '').Substring(0,16)
        $head = (($buf[0..15] | ForEach-Object { $_.ToString('x2') }) -join ' ')
        $extra = ''
        # assinatura ext4: magic 0xEF53 em superbloco (offset+1024+56)
        if ($name -like 'p2*') { $m = [BitConverter]::ToUInt16($buf, 1024 + 56); $extra = " ext4_magic=0x{0:x4}" -f $m }
        if ($name -like 'p3*') { $extra = " OEM='" + [Text.Encoding]::ASCII.GetString($buf, 3, 8) + "'" }
        Log ("OK    {0,-28} off={1,-12} {2,6} ms  nao-zero={3,5} 0xFF={4,5} sha={5} head=[{6}]{7}" -f $name, $offset, $t.ElapsedMilliseconds, $nz, $ff, $h, $head, $extra)
        $script:results[$name] = $h
        $script:nonzero[$name] = $nz
        return $true
    } catch {
        Log ("FALHA {0,-28} off={1,-12} {2,6} ms  {3}" -f $name, $offset, $t.ElapsedMilliseconds, $_.Exception.Message)
        $script:results[$name] = $null
        return $false
    }
}

# 1. Pontos seguros já lidos antes (controle)
Probe 'controle_MBR'            0 | Out-Null
Probe 'controle_bootfs_64MiB'   (64MB) | Out-Null

# 2. Áreas nunca lidas: rootfs, partição 3, fim do disco
Probe 'p2_inicio_superbloco'    545259520 | Out-Null
Probe 'p2_meio'                 (545259520 + 1280MB) | Out-Null
Probe 'p3_inicio_VBR'           3229614080 | Out-Null
Probe 'p3_meio'                 (3229614080 + 30GB) | Out-Null
Probe 'fim_do_disco'            ($ExpectedSize - $N) | Out-Null

# 3. Teste de espelhamento (cartão falso): compara 64 MiB com 64 MiB + 8/16/32 GiB
foreach ($g in 8,16,32) {
    $name = "espelho_64MiB+${g}GiB"
    if ((Probe $name ((64MB) + [long]$g * 1GB))) {
        if ($nonzero['controle_bootfs_64MiB'] -gt 0 -and $results[$name] -and $results[$name] -eq $results['controle_bootfs_64MiB']) { Log "  >>> IDÊNTICO ao controle: forte indício de cartão falso com capacidade real de $g GiB" }
    }
}

# 4. Região suspeita por último (pode derrubar o cartão de novo)
Probe 'antes_96MiB'             (96MB - $N) | Out-Null
Probe 'exato_96MiB'             (96MB) | Out-Null
Probe 'depois_96MiB+1MiB'       (97MB) | Out-Null

$src.Dispose()
$still = Get-Disk | Where-Object { $_.Size -eq $ExpectedSize -and $_.BusType -eq 'USB' }
Log ("Cartão ainda presente ao final: {0}" -f [bool]$still)
Write-Host "`nPronto. Log: $log" -ForegroundColor Green
