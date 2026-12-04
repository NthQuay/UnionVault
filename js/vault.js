// ── Vault: private vows, one passphrase-locked box per partner ──────────────
// Vows are encrypted in the browser (WebCrypto) before they are saved. A random data key
// encrypts the drafts; that key is wrapped twice (passphrase + recovery key). The server only
// ever holds ciphertext plus a plain word count. Nothing here touches STATE or localStorage.
const _VLT_BOXES=[
  {id:'ivory-posy',name:"Ivory & Baby's Breath"},{id:'walnut-olive',name:'Walnut & Olive'},
  {id:'ivory-lace',name:'Ivory Lace'},{id:'heart-seal',name:'Heart Seal'},
  {id:'ivory-heirloom',name:'Ivory Heirloom'},{id:'leather-compass',name:'Leather & Compass'}
];
const _VLT_WPM=130, _VLT_IDLE_MS=10*60*1000, _VLT_ALPHA='ABCDEFGHJKMNPQRSTUVWXYZ23456789';
const VLT={rows:{},loaded:false,loading:false,failed:false,view:'hub',p:1,keys:{},data:{},cur:{},setup:{},err:'',idle:null,saveT:{},status:''};
const _vte=new TextEncoder(), _vtd=new TextDecoder();

// ── crypto helpers ──
function _vb64(buf){ const b=new Uint8Array(buf); let s=''; for(let i=0;i<b.length;i++) s+=String.fromCharCode(b[i]); return btoa(s); }
function _vunb64(s){ const b=atob(s), u=new Uint8Array(b.length); for(let i=0;i<b.length;i++) u[i]=b.charCodeAt(i); return u; }
function _vrand(n){ return _vb64(crypto.getRandomValues(new Uint8Array(n))); }
async function _vkdf(secret,saltB64,iters){
  const base=await crypto.subtle.importKey('raw',_vte.encode(secret),'PBKDF2',false,['deriveKey']);
  return crypto.subtle.deriveKey({name:'PBKDF2',salt:_vunb64(saltB64),iterations:iters,hash:'SHA-256'},base,{name:'AES-GCM',length:256},false,['encrypt','decrypt']);
}
async function _vseal(key,bytes){ const iv=crypto.getRandomValues(new Uint8Array(12)); const ct=await crypto.subtle.encrypt({name:'AES-GCM',iv},key,bytes); return _vb64(iv)+'.'+_vb64(ct); }
async function _vopen(key,str){ const a=String(str).split('.'); return new Uint8Array(await crypto.subtle.decrypt({name:'AES-GCM',iv:_vunb64(a[0])},key,_vunb64(a[1]))); }
const _vPassKey=(pass,salt)=>_vkdf(pass,salt,250000);
const _vRecKey=(rec,salt)=>_vkdf(_vNormRec(rec),salt,100000);
function _vNormRec(s){ return String(s||'').toUpperCase().replace(/[^A-Z0-9]/g,''); }
function _vNewRecovery(){
  let out=''; const lim=256-(256%_VLT_ALPHA.length);
  while(out.length<20){ const b=crypto.getRandomValues(new Uint8Array(32)); for(const x of b){ if(x<lim && out.length<20) out+=_VLT_ALPHA[x%_VLT_ALPHA.length]; } }
  return out.match(/.{5}/g).join('-');
}
async function _vImportData(raw){ return crypto.subtle.importKey('raw',raw,{name:'AES-GCM'},true,['encrypt','decrypt']); }

// ── words / read-aloud ──
function _vWords(t){ return (String(t||'').trim().match(/\S+/g)||[]).length; }
function _vSecs(w){
  const secs=Math.max(1,Math.round(w/_VLT_WPM*60)), m=Math.floor(secs/60), r=secs%60;
  return m?(m+' min'+(r?' '+r+' sec':'')):(secs+' sec');
}
function _vFmt(w){
  if(!w) return '0 words';
  return w+' word'+(w===1?'':'s')+' · about '+_vSecs(w)+' to read aloud';
}
function _vCounts(d){
  const s=d.drafts.find(x=>x.sealed);
  if(s) return {wc:_vWords(s.text),kind:'sealed'};
  const l=[...d.drafts].sort((a,b)=>(b.updated||0)-(a.updated||0))[0];
  return {wc:l?_vWords(l.text):0,kind:'latest'};
}

// ── names / data ──
function _vNames(){ const e=(typeof STATE!=='undefined'&&STATE.event)||{}; return [e.partner1||'Partner 1',e.partner2||'Partner 2']; }
function _vName(p){ return _escHtml(_vNames()[p-1]); }
function _vToast(m,t){ if(typeof showToast==='function') showToast(m,t||'success'); }
async function _vLoad(force){
  if(!_sbSession) return;
  if(VLT.loading || (VLT.loaded && !force)) return;
  VLT.loading=true;
  const r=await _sbSelect('vault_boxes','select=*&user_id=eq.'+_sbSession.user.id);
  VLT.loading=false;
  if(r===null){ VLT.failed=true; }
  else { VLT.failed=false; VLT.loaded=true; VLT.rows={}; r.forEach(x=>{ VLT.rows[x.partner]=x; }); }
  if(_currentPage==='vault') _vRender();
  _vaultDashFill();
}
async function _vPersist(row){
  row.updated_at=new Date().toISOString();
  const ok=await _sbUpsert('vault_boxes',[row],'user_id,partner');
  if(ok) VLT.rows[row.partner]=row;
  return ok;
}
function _vSnapshotSave(p){
  // Snapshot synchronously so a lock/leave right after cannot lose the last keystrokes.
  const key=VLT.keys[p], d=VLT.data[p], row=VLT.rows[p];
  if(!key||!d||!row) return Promise.resolve(true);
  const json=JSON.stringify(d), c=_vCounts(d), n=d.drafts.length;
  return (async()=>{
    const cipher=await _vseal(key.data,_vte.encode(json));
    const ok=await _vPersist(Object.assign({},row,{cipher:cipher,word_count:c.wc,count_kind:c.kind,draft_count:n}));
    VLT.status=ok?'Saved · encrypted':'Could not save, will retry';
    const el=document.getElementById('vlt-status'); if(el) el.textContent=VLT.status;
    return ok;
  })();
}
function _vQueueSave(p){
  clearTimeout(VLT.saveT[p]);
  VLT.status='Saving…'; const el=document.getElementById('vlt-status'); if(el) el.textContent=VLT.status;
  VLT.saveT[p]=setTimeout(()=>_vSnapshotSave(p),1200);
}
function _vClearP(p){ clearTimeout(VLT.saveT[p]); delete VLT.keys[p]; delete VLT.data[p]; delete VLT.cur[p]; }
function _vaultLeave(){
  // Called on every navigation away: save (snapshot is taken synchronously) then forget the keys.
  [1,2].forEach(p=>{ if(VLT.keys[p]){ clearTimeout(VLT.saveT[p]); _vSnapshotSave(p); _vClearP(p); } });
  clearTimeout(VLT.idle); VLT.view='hub';
}
function _vIdleReset(){
  clearTimeout(VLT.idle);
  if(!VLT.keys[1]&&!VLT.keys[2]) return;
  VLT.idle=setTimeout(async()=>{ await _vLockAll(true); },_VLT_IDLE_MS);
}
async function _vLockAll(auto){
  await Promise.all([1,2].filter(p=>VLT.keys[p]).map(p=>{ clearTimeout(VLT.saveT[p]); return _vSnapshotSave(p); }));
  [1,2].forEach(_vClearP); VLT.view='hub'; VLT.err='';
  if(_currentPage==='vault') _vRender();
  if(auto) _vToast('Vault locked after a period of inactivity.','info');
}

// ── page ──
function renderVault(c,actions){
  VLT.view = VLT.keys[VLT.p] && VLT.view==='write' ? 'write' : 'hub';
  VLT.err=''; VLT.setup={};
  if(_sbSession) _vLoad();
  _vRender();
}
function _vRender(){
  const c=document.getElementById('main-content'); if(!c||_currentPage!=='vault') return;
  const f=document.activeElement, keep=f&&f.id&&f.closest&&f.closest('#vlt-root')?{id:f.id,s:f.selectionStart,e:f.selectionEnd}:null;
  let h;
  if(!_sbSession) h=_vGate('Sign in to use the Vault','Your vows are encrypted on your device and saved to your account, so you need to be signed in.');
  else if(VLT.failed) h=_vGate('Could not reach the Vault','Check your connection and try again.','<button class="btn btn-primary" onclick="VLT.failed=false;_vLoad(true)">Try again</button>');
  else if(!VLT.loaded) h=_vGate('Opening the Vault…','');
  else h={hub:_vHub,setup:_vSetup,unlock:_vUnlock,forgot:_vForgot,change:_vChange,write:_vWrite}[VLT.view]();
  c.innerHTML='<div class="vlt" id="vlt-root" onkeydown="_vIdleReset()" onpointerdown="_vIdleReset()">'+h+'</div>';
  if(keep){ const el=document.getElementById(keep.id); if(el){ el.focus(); try{ el.setSelectionRange(keep.s,keep.e); }catch(_){} } }
}
function _vGate(t,s,extra){ return `<div class="vlt-panel"><h3>${t}</h3><p>${s}</p>${extra||''}</div>`; }
const _vImg=(b,a)=>`<img src="/assets/vault/box-${b}.webp" alt="${_escHtml(a||'')}" loading="lazy">`;
const _vI={back:'<svg width="17" height="17" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="1.8" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true"><path d="M15 5l-7 7 7 7"/></svg>',dl:'<svg width="17" height="17" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="1.8" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true"><path d="M12 4v11M7 11l5 5 5-5M5 20h14"/></svg>',pr:'<svg width="17" height="17" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="1.8" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true"><path d="M7 9V4h10v5M7 17H5v-6h14v6h-2M7 14h10v6H7z"/></svg>',box:'<svg width="17" height="17" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="1.8" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true"><rect x="3" y="9" width="18" height="11" rx="2"/><path d="M3 13h18M12 9V4"/></svg>',del:'<svg width="17" height="17" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="1.8" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true"><path d="M4 7h16M9 7V4h6v3M6 7l1 13h10l1-13"/></svg>'};
const _vLOCK='<svg width="16" height="16" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="1.9" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true"><rect x="4" y="10" width="16" height="11" rx="2"/><path d="M8 10V7a4 4 0 0 1 8 0v3"/></svg>';
const _vNOTE='Vows are encrypted on your device with your passphrase before they are saved. We cannot read them and we cannot reset the passphrase, so choose one you will remember.';

function _vHub(){
  const n=_vNames();
  const card=p=>{
    const r=VLT.rows[p], open=!!VLT.keys[p];
    const sub=!r?'Not set up yet':(r.word_count?(r.count_kind==='sealed'?'Sealed version':'Latest draft'):'Locked');
    const acts=!r?`<button class="btn btn-primary" onclick="VLT_.startSetup(${p})">Set up ${_escHtml(n[p-1])}'s box</button>`
      :open?`<button class="btn btn-primary" onclick="VLT_.openBox(${p})">Open</button><button class="btn btn-outline" onclick="VLT_.lockOne(${p})">Lock</button>`
      :`<button class="btn btn-primary" onclick="VLT_.askUnlock(${p})">Unlock</button>`;
    return `<div class="vlt-card"><div class="vlt-st">${_vImg(r?r.box:'heart-seal',r?'Locked box':'')}</div><div class="vlt-ct"><div class="vlt-tx"><div class="who">${_escHtml(n[p-1])}</div><div class="sub">${sub}</div></div><div class="acts">${acts}</div></div></div>`;
  };
  let cmp='';
  const a=VLT.rows[1], b=VLT.rows[2];
  if(a||b){
    const w1=a?a.word_count:0, w2=b?b.word_count:0, mx=Math.max(w1,w2,1);
    const bar=(nm,w,has)=>`<div class="vlt-bar"><span>${_escHtml(nm)}</span><i style="width:${has?Math.max(3,Math.round(w/mx*100)):0}%"></i><b>${has?w:'–'}${has&&w?`<small>${_vSecs(w)}</small>`:''}</b></div>`;
    cmp=`<div class="vlt-compare"><div class="k">Word count, side by side</div>${bar(n[0],w1,!!a)}${bar(n[1],w2,!!b)}<div class="vlt-apart">${a&&b?(w1===w2?'Exactly the same length.':Math.abs(w1-w2)+' words apart.'):'Waiting for the other box.'} Only counts are shown, never the vows.</div></div>`;
  }
  return `<p class="vlt-lede">A locked box for each of you. Write your vows, keep as many drafts as you like, and nobody else can read them, not even us.</p><div class="vlt-grid">${card(1)}${card(2)}</div>${cmp}<p class="vlt-note">${_vLOCK}<span>${_vNOTE}</span></p>`;
}
function _vSetup(){
  const p=VLT.p, s=VLT.setup, nm=_vName(p);
  if(s.step===3) return `<div class="vlt-panel"><div class="vlt-steps">Step 3 of 3</div><h3>Your recovery key</h3><p>If you forget your passphrase, this key is the only way back in. Write it down or save it somewhere safe. It is shown once.</p><div class="vlt-rec" id="vlt-rec">${s.rec}</div><div class="vlt-row"><button class="btn btn-outline btn-sm" onclick="VLT_.copyRec()">Copy</button></div><label class="vlt-check"><input type="checkbox" id="vlt-saved" onchange="document.getElementById('vlt-go').disabled=!this.checked"> <span>I have saved my recovery key.</span></label><div class="vlt-err">${VLT.err}</div><div class="vlt-row"><button class="btn btn-primary" id="vlt-go" disabled onclick="VLT_.finishSetup()">Open my vault</button></div></div>`;
  if(s.step===2) return `<div class="vlt-panel">${_vImg(s.box,'')}<div class="vlt-steps">Step 2 of 3</div><h3>Choose a passphrase</h3><p>${nm}, this opens your box. At least 8 characters. Something you will remember, not something others could guess.</p><input class="form-input" id="vlt-p1" type="password" autocomplete="new-password" placeholder="Passphrase" value="${_escHtml(s.pass||'')}"><input class="form-input" id="vlt-p2" type="password" autocomplete="new-password" placeholder="Repeat passphrase" onkeydown="if(event.key==='Enter')VLT_.makeBox()"><div class="vlt-err">${VLT.err}</div><div class="vlt-row"><button class="btn btn-outline" onclick="VLT_.setupStep(1)">Back</button><button class="btn btn-primary" onclick="VLT_.makeBox()" id="vlt-mk">Create my box</button></div></div>`;
  return `<div class="vlt-panel" style="max-width:600px"><div class="vlt-steps">Step 1 of 3</div><h3>Choose ${nm}'s box</h3><p>Pick the box your vows will live in. You can change it later.</p>${_vPicker(s.box||'heart-seal','VLT_.pickBox')}<div class="vlt-row"><button class="btn btn-outline" onclick="VLT_.home()">Cancel</button><button class="btn btn-primary" onclick="VLT_.setupStep(2)">Continue</button></div></div>`;
}
function _vPicker(sel,fn){
  return '<div class="vlt-pick">'+_VLT_BOXES.map(b=>`<button class="vlt-tile${b.id===sel?' on':''}" onclick="${fn}('${b.id}')" aria-pressed="${b.id===sel}">${_vImg(b.id,b.name)}<span>${_escHtml(b.name)}</span></button>`).join('')+'</div>';
}
function _vUnlock(){
  const p=VLT.p, r=VLT.rows[p];
  return `<div class="vlt-panel">${_vImg(r.box,'Locked box')}<h3>${_vName(p)}'s box</h3><p>Enter your passphrase to open it.</p><input class="form-input" id="vlt-pw" type="password" autocomplete="current-password" placeholder="Passphrase" onkeydown="if(event.key==='Enter')VLT_.unlock()"><div class="vlt-err">${VLT.err}</div><div class="vlt-row"><button class="btn btn-outline" onclick="VLT_.home()">Back</button><button class="btn btn-primary" onclick="VLT_.unlock()" id="vlt-un">Unlock</button></div><div class="vlt-row"><button class="vlt-link" onclick="VLT_.forgot()">Forgot your passphrase?</button></div></div>`;
}
function _vForgot(){
  const p=VLT.p, er=VLT.erase;
  return `<div class="vlt-panel"><h3>Forgot your passphrase?</h3><p>We cannot reset it, because your vows are encrypted with it. If you saved your recovery key, enter it here and choose a new passphrase. Your vows stay as they are.</p><input class="form-input" id="vlt-rk" placeholder="XXXXX-XXXXX-XXXXX-XXXXX" autocomplete="off" autocapitalize="characters"><input class="form-input" id="vlt-np" type="password" autocomplete="new-password" placeholder="New passphrase (8+ characters)"><input class="form-input" id="vlt-np2" type="password" autocomplete="new-password" placeholder="Repeat new passphrase" onkeydown="if(event.key==='Enter')VLT_.recover()"><div class="vlt-err">${VLT.err}</div><div class="vlt-row"><button class="btn btn-outline" onclick="VLT_.askUnlock(${p})">Back</button><button class="btn btn-primary" onclick="VLT_.recover()">Recover my box</button></div><hr style="border:none;border-top:1px solid var(--border);margin:18px 0 12px"><p style="margin-bottom:8px">No recovery key? The only option is to erase this box and start fresh. Your drafts will be gone for good.</p>${er?`<input class="form-input" id="vlt-er" placeholder="Type ERASE to confirm" autocomplete="off"><div class="vlt-row"><button class="btn btn-danger" onclick="VLT_.eraseNow()">Erase this box</button><button class="btn btn-outline" onclick="VLT.erase=false;_vRender()">Cancel</button></div>`:`<button class="vlt-link" style="color:var(--red)" onclick="VLT.erase=true;_vRender()">Erase and start fresh</button>`}</div>`;
}
function _vChange(){
  const p=VLT.p, r=VLT.rows[p];
  return `<div class="vlt-panel" style="max-width:600px"><h3>Change ${_vName(p)}'s box</h3><p>Only the look of the box changes. Your vows and passphrase stay the same.</p>${_vPicker(VLT.setup.box||r.box,'VLT_.pickBoxChange')}<div class="vlt-row"><button class="btn btn-outline" onclick="VLT.keys[VLT.p]?(VLT.view='write',VLT.setup={},_vRender()):VLT_.home()">Cancel</button><button class="btn btn-primary" onclick="VLT_.saveBox()">Save</button></div></div>`;
}
function _vWrite(){
  const p=VLT.p, d=VLT.data[p], cur=d.drafts.find(x=>x.id===VLT.cur[p])||d.drafts[0];
  if(!cur) return `<div class="vlt-diary"><div class="vlt-rail"><div class="hd">Drafts</div><button class="btn btn-outline btn-sm" style="width:100%" onclick="VLT_.newDraft()">+ New draft</button></div><div class="vlt-panel" style="margin:0;max-width:none"><h3>Your first page</h3><p>Start a draft and begin writing. Everything is encrypted before it leaves this device.</p><button class="btn btn-primary" onclick="VLT_.newDraft()">+ New draft</button></div></div><div class="vlt-bar2"><button class="btn btn-outline btn-sm" onclick="VLT_.home()">Back to Vault</button><span class="sp"></span><button class="btn btn-outline btn-sm" onclick="VLT_.changeBox(${p})">Change box</button><button class="btn btn-outline btn-sm" onclick="VLT_.lockOne(${p})">Lock vault</button></div>`;
  VLT.cur[p]=cur.id;
  const ro=!!cur.sealed, w=_vWords(cur.text);
  const rail=[...d.drafts].sort((a,b)=>(b.updated||0)-(a.updated||0)).map(x=>`<button class="vlt-dr${x.id===cur.id?' on':''}" onclick="VLT_.pick('${x.id}')"><b>${_escHtml(x.title||'Untitled draft')}</b><small>${x.sealed?'<span class="seal">Sealed</span> · ':''}${_vWords(x.text)} words</small></button>`).join('');
  return `<div class="vlt-diary"><div class="vlt-rail"><div class="hd">${_vName(p)}'s drafts</div>${rail}<button class="btn btn-outline btn-sm" style="width:100%;margin-top:8px" onclick="VLT_.newDraft()">+ New draft</button></div>
  <div><div class="vlt-tb"><button onclick="VLT_.home()">${_vI.back}Back</button><i></i><button onclick="VLT_.download()">${_vI.dl}Download</button><button onclick="VLT_.print()">${_vI.pr}Print</button><button onclick="VLT_.changeBox(${p})">${_vI.box}Box</button><i></i><button class="d" onclick="VLT_.del()">${_vI.del}Delete</button></div><div class="vlt-paper"><input class="vlt-title" id="vlt-ti" placeholder="Title" value="${_escHtml(cur.title)}" ${ro?'readonly':''} oninput="VLT_.edit('title',this.value)">${ro?'<span class="vlt-sealed">Sealed</span>':''}<textarea class="vlt-text" id="vlt-tx" placeholder="My love…" ${ro?'readonly':''} oninput="VLT_.edit('text',this.value)">${_escHtml(cur.text)}</textarea><div class="vlt-foot"><span id="vlt-stats"><b>${_vFmt(w)}</b></span><span id="vlt-status">${VLT.status||'Encrypted on this device'}</span></div></div>
  <div class="vlt-bar2"><button class="btn btn-outline btn-sm b-back" onclick="VLT_.home()">Back to Vault</button><span class="sp"></span>${ro?'<button class="btn btn-outline btn-sm b-seal" onclick="VLT_.seal(false)">Unseal</button>':'<button class="btn btn-primary btn-sm b-seal" onclick="VLT_.seal(true)">Seal this draft</button>'}<button class="btn btn-outline btn-sm b-chg" onclick="VLT_.changeBox(${p})">Change box</button><button class="btn btn-outline btn-sm b-dl" onclick="VLT_.download()">Download</button><button class="btn btn-outline btn-sm b-pr" onclick="VLT_.print()">Print</button><button class="btn btn-danger-ghost b-del" onclick="VLT_.del()">Delete draft</button><button class="btn btn-outline btn-sm b-lock" onclick="VLT_.lockOne(${p})">Lock vault</button></div></div></div>
  <p class="vlt-note">Sealing marks this draft as your final version. Its word count is the one your partner sees on the Vault page.</p>`;
}

// ── actions ──
const VLT_={
  home(){ VLT.view='hub'; VLT.err=''; VLT.setup={}; VLT.erase=false; _vRender(); },
  startSetup(p){ VLT.p=p; VLT.view='setup'; VLT.err=''; VLT.setup={step:1,box:'heart-seal'}; _vRender(); },
  pickBox(id){ VLT.setup.box=id; _vRender(); },
  setupStep(n){
    if(n===3) return;
    if(VLT.setup.step===2){ const e=document.getElementById('vlt-p1'); if(e) VLT.setup.pass=e.value; }
    VLT.setup.step=n; VLT.err=''; _vRender();
  },
  async makeBox(){
    const p1=document.getElementById('vlt-p1').value, p2=document.getElementById('vlt-p2').value;
    if(p1.length<8){ VLT.err='Use at least 8 characters.'; VLT.setup.pass=p1; return _vRender(); }
    if(p1!==p2){ VLT.err='The two passphrases do not match.'; VLT.setup.pass=p1; return _vRender(); }
    const btn=document.getElementById('vlt-mk'); if(btn){ btn.disabled=true; btn.textContent='Creating…'; }
    try{
      const rec=_vNewRecovery(), salt=_vrand(16), rsalt=_vrand(16);
      const dk=await _vImportData(crypto.getRandomValues(new Uint8Array(32)));
      const raw=new Uint8Array(await crypto.subtle.exportKey('raw',dk));
      const wp=await _vseal(await _vPassKey(p1,salt),raw), wr=await _vseal(await _vRecKey(rec,rsalt),raw);
      const data={drafts:[]};
      const cipher=await _vseal(dk,_vte.encode(JSON.stringify(data)));
      VLT.setup.rec=rec; VLT.setup.step=3; VLT.setup.pass='';
      VLT.setup.pending={user_id:_sbSession.user.id,partner:VLT.p,box:VLT.setup.box,salt:salt,wrapped_pass:wp,wrapped_rec:wr,rec_salt:rsalt,cipher:cipher,word_count:0,count_kind:'latest',draft_count:0};
      VLT.setup.dk=dk; VLT.setup.data=data; VLT.err=''; _vRender();
    }catch(e){ console.error(e); VLT.err='Something went wrong creating the box.'; _vRender(); }
  },
  copyRec(){ try{ navigator.clipboard.writeText(VLT.setup.rec); _vToast('Recovery key copied.'); }catch(_){} },
  async finishSetup(){
    const s=VLT.setup, p=VLT.p, btn=document.getElementById('vlt-go'); if(btn) btn.disabled=true;
    const ok=await _vPersist(s.pending);
    if(!ok){ VLT.err='Could not save the box. Check your connection and try again.'; if(btn) btn.disabled=false; return _vRender(); }
    VLT.keys[p]={data:s.dk}; VLT.data[p]=s.data; VLT.setup={}; VLT.view='write'; VLT.status=''; _vIdleReset();
    VLT_.newDraft(true);
  },
  askUnlock(p){ VLT.p=p; VLT.view='unlock'; VLT.err=''; VLT.erase=false; _vRender(); const e=document.getElementById('vlt-pw'); if(e) e.focus(); },
  async unlock(){
    const p=VLT.p, r=VLT.rows[p], pw=document.getElementById('vlt-pw').value, btn=document.getElementById('vlt-un');
    if(!pw){ VLT.err='Enter your passphrase.'; return _vRender(); }
    if(btn){ btn.disabled=true; btn.textContent='Opening…'; }
    try{
      let raw; try{ raw=await _vopen(await _vPassKey(pw,r.salt),r.wrapped_pass); }catch(_){ VLT.err='That passphrase did not open the box.'; return _vRender(); }
      await VLT_._enter(p,raw);
    }catch(e){ console.error(e); VLT.err='Could not open the box.'; _vRender(); }
  },
  async _enter(p,raw){
    const r=VLT.rows[p], dk=await _vImportData(raw);
    let data={drafts:[]};
    if(r.cipher){ try{ data=JSON.parse(_vtd.decode(await _vopen(dk,r.cipher))); }catch(_){ VLT.err='The saved vows could not be read.'; return _vRender(); } }
    if(!Array.isArray(data.drafts)) data.drafts=[];
    VLT.keys[p]={data:dk}; VLT.data[p]=data; VLT.cur[p]=(data.drafts[0]||{}).id; VLT.view='write'; VLT.err=''; VLT.status=''; _vIdleReset(); _vRender();
  },
  openBox(p){ VLT.p=p; VLT.view='write'; _vRender(); },
  async lockOne(p){ clearTimeout(VLT.saveT[p]); await _vSnapshotSave(p); _vClearP(p); VLT.view='hub'; _vIdleReset(); _vRender(); },
  forgot(){ VLT.view='forgot'; VLT.err=''; _vRender(); },
  async recover(){
    const p=VLT.p, r=VLT.rows[p], rk=document.getElementById('vlt-rk').value, n1=document.getElementById('vlt-np').value, n2=document.getElementById('vlt-np2').value;
    if(_vNormRec(rk).length!==20){ VLT.err='A recovery key has 20 letters and numbers.'; return _vRender(); }
    if(n1.length<8){ VLT.err='Use at least 8 characters for the new passphrase.'; return _vRender(); }
    if(n1!==n2){ VLT.err='The two passphrases do not match.'; return _vRender(); }
    let raw; try{ raw=await _vopen(await _vRecKey(rk,r.rec_salt),r.wrapped_rec); }catch(_){ VLT.err='That recovery key did not open the box.'; return _vRender(); }
    try{
      const salt=_vrand(16), wp=await _vseal(await _vPassKey(n1,salt),raw);
      const ok=await _vPersist(Object.assign({},r,{salt:salt,wrapped_pass:wp}));
      if(!ok){ VLT.err='Could not save the new passphrase.'; return _vRender(); }
      _vToast('New passphrase set.'); await VLT_._enter(p,raw);
    }catch(e){ console.error(e); VLT.err='Something went wrong.'; _vRender(); }
  },
  async eraseNow(){
    const p=VLT.p;
    if((document.getElementById('vlt-er').value||'').trim()!=='ERASE'){ VLT.err='Type ERASE exactly to confirm.'; return _vRender(); }
    const r=await fetch(`${_SB_URL}/rest/v1/vault_boxes?user_id=eq.${_sbSession.user.id}&partner=eq.${p}`,{method:'DELETE',headers:{'apikey':_SB_KEY,'Authorization':_sbAuthHdr()}});
    if(!r.ok){ VLT.err='Could not erase the box. Try again.'; return _vRender(); }
    delete VLT.rows[p]; _vClearP(p); VLT.erase=false; VLT.view='hub'; VLT.err=''; _vToast('Box erased. You can set up a new one.','info'); _vRender();
  },
  changeBox(p){ VLT.p=p; VLT.view='change'; VLT.setup={box:VLT.rows[p].box}; _vRender(); },
  pickBoxChange(id){ VLT.setup.box=id; _vRender(); },
  async saveBox(){ const p=VLT.p, r=VLT.rows[p]; await _vPersist(Object.assign({},r,{box:VLT.setup.box})); if(VLT.keys[p]){ VLT.view='write'; VLT.setup={}; _vRender(); } else VLT_.home(); },
  // drafts
  _cur(){ const p=VLT.p,d=VLT.data[p]; return d.drafts.find(x=>x.id===VLT.cur[p]); },
  newDraft(first){
    const p=VLT.p, d=VLT.data[p], id='d'+Date.now().toString(36)+Math.floor(Math.random()*1e4).toString(36);
    d.drafts.push({id:id,title:'Draft '+(d.drafts.length+1),text:'',sealed:false,updated:Date.now()});
    VLT.cur[p]=id; _vQueueSave(p); _vRender();
    const t=document.getElementById('vlt-tx'); if(t&&!first) t.focus();
  },
  pick(id){ VLT.cur[VLT.p]=id; _vRender(); },
  edit(k,v){
    const x=VLT_._cur(); if(!x||x.sealed) return; x[k]=v; x.updated=Date.now(); _vQueueSave(VLT.p);
    if(k==='text'){ const el=document.getElementById('vlt-stats'); if(el) el.innerHTML='<b>'+_vFmt(_vWords(v))+'</b>'; }
  },
  seal(on){
    const p=VLT.p, d=VLT.data[p], x=VLT_._cur(); if(!x) return;
    if(on) d.drafts.forEach(y=>{ y.sealed=false; });
    x.sealed=on; x.updated=Date.now(); _vQueueSave(p); _vRender();
  },
  // Download / print: built in the browser from the unlocked draft; nothing is sent anywhere.
  download(){
    const x=VLT_._cur(); if(!x) return;
    const txt=(x.title?x.title+'\n\n':'')+x.text+'\n';
    const a=document.createElement('a'); a.href=URL.createObjectURL(new Blob([txt],{type:'text/plain;charset=utf-8'}));
    a.download=((x.title||'vows').replace(/[^\w\- ]+/g,'').trim()||'vows')+'.txt'; document.body.appendChild(a); a.click();
    setTimeout(()=>{ URL.revokeObjectURL(a.href); a.remove(); },500);
  },
  print(){
    const x=VLT_._cur(); if(!x) return;
    const doc='<!doctype html><meta charset="utf-8"><title>'+_escHtml(x.title||'Vows')+'</title><style>@page{margin:26mm 24mm}body{font:italic 400 17pt/1.8 "Cormorant Garamond",Georgia,serif;color:#2b2520;margin:0}h1{font:500 30pt "Cormorant Garamond",Georgia,serif;text-align:center;font-style:normal;margin:0 0 .6em}p{white-space:pre-wrap;margin:0}.f{margin-top:2.4em;text-align:center;font:9pt Arial,sans-serif;letter-spacing:.2em;text-transform:uppercase;color:#8b7355}</style><h1>'+_escHtml(x.title||'')+'</h1><p>'+_escHtml(x.text)+'</p><div class="f">'+_vName(VLT.p)+'</div>';
    const f=document.createElement('iframe'); f.style.cssText='position:fixed;right:0;bottom:0;width:0;height:0;border:0'; document.body.appendChild(f);
    f.srcdoc=doc; f.onload=()=>{ try{ f.contentWindow.focus(); f.contentWindow.print(); }catch(_){} setTimeout(()=>f.remove(),60000); };
  },
  del(){
    const p=VLT.p, d=VLT.data[p], x=VLT_._cur(); if(!x) return;
    if(!confirm('Delete "'+(x.title||'this draft')+'"? This cannot be undone.')) return;
    d.drafts=d.drafts.filter(y=>y.id!==x.id); VLT.cur[p]=(d.drafts[0]||{}).id; _vQueueSave(p); _vRender();
  }
};

// ── Dashboard tile (counts only) ──
function _vaultDashInner(){
  const n=_vNames(), a=VLT.rows[1], b=VLT.rows[2], lock='<svg width="20" height="20" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="1.9" stroke-linecap="round" stroke-linejoin="round"><rect x="4" y="10" width="16" height="11" rx="2"/><path d="M8 10V7a4 4 0 0 1 8 0v3"/></svg>';
  const go=typeof dashEditMode!=='undefined'&&dashEditMode?'':' onclick="navigate(\'vault\')"';
  let mid, btn='Open Vault';
  if(!VLT.loaded) mid=`<div class="t">Your vows, in a locked box</div><div style="font-size:12px;color:var(--muted)">${VLT.failed?'Could not load.':'Loading…'}</div>`;
  else if(!a&&!b){ mid=`<div class="t">Write your vows in a locked box</div><div style="font-size:12.5px;color:var(--muted)">Private to each of you, encrypted on your device.</div>`; btn='Set up Vault'; }
  else{
    const w1=a?a.word_count:0, w2=b?b.word_count:0, mx=Math.max(w1,w2,1);
    const bar=(nm,w,has)=>`<div class="vlt-bar"><span>${_escHtml(nm)}</span><i style="width:${has?Math.max(3,Math.round(w/mx*100)):0}%"></i><b>${has?w:'–'}${has&&w?`<small>${_vSecs(w)}</small>`:''}</b></div>`;
    mid=`<div class="t">Your vows, side by side</div>${bar(n[0],w1,!!a)}${bar(n[1],w2,!!b)}<div class="vlt-apart" style="text-align:left">${a&&b?(w1===w2?'Exactly the same length.':Math.abs(w1-w2)+' words apart.'):'Waiting for the other box.'} Only counts are shown here.</div>`;
  }
  return `<div class="vlt-dash"${go}><div class="ic">${lock}</div><div><div class="k">Vault</div>${mid}</div><button class="btn btn-outline" onclick="event.stopPropagation();navigate('vault')">${btn}</button></div>`;
}
function _vaultDashHtml(){
  if(!_sbSession) return null;
  if(!VLT.loaded && !VLT.loading) _vLoad();
  return `<div id="db-w-vault" class="db-widget" style="padding:0;background:none;border:none;box-shadow:none">${_vaultDashInner()}</div>`;
}
function _vaultDashFill(){ const el=document.getElementById('db-w-vault'); if(el) el.innerHTML=_vaultDashInner(); }
