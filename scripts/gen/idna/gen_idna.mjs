
import fs from 'node:fs';
const D = '/tmp/w3-dl/';
const out = process.argv[2];
const ALPH = 'ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/';
function vlq(n) { if (n < 0) throw new Error('neg ' + n); let s=''; do { let d = n & 31; n = Math.floor(n/32); if (n>0) d |= 32; s += ALPH[d]; } while (n>0); return s; }
const zz = n => n >= 0 ? n*2 : -n*2-1;
const hex = s => parseInt(s, 16);
function parseRanges(file, cb) {
  for (const raw of fs.readFileSync(D+file,'utf8').split('\n')) {
    const line = raw.split('#')[0].trim(); if (!line) continue;
    const f = line.split(';').map(x=>x.trim());
    const [a,b] = f[0].split('..'); cb(hex(a), b?hex(b):hex(a), f);
  }
}
// ---- IDNA mapping table: contiguous coverage
const ST = {valid:0, deviation:0, ignored:1, mapped:2, disallowed:3};
const recs = [];
parseRanges('idna/IdnaMappingTable17.txt', (a,b,f) => {
  const st = ST[f[1]]; if (st === undefined) throw new Error('status '+f[1]);
  const map = st===2 ? f[2].split(/\s+/).map(hex) : [];
  recs.push({a,b,st,map});
});
recs.sort((x,y)=>x.a-y.a);
const merged=[];
for (const r of recs) {
  const p = merged[merged.length-1];
  if (p && p.b+1 !== r.a) throw new Error('gap at '+r.a.toString(16));
  if (p && p.st===r.st && r.st!==2) { p.b=r.b; continue; }
  merged.push({...r});
}
if (merged[merged.length-1].b !== 0x10FFFF) throw new Error('coverage');
let idna='';
for (const r of merged) {
  idna += vlq(r.b-r.a+1) + vlq(r.st);
  if (r.st===2) { idna += vlq(r.map.length); let prev=r.a; for (const c of r.map) { idna += vlq(zz(c-prev)); prev=c; } }
}
// ---- UnicodeData: ccc, canonical decomposition, marks
const ccc = new Map(), decomp=[], marks=new Set();
const ud = fs.readFileSync(D+'ucd/UnicodeData.txt','utf8').split('\n').filter(Boolean).map(l=>l.split(';'));
for (let i=0;i<ud.length;i++) {
  const f=ud[i]; const cp=hex(f[0]);
  let last=cp;
  if (f[1].endsWith(', First>')) { last=hex(ud[i+1][0]); i++; }
  for (let c=cp;c<=last;c++) {
    if (+f[3]) ccc.set(c,+f[3]);
    if (f[2][0]==='M') marks.add(c);
  }
  if (f[5] && !f[5].startsWith('<')) decomp.push([cp, f[5].split(' ').map(hex)]);
}
const excl=new Set();
parseRanges('ucd/DerivedNormalizationProps.txt',(a,b,f)=>{ if (f[1]==='Full_Composition_Exclusion') for(let c=a;c<=b;c++) excl.add(c); });
let dec=''; let prev=0;
for (const [cp, m] of decomp) {
  if (m.length>2) throw new Error('decomp len');
  dec += vlq(cp-prev) + vlq((m.length-1)*2 + (excl.has(cp)?1:0)); prev=cp;
  for (const c of m) dec += vlq(zz(c-cp));
}
// generic contiguous range table from a value function over all code points
function rangeTable(val) {
  let s='', start=0, cur=val(0);
  for (let c=1;c<=0x110000;c++) { const v = c===0x110000 ? -1 : val(c); if (v!==cur) { s += vlq(c-start)+vlq(cur); start=c; cur=v; } }
  return s;
}
const cccS = rangeTable(c=>ccc.get(c)||0);
const markS = rangeTable(c=>marks.has(c)?1:0);
// Bidi: 0 L,1 R,2 AL,3 AN,4 EN,5 ES,6 CS,7 ET,8 ON,9 BN,10 NSM,11 other (B,S,WS,LRE,...)
const BID={L:0,R:1,AL:2,AN:3,EN:4,ES:5,CS:6,ET:7,ON:8,BN:9,NSM:10};
const bidi=new Map();
parseRanges('ucd/extracted/../DerivedBidiClass.txt'.replace('extracted/../',''),(a,b,f)=>{ const v = BID[f[1]] ?? 11; for(let c=a;c<=b;c++) bidi.set(c,v); });
const bidiS = rangeTable(c=>bidi.has(c)?bidi.get(c):0);
// Joining type: 0 none (U/C), 1 L, 2 D, 3 R, 4 T
const JT={L:1,D:2,R:3,T:4};
const jt=new Map();
parseRanges('ucd/DerivedJoiningType.txt',(a,b,f)=>{ const v=JT[f[1]]; if(v) for(let c=a;c<=b;c++) jt.set(c,v); });
const jtS = rangeTable(c=>jt.get(c)||0);
function lit(name, doc, s) {
  const lines=[]; for (let i=0;i<s.length;i+=76) lines.push('  #|'+s.slice(i,i+76));
  return '///|\n/// '+doc+'\nlet '+name+' : String =\n'+lines.join('\n')+'\n';
}
const header = String.raw`/// - **Overlay**: pure-data — Unicode 17.0 tables for IDNA (Net domain names and Http Url hosts): UTS #46 mapping, NFC (canonical decompositions, combining classes, composition exclusions), General_Category=Mark, Bidi_Class and Joining_Type.
///|
// GENERATED from Unicode 17.0.0 data (the version Node 26 / ada 4.0 use):
// idna/IdnaMappingTable.txt, ucd/UnicodeData.txt,
// ucd/DerivedNormalizationProps.txt (Full_Composition_Exclusion),
// ucd/extracted/DerivedBidiClass.txt, ucd/extracted/DerivedJoiningType.txt.
// Do not edit by hand. Encoding: every value is an unsigned base-64 VLQ
// (alphabet A-Za-z0-9+/, 5 data bits per digit, bit 5 = continuation);
// "signed" values are zigzag-encoded. See idna.mbt for the decoders.
`;
const body = [header,
 lit('idna_mapping_data','UTS #46 mapping: contiguous ranges (length, status 0 valid/deviation, 1 ignored, 2 mapped, 3 disallowed); mapped ranges add (count, signed deltas: first from the range start, then from the previous code point).', idna),
 lit('idna_decomposition_data','Canonical decompositions: (code point delta, (length - 1) * 2 + Full_Composition_Exclusion, signed deltas from the code point); Hangul syllables are algorithmic.', dec),
 lit('idna_ccc_data','Canonical_Combining_Class: contiguous ranges (length, class).', cccS),
 lit('idna_mark_data','General_Category=Mark: contiguous ranges (length, 1 when a mark).', markS),
 lit('idna_bidi_data','Bidi_Class: contiguous ranges (length, 0 L, 1 R, 2 AL, 3 AN, 4 EN, 5 ES, 6 CS, 7 ET, 8 ON, 9 BN, 10 NSM, 11 other).', bidiS),
 lit('idna_joining_data','Joining_Type: contiguous ranges (length, 0 other, 1 L, 2 D, 3 R, 4 T).', jtS),
].join('\n');
fs.writeFileSync(out, body);
console.log(JSON.stringify({idna:idna.length, dec:dec.length, ccc:cccS.length, mark:markS.length, bidi:bidiS.length, jt:jtS.length, ranges:merged.length, decomp:decomp.length, total: body.length}));
