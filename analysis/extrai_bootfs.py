import struct,sys,hashlib,os,gzip,zlib
IMG,OUT=sys.argv[1],sys.argv[2]; P1=16384*512
f=open(IMG,'rb'); f.seek(P1); bs=f.read(512)
bps,spc,res,nf=struct.unpack('<HBHB',bs[11:17]); fatsz,=struct.unpack('<I',bs[36:40]); rootc,=struct.unpack('<I',bs[44:48])
cs=bps*spc; fat_off=P1+res*bps; data_off=fat_off+nf*fatsz*bps
f.seek(fat_off); fat1=f.read(fatsz*bps); fat2=f.read(fatsz*bps)
print("FAT1 == FAT2:", fat1==fat2)
def nxt(c): return struct.unpack('<I',fat1[4*c:4*c+4])[0]&0x0FFFFFFF
def chain(c):
    o=[]
    while 2<=c<0x0FFFFFF7: o.append(c); c=nxt(c)
    return o
def rd(ch): 
    out=bytearray()
    for c in ch: f.seek(data_off+(c-2)*cs); out+=f.read(cs)
    return bytes(out)
res_=[]
def walk(c,path):
    d=rd(chain(c)); lfn=''
    for i in range(0,len(d),32):
        e=d[i:i+32]
        if e[0]==0: break
        if e[0]==0xE5: lfn='';continue
        if e[11]==0x0F: lfn=(e[1:11]+e[14:26]+e[28:32]).decode('utf-16le','ignore').split('\x00')[0]+lfn; continue
        name=lfn or (e[0:8].decode('latin1').strip()+('.'+e[8:11].decode('latin1').strip() if e[8:11].strip() else '')); lfn=''
        if name in('.','..') or e[11]&0x08: continue
        cl=(struct.unpack('<H',e[20:22])[0]<<16)|struct.unpack('<H',e[26:28])[0]; size,=struct.unpack('<I',e[28:32])
        if e[11]&0x10: os.makedirs(OUT+path+name,exist_ok=True); walk(cl,path+name+'/')
        else:
            ch=chain(cl) if cl else []
            data=rd(ch)
            alloc=len(data); data=data[:size]
            open(OUT+path+name,'wb').write(data)
            res_.append((path+name,size,alloc,ch))
walk(rootc,'/')
print("arquivos extraidos:",len(res_))
for p in ['/cmdline.txt','/config.txt','/issue.txt','/meta-data','/network-config','/user-data','/1.H2W']:
    print(hashlib.sha256(open(OUT+p,'rb').read()).hexdigest(), p)
# integridade de compactados
bad=[]
for p,s,a,ch in res_:
    if p.startswith('/initramfs'):
        b=open(OUT+p,'rb').read()
        print(p, "magic", b[:4].hex())
    if p.endswith('.img'):
        b=open(OUT+p,'rb').read(); print(p,"magic",b[:4].hex(), "(1f8b = gzip)")
        if b[:2]==b'\x1f\x8b':
            try: gzip.decompress(b); print("   gzip OK")
            except Exception as ex: print("   gzip ERRO",ex)
# H2testw: verifica todos os setores alocados ao 1.h2w (inclusive alem do tamanho registrado)
h=[r for r in res_ if r[0]=='/1.H2W'][0]
ok=badh=0; lastok=-1
for i,c in enumerate(h[3]):
    f.seek(data_off+(c-2)*cs); sec=f.read(512)
    q1,q2=struct.unpack('<QQ',sec[:16])
    if q1==i*512 and (q2>>32)==(q1&0xffffffff) or (i==0 and q1==0): ok+=1; lastok=i
    else: badh+=1
print(f"1.h2w: tamanho no diretorio={h[1]} B, clusters alocados={len(h[3])} ({len(h[3])*512/2**20:.1f} MiB); setores com cabecalho H2testw correto={ok}, incorretos={badh}, ultimo ok={lastok*512/2**20:.2f} MiB")
