import struct,sys
IMG=sys.argv[1]; P1=16384*512
f=open(IMG,'rb')
f.seek(P1); bs=f.read(512)
bps,spc,res,nf=struct.unpack('<HBHB',bs[11:17]); fatsz,=struct.unpack('<I',bs[36:40]); rootc,=struct.unpack('<I',bs[44:48])
cs=bps*spc; fat_off=P1+res*bps; data_off=fat_off+nf*fatsz*bps
f.seek(fat_off); fat=f.read(fatsz*bps)
def nxt(c): return struct.unpack('<I',fat[4*c:4*c+4])[0]&0x0FFFFFFF
def chain(c):
    out=[]
    while 2<=c<0x0FFFFFF7 and len(out)<10**7: out.append(c); c=nxt(c)
    return out
def coff(c): return data_off+(c-2)*cs
def readchain(c):
    return b''.join((f.seek(coff(x)),f.read(cs))[1] for x in chain(c))
LIM=100663296
files=[]
def walk(c,path):
    d=readchain(c); lfn=''
    for i in range(0,len(d),32):
        e=d[i:i+32]
        if e[0]==0: break
        if e[0]==0xE5: lfn='';continue
        if e[11]==0x0F:
            part=(e[1:11]+e[14:26]+e[28:32]).decode('utf-16le','ignore').split('\x00')[0]
            lfn=part+lfn; continue
        name=lfn or (e[0:8].decode('latin1').strip()+('.'+e[8:11].decode('latin1').strip() if e[8:11].strip() else ''))
        lfn=''
        if name in('.','..') or e[11]&0x08: continue
        cl=(struct.unpack('<H',e[20:22])[0]<<16)|struct.unpack('<H',e[26:28])[0]
        size,=struct.unpack('<I',e[28:32])
        if e[11]&0x10: walk(cl,path+name+'/')
        else:
            ch=chain(cl) if cl else []
            frag=sum(1 for a,b in zip(ch,ch[1:]) if b!=a+1)
            files.append((path+name,size,ch,frag))
walk(rootc,'/')
used=[x for x in range(2,len(fat)//4) if nxt(x)!=0]
print(f"cluster={cs}B data_off={data_off} arquivos={len(files)} clusters_usados={len(used)} max_cluster_usado={max(used)} -> byte {coff(max(used))+cs} ({(coff(max(used))+cs)/2**20:.1f} MiB)")
alem=[]
for p,s,ch,fr in sorted(files,key=lambda x:x[2][0] if x[2] else 0):
    if not ch: continue
    a=coff(ch[0]); b=coff(max(ch))+cs
    flag = 'ALEM_96MiB' if b>LIM else ''
    if flag: alem.append(p)
    if flag or p.count('/')==1:
        print(f"{p:40} {s:>10}B  {a/2**20:7.2f}-{b/2**20:7.2f} MiB frag={fr} {flag}")
print("arquivos (incl. overlays) que passam de 96 MiB:",len(alem))
import json; json.dump([(p,s,ch[0] if ch else 0) for p,s,ch,fr in files],open(sys.argv[2],'w'))
