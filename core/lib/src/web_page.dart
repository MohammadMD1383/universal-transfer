import 'dart:convert';

const _esc = HtmlEscape();

/// The same colours and movement as the app: blue leaves, amber arrives.
const _style = '''
:root{color-scheme:light dark;--bg:#edf3f5;--card:#fff;--ink:#10212a;--dim:#475b66;--line:#d5e0e5;--go:#00587a;--on:#fff;--in:#f5ab23}
@media(prefers-color-scheme:dark){:root{--bg:#0b161b;--card:#14232a;--ink:#e4edf1;--dim:#a3b7c1;--line:#30464f;--go:#7fd0f7;--on:#00344a;--in:#ffc25c}}
*{box-sizing:border-box}body{margin:0;background:var(--bg);color:var(--ink);font:16px/1.5 Rubik,system-ui,sans-serif}
main{max-width:640px;margin:0 auto;padding:28px 16px 64px}h1{font-size:28px;line-height:1.2;letter-spacing:-.02em;margin:0 0 6px;overflow-wrap:anywhere}h2{font-size:18px;margin:32px 0 10px}
p{margin:0 0 18px;color:var(--dim)}.c{background:var(--card);border-radius:20px;padding:16px 18px;margin:0 0 12px}
.r{display:flex;gap:12px;align-items:center;justify-content:space-between}.n{overflow-wrap:anywhere;min-width:0}.s{color:var(--dim);font-size:14px}
pre{white-space:pre-wrap;overflow-wrap:anywhere;font:inherit;margin:0 0 12px;unicode-bidi:plaintext;max-height:50vh;overflow:auto}
button,.b{appearance:none;border:0;border-radius:22px;background:var(--go);color:var(--on);font:600 16px Rubik,system-ui,sans-serif;padding:11px 20px;min-height:44px;text-decoration:none;display:inline-block;cursor:pointer;flex:none}
button.q{background:transparent;color:var(--go);box-shadow:inset 0 0 0 1px var(--line)}
input,textarea{width:100%;font:inherit;color:inherit;background:var(--card);border:1px solid var(--line);border-radius:14px;padding:12px}
input:focus-visible,textarea:focus-visible,button:focus-visible,.b:focus-visible{outline:3px solid var(--go);outline-offset:2px}
.a{display:flex;gap:8px;flex-wrap:wrap}progress{appearance:none;display:block;width:100%;height:8px;border:0;border-radius:4px;overflow:hidden;background:var(--line)}
progress::-webkit-progress-bar{background:var(--line)}progress::-webkit-progress-value{background:var(--go);border-radius:4px}progress::-moz-progress-bar{background:var(--go);border-radius:4px}
.w{height:26px;width:132px;margin:0 0 18px;background:radial-gradient(circle,var(--line) 2px,transparent 2.5px) 0 50%/12px 12px repeat-x}
.w i{display:block;width:26px;height:26px;border-radius:9px;background:var(--in)}
@media(prefers-reduced-motion:no-preference){button,.b{transition:transform .18s cubic-bezier(.2,1.6,.4,1)}button:active,.b:active{transform:scale(.95)}
progress::-webkit-progress-value{transition:width .2s linear}
.c,main>.b{animation:up .4s cubic-bezier(.05,.7,.1,1) backwards}.c:nth-of-type(3){animation-delay:.05s}.c:nth-of-type(4){animation-delay:.1s}.c:nth-of-type(n+5){animation-delay:.15s}
@keyframes up{from{opacity:0;transform:translateY(16px)}}
.w i{animation:go 2.6s cubic-bezier(.6,0,.2,1) 3 forwards}@keyframes go{from{transform:none}60%,to{transform:translateX(106px)}}}
@media(prefers-reduced-motion:reduce){.w i{margin-left:106px}}
''';

String _shell(String title, String body, [String js = '']) =>
    '<!doctype html><html lang="en"><meta charset="utf-8">'
    '<meta name="viewport" content="width=device-width,initial-scale=1">'
    '<title>${_esc.convert(title)}</title><style>$_style</style><main><div class="w" aria-hidden="true"><i></i></div>$body</main>'
    '${js.isEmpty ? '' : '<script>$js</script>'}</html>';

String pinPage(String device, [String? error]) => _shell(
  'Connect to $device',
  '<h1>Connect to ${_esc.convert(device)}</h1><p>Type the 6-digit code shown on that device.</p>'
  '<form method="post" action="/"><input name="pin" inputmode="numeric" autocomplete="off" '
  'maxlength="6" aria-label="6-digit code" autofocus><p role="alert">${error ?? ''}</p>'
  '<button>Open</button></form>',
);

bool isApk(String name) => name.toLowerCase().endsWith('.apk');

const _install = '<div class="s">For Android. Open it after the download. The phone may first ask you to allow installing.</div>';

/// The page. Text is not in it readably: the script opens it.
String sharePage(String device, List<Map<String, Object>> items, bool uploads) {
  final files = items.where((i) => !i.containsKey('c')).toList();
  final b = StringBuffer('<h1>${_esc.convert(device)}</h1>');
  b.write(items.isEmpty
      ? '<p>Send something to this device below.</p>'
      : '<p>${items.length} item${items.length == 1 ? '' : 's'} shared with you.</p>');
  b.write('<div id="t"></div>');
  for (final f in files) {
    b.write('<div class="c r"><div class="n">${_esc.convert('${f['n']}')}'
        '<div class="s">${f['s']}</div>${isApk('${f['n']}') ? _install : ''}</div>'
        '<a class="b" href="f/${f['i']}" download>Download</a></div>');
  }
  if (files.length > 1) b.write('<a class="b" href="all.zip" download>Download all as ZIP</a>');
  if (uploads) {
    b.write('<h2>Send to ${_esc.convert(device)}</h2><div class="c"><input id="f" type="file" multiple aria-label="Choose files">'
        '<div id="u" role="status"></div></div><div class="c" id="tx"><textarea id="m" rows="3" dir="auto" aria-label="Text to send"></textarea>'
        '<div class="a"><button id="g">Send text</button></div><div id="v" role="status"></div></div>');
  }
  final data = jsonEncode(items.where((i) => i.containsKey('c')).toList())
      .replaceAll('<', r'\u003c');
  return _shell(device, b.toString(), 'const D=$data;$_js');
}

/// Decrypts text in the page. Browsers switch off their own crypto on plain
/// HTTP pages, so ChaCha20-Poly1305 (RFC 8439) is included here.
const _js = r'''
const te=new TextEncoder,td=new TextDecoder,$=i=>document.getElementById(i);
const un=s=>Uint8Array.from(atob(s.replace(/-/g,'+').replace(/_/g,'/')),c=>c.charCodeAt(0));
function block(k,n,c){const s=new Uint32Array(16),v=new DataView(k.buffer,k.byteOffset),w=new DataView(n.buffer,n.byteOffset);
s.set([0x61707865,0x3320646e,0x79622d32,0x6b206574]);for(let i=0;i<8;i++)s[4+i]=v.getUint32(i*4,true);s[12]=c;for(let i=0;i<3;i++)s[13+i]=w.getUint32(i*4,true);
const x=s.slice(),r=(a,b)=>a<<b|a>>>32-b,q=(a,b,c,d)=>{x[a]+=x[b];x[d]=r(x[d]^x[a],16);x[c]+=x[d];x[b]=r(x[b]^x[c],12);x[a]+=x[b];x[d]=r(x[d]^x[a],8);x[c]+=x[d];x[b]=r(x[b]^x[c],7)};
for(let i=0;i<10;i++){q(0,4,8,12);q(1,5,9,13);q(2,6,10,14);q(3,7,11,15);q(0,5,10,15);q(1,6,11,12);q(2,7,8,13);q(3,4,9,14)}
const o=new Uint8Array(64),d=new DataView(o.buffer);for(let i=0;i<16;i++)d.setUint32(i*4,x[i]+s[i],true);return o}
function xor(k,n,m){const o=new Uint8Array(m.length);for(let i=0;i<m.length;i+=64){const b=block(k,n,1+i/64);for(let j=0;j<64&&i+j<m.length;j++)o[i+j]=m[i+j]^b[j]}return o}
function num(b){let x=0n;for(let i=b.length-1;i>=0;i--)x=x<<8n|BigInt(b[i]);return x}
function mac(k,n,c){const t=block(k,n,0),P=(1n<<130n)-5n,r=num(t.slice(0,16))&0x0ffffffc0ffffffc0ffffffc0fffffffn,z=num(t.slice(16,32)),pad=(16-c.length%16)%16,m=new Uint8Array(c.length+pad+16);
m.set(c);new DataView(m.buffer).setUint32(c.length+pad+8,c.length,true);let a=0n;for(let i=0;i<m.length;i+=16)a=(a+num(m.slice(i,i+16))+(1n<<128n))*r%P;a=a+z&(1n<<128n)-1n;
const o=new Uint8Array(16);for(let i=0;i<16;i++){o[i]=Number(a&255n);a>>=8n}return o}
function open(k,d){const n=d.slice(0,12),c=d.slice(12,-16),t=d.slice(-16);return mac(k,n,c).every((x,i)=>x===t[i])?xor(k,n,c):null}
function seal(k,m){const n=new Uint8Array(12);crypto.getRandomValues(n);const c=xor(k,n,m),t=mac(k,n,c),o=new Uint8Array(28+c.length);o.set(n);o.set(c,12);o.set(t,12+c.length);return o}
// X25519 (RFC 7748), for people who typed the address and so have no key yet.
function dh(k,u){const P=(1n<<255n)-19n,M=x=>((x%P)+P)%P;let e=num(k)&~7n&(1n<<255n)-1n|1n<<254n,x1=num(u)&(1n<<255n)-1n,x2=1n,z2=0n,x3=x1,z3=1n,s=0n;
for(let t=254n;t>=0n;t--){const b=e>>t&1n;if(s^b){[x2,x3]=[x3,x2];[z2,z3]=[z3,z2]}s=b;const A=x2+z2,AA=A*A%P,B=M(x2-z2),BB=B*B%P,E=M(AA-BB),C=x3+z3,D=M(x3-z3),F=D*A%P,G=C*B%P;
x3=(F+G)*(F+G)%P;z3=x1*M(F-G)*M(F-G)%P;x2=AA*BB%P;z2=E*(AA+121665n*E%P)%P}if(s){x2=x3;z2=z3}
let r=1n,b=z2,n=P-2n;while(n){if(n&1n)r=r*b%P;b=b*b%P;n>>=1n}let o=x2*r%P;const q=new Uint8Array(32);for(let i=0;i<32;i++){q[i]=Number(o&255n);o>>=8n}return q}
const h=/[#&]k=([\w-]+)/.exec(location.hash);let K=h?un(h[1]):null;
async function agree(){const a=new Uint8Array(32),n=new Uint8Array(32);crypto.getRandomValues(a);n[0]=9;
const j=await(await fetch('key',{method:'POST',body:dh(a,n)})).json();K=block(dh(a,un(j.p)),new Uint8Array(12),1).slice(0,32);return j.d}
async function copy(t){try{await navigator.clipboard.writeText(t)}catch(e){const a=document.createElement('textarea');a.value=t;a.style.position='fixed';a.style.opacity=0;document.body.append(a);a.select();a.setSelectionRange(0,t.length);document.execCommand('copy');a.remove()}}
function el(t,c,x){const e=document.createElement(t);if(c)e.className=c;if(x!=null)e.textContent=x;return e}
const fa=(t,k)=>[...t.replace(/\r/g,'').replace(/\n[ \t]/g,'').matchAll(new RegExp('^(?:item\\d+\\.)?'+k+'(?:;[^:\\n]*)?:(.*)$','gim'))].map(m=>m[1].replace(/\\n/gi,'\n').replace(/\\(.)/g,'$1').trim()).filter(x=>x),f1=(t,k)=>fa(t,k)[0]||'';
function readable(k,t){if(k==='location'){const g=/^geo:(-?[\d.]+),(-?[\d.]+)(?:\?q=[^(]*\((.*)\))?/i.exec(t);if(g){let n='';try{n=decodeURIComponent(g[3]||'')}catch(e){}const c=+g[1]+', '+ +g[2];return[n?n+'\n\u2066'+c+'\u2069':c,c]}}
if(k==='event'){t=t.slice(Math.max(0,t.indexOf('BEGIN:VEVENT')));const d=/^(\d{4})(\d\d)(\d\d)(?:T(\d\d)(\d\d)\d\d(Z?))?/.exec(f1(t,'DTSTART'));let w='';if(d){const a=[+d[1],d[2]-1,+d[3],+(d[4]||0),+(d[5]||0)];w=(d[6]?new Date(Date.UTC(...a)):new Date(...a)).toLocaleString([],d[4]?{dateStyle:'full',timeStyle:'short'}:{dateStyle:'full'})}
const v=[f1(t,'SUMMARY'),w,f1(t,'LOCATION')].filter(x=>x).join('\n');if(v)return[v,v]}
if(k==='contact'){const v=[f1(t,'FN'),...fa(t,'ORG')],w=['TEL','EMAIL','URL'].flatMap(x=>fa(t,x)),j=l=>l.filter(x=>x).join('\n');if(j([...v,...w]))return[j([...v,...w.map(x=>'\u2066'+x+'\u2069')]),j([...v,...w])]}
if(k==='wifi'){const g=/[:;]P:((?:\\.|[^;\\])*)/.exec(t);if(g){const w=g[1].replace(/\\(.)/g,'$1');return[w,w]}}return[t,t]}
function show(D){for(const i of D){const p=open(K,un(i.c));const b=el('div','c');if(!p){b.textContent='This text was damaged on the way. Scan the code again.';$('t').append(b);continue}
let t=td.decode(p);const lg=i.k==='login'?JSON.parse(t):null,s=i.k==='secret'||!!lg||i.k==='wifi';if(lg)t=lg.password;const raw=t,[see,use]=readable(i.k,t);t=use;const pre=el('pre','',s?'••••••••':see),a=el('div','a'),cp=el('button','',s?'Copy password':'Copy');const cl=cp.textContent;if(s)b.append(el('div','s',i.k==='wifi'?'Wi-Fi: '+i.n:i.n));if(lg&&lg.user){const u=el('div','r'),x=el('button','q','Copy user name');u.append(el('div','n',lg.user),x);x.onclick=()=>copy(lg.user);b.append(u)}pre.dir='auto';
cp.onclick=async()=>{await copy(t);cp.textContent='Copied';setTimeout(()=>cp.textContent=cl,1500)};a.append(cp);
if(s){const v=el('button','q','Show');v.onclick=()=>{const h=v.textContent==='Show';pre.textContent=h?t:'••••••••';v.textContent=h?'Hide':'Show'};a.append(v)}
if(i.k==='location'){const g=/^geo:(-?[\d.]+),(-?[\d.]+)/i.exec(raw);if(g){const l=el('a','b','Open in maps');l.href='https://www.openstreetmap.org/?mlat='+g[1]+'&mlon='+g[2]+'#map=16/'+g[1]+'/'+g[2];l.rel='noreferrer';a.append(l)}}
if(i.k==='event'||i.k==='contact'){const l=el('a','b',i.k==='event'?'Add to calendar':'Save contact');l.href=URL.createObjectURL(new Blob([p],{type:i.k==='event'?'text/calendar':'text/vcard'}));l.download=i.k==='event'?'event.ics':'contact.vcf';a.append(l)}
if(i.k==='link'&&/^https?:\/\//i.test(t.trim())){const l=el('a','b','Open');l.href=t.trim();l.rel='noreferrer';a.append(l)}
b.append(pre,a);$('t').append(b)}}
if(K)show(D);else agree().then(show).catch(()=>{if(D.length)$('t').append(el('div','c','The text could not be opened. Load this page again.'))});
async function ask(l){try{const r=await fetch('ask',{method:'POST',body:JSON.stringify(l)});return r.ok?await r.text():null}catch(e){return null}}
if($('f'))$('f').onchange=async e=>{const all=[...e.target.files];if(!all.length)return;const w=el('div','s','Waiting for the other person to accept');$('u').append(w);
const g=await ask(all.map(f=>({n:f.name,s:f.size})));if(g==null){w.textContent='Not accepted.';e.target.value='';return}w.remove();for(const f of all){const r=el('div','s',f.name),p=el('progress');p.max=1;p.value=0;$('u').append(r,p);
await new Promise(ok=>{const x=new XMLHttpRequest;x.open('PUT','up?g='+g+'&name='+encodeURIComponent(f.name));x.upload.onprogress=v=>p.value=v.loaded/v.total;
x.onloadend=()=>{p.remove();r.textContent=f.name+(x.status===204?': sent':': did not arrive. Try again.');ok()};x.send(f)})}e.target.value=''};
if($('g'))$('g').onclick=async()=>{const t=$('m').value;if(!t)return;const v=$('v');v.textContent='Waiting for the other person to accept';let ok=false;const b=te.encode(t),g=await ask([{n:'Text',s:b.length}]);if(g==null){v.textContent='Not accepted.';return}
try{ok=(await fetch('text?g='+g,{method:'POST',body:seal(K,b)})).ok}catch(e){}
v.textContent=ok?'Sent':'Did not arrive. Try again.';if(ok)$('m').value=''}
''';
