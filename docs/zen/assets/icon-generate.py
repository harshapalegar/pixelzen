import sys
R='paper-asset:///Users/harshapalegar/pixelzen/docs/zen/assets/zen-mascot.png'
V='paper-asset:///Users/harshapalegar/pixelzen/docs/zen/assets/mascot/zen-awake-v2.svg'
def icon(S, v='light', shadow=True):
    r=round(S*0.225); g=lambda f: round(S*f)
    if v=='light':
        bg='linear-gradient(165deg,#FFFFFF 0%,#F1F3FB 55%,#E9E6F7 100%)'
        img=f'<img src="{R}" style="position:absolute;left:{g(-0.297)}px;top:{g(-0.075)}px;width:{g(1.594)}px;height:{g(1.594)}px" />'
        glow=f'<div style="position:absolute;left:{g(-0.2)}px;top:{g(0.55)}px;width:{g(0.7)}px;height:{g(0.7)}px;border-radius:{g(0.35)}px;background:radial-gradient(circle,rgba(92,204,249,0.28) 0%,rgba(92,204,249,0) 70%)"></div><div style="position:absolute;left:{g(0.55)}px;top:{g(0.55)}px;width:{g(0.7)}px;height:{g(0.7)}px;border-radius:{g(0.35)}px;background:radial-gradient(circle,rgba(255,114,184,0.25) 0%,rgba(255,114,184,0) 70%)"></div>'
        ledge=f'linear-gradient(180deg,rgba(255,255,255,0.62) 0%,rgba(248,249,255,0.9) 100%)'; edge='rgba(255,255,255,1)'; bd='rgba(255,255,255,0.9)'
        sh=f'0 {g(0.09)}px {g(0.19)}px rgba(60,70,120,0.18), 0 {g(0.02)}px {g(0.04)}px rgba(60,70,120,0.10)'
    elif v=='dark':
        bg='radial-gradient(circle at 30% 15%,#3A3F6A 0%,#191B2E 60%,#0D0E17 100%)'
        img=f'<img src="{V}" style="position:absolute;left:{g(-0.05)}px;top:{g(0.13)}px;width:{g(1.1)}px;height:{g(1.1)}px" />'
        glow=f'<div style="position:absolute;left:{g(0.1)}px;top:{g(0.2)}px;width:{g(0.8)}px;height:{g(0.8)}px;border-radius:{g(0.4)}px;background:radial-gradient(circle,rgba(127,174,248,0.35) 0%,rgba(127,174,248,0) 70%)"></div>'
        ledge='linear-gradient(180deg,rgba(255,255,255,0.10) 0%,rgba(255,255,255,0.18) 100%)'; edge='rgba(255,255,255,0.35)'; bd='rgba(255,255,255,0.12)'
        sh=f'0 {g(0.09)}px {g(0.19)}px rgba(0,0,0,0.5)'
    else:
        bg='linear-gradient(165deg,#5A4C8A 0%,#2E2648 100%)'
        img=f'<svg style="position:absolute;left:{g(-0.05)}px;top:{g(0.13)}px" width="{g(1.1)}" height="{g(1.1)}" viewBox="0 0 100 100" xmlns="http://www.w3.org/2000/svg"><g fill="#E3D9FF"><circle cx="50" cy="34" r="22"/><circle cx="29" cy="47" r="19"/><circle cx="71" cy="45" r="20"/><circle cx="33" cy="70" r="20"/><circle cx="65" cy="71" r="21"/><circle cx="50" cy="56" r="26"/></g><path d="M27.6 33h19.2v25.6H27.6zM53.2 33h19.2v25.6H53.2z" fill="#2E2648"/><path d="M34 41h6.4v9.6H34zM59.6 41h6.4v9.6h-6.4z" fill="#E3D9FF"/></svg>'
        glow=''; ledge='linear-gradient(180deg,rgba(255,255,255,0.14) 0%,rgba(255,255,255,0.22) 100%)'; edge='rgba(255,255,255,0.45)'; bd='rgba(255,255,255,0.15)'
        sh=f'0 {g(0.09)}px {g(0.19)}px rgba(0,0,0,0.4)'
    if not shadow: sh='none'
    gloss=f'<div style="position:absolute;left:0;top:0;width:{S}px;height:{g(0.42)}px;background:linear-gradient(180deg,rgba(255,255,255,{0.5 if v=="light" else 0.1}) 0%,rgba(255,255,255,0) 100%)"></div>'
    led=f'<div layer-name="Glass ledge" style="position:absolute;left:0;top:{g(0.79)}px;width:{S}px;height:{g(0.21)}px;background:{ledge};border-top:{max(1,g(0.006))}px solid {edge}"></div>'
    led=''  # glass ledge removed per final light design (2026-11-25)
    return f'<div layer-name="Icon {v} {S}" style="position:relative;display:flex;width:{S}px;height:{S}px;flex-shrink:0;border-radius:{r}px;overflow:hidden;background:{bg};border:{max(1,S//300)}px solid {bd};box-shadow:{sh}">{img}{glow}{led}{gloss}</div>'
if __name__=='__main__':
    print(icon(int(sys.argv[1]), sys.argv[2]))
