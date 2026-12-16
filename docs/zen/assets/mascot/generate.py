import sys
D='#141A33'; W='#FFFFFF'; P='#FF6FB5'
U=3.2
import re  # pixel size in viewBox units
# grid art: W=white, D=dark, P=pink, .=empty
EYE={
'awake':[".WWWW.","WWWWWW","WWDDDW","WDDWDW","WDDDDW","WDDDDW","WWDDWW",".WWWW."],
'listen':[".WWWW.","WWDDWW","WDWDDW","WDDDDW","WDDDDW","WWDDWW","WWWWWW","WWWWWW",".WWWW."],
'think':[".WWWW.","WWWDDW","WWDWDD","WWDDDD","WWWDDW","WWWWWW","WWWWWW",".WWWW."],
'work':[".WWWW.","WWWWWW","WWDDWW","WDDDDW",".WDDW."],
'sleep':["......","......","......","D....D",".DDDD.","......"],
'happy':["......","..DD..",".D..D.","D....D","......","......"],
'error':["D....D",".D..D.","..DD..","..DD..",".D..D.","D....D"],
'small':[".WWW.","WWDWW","WDDDW","WWDWW",".WWW."],
}
def px(art, ox, oy, glint=True):
    out={}
    for r,row in enumerate(art):
        c=0
        while c<len(row):
            ch=row[c]
            if ch=='.': c+=1; continue
            n=1
            while c+n<len(row) and row[c+n]==ch: n+=1
            out.setdefault(ch,[]).append(f'M{ox+c*U:g} {oy+r*U:g}h{n*U:g}v{U:g}h-{n*U:g}z')
            c+=n
    return ''.join(f'<path d="{"".join(v)}" fill="{ {"W":W,"D":D,"P":P}[k] }"/>' for k,v in out.items())
def eyes(kind):
    Lx,Rx,Y=27.6,53.2,33
    if kind=='confused':
        return px(EYE['listen'],Lx-1,Y-2)+px(EYE['small'],Rx+2,Y+5)
    if kind=='speak':
        mouth=[".DD.","DDDD",".DD."]
        return px(EYE['awake'],Lx,Y-1)+px(EYE['awake'],Rx,Y-1)+px(mouth,43.6,64)
    a=EYE[kind]; yy=Y+(5 if kind=='work' else 0)+(-1 if kind=='listen' else 0)
    s=px(a,Lx,yy)+px(a,Rx,yy)
    if kind=='happy':
        bl=["PPP"]; s+=px(bl,22,54)+px(bl,69,54)
    if kind=='think':
        s+=px(["D"],80,18)+px(["D"],86,11)
    if kind=='sleep':
        s+=f'<path d="M78 14h6v2.4h-6zM81.6 16.4h2.4v2.4h-2.4zM78 18.8h2.4v2.4h-2.4zM78 21.2h6v2.4h-6z" fill="#8C93B8"/>'
    return s
def zen(kind='awake', size=128, uid='a'):
    g=f'b{uid}'; h=f'h{uid}'; sh=f's{uid}'; rim=f'r{uid}'
    circles=[(50,34,22),(29,47,19),(71,45,20),(33,70,20),(65,71,21),(50,56,26)]
    body=''.join(f'<circle cx="{x}" cy="{y}" r="{r}" fill="url(#{g})"/>' for x,y,r in circles)
    return (f'<svg width="{size}" height="{size}" viewBox="0 0 100 100" xmlns="http://www.w3.org/2000/svg"><defs>'
      f'<radialGradient id="{sh}" cx="0.5" cy="0.5" r="0.5"><stop offset="0" stop-color="#9A7BE8" stop-opacity="0.45"/><stop offset="1" stop-color="#FF7FC4" stop-opacity="0"/></radialGradient>'
      f'<radialGradient id="{g}" cx="38" cy="28" r="72" gradientUnits="userSpaceOnUse"><stop offset="0" stop-color="#C9F3FF"/><stop offset="0.22" stop-color="#5CCCF9"/><stop offset="0.5" stop-color="#7FAEF8"/><stop offset="0.72" stop-color="#C9A3F0"/><stop offset="1" stop-color="#FF72B8"/></radialGradient>'
      f'<radialGradient id="{h}" cx="43" cy="24" r="13" gradientUnits="userSpaceOnUse"><stop offset="0" stop-color="#FFFFFF" stop-opacity="0.75"/><stop offset="1" stop-color="#FFFFFF" stop-opacity="0"/></radialGradient>'
            f'</defs><ellipse cx="50" cy="94" rx="30" ry="3" fill="url(#{sh})"/>{body}'
      f'<circle cx="43" cy="24" r="13" fill="url(#{h})"/>{eyes(kind)}</svg>').replace('.000000001','')
if __name__=='__main__':
    print(zen(sys.argv[1], int(sys.argv[2]) if len(sys.argv)>2 else 128, sys.argv[3] if len(sys.argv)>3 else 'a'))
