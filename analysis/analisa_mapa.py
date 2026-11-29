#!/usr/bin/env python3
"""Classifica as amostras de evidence/mapa.csv (gerado por scripts/03_mapa.ps1).

Para cada amostra de 4 KiB:
  zero  -> só zeros
  h2w   -> setor do H2testw (os 8 primeiros bytes = deslocamento do setor no fluxo de teste)
  real  -> outro dado não-zero
Também mede a "assinatura de bloco repetido": se as contagens de bytes 0x00 e 0xFF
são sempre múltiplas de 8 em 4 KiB, o bloco é 1 setor de 512 B repetido 8 vezes.
Dado real quase nunca tem essa propriedade; o conteúdo fabricado pelo controlador sempre tem.

Uso: python3 analisa_mapa.py evidence/mapa.csv
"""
import csv
import struct
import sys
from collections import Counter, defaultdict


def is_h2w(head16: str) -> bool:
    q1, q2 = struct.unpack('<QQ', bytes.fromhex(head16))
    return (q1 % 512 == 0 and (q2 >> 32) == (q1 & 0xFFFFFFFF) and q1 > 0) or (q1 == 0 and q2 == 17)


def main(path: str) -> None:
    rows = list(csv.DictReader(open(path, encoding='utf-8-sig')))
    print(f"amostras: {len(rows)} | falhas de leitura: {sum(r['ok'] != '1' for r in rows)}")

    # estabilidade: releituras feitas pelo 03_mapa.ps1 a cada 16 amostras
    rr = [r for r in rows if r['reread_sha16']]
    print(f"releituras: {len(rr)} | instáveis: {sum(r['sha16'] != r['reread_sha16'] for r in rr)}")

    # classificação e assinatura de bloco repetido por região
    regions = defaultdict(lambda: [0, 0])
    kinds = Counter()
    for r in rows:
        mib = int(r['offset']) // 2**20
        nz, ff = int(r['nonzero']), int(r['ff'])
        if nz == 0:
            kinds['zero'] += 1
            continue
        kind = 'h2w' if is_h2w(r['head16']) else 'real'
        kinds[kind] += 1
        reg = 'abaixo de 500 MiB' if mib < 500 else '500 MiB em diante'
        regions[reg][0] += 1
        regions[reg][1] += (nz % 8 == 0 and ff % 8 == 0)
    print("classes:", dict(kinds))
    for reg, (tot, m8) in regions.items():
        print(f"  {reg:20} amostras não-zero={tot:5} | contagens múltiplas de 8: {m8} ({100 * m8 / tot:.0f}%)")


if __name__ == '__main__':
    main(sys.argv[1] if len(sys.argv) > 1 else 'evidence/mapa.csv')
