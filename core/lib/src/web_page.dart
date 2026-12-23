import 'dart:convert';

const _esc = HtmlEscape();

const _style = '''
:root{color-scheme:light dark;--bg:#f6f7f9;--card:#fff;--ink:#14181f;--dim:#5d6675;--line:#dfe3ea;--go:#0b63ce;--on:#fff}
@media(prefers-color-scheme:dark){:root{--bg:#0f1216;--card:#191e25;--ink:#eef1f5;--dim:#9aa5b5;--line:#2b323c;--go:#6aaeff;--on:#08131f}}
*{box-sizing:border-box}body{margin:0;background:var(--bg);color:var(--ink);font:16px/1.5 system-ui,sans-serif}
main{max-width:640px;margin:0 auto;padding:24px 16px 64px}h1{font-size:22px;margin:0 0 4px}h2{font-size:17px;margin:32px 0 8px}
p{margin:0 0 16px;color:var(--dim)}.c{background:var(--card);border:1px solid var(--line);border-radius:12px;padding:14px;margin:0 0 10px}
.r{display:flex;gap:12px;align-items:center;justify-content:space-between}.n{overflow-wrap:anywhere;min-width:0}.s{color:var(--dim);font-size:14px}
pre{white-space:pre-wrap;overflow-wrap:anywhere;font:inherit;margin:0 0 12px;unicode-bidi:plaintext;max-height:50vh;overflow:auto}
button,.b{appearance:none;border:0;border-radius:9px;background:var(--go);color:var(--on);font:600 16px system-ui;padding:11px 16px;min-height:44px;text-decoration:none;display:inline-block;cursor:pointer;flex:none}
button.q{background:transparent;color:var(--go);border:1px solid var(--line)}
input,textarea{width:100%;font:inherit;color:inherit;background:var(--card);border:1px solid var(--line);border-radius:9px;padding:11px}
input:focus-visible,textarea:focus-visible,button:focus-visible,.b:focus-visible{outline:3px solid var(--go);outline-offset:2px}
.a{display:flex;gap:8px;flex-wrap:wrap}progress{width:100%}
''';

String _shell(String title, String body, [String js = '']) =>
    '<!doctype html><html lang="en"><meta charset="utf-8">'
    '<meta name="viewport" content="width=device-width,initial-scale=1">'
    '<title>${_esc.convert(title)}</title><style>$_style</style><main>$body</main>'
    '${js.isEmpty ? '' : '<script>$js</script>'}</html>';

String pinPage(String device, [String? error]) => _shell(
  'Connect to $device',
  '<h1>Connect to ${_esc.convert(device)}</h1><p>Type the 6-digit code shown on that device.</p>'
  '<form method="post" action="/"><input name="pin" inputmode="numeric" autocomplete="off" '
  'maxlength="6" aria-label="6-digit code" autofocus><p role="alert">${error ?? ''}</p>'
  '<button>Open</button></form>',
);

String sharePage(String device, List<Map<String, Object>> items, bool uploads) {
  final files = items.where((i) => !i.containsKey('c')).toList();
  final b = StringBuffer('<h1>${_esc.convert(device)}</h1>');
  b.write(items.isEmpty
      ? '<p>Send something to this device below.</p>'
      : '<p>${items.length} item${items.length == 1 ? '' : 's'} shared with you.</p>');
  b.write('<div id="t"></div>');
  for (final f in files) {
    b.write('<div class="c r"><div class="n">${_esc.convert('${f['n']}')}'
        '<div class="s">${f['s']}</div></div>'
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
const m=/[#&]k=([\w-]+)/.exec(location.hash),K=m?un(m[1]):null;
async function copy(t){try{await navigator.clipboard.writeText(t)}catch(e){const a=document.createElement('textarea');a.value=t;a.style.position='fixed';a.style.opacity=0;document.body.append(a);a.select();a.setSelectionRange(0,t.length);document.execCommand('copy');a.remove()}}
function el(t,c,x){const e=document.createElement(t);if(c)e.className=c;if(x!=null)e.textContent=x;return e}
if(D.length&&!K)$('t').append(el('div','c','Text and passwords only open from the QR code. Scan it to see them.'));
if(K)for(const i of D){const p=open(K,un(i.c));const b=el('div','c');if(!p){b.textContent='This text was damaged on the way. Scan the code again.';$('t').append(b);continue}
const t=td.decode(p),s=i.k==='secret',pre=el('pre','',s?'••••••••':t),a=el('div','a'),cp=el('button','','Copy');if(s)b.append(el('div','s',i.n));pre.dir='auto';
cp.onclick=async()=>{await copy(t);cp.textContent='Copied';setTimeout(()=>cp.textContent='Copy',1500)};a.append(cp);
if(s){const v=el('button','q','Show');v.onclick=()=>{const h=v.textContent==='Show';pre.textContent=h?t:'••••••••';v.textContent=h?'Hide':'Show'};a.append(v)}
if(i.k==='link'&&/^https?:\/\//i.test(t.trim())){const l=el('a','b','Open');l.href=t.trim();l.rel='noreferrer';a.append(l)}
b.append(pre,a);$('t').append(b)}
if($('f'))$('f').onchange=async e=>{for(const f of e.target.files){const r=el('div','s',f.name),p=el('progress');p.max=1;p.value=0;$('u').append(r,p);
await new Promise(ok=>{const x=new XMLHttpRequest;x.open('PUT','up?name='+encodeURIComponent(f.name));x.upload.onprogress=v=>p.value=v.loaded/v.total;
x.onloadend=()=>{p.remove();r.textContent=f.name+(x.status===204?': sent':': did not arrive. Try again.');ok()};x.send(f)})}e.target.value=''};
if($('g')){if(!K)$('tx').remove();else $('g').onclick=async()=>{const t=$('m').value;if(!t)return;let ok=false;try{ok=(await fetch('text',{method:'POST',body:seal(K,te.encode(t))})).ok}catch(e){}
$('v').textContent=ok?'Sent':'Did not arrive. Try again.';if(ok)$('m').value=''}}
''';
