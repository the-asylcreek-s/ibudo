// ibùdó and its short mark ió_ in Maple Mono Italic, and the animation between them.
// Used by icon.html and dmg-window.html, after glyphs.js.
const mixc = (h, to, t) => '#' + [1, 3, 5].map(i => Math.round(parseInt(h.slice(i, i + 2), 16) * (1 - t) + to * t).toString(16).padStart(2, '0')).join('');
// One raised piece: colour, then light along the top edge and shade along the bottom.
function raised(g, px, M, paint, col, z) {
  const mk = () => { const c = document.createElement('canvas'); c.width = c.height = px; return c; }, mask = mk(), h = mask.getContext('2d'); h.setTransform(M); h.lineCap = h.lineJoin = 'round'; h.fillStyle = h.strokeStyle = col; paint(h);
  const edge = (dy, c) => { const k = mk(), q = k.getContext('2d'); q.fillStyle = c; q.fillRect(0, 0, px, px); q.globalCompositeOperation = 'destination-out'; q.drawImage(mask, 0, dy * z); return k; };
  const hi = edge(6, '#fff'), lo = edge(-6, '#461804'); h.setTransform(1, 0, 0, 1, 0, 0); h.globalCompositeOperation = 'source-atop'; h.filter = `blur(${2.6 * z}px)`; h.globalAlpha = .34; h.drawImage(hi, 0, 0); h.drawImage(lo, 0, 0);
  g.save(); g.setTransform(1, 0, 0, 1, 0, 0); g.drawImage(mask, 0, 0); g.restore();
}


const clamp=x=>Math.min(1,Math.max(0,x)),ease=x=>(x=clamp(x))<.5?4*x*x*x:1-Math.pow(-2*x+2,3)/2;
const mixP=(a,b,p)=>p<=0?a:p>=1?b:a.map((q,i)=>[q[0]+(b[i][0]-q[0])*p,q[1]+(b[i][1]-q[1])*p]);
const dotOf=p=>{const c=p.reduce((s,q)=>[s[0]+q[0]/p.length,s[1]+q[1]/p.length],[0,0]);return p.map(()=>c)};
// The strokes' centre lines, taken from the outlines. Maple's strokes are an even 90 units wide.
const HW=45,area=p=>p.reduce((s,[x,y],i)=>{const q=p[(i+1)%p.length];return s+x*q[1]-q[0]*y},0)/2;
const offset=(p,d,closed)=>{const n=p.length,at=i=>closed?p[(i+n)%n]:p[Math.min(n-1,Math.max(0,i))];return p.map(([x,y],i)=>{const a=at(i-3),b=at(i+3),dx=b[0]-a[0],dy=b[1]-a[1],l=Math.hypot(dx,dy)||1;return[x+dy/l*d,y-dx/l*d]})};
const cuts=(p,y)=>{const r=[];p.forEach((a,i)=>{const b=p[(i+1)%p.length];if((a[1]<=y)!==(b[1]<=y))r.push(a[0]+(b[0]-a[0])*(y-a[1])/(b[1]-a[1]))});return r.sort((a,b)=>a-b)};
const seg=(a,b,n=60)=>Array.from({length:n+1},(_,i)=>[a[0]+(b[0]-a[0])*i/n,a[1]+(b[1]-a[1])*i/n]);
// Ring around a counter: starts at the top and runs clockwise, as in the original animation
const ring=h=>{let q=offset(h,area(h)>0?HW:-HW,true);if(area(q)<0)q.reverse();const k=q.reduce((m,v,i)=>v[1]<q[m][1]?i:m,0);q=q.slice(k).concat(q.slice(0,k));return q.concat([q[0]])};
const stem=(f,top,bottom)=>{const at=y=>f(y),m=(at(-700)-at(-600))/-100;return seg([at(-700)+(top+700)*m,top],[at(-700)+(bottom+700)*m,bottom])};
const strokes=(()=>{const g=GLYPHS,b=g.b,d=g.d,u=g['ù'][0],mid=(p,i)=>y=>{const c=cuts(p,y);return(c[i]+c[i+1])/2};
  // inner edge of the u, from the top of its left stem round to the top of its right one
  const n=u.length,cx=(Math.min(...u.map(q=>q[0]))+Math.max(...u.map(q=>q[0])))/2,topOf=f=>u.reduce((m,q,i)=>f(q)&&(m<0||q[1]<u[m][1])?i:m,-1),L=topOf(q=>q[0]<cx),R=topOf(q=>q[0]>=cx);
  const walk=(a,z)=>{const r=[];for(let i=a;i!==z;i=(i+1)%n)r.push(u[i]);return r};let e=walk(L,R);const e2=walk(R,L).reverse();if(Math.max(...e.map(q=>q[1]))>Math.max(...e2.map(q=>q[1])))e=e2;
  let c=offset(e,HW,false),chk=c[Math.floor(c.length/2)][1]>e[Math.floor(e.length/2)][1];if(!chk)c=offset(e,-HW,false);c=c.filter(q=>q[1]>-512);
  const low=c.reduce((m,q,i)=>q[1]>c[m][1]?i:m,0),half=c.findIndex(q=>q[1]>-280),last=c.length-1-[...c].reverse().findIndex(q=>q[1]>-280);
  const hi=c[c.length-1],r=c.slice(low).reverse().find(q=>q[1]>-400)||hi,m=(hi[0]-r[0])/(hi[1]-r[1]||1);
  return{bS:stem(mid(b[0],0),-695,-35),bB:ring(b[1]),uL:c.slice(0,half+1),uB:c.slice(half,last+1).reverse(),uS:seg([hi[0]+(-515-hi[1])*m,-515],[hi[0]+(-35-hi[1])*m,-35]),dS:stem(mid(d[0],0),-695,-35),dB:ring(d[1]),oc:ring(g['ó'][1]),im:[[mid(g.i[0],0)(-265),-265]]}})()
const PIECES={i:GLYPHS.i[0],dot:GLYPHS.i[1],b:GLYPHS.b[0],bh:GLYPHS.b[1],u:GLYPHS['ù'][0],grave:GLYPHS['ù'][1],d:GLYPHS.d[0],dh:GLYPHS.d[1],o:GLYPHS['ó'][0],oh:GLYPHS['ó'][1],acute:GLYPHS['ó'][2],cursor:GLYPHS._[0],...strokes};
const LETTERS={i:['i','dot','im'],b:['b','bh','bS','bB'],'ù':['u','grave','uL','uB','uS'],d:['d','dh','dS','dB'],'ó':['o','oh','acute','oc'],_:['cursor']},GUIDES=['bS','bB','uL','uB','uS','dS','dB','oc','im'];
const move=(p,x,y,k)=>p.map(([a,b])=>[(a+x)*k,(b+y)*k]);
// spots: letter -> its position in font units. In the short mark, the grave has become the cursor.
const lay=(spots,k)=>Object.fromEntries(Object.entries(spots).flatMap(([l,[x,y]])=>LETTERS[l].map(n=>[n==='cursor'?'grave':n,move(PIECES[n],x,y,k)])));
const bounds=o=>{let l=1e9,t=1e9,r=-1e9,b=-1e9;for(const[n,p]of Object.entries(o))if(!GUIDES.includes(n))for(const[x,y]of p){l=Math.min(l,x);r=Math.max(r,x);t=Math.min(t,y);b=Math.max(b,y)}return{l,t,r,b}};
const shift=(o,dx,dy)=>Object.fromEntries(Object.entries(o).map(([n,p])=>[n,p.map(([x,y])=>[x+dx,y+dy])]));
const SHORT={i:[0,0],'ó':[535,0],_:[1040,0]}; // slightly closer than the font sets them
// Turns and stretches one bar into another: an accent into the cursor, or into an arm of the DMG's arrow
const tilt=p=>{const[cx,cy]=dotOf(p)[0];let xx=0,yy=0,xy=0;p.forEach(([x,y])=>{x-=cx;y-=cy;xx+=x*x;yy+=y*y;xy+=x*y});return Math.atan2(2*xy,xx-yy)/2};
const turn=(p,[cx,cy],t)=>p.map(([x,y])=>{const X=x-cx,Y=y-cy;return[X*Math.cos(t)-Y*Math.sin(t),X*Math.sin(t)+Y*Math.cos(t)]});
const start=p=>{const k=p.reduce((m,q,i)=>q[0]-q[1]*.2<p[m][0]-p[m][1]*.2?i:m,0);return p.slice(k).concat(p.slice(0,k))};
function turnInto(a,z,g){if(g<=0)return a;if(g>=1)return z;const c=dotOf(a)[0],d=dotOf(z)[0],t=tilt(a),u=tilt(z);
  return turn(mixP(start(turn(a,c,-t)),start(turn(z,d,-u)),g),[0,0],t+(u-t)*g).map(([x,y])=>[x+c[0]+(d[0]-c[0])*g,y+c[1]+(d[1]-c[1])*g])}
// [stroke, start time, which letter it joins]. Strokes draw back to a dot, then fly in.
const LOOSE=[['bS',0,'i'],['bB',.05,'o'],['uL',.08,'i'],['uB',.11,'o'],['uS',.14,'i'],['dS',.17,'i'],['dB',.20,'o']];
// a: the word, z: the short mark, w: the word's stroke width. T runs from 0 (word) to 1 (mark).
function frame({a,z,w},T){if(T>=1)return z;if(T<=0)return a;const o={lines:[]},m=ease((T-.34)/.6),g=ease((T-.42)/.58),hop=Math.sin(g*Math.PI)*-46;
  for(const n of ['i','dot','o','oh','acute'])o[n]=mixP(a[n],z[n],m);
  o.grave=turnInto(a.grave,z.grave,g).map(([x,y])=>[x,y+hop]);
  const im=mixP(a.im,z.im,m)[0],oc=mixP(a.oc,z.oc,m),oh=oc[Math.round(oc.length*.875)];
  for(const[n,t0,to]of LOOSE){const c=ease((T-t0)/.24),f=ease((T-t0-.16)/.36);if(f>=1)continue;const p=a[n],N=p.length-1,home=to==='i'?im:oh;let q;
    if(n[1]==='S'||n==='uL'){const h=N/2*(1-c);q=p.slice(Math.floor(N/2-h),Math.ceil(N/2+h)+1)}else q=p.slice(0,Math.max(2,Math.round(N*(1-c))+1));
    const from=n[1]==='S'||n==='uL'?p[Math.round(N/2)]:p[0],dx=(home[0]-from[0])*f,dy=(home[1]-from[1])*f;if(q.length<2)q=[q[0],[q[0][0]+.1,q[0][1]]]; // a lone point would draw nothing
    o.lines.push({p:q.map(([x,y])=>[x+dx,y+dy]),w:w*(1-.22*c)})}
  return o}
const INKED=[['i'],['b','bh'],['u'],['d','dh'],['o','oh']],MARKS=['dot','grave','acute'];
const fillShape=(h,parts)=>{const p=new Path2D;parts.forEach(q=>{q.forEach(([x,y],i)=>i?p.lineTo(x,y):p.moveTo(x,y));p.closePath()});h.fill(p,'evenodd')};
const paintLetters=(h,o)=>{(o.lines||[]).forEach(({p,w})=>{h.lineWidth=w;h.beginPath();p.forEach(([x,y],i)=>i?h.lineTo(x,y):h.moveTo(x,y));h.stroke()});INKED.forEach(ns=>o[ns[0]]&&fillShape(h,ns.map(n=>o[n])))};
const paintMarks=(h,o,names=MARKS)=>names.forEach(n=>o[n]&&fillShape(h,[o[n]]));
