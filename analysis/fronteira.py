#!/usr/bin/env python3
"""Localiza, byte a byte, onde o cartão para de devolver dados reais.

Lê a imagem (evidence/sd_bootfs.img, 0 a 520 MiB) em blocos de 4 KiB e classifica:
  Z -> só zeros
  S -> o MESMO setor de 512 B repetido 8 vezes (conteúdo fabricado pelo controlador)
  D -> dado com setores distintos (dado real)
Depois mostra as faixas contíguas, a fronteira exata e quantos setores distintos
existem na região fabricada, e confere se algum deles é cópia de um setor da área válida
(o que indicaria "espelhamento", outra técnica comum de cartão falso).

Uso: python3 fronteira.py evidence/sd_bootfs.img
"""
import hashlib
import sys
from collections import Counter

BS = 4096


def main(img: str) -> None:
    f = open(img, 'rb')
    kinds = []
    while True:
        blk = f.read(BS)
        if len(blk) < BS:
            break
        if blk.count(0) == BS:
            kinds.append('Z')
        else:
            secs = {blk[j:j + 512] for j in range(0, BS, 512)}
            kinds.append('S' if len(secs) == 1 else 'D')

    runs, c, st = [], kinds[0], 0
    for i, k in enumerate(kinds[1:], 1):
        if k != c:
            runs.append((c, st, i - 1))
            c, st = k, i
    runs.append((c, st, len(kinds) - 1))

    print("faixas >= 1 MiB (ou fabricadas):")
    for c, s, e in runs:
        if e - s >= 255 or c == 'S':
            print(f"  {c}  bytes {s * BS:>10} - {(e + 1) * BS - 1:>10}  ({s * BS / 2**20:8.3f} - {(e + 1) * BS / 2**20:8.3f} MiB)")
    print("blocos:", dict(Counter(kinds)))

    first_s = kinds.index('S') * BS if 'S' in kinds else None
    if first_s is None:
        print("nenhum bloco fabricado encontrado")
        return
    print(f"\nFRONTEIRA: byte {first_s} = {first_s / 2**20:.3f} MiB = LBA {first_s // 512}")

    # setores da área válida (para testar espelhamento)
    f.seek(0)
    valid = set()
    for _ in range(first_s // 512):
        sec = f.read(512)
        if sec.count(0) != 512:
            valid.add(hashlib.md5(sec).digest())
    f.seek(first_s)
    fab, mirrored = Counter(), 0
    while True:
        blk = f.read(BS)
        if len(blk) < BS:
            break
        h = hashlib.md5(blk[:512]).digest()
        fab[h] += 1
        mirrored += h in valid
    print(f"região fabricada: {sum(fab.values())} blocos, {len(fab)} setores distintos, "
          f"{mirrored} cópias de setores da área válida")


if __name__ == '__main__':
    main(sys.argv[1] if len(sys.argv) > 1 else 'evidence/sd_bootfs.img')
