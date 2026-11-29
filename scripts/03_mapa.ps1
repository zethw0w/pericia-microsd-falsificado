<#
.SYNOPSIS
  Mapa somente-leitura do microSD: amostra de 4 KiB a cada 1 MiB.

.DESCRIPTION
  Objetivo: achar onde termina a região com dados válidos.
  O Raspberry Pi Imager gravou ~3080 MiB (bootfs + rootfs). A rootfs (520 MiB) devolve
  bytes aleatórios em vez de ext4, mas o issue.txt em 116,9 MiB foi lido corretamente.
  Este script amostra de -From até -To e, a cada 16 amostras, relê o mesmo ponto para
  testar se o conteúdo é estável (dado gravado) ou muda a cada leitura (ruído).
  Para após 20 falhas seguidas (cartão desconectado) em vez de seguir lendo no vazio.
  Saída: evidence\mapa.csv e evidence\mapa.log

.NOTES
  powershell -ExecutionPolicy Bypass -File .\scripts\03_mapa.ps1
#>
#Requires -RunAsAdministrator
param(
    [long]  $ExpectedSize = 67108864000,
    [long]  $From = 0,
    [long]  $To   = 3229614080,     # início da partição 3 (fim da imagem do Pi)
    [long]  $Step = 1MB,
    [int]   $N    = 4096,
    [string]$OutDir = (Join-Path $PSScriptRoot '..\evidence')
)
$ErrorActionPreference = 'Stop'
$disk = Get-Disk | Where-Object { $_.Size -eq $ExpectedSize -and $_.BusType -eq 'USB' }
if (@($disk).Count -ne 1) { throw "Não encontrei exatamente um disco USB de $ExpectedSize bytes." }

New-Item -ItemType Directory -Force -Path $OutDir | Out-Null
$csv = Join-Path $OutDir 'mapa.csv'
$log = Join-Path $OutDir 'mapa.log'
function Log($m) { $l = "[{0:yyyy-MM-dd HH:mm:ss}] {1}" -f (Get-Date), $m; Write-Host $l; Add-Content -Path $log -Value $l -Encoding UTF8 }

Log ("=== Mapa: disco {0}, de {1} a {2}, passo {3}, amostra {4} B ===" -f $disk.Number, $From, $To, $Step, $N)
$src = New-Object System.IO.FileStream("\\.\PhysicalDrive$($disk.Number)", [IO.FileMode]::Open, [IO.FileAccess]::Read, [IO.FileShare]::ReadWrite)
$sha = [Security.Cryptography.SHA256]::Create()
$buf = New-Object byte[] $N
$sb  = New-Object System.Text.StringBuilder
[void]$sb.AppendLine('offset,ok,nonzero,ff,sha16,reread_sha16,head16')

function ReadAt([long]$off) {
    $src.Position = $off
    $got = 0
    while ($got -lt $N) { $r = $src.Read($buf, $got, $N - $got); if ($r -le 0) { throw 'EOF' }; $got += $r }
    return (($sha.ComputeHash($buf) | ForEach-Object { $_.ToString('x2') }) -join '').Substring(0,16)
}

$fails = 0; $i = 0
$total = [math]::Ceiling(($To - $From) / $Step)
for ($off = $From; $off -lt $To; $off += $Step) {
    $i++
    try {
        $h = ReadAt $off
        $nz = 0; $ff = 0
        foreach ($b in $buf) { if ($b -ne 0) { $nz++ }; if ($b -eq 255) { $ff++ } }
        $head = (($buf[0..15] | ForEach-Object { $_.ToString('x2') }) -join '')
        $h2 = ''
        if ($i % 16 -eq 0) { $h2 = ReadAt $off }
        [void]$sb.AppendLine("$off,1,$nz,$ff,$h,$h2,$head")
        $fails = 0
    } catch {
        [void]$sb.AppendLine("$off,0,,,,,")
        $fails++
        if ($fails -ge 20) { Log "20 falhas seguidas em $off - cartão provavelmente desconectou. Parando."; break }
    }
    if ($i % 64 -eq 0) { Write-Progress -Activity 'Mapeando microSD (somente leitura)' -Status "$([int]($off/1MB)) MiB" -PercentComplete ([int](100*$i/$total)) }
}
$src.Dispose()
[IO.File]::WriteAllText($csv, $sb.ToString())
Log "Amostras: $i | CSV: $csv"
Write-Host "`nPronto." -ForegroundColor Green
