<#
.SYNOPSIS
  Diagnóstico: o cartão ainda aceita gravação? Alguma gravação anterior chegou a acontecer?

.DESCRIPTION
  Contexto: Clear-Disk e Remove-Partition falharam com StorageWMI 40007
  ("fatal device hardware error"), inclusive ao gravar a tabela de partições no setor 0.
  1. Mostra o estado do disco (IsReadOnly, OperationalStatus, partições).
  2. Compara os primeiros 8 MiB do cartão com a evidência sd_bootfs.img (o que mudou?).
  3. Teste de escrita mínimo: grava 4 KiB com padrão conhecido no offset 1 MiB
     (área vazia entre o MBR e o bootfs, fora de qualquer partição), fecha, reabre,
     relê e compara. Repete no offset 2 MiB.
  Saída: evidence\05_diagnostico.log

.NOTES
  powershell -ExecutionPolicy Bypass -File .\scripts\05_diagnostico_escrita.ps1
#>
#Requires -RunAsAdministrator
param(
    [long]  $ExpectedSize = 67108864000,
    [string]$EvDir        = (Join-Path $PSScriptRoot '..\evidence')
)
$ErrorActionPreference = 'Stop'
$log = Join-Path $EvDir '05_diagnostico.log'
function Log($m) { $l = "[{0:yyyy-MM-dd HH:mm:ss}] {1}" -f (Get-Date), $m; Write-Host $l; Add-Content -Path $log -Value $l -Encoding UTF8 }
function Hex($b, $n) { (($b[0..($n-1)] | ForEach-Object { $_.ToString('x2') }) -join ' ') }

$cands = @(Get-Disk | Where-Object { $_.BusType -eq 'USB' -and $_.Size -eq $ExpectedSize })
if ($cands.Count -ne 1) { throw "Esperava exatamente 1 disco USB de $ExpectedSize bytes, achei $($cands.Count)." }
$disk = $cands[0]; $dn = $disk.Number
Log "=== Diagnóstico de escrita ==="
Log ("Disco {0}: {1} | IsReadOnly={2} | Operational={3} | Health={4} | Estilo={5}" -f $dn, $disk.FriendlyName, $disk.IsReadOnly, $disk.OperationalStatus, $disk.HealthStatus, $disk.PartitionStyle)
Get-Partition -DiskNumber $dn -ErrorAction SilentlyContinue | ForEach-Object {
    Log ("  Partição {0}: letra={1} offset={2} tamanho={3} MbrType={4}" -f $_.PartitionNumber, $_.DriveLetter, $_.Offset, $_.Size, $_.MbrType)
}

# --- 2. Comparação com a evidência ---
$path = "\\.\PhysicalDrive$dn"
$L = 8MB
$cur = New-Object byte[] $L
# lê em blocos de 64 KiB; bloco ilegível vira zeros e é registrado (não para no primeiro erro)
$fs = New-Object System.IO.FileStream($path, [IO.FileMode]::Open, [IO.FileAccess]::Read, [IO.FileShare]::ReadWrite)
$badChunks = New-Object System.Collections.Generic.List[string]
for ($o = 0; $o -lt $L; $o += 64KB) {
    try {
        $fs.Position = $o; $got = 0
        while ($got -lt 64KB) { $r = $fs.Read($cur, $o + $got, 64KB - $got); if ($r -le 0) { throw 'EOF' }; $got += $r }
    } catch { [Array]::Clear($cur, $o, 64KB); $badChunks.Add("$([int]($o/1KB))KiB") }
}
$fs.Dispose()
Log ("Leitura dos primeiros 8 MiB: {0} de 128 blocos de 64 KiB ilegíveis{1}" -f $badChunks.Count, $(if ($badChunks.Count) { " (" + (($badChunks | Select-Object -First 12) -join ', ') + ")" } else { '' }))
$ev = New-Object byte[] $L
$e = [IO.File]::OpenRead((Join-Path $EvDir 'sd_bootfs.img')); [void]$e.Read($ev, 0, $L); $e.Dispose()
$diffSec = @()
for ($s = 0; $s -lt $L / 512; $s++) {
    for ($i = $s * 512; $i -lt ($s + 1) * 512; $i++) { if ($cur[$i] -ne $ev[$i]) { $diffSec += $s; break } }
}
Log ("Primeiros 8 MiB vs evidência: {0} setores diferentes{1}" -f $diffSec.Count, $(if ($diffSec.Count) { " (LBAs: " + (($diffSec | Select-Object -First 20) -join ', ') + ")" } else { '' }))
Log ("  MBR atual, tabela (446..509): " + (Hex ([byte[]]$cur[446..509]) 64))
Log ("  MBR evid., tabela (446..509): " + (Hex ([byte[]]$ev[446..509]) 64))

# --- 3. Teste de escrita mínimo ---
function WriteTest([long]$off) {
    $pat = New-Object byte[] 4096
    $txt = [Text.Encoding]::ASCII.GetBytes(("SD-RECOVERY WRITE TEST {0:o} off={1} " -f (Get-Date), $off))
    for ($i = 0; $i -lt 4096; $i++) { $pat[$i] = $txt[$i % $txt.Length] }
    try {
        $w = New-Object System.IO.FileStream($path, [IO.FileMode]::Open, [IO.FileAccess]::ReadWrite, [IO.FileShare]::ReadWrite, 4096, [IO.FileOptions]::WriteThrough)
        $w.Position = $off; $w.Write($pat, 0, 4096); $w.Flush($true); $w.Dispose()
        Log "  escrita em $off : sem erro do Windows"
    } catch {
        Log "  escrita em $off : FALHOU -> $($_.Exception.Message)"
        return
    }
    Start-Sleep -Milliseconds 500
    $rb = New-Object byte[] 4096
    $r2 = New-Object System.IO.FileStream($path, [IO.FileMode]::Open, [IO.FileAccess]::Read, [IO.FileShare]::ReadWrite)
    $r2.Position = $off; [void]$r2.Read($rb, 0, 4096); $r2.Dispose()
    $same = $true; for ($i = 0; $i -lt 4096; $i++) { if ($rb[$i] -ne $pat[$i]) { $same = $false; break } }
    $before = $cur[$off]   # off < 8 MiB: valor antes do teste
    Log ("  releitura em {0}: {1} | primeiros bytes: {2}" -f $off, $(if ($same) { 'GRAVOU CORRETAMENTE' } else { 'NÃO PERSISTIU (conteúdo diferente do gravado)' }), (Hex $rb 24))
}
Log "Teste de escrita (área fora de partições):"
WriteTest (1MB)
WriteTest (2MB)
Write-Host "`nPronto. Log: $log" -ForegroundColor Green
