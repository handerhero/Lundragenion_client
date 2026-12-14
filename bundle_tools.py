#!/usr/bin/env python3
"""bundle_tools.py — 4 бандла (All_Data/Memory/Operations/Orchestration.txt) <-> дерево проекта.
  bundle   <project_dir> <out_dir>      собрать бандлы из проекта (формат как у вашего бандлера)
  unbundle <bundle_dir> <project_dir> [--dry-run]   развернуть бандлы в проект; пишет только изменившиеся
                                        файлы, создаёт новые каталоги/файлы, ничего не удаляет.
Модуль = '// ====(60)\n// MODULE: <путь относительно project_dir>\n// ====\n\n' + файл + '\n\n'.
Файлы нормализуются: без ведущих пустых строк, ровно один '\n' в конце."""
import os,re,sys
LAYERS=['Data','Memory','Operations','Orchestration']
BAR='// '+'='*60
HDR=re.compile(r'^// =+\n// MODULE: (.+)\n// =+\n',re.M)
def norm(t): return t.strip('\n')+'\n'
def bundle(proj,out):
    mods={L:[] for L in LAYERS}
    for dp,dn,fs in os.walk(proj):
        dn[:]=sorted(d for d in dn if not d.startswith('.'))
        for f in fs:
            if f.endswith('.odin') and f[:-5] in LAYERS:
                rel=os.path.relpath(os.path.join(dp,f),proj).replace(os.sep,'/')
                mods[f[:-5]].append(rel)
    key=lambda r:(os.path.dirname(r)!='', os.path.dirname(r))  # корень первым, затем по пути каталога
    os.makedirs(out,exist_ok=True)
    for L in LAYERS:
        parts=[]
        for rel in sorted(mods[L],key=key):
            t=norm(open(os.path.join(proj,rel),encoding='utf-8',newline='').read())
            parts.append(f'{BAR}\n// MODULE: {rel}\n{BAR}\n\n{t}\n\n')
        open(os.path.join(out,f'All_{L}.txt'),'w',encoding='utf-8',newline='').write(''.join(parts))
        print(f'All_{L}.txt: {len(parts)} модулей')
def unbundle(bdir,proj,dry=False):
    new=chg=same=0
    for L in LAYERS:
        p=os.path.join(bdir,f'All_{L}.txt')
        if not os.path.exists(p): print('нет',p); continue
        t=open(p,encoding='utf-8',newline='').read()
        ms=list(HDR.finditer(t))
        for i,m in enumerate(ms):
            rel=m.group(1).strip()
            body=t[m.end():ms[i+1].start() if i+1<len(ms) else len(t)]
            if os.path.basename(rel)!=L+'.odin': print('ПРОПУСК (слой не совпадает с файлом):',rel); continue
            dst=os.path.join(proj,rel); data=norm(body)
            if os.path.exists(dst):
                cur=open(dst,encoding='utf-8',newline='').read()
                if norm(cur)==data: same+=1; continue
                chg+=1; tag='изменён'
            else: new+=1; tag='новый'
            print(f'  {tag}: {rel}')
            if not dry:
                os.makedirs(os.path.dirname(dst) or '.',exist_ok=True)
                open(dst,'w',encoding='utf-8',newline='').write(data)
    print(f'итого: изменено {chg}, новых {new}, без изменений {same}'+(' (dry-run)' if dry else ''))
if __name__=='__main__':
    a=sys.argv[1:]
    if len(a)>=3 and a[0]=='bundle': bundle(a[1],a[2])
    elif len(a)>=3 and a[0]=='unbundle': unbundle(a[1],a[2],'--dry-run' in a)
    else: print(__doc__)
