# Perícia de um microSD "corrompido" de Raspberry Pi

Investigação forense de um microSD de **64 GB** com Raspberry Pi OS que aparecia como corrompido
no Windows. A análise somente leitura mostrou que o cartão **é falsificado**: ele armazena só
**~500,5 MiB** dos 62,5 GiB que anuncia. Tudo o que é gravado depois desse ponto se perde, e a
leitura devolve conteúdo fabricado pelo controlador. O teste destrutivo com o **H2testw**
confirmou de forma independente: **495,7 MByte OK, 62,0 GByte DATA LOST**.

> Exercício de aprendizado em forense de mídia removível: aquisição com hash, análise sem
> alterar a evidência, hipóteses testadas e descartadas, e só no fim testes destrutivos.

![Mapa do cartão](docs/mapa_cartao.png)

## Resumo

| Item | Resultado |
|---|---|
| Capacidade anunciada | 67.108.864.000 bytes (64.000 MiB exatos: número redondo, já suspeito) |
| **Capacidade real** | **524.812.288 bytes (500,5 MiB, LBA 1.025.024)**, cerca de 0,8% do anunciado |
| Comportamento após o limite | escrita "aceita" e perdida; leitura devolve **1 setor de lixo replicado por todo o pedido** |
| Gravar no fim do disco | derruba o controlador (`StorageWMI 40007 – fatal device hardware error`) até reconectar |
| **H2testw (Write + Verify, 63.995 MByte)** | **495,7 MByte OK, 62,0 GByte corrompidos, 0 KByte espelhados** |
| Partição de boot (FAT32) | íntegra: 417 arquivos extraídos, FAT1 = FAT2, kernels passam no CRC do gzip |
| Partição do sistema (ext4) | **nunca existiu no cartão**: começa em 520 MiB, depois do limite real |
| Dados pessoais perdidos | provavelmente nenhum: imagem de fábrica, cloud-init padrão, rootfs nunca expandida |

## Sintoma inicial

O Windows mostrava duas unidades para o mesmo cartão:

- `J: bootfs`: FAT32, 364 MB livres de 504 MB, com aviso "Scan and fix";
- `L: USB Drive`: sem tamanho e sem sistema de arquivos.

A primeira hipótese foi o caso clássico de "o Windows não lê ext4". Ela foi **descartada** pela
tabela de partições: o `L:` era uma **terceira** partição (tipo `0x07`, 59,5 GiB, RAW), criada
depois pelo Windows no espaço que sobrou. A partição ext4 (`0x83`) nem tinha letra.

## Metodologia

Regra principal: **nada grava no cartão antes de existir uma imagem com hash**.
O botão "Scan and fix" (chkdsk) foi recusado justamente por isso.

| # | Script | Grava no cartão? | O que faz |
|---|---|---|---|
| 01 | `scripts/01_imagem_forense.ps1` | não | Imagem bruta de `\\.\PhysicalDriveN` + SHA-256. Bloco ilegível → tenta setor a setor, zera e registra. Para sozinho se o cartão desconectar |
| 02 | `scripts/02_sondagem.ps1` | não | Amostras de 64 KiB em pontos-chave: assinatura ext4, VBR da p3, fim do disco, teste de espelhamento (+8/16/32 GiB) |
| 03 | `scripts/03_mapa.ps1` | não | 4 KiB a cada 1 MiB (0–3080 MiB), relendo a cada 16 amostras para testar estabilidade |
| 04 | `scripts/04_preparar_h2testw.ps1` | **sim** | Confere o hash da evidência e a "impressão digital" do disco, pede `APAGAR`, recria partição. *Falhou: ver Achado 5* |
| 05 | `scripts/05_diagnostico_escrita.ps1` | sim (4 KiB) | Compara o início do cartão com a evidência e testa escrita em 1 e 2 MiB |
| 06 | `scripts/06_criar_particao.ps1` | **sim** | Grava o MBR manualmente no setor 0 (sem tocar o fim do disco) e formata em exFAT |

Análise em Python (roda sobre as imagens, nunca sobre o cartão):

| Script | O que faz |
|---|---|
| `analysis/fat_mapa.py` | Lê a FAT32 da imagem e mapeia onde cada arquivo fica fisicamente |
| `analysis/extrai_bootfs.py` | Extrai os 417 arquivos, compara FAT1×FAT2, testa gzip e valida cada setor do H2testw |
| `analysis/analisa_mapa.py` | Classifica o `mapa.csv` e mede a assinatura de "bloco repetido" por região |
| `analysis/fronteira.py` | Acha a fronteira exata e testa se o lixo é espelho da área válida |

### Evidências (não versionadas, ver `.gitignore`)

| Arquivo | Conteúdo | SHA-256 |
|---|---|---|
| `sd_inicio.img` | 0–3,07 GiB, **parcial**: o cartão caiu em 96 MiB, o resto ficou zerado | `154e12fb98de54005ec12c9532ca6fd2f2bc43d305a6f839e95c04ed10116aa5` |
| `sd_bootfs.img` | 0–520 MiB (MBR + bootfs inteiro), 0 setores ilegíveis | `cf7c03356a9a2b25c13c6736134c2a36cd438e2e60eb60b3b89a5b49702f70a5` |
| `h2testw.exe` 1.4 | ferramenta de teste (heise/c't) | `98d7b2530dcd13bcd784c3a9c67b664bcd6290f6f8de0f4ff8123488f0c9bbe4` |

Os primeiros 96 MiB das duas aquisições são idênticos byte a byte.

## Achados

### 1. A primeira aquisição "morreu" em 96 MiB, mas foi uma queda passageira

A imagem 01 marcou como ilegível **uma única faixa contínua**, de 96 MiB até o fim, e o `J:`
sumiu do Windows. Uma faixa contínua até o fim indica que o dispositivo desconectou, não mídia
danificada. Depois de reconectar, a sondagem leu 96 MiB sem erro.

### 2. O bootfs conta a história do H2testw interrompido

- O `1.h2w` ocupa **137.216 clusters (67 MiB)**, mas o diretório registra só **9 MiB**.
- Os **131.072 setores** do H2testw (64,00 MiB exatos) estão corretos: cada setor começa com o
  próprio deslocamento. Os 3 MiB restantes foram reservados e nunca escritos.
- O byte `0x41` do setor de boot FAT32 está em `01`: é o *dirty bit* por trás do "Scan and fix".

Ou seja, alguém já desconfiou do cartão, rodou o H2testw no `J:` e o teste foi interrompido.

### 3. A rootfs não é ext4, e o "lixo" é estável

- No superbloco da p2 (offset +1024+56) aparece `0xBA63` no lugar de `0xEF53`.
- 2.579 amostras depois de 500 MiB têm estatística de ruído (~1/256 de zeros), mas
  **todas as 192 releituras deram o mesmo conteúdo**. Não é ruído elétrico.
- O teste de espelhamento (+8/16/32 GiB) deu negativo: não é o tipo mais comum de falsificação.

### 4. A assinatura que separa dado real de dado fabricado

Em 4 KiB de dado real, as contagens de bytes `0x00` e `0xFF` são números quaisquer. Na região
suspeita, elas são **sempre múltiplas de 8**:

| Região | Amostras com contagens múltiplas de 8 |
|---|---|
| Abaixo de 500 MiB (FAT, kernels, H2testw) | 1% |
| **500 MiB em diante** | **100% (2.579 de 2.579)** |

Na imagem completa do bootfs, a partir do **byte 524.812.288** cada bloco de 4 KiB é **o mesmo
setor de 512 B repetido 8 vezes**. São só **5 setores distintos** em 20 MiB, e nenhum é cópia
da área válida.

O detalhe decisivo: o conteúdo depende **de como se lê**. A imagem, lida em blocos de 4 MiB,
devolve 1 setor replicado por bloco. O mapa, lido em blocos de 4 KiB, devolveu um setor
diferente a cada MiB. O controlador pega o lixo do primeiro setor pedido e o replica no pedido
inteiro. **Não há dado armazenado ali.**

### 5. Gravar além do limite trava o controlador

| Tentativa | Resultado |
|---|---|
| `Clear-Disk` (zera o primeiro **e o último** MiB) | `40007 – fatal device hardware error` |
| `Remove-Partition` logo em seguida | `40007`, mas a tabela foi zerada e a assinatura do MBR virou `11 AA` |
| Leitura do setor 0 | também `40007` até reconectar |
| Após reconectar: escrita de 4 KiB em 1 e 2 MiB | gravou e persistiu |
| MBR gravado manualmente no setor 0 + exFAT rápida | funcionou |

## Teste destrutivo (H2testw)

Depois do MBR manual (script 06): partição exFAT `H2TEST` de 63.995 MByte, **Write + Verify**
em todo o espaço com o H2testw 1.4. A escrita levou 3h10 (5,59 MByte/s) e a verificação 3h22
(5,27 MByte/s).

![Resultado do H2testw](docs/h2testw_resultado.png)

```
Error reading file 'J:\63.h2w', offset 0x1fa00000.
(The device is not ready. Code 21)
Warning: Only 63995 of 63996 MByte tested.
The media is likely to be defective.
495.7 MByte OK (1015296 sectors)
62.0 GByte DATA LOST (130044416 sectors)
Details:0 KByte overwritten (0 sectors)
0 KByte slightly changed (< 8 bit/sector, 0 sectors)
62.0 GByte corrupted (130044416 sectors)
0 KByte aliased memory (0 sectors)
First error at offset: 0x000000001efc0000
Expected: 0x000000001efc0000
Found: 0x20c0cbb6727b4129
```

Leitura do resultado:

| Linha do H2testw | Bate com a análise só leitura? |
|---|---|
| `495.7 MByte OK` | Sim. O primeiro erro está no byte 519.831.552 **dos dados de teste**. Somando o offset da partição (1 MiB) e a área inicial do exFAT, dá ~524.812.288 bytes físicos, a fronteira medida no Achado 4 (*inferência: o setor de boot do exFAT não foi lido para confirmar*) |
| `62.0 GByte corrupted` / `Found: 0x20c0…` | Sim. Onde deveria estar o deslocamento do setor vem lixo, o "conteúdo fabricado" do Achado 4 |
| `0 KByte aliased memory` | Sim. Não há espelhamento, o mesmo resultado negativo do teste +8/16/32 GiB da sondagem |
| `The device is not ready (Code 21)` no último arquivo | Sim. O cartão desconectou de novo perto do fim, como no Achado 5 |

**Veredito:** cartão falsificado, com ~0,5 GB reais vendido como 64 GB. Não deve ser usado
nem "consertado" com uma partição menor: o controlador já mostrou que trava e corrompe o MBR.

## Lições

1. **"Corrompido" é sintoma, não diagnóstico.** Aqui a corrupção era consequência de uma mentira
   de capacidade, e o sistema do Pi nunca chegou a existir no cartão.
2. **Primeiro a imagem e o hash, depois as hipóteses.** Os achados 3 e 4 só foram possíveis
   comparando leituras repetidas com a evidência preservada.
3. **Teste as próprias hipóteses.** "O L: é a ext4" e "o lixo é ruído" pareciam óbvias e
   estavam erradas.
4. **Ferramentas de alto nível escondem I/O.** `Clear-Disk` grava no fim do disco, e foi isso
   que derrubou o cartão. Quando a mídia é suspeita, faça você mesmo o I/O mínimo e verificado.
5. **Número redondo é bandeira vermelha.** Cartões reais anunciam capacidades "quebradas".

## Como reproduzir

Requisitos: Windows (PowerShell 5.1 como Administrador) para a aquisição, Python 3 para a análise.

```powershell
cd sd-recovery
powershell -ExecutionPolicy Bypass -File .\scripts\01_imagem_forense.ps1 -Length 545259520 -Name sd_bootfs
powershell -ExecutionPolicy Bypass -File .\scripts\03_mapa.ps1
```
```bash
python3 analysis/fronteira.py   evidence/sd_bootfs.img
python3 analysis/analisa_mapa.py evidence/mapa.csv
```

Os scripts 01 a 03 só leem. Os scripts 04 a 06 **apagam o cartão** e pedem confirmação digitada.
Os scripts de aquisição assumem o layout deste cartão (tamanho e offsets). Ajuste os
parâmetros antes de usar em outro dispositivo.
