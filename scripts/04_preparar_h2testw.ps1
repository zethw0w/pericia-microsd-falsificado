<#
.SYNOPSIS
  DESTRUTIVO: apaga o microSD e cria uma única partição exFAT para o teste do H2testw.

.DESCRIPTION
  Só roda depois da fase somente-leitura (scripts 01-03). Antes de apagar, confere:
    1. as evidências (sd_bootfs.img + .sha256) existem e o hash bate;
    2. o disco é o microSD esperado, por quatro critérios ao mesmo tempo: USB,
       67108864000 bytes, MBR com 3 partições nos offsets originais e volume 'bootfs';
    3. você digita a palavra APAGAR.
  Depois: remove as partições -> (Initialize-Disk MBR se estiver RAW) -> 1 partição -> exFAT rápida.
  NÃO usa Clear-Disk: ele zera também o último MiB do disco, região que este cartão não
  consegue gravar (falhou com StorageWMI 40007 = "fatal device hardware error").
  -Retomar: para quando uma tentativa anterior já alterou o layout. Identifica o disco só
  por USB + tamanho exato (precisa ser o único) e mostra o estado atual antes de pedir APAGAR.
  Registra tudo em evidence\04_preparo.log.

.NOTES
  powershell -ExecutionPolicy Bypass -File .\scripts\04_preparar_h2testw.ps1
#>
#Requires -RunAsAdministrator
param(
    [long]  $ExpectedSize = 67108864000,
    [string]$Label        = 'H2TEST',
    [switch]$Retomar,
    [string]$EvDir        = (Join-Path $PSScriptRoot '..\evidence')
)
$ErrorActionPreference = 'Stop'
$log = Join-Path $EvDir '04_preparo.log'
function Log($m) { $l = "[{0:yyyy-MM-dd HH:mm:ss}] {1}" -f (Get-Date), $m; Write-Host $l; Add-Content -Path $log -Value $l -Encoding UTF8 }

# --- 1. Evidências preservadas? ---
$img = Join-Path $EvDir 'sd_bootfs.img'
$shaFile = "$img.sha256"
if (-not (Test-Path $img) -or -not (Test-Path $shaFile)) { throw "Evidência sd_bootfs.img/.sha256 não encontrada. NÃO vou apagar o cartão." }
$expected = ((Get-Content $shaFile -Raw).Trim() -split '\s+')[0].ToLower()
Write-Host "Conferindo hash da evidência (alguns segundos)..."
$actual = (Get-FileHash -Algorithm SHA256 -Path $img).Hash.ToLower()
if ($actual -ne $expected) { throw "Hash da evidência NÃO confere ($actual). NÃO vou apagar o cartão." }
Log "Evidência OK: sd_bootfs.img SHA-256 $actual"

# --- 2. Identificação do disco por impressão digital ---
$cands = @(Get-Disk | Where-Object { $_.BusType -eq 'USB' -and $_.Size -eq $ExpectedSize })
if ($cands.Count -ne 1) { throw "Esperava exatamente 1 disco USB de $ExpectedSize bytes, achei $($cands.Count). Abortando." }
$disk = $cands[0]
$parts = @(Get-Partition -DiskNumber $disk.Number -ErrorAction SilentlyContinue | Sort-Object Offset)
$fp = ($parts | ForEach-Object { $_.Offset }) -join ','
Log ("Estado atual: disco {0} | {1} | Serial {2} | {3} bytes | estilo {4} | partições em [{5}] | letras [{6}]" -f $disk.Number, $disk.FriendlyName, $disk.SerialNumber, $disk.Size, $disk.PartitionStyle, $fp, (($parts | ForEach-Object { $_.DriveLetter }) -join ','))
if (-not $Retomar) {
    if ($disk.PartitionStyle -ne 'MBR' -or $fp -ne '8388608,545259520,3229614080') { throw "Layout inesperado ($($disk.PartitionStyle): $fp). Se uma tentativa anterior já mexeu no cartão, rode de novo com -Retomar." }
    $vol = Get-Partition -DiskNumber $disk.Number -PartitionNumber 1 | Get-Volume
    if ($vol.FileSystemLabel -ne 'bootfs') { throw "Partição 1 não é 'bootfs' (é '$($vol.FileSystemLabel)'). Abortando." }
}
Write-Host ""
Write-Host "ATENÇÃO: o disco $($disk.Number) ($($disk.FriendlyName), $([math]::Round($disk.Size/1GB,1)) GB, USB) será APAGADO." -ForegroundColor Yellow
Write-Host "Todos os outros discos ficam intocados." -ForegroundColor Yellow
$c = Read-Host "Digite APAGAR para continuar (qualquer outra coisa cancela)"
if ($c -cne 'APAGAR') { Log "Cancelado pelo usuário."; return }

# --- 3. Apagar e formatar ---
# remove uma a uma, relendo a lista a cada volta (a numeração pode mudar após cada remoção)
for ($k = 0; $k -lt 8; $k++) {
    $pt = Get-Partition -DiskNumber $disk.Number -ErrorAction SilentlyContinue | Select-Object -First 1
    if (-not $pt) { break }
    Log "Removendo partição $($pt.PartitionNumber) (offset $($pt.Offset))..."
    Remove-Partition -DiskNumber $disk.Number -PartitionNumber $pt.PartitionNumber -Confirm:$false
}
$disk = Get-Disk -Number $disk.Number
if ($disk.PartitionStyle -eq 'RAW') {
    Log "Disco está RAW -> Initialize-Disk MBR..."
    Initialize-Disk -Number $disk.Number -PartitionStyle MBR
}
Log "New-Partition (tamanho máximo)..."
$p = New-Partition -DiskNumber $disk.Number -UseMaximumSize -AssignDriveLetter
Start-Sleep -Seconds 2
$p = Get-Partition -DiskNumber $disk.Number -PartitionNumber $p.PartitionNumber   # atualiza a letra atribuída
Log "Format-Volume exFAT (rápida) na letra $($p.DriveLetter)..."
$v = Format-Volume -Partition $p -FileSystem exFAT -NewFileSystemLabel $Label -Confirm:$false
Log ("Pronto: {0}: '{1}' {2} | tamanho {3} | livre {4}" -f $p.DriveLetter, $v.FileSystemLabel, $v.FileSystem, $v.Size, $v.SizeRemaining)
Write-Host "`nCartão pronto para o H2testw na unidade $($p.DriveLetter):" -ForegroundColor Green
