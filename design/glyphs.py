# Writes glyphs.js: the outlines of ibùdó_ in Maple Mono Italic as evenly spaced points, each accent as its own piece.
# Needs the font installed. Run: uv run --no-project --with fonttools python glyphs.py
import json, os, math
from fontTools.ttLib import TTFont
from fontTools.varLib.instancer import instantiateVariableFont
from fontTools.pens.recordingPen import DecomposingRecordingPen
from fontTools.pens.basePen import decomposeQuadraticSegment
N=600; F=os.path.expanduser('~/Library/Fonts/')
def polys(font,ch):
    gs=font.getGlyphSet(); pen=DecomposingRecordingPen(gs); gs[font.getBestCmap()[ord(ch)]].draw(pen); out=[];cur=[]
    for op,a in pen.value:
        if op=='moveTo': cur=[a[0]]
        elif op=='lineTo': cur.append(a[0])
        elif op=='qCurveTo':
            if a[-1] is None:
                pts=list(a[:-1]); s=((pts[0][0]+pts[-1][0])/2,(pts[0][1]+pts[-1][1])/2); cur=[s]; a=tuple(pts)+(s,)
            for c,e in decomposeQuadraticSegment(a):
                s=cur[-1]
                for i in range(1,25): t=i/24; cur.append(tuple((1-t)**2*s[k]+2*t*(1-t)*c[k]+t*t*e[k] for k in(0,1)))
        elif op=='curveTo':
            s=cur[-1]
            for i in range(1,33): t=i/32; cur.append(tuple((1-t)**3*s[k]+3*t*(1-t)**2*a[0][k]+3*t*t*(1-t)*a[1][k]+t**3*a[2][k] for k in(0,1)))
        elif op in('closePath','endPath'): out.append(cur)
    return [resample(p) for p in out]
def resample(p):
    p=[q for i,q in enumerate(p) if q!=p[i-1]]; p=p+[p[0]]; d=[0]
    for a,b in zip(p,p[1:]): d.append(d[-1]+math.dist(a,b))
    r=[];j=0
    for i in range(N):
        t=d[-1]*i/N
        while d[j+1]<t: j+=1
        u=(t-d[j])/((d[j+1]-d[j]) or 1); r.append((p[j][0]+(p[j+1][0]-p[j][0])*u,p[j][1]+(p[j+1][1]-p[j][1])*u))
    area=sum(a[0]*b[1]-b[0]*a[1] for a,b in zip(r,r[1:]+r[:1]))/2
    if area<0: r.reverse()
    k=min(range(N),key=lambda i:r[i][0]+r[i][1]); r=r[k:]+r[:k]   # start bottom-left so morphs line up
    return [[round(x,1),round(-y,1)] for x,y in r]
f=instantiateVariableFont(TTFont(F+'MapleMono-Italic[wght].ttf'),{'wght':400})
notice=next(n.toUnicode() for n in f['name'].names if n.nameID==0)
glyphs={ch:polys(f,ch) for ch in 'ibùdó_'}
open(os.path.join(os.path.dirname(os.path.abspath(__file__)),'glyphs.js'),'w').write(
    f'// Outlines from Maple Mono Italic. {notice} SIL Open Font License 1.1.\nconst GLYPHS = '+json.dumps(glyphs,separators=(',',':'),ensure_ascii=False)+';\n')
