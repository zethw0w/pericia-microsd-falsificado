<#
.SYNOPSIS
  DESTRUTIVO: grava um MBR novo (1 partição) direto no setor 0 e formata em exFAT.

.DESCRIPTION
  Por que manual: Clear-Disk / diskpart clean gravam também no último MiB do disco,
  ~64.000 MiB, muito além da capacidade real (~500,5 MiB). Isso travou o controlador
  (StorageWMI 40007 "fatal device hardware error") até o cartão ser reconectado.
  O script 05 mostrou que gravar em setores baixos funciona e persiste.

  Passos:
    1. Identifica o cartão (USB + 67108864000 bytes, único).
    2. Confere que a tabela de partições atual está zerada (estado deixado pelo 04).
    3. Monta o MBR: 1 partição tipo 0x07 (exFAT/NTFS), início LBA 2048 (1 MiB), até o fim
       do tamanho ANUNCIADO, para o H2testw testar o que o cartão alega ter.
    4. Grava só o setor 0 (WriteThrough), relê e confere.
    5. Atualiza o cache do Windows, atribui letra e formata exFAT (rápida, metadados no início).
  Log: evidence\06_particao.log

.NOTES
  powershell -ExecutionPolicy Bypass -File .\scripts\06_criar_particao.ps1
#>
#Requires -RunAsAdministrator
param(
    [long]  $ExpectedSize = 67108864000,
    [string]$Label        = 'H2TEST',
    [string]$EvDir        = (Join-Path $PSScriptRoot '..\evidence')
)
$ErrorActionPreference = 'Stop'
$log = Join-Path $EvDir '06_particao.log'
function Log($m) { $l = "[{0:yyyy-MM-dd HH:mm:ss}] {1}" -f (Get-Date), $m; Write-Host $l; Add-Content -Path $log -Value $l -Encoding UTF8 }

# --- 1. Disco ---
$cands = @(Get-Disk | Where-Object { $_.BusType -eq 'USB' -and $_.Size -eq $ExpectedSize })
if ($cands.Count -ne 1) { throw "Esperava exatamente 1 disco USB de $ExpectedSize bytes, achei $($cands.Count)." }
$disk = $cands[0]; $dn = $disk.Number; $path = "\\.\PhysicalDrive$dn"
$totalSectors = [long]($disk.Size / 512)
Log "=== Criação manual de partição ==="
Log ("Disco {0}: {1} | {2} bytes | {3} setores" -f $dn, $disk.FriendlyName, $disk.Size, $totalSectors)

# --- 2. Estado atual do setor 0 ---
$fs = New-Object System.IO.FileStream($path, [IO.FileMode]::Open, [IO.FileAccess]::Read, [IO.FileShare]::ReadWrite)
$mbr = New-Object byte[] 512; [void]$fs.Read($mbr, 0, 512); $fs.Dispose()
$tableZero = $true; for ($i = 446; $i -lt 510; $i++) { if ($mbr[$i] -ne 0) { $tableZero = $false; break } }
Log ("Setor 0 atual: assinatura={0:x2}{1:x2} | tabela zerada={2}" -f $mbr[510], $mbr[511], $tableZero)
if (-not $tableZero) { throw "A tabela de partições não está zerada (estado diferente do esperado). Abortando sem gravar." }

# --- 3. Novo MBR ---
$start = [long]2048
$count = [long]($totalSectors - $start)
$new = New-Object byte[] 512
[Array]::Copy($mbr, 0, $new, 0, 440)                       # mantém o código de boot existente
$sig = [BitConverter]::GetBytes([uint32](Get-Random -Minimum 1 -Maximum ([int]::MaxValue)))
[Array]::Copy($sig, 0, $new, 440, 4)                       # nova assinatura de disco
$e = 446
$new[$e+0] = 0x00                                           # não inicializável
$new[$e+1] = 0xFE; $new[$e+2] = 0xFF; $new[$e+3] = 0xFF     # CHS início (LBA é o que vale)
$new[$e+4] = 0x07                                           # tipo: exFAT/NTFS
$new[$e+5] = 0xFE; $new[$e+6] = 0xFF; $new[$e+7] = 0xFF     # CHS fim
[Array]::Copy([BitConverter]::GetBytes([uint32]$start), 0, $new, $e+8, 4)
[Array]::Copy([BitConverter]::GetBytes([uint32]$count), 0, $new, $e+12, 4)
$new[510] = 0x55; $new[511] = 0xAA
Log ("Novo MBR: partição tipo 0x07, LBA {0}, {1} setores ({2:N1} GiB anunciados), assinatura {3}" -f $start, $count, ($count*512/1GB), (($sig | ForEach-Object { $_.ToString('x2') }) -join ''))

Write-Host ""
Write-Host "ATENÇÃO: o setor 0 do disco $dn ($($disk.FriendlyName)) será sobrescrito e a partição formatada." -ForegroundColor Yellow
$c = Read-Host "Digite APAGAR para continuar (qualquer outra coisa cancela)"
if ($c -cne 'APAGAR') { Log "Cancelado pelo usuário."; return }

# --- 4. Grava e confere ---
$w = New-Object System.IO.FileStream($path, [IO.FileMode]::Open, [IO.FileAccess]::ReadWrite, [IO.FileShare]::ReadWrite, 4096, [IO.FileOptions]::WriteThrough)
$w.Position = 0; $w.Write($new, 0, 512); $w.Flush($true); $w.Dispose()
Start-Sleep -Milliseconds 500
$fs = New-Object System.IO.FileStream($path, [IO.FileMode]::Open, [IO.FileAccess]::Read, [IO.FileShare]::ReadWrite)
$chk = New-Object byte[] 512; [void]$fs.Read($chk, 0, 512); $fs.Dispose()
for ($i = 0; $i -lt 512; $i++) { if ($chk[$i] -ne $new[$i]) { throw "O setor 0 relido difere do gravado (byte $i). O cartão não persistiu o MBR." } }
Log "Setor 0 gravado e conferido."

# --- 5. Windows reconhece, letra, formatação ---
Update-HostStorageCache
Start-Sleep -Seconds 3
$p = Get-Partition -DiskNumber $dn | Where-Object { $_.Offset -eq ($start * 512) }
if (-not $p) { throw "Windows ainda não enxerga a partição nova. Reconecte o cartão e rode só a formatação (ver README)." }
if (-not $p.DriveLetter -or $p.DriveLetter -eq [char]0) {
    Add-PartitionAccessPath -DiskNumber $dn -PartitionNumber $p.PartitionNumber -AssignDriveLetter
    Start-Sleep -Seconds 2
    $p = Get-Partition -DiskNumber $dn -PartitionNumber $p.PartitionNumber
}
Log ("Partição {0}: offset {1}, tamanho {2}, letra {3}" -f $p.PartitionNumber, $p.Offset, $p.Size, $p.DriveLetter)
Log "Format-Volume exFAT (rápida)..."
$v = Format-Volume -Partition $p -FileSystem exFAT -NewFileSystemLabel $Label -Confirm:$false
Log ("Pronto: {0}: '{1}' {2} | tamanho {3} | livre {4}" -f $p.DriveLetter, $v.FileSystemLabel, $v.FileSystem, $v.Size, $v.SizeRemaining)
Write-Host "`nCartão pronto para o H2testw na unidade $($p.DriveLetter):" -ForegroundColor Green
