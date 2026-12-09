// UTILS
// ══════════════════════════════════════════════
function uid(){ return 'id'+Date.now().toString(36)+Math.random().toString(36).slice(2,5); }
// Currency table: code → {label, symbol, locale}. Locale drives digit grouping.
const CURRENCIES = {
  AUD:{label:'Australian dollar', symbol:'$',  locale:'en-AU'},
  USD:{label:'US dollar',         symbol:'$',  locale:'en-US'},
  GBP:{label:'British pound',     symbol:'£',  locale:'en-GB'},
  EUR:{label:'Euro',              symbol:'€',  locale:'en-IE'},
  NZD:{label:'New Zealand dollar',symbol:'$',  locale:'en-NZ'},
  CAD:{label:'Canadian dollar',   symbol:'$',  locale:'en-CA'},
  SGD:{label:'Singapore dollar',  symbol:'$',  locale:'en-SG'},
  ZAR:{label:'South African rand',symbol:'R',  locale:'en-ZA'},
  INR:{label:'Indian rupee',      symbol:'₹',  locale:'en-IN'},
  JPY:{label:'Japanese yen',      symbol:'¥',  locale:'ja-JP'},
  CHF:{label:'Swiss franc',       symbol:'CHF ',locale:'de-CH'},
  AED:{label:'UAE dirham',        symbol:'AED ',locale:'en-AE'}
};
const _REGION_TO_CURRENCY={AU:'AUD',US:'USD',GB:'GBP',NZ:'NZD',CA:'CAD',SG:'SGD',ZA:'ZAR',IN:'INR',JP:'JPY',CH:'CHF',AE:'AED',IE:'EUR',DE:'EUR',FR:'EUR',IT:'EUR',ES:'EUR',NL:'EUR',PT:'EUR',AT:'EUR',BE:'EUR',FI:'EUR',GR:'EUR',LU:'EUR',MT:'EUR',SK:'EUR',SI:'EUR',EE:'EUR',LV:'EUR',LT:'EUR',CY:'EUR',HR:'EUR'};
function _detectCurrencyFromLocale(){try{const t=(navigator.languages||[navigator.language||'']).find(l=>/[-_]/.test(l))||'';const r=(t.split(/[-_]/).pop()||'').toUpperCase();return _REGION_TO_CURRENCY[r]||null;}catch(_){return null;}}
function _curCode(){ const c=STATE.settings && STATE.settings.currencyCode; return (c && CURRENCIES[c]) ? c : 'AUD'; }
function _curMeta(){ return CURRENCIES[_curCode()]; }
function _curSym(){ return _curMeta().symbol; }
function _curLocale(){ return _curMeta().locale; }
function fmt(n){
  const showCents = STATE.settings && STATE.settings.currencyDecimals;
  const num = Number(n)||0;
  const sym = _curSym();
  const loc = _curLocale();
  if(showCents){
    return sym+num.toLocaleString(loc,{minimumFractionDigits:2,maximumFractionDigits:2});
  }
  return sym+Math.round(num).toLocaleString(loc,{minimumFractionDigits:0,maximumFractionDigits:0});
}
function _todayISO(){ const d=new Date(); const o=d.getTimezoneOffset(); const local=new Date(d.getTime()-o*60000); return local.toISOString().slice(0,10); }

// Recommended lead time (in days) before the wedding for each DEFAULT checklist task.
// Used to suggest a due date once a wedding date is set. Keyed by seed task id.
const SEED_CHECKLIST_LEAD_DAYS = {
  cl0:420,  // Research & visit venues — ~14 months
  cl1:390,  // Book venue — ~13 months
  cl8:365,  // Send save the dates — ~12 months
  cl2:300,  // Hire celebrant / officiant — ~10 months
  cl4:300,  // Book photographer — ~10 months
  cl5:300,  // Book videographer — ~10 months
  cl7:270,  // Book caterer — ~9 months
  cl3:240,  // Order wedding attire — ~8 months
  cl15:240, // Book DJ or band — ~8 months
  cl11:180, // Book honeymoon travel — ~6 months
  cl10:180, // Arrange guest accommodation — ~6 months
  cl6:180,  // Arrange florals — ~6 months
  cl9:150,  // Book hair & makeup — ~5 months
  cl17:120, // Arrange wedding transport — ~4 months
  cl12:150, // Purchase rings — ~5 months
  cl13:180, // Send formal invitations — ~6 months
  cl19:56,  // Plan rehearsal dinner — ~8 weeks
  cl18:42,  // Write vows — ~6 weeks
  cl14:42,  // Finalise menu choices — ~6 weeks
  cl16:21,  // Create seating plan — ~3 weeks
  cl20:14   // Collect marriage certificate — ~2 weeks
};

// Add/subtract days from an ISO (yyyy-mm-dd) date, returning ISO.
function _isoShiftDays(iso, days){
  const d=new Date(iso+'T00:00:00');
  if(isNaN(d)) return '';
  d.setDate(d.getDate()+days);
  const o=d.getTimezoneOffset();
  return new Date(d.getTime()-o*60000).toISOString().slice(0,10);
}

// Suggest due dates for UNTOUCHED default checklist tasks based on the wedding date.
// - Only fills a task that is still a recognised seed (id in the lead-time map) AND whose
//   dueDate is either blank or was previously auto-suggested (tracked via _autoDue flag).
// - Never overwrites a date the user set manually (those have _autoDue falsy once edited).
// - If a computed date is already in the past, it falls back to a near-future spread so the
//   user isn't greeted with a wall of overdue items.
function applySuggestedChecklistDueDates(){
  const wedding = STATE.event && STATE.event.date;
  if(!wedding) return;
  const today = _todayISO();
  // Build a fallback ordering: tasks whose ideal date is past get spread out from today,
  // soonest-recommended last, so longer-lead tasks still come first.
  const ids = Object.keys(SEED_CHECKLIST_LEAD_DAYS);
  STATE.checklist.forEach(t=>{
    if(!t || !(t.id in SEED_CHECKLIST_LEAD_DAYS)) return;      // not a default task
    if(t.dueDate && !t._autoDue) return;                       // user set this date — leave it
    const ideal = _isoShiftDays(wedding, -SEED_CHECKLIST_LEAD_DAYS[t.id]);
    if(!ideal) return;
    let due = ideal;
    if(ideal < today){
      // Past — fall back to a near-future date, ordered by remaining lead time.
      // Tasks closest to the wedding get the later fallback dates.
      const idx = ids.indexOf(t.id);
      const rank = ids.length - idx; // longer-lead tasks => smaller offset (sooner)
      due = _isoShiftDays(today, Math.min(rank * 3, 90));
      if(due > wedding) due = wedding;
    }
    t.dueDate = due;
    t._autoDue = true; // mark as auto-suggested so a later date change can refresh it
  });
}

// Handler for the Event Details wedding-date field.
// On a genuine date CHANGE where checklist due dates already exist, offer a two-step
// prompt: (1) adjust or keep, then (2) choose HOW to adjust. Otherwise apply suggestions
// silently (e.g. first time a date is set with only blank/auto dates).
function onWeddingDateChange(val){
  const oldDate = STATE.event.date || '';
  const newDate = val || '';
  STATE.event.date = newDate;

  const hasExistingDueDates = STATE.checklist.some(t=>t && t.dueDate);
  const isRealChange = oldDate && newDate && oldDate!==newDate;

  if(isRealChange && hasExistingDueDates){
    _askAdjustDueDates(oldDate, newDate);
    // updateTopbarSub/save happen inside the flow handlers
    updateTopbarSub();
    saveToStorage();
    return;
  }

  // No prompt needed: fill suggestions for untouched defaults and move on.
  applySuggestedChecklistDueDates();
  updateTopbarSub();
  saveToStorage();
  if(_currentPage==='checklist') navigate('checklist');
}

// Whole-day difference between two ISO dates (newDate - oldDate), in days.
function _dateOffsetDays(oldISO, newISO){
  const a=new Date(oldISO+'T00:00:00'), b=new Date(newISO+'T00:00:00');
  if(isNaN(a)||isNaN(b)) return 0;
  return Math.round((b-a)/86400000);
}

// STEP 1: ask whether to adjust the existing due dates at all.
function _askAdjustDueDates(oldISO, newISO){
  const off = _dateOffsetDays(oldISO, newISO);
  const dir = off>0 ? 'later' : 'earlier';
  const absDays = Math.abs(off);
  const dayWord = absDays===1 ? 'day' : 'days';
  _pendingDateAdjust = {oldISO, newISO, off};
  openModal('Adjust due dates?',
    `<div style="text-align:center;padding:6px 2px">
       <div style="font-family:'Cormorant Garamond',serif;font-size:22px;margin-bottom:8px;color:var(--ink)">Adjust due dates?</div>
       <div style="font-size:13.5px;color:var(--muted);line-height:1.6">Your wedding date moved from <strong style="color:var(--ink)">${fmtBudgetDate(oldISO)}</strong> to <strong style="color:var(--ink)">${fmtBudgetDate(newISO)}</strong> — ${absDays} ${dayWord} ${dir}.<br><br>Would you like to adjust your checklist due dates to match?</div>
     </div>`,
    `<button class="btn btn-outline" onclick="_keepDueDatesAsIs()">Keep as they are</button>
     <button class="btn btn-primary" onclick="_chooseDueDateAdjust()">Auto-adjust dates</button>`);
}

function _keepDueDatesAsIs(){
  _pendingDateAdjust = null;
  closeModalDirect();
  if(_currentPage==='checklist') navigate('checklist');
}

// STEP 2: choose HOW to adjust.
function _chooseDueDateAdjust(){
  if(!_pendingDateAdjust){ closeModalDirect(); return; }
  const off = _pendingDateAdjust.off;
  const absDays = Math.abs(off);
  const dayWord = absDays===1 ? 'day' : 'days';
  const dir = off>0 ? 'later' : 'earlier';
  const optBox = (onclick,title,desc)=>
    `<div onclick="${onclick}" style="border:1px solid var(--border);border-radius:10px;padding:11px 13px;margin-bottom:9px;background:var(--cream);cursor:pointer" onmouseover="this.style.borderColor='var(--gold-deep)'" onmouseout="this.style.borderColor='var(--border)'">
       <div style="font-size:13px;font-weight:500;color:var(--ink);margin-bottom:2px">${title}</div>
       <div style="font-size:11.5px;color:var(--muted);line-height:1.5">${desc}</div>
     </div>`;
  openModal('How should they adjust?',
    `<div style="padding:2px">
       ${optBox(`_applyDueDateAdjust('shift')`,`Shift everything by ${absDays} ${dayWord}`,`Keep your spacing — move every due date ${dir} by the same amount the wedding moved.`)}
       ${optBox(`_applyDueDateAdjust('recalc-shift')`,`Recalculate from recommended lead times`,`Reset default tasks to their suggested timing; shift your own custom dates by ${absDays} ${dayWord}.`)}
       ${optBox(`_applyDueDateAdjust('recalc-only')`,`Recalculate default tasks only`,`Reset default tasks to suggested timing; leave your custom dates untouched.`)}
     </div>`,
    `<button class="btn btn-outline" onclick="_keepDueDatesAsIs()">Cancel</button>`);
}

// Apply the chosen adjustment mode, then close and re-render.
function _applyDueDateAdjust(mode){
  if(!_pendingDateAdjust){ closeModalDirect(); return; }
  const off = _pendingDateAdjust.off;
  const seedIds = SEED_CHECKLIST_LEAD_DAYS;

  if(mode==='shift'){
    // Move every existing due date by the offset (keeps spacing for all tasks).
    STATE.checklist.forEach(t=>{
      if(t && t.dueDate){ t.dueDate = _isoShiftDays(t.dueDate, off); }
    });
  } else if(mode==='recalc-shift'){
    // Defaults: recalc from lead times. Custom dates: shift by offset.
    STATE.checklist.forEach(t=>{
      if(!t || !t.dueDate) return;
      if((t.id in seedIds) && t._autoDue){ return; } // recalculated below
      if(t.id in seedIds){ /* default but user-edited -> treat as custom: shift */ }
      t.dueDate = _isoShiftDays(t.dueDate, off);
    });
    // Now recalc the auto defaults from the new wedding date.
    STATE.checklist.forEach(t=>{ if(t && (t.id in seedIds) && t._autoDue) t.dueDate=''; });
    applySuggestedChecklistDueDates();
  } else if(mode==='recalc-only'){
    // Only recalc the auto defaults; leave everything else exactly as-is.
    STATE.checklist.forEach(t=>{ if(t && (t.id in seedIds) && t._autoDue) t.dueDate=''; });
    applySuggestedChecklistDueDates();
  }

  _pendingDateAdjust = null;
  closeModalDirect();
  updateTopbarSub();
  saveToStorage();
  if(_currentPage==='checklist') navigate('checklist');
}

// Does a sub-item / item have a due date listed?
function _subHasDue(s){ return !!(s && (s.showDueDate || s.balanceDueDate)); }
function _itemHasDue(b){ return !!(b && b.balanceDueDate); }
// On check: auto-stamp paid date as today ONLY if a due date is listed (otherwise leave blank for manual entry).
// Always preserves any previously-stored date (never overwrites).
function _stampSubPaidDate(s){ if(s && !s.paidDate && _subHasDue(s)) s.paidDate=_todayISO(); }
function _stampItemPaidDate(b){ if(b && !b.balancePaidDate && _itemHasDue(b)) b.balancePaidDate=_todayISO(); }
function _latestSubPaidDate(b,kind){
  const field = kind==='deposit' ? 'depositPaidDate' : 'paidDate';
  const dates = (b.subItems||[]).map(s=>s[field]).filter(Boolean).sort();
  return dates.length ? dates[dates.length-1] : '';
}
function _allSubDepositsPaid(b){
  const withDep = (b.subItems||[]).filter(s=>Number(s.deposit||0)>0 || s.depositDueDate || s.showDeposit);
  if(!withDep.length) return false;
  return withDep.every(s=>s.depositPaid);
}
function paidRelative(dateStr){
  // Returns 'today' | 'yesterday' | '' (absolute) for a YYYY-MM-DD paid date
  if(!dateStr) return '';
  const today=new Date(); today.setHours(0,0,0,0);
  const d=new Date(dateStr+'T00:00:00');
  const diffDays=Math.round((today-d)/86400000);
  if(diffDays===0) return 'today';
  if(diffDays===1) return 'yesterday';
  return '';
}
function fmtDate(d){
  if(!d)return'';
  const dt=new Date(d+'T00:00:00');
  return dt.toLocaleDateString('en-AU',{day:'numeric',month:'short',year:'numeric'});
}
function fmtBudgetDate(d){
  if(!d)return'';
  const dt=new Date(d+'T00:00:00');
  const showYear = !(STATE.settings && STATE.settings.budgetHideYear);
  const opts = showYear ? {day:'numeric',month:'short',year:'numeric'} : {day:'numeric',month:'short'};
  return dt.toLocaleDateString('en-AU',opts);
}
function dueDateClass(d,paid){
  if(!d||paid)return'';
  const today=new Date();today.setHours(0,0,0,0);
  const due=new Date(d+'T00:00:00');
  const diff=(due-today)/(86400000);
  if(diff<0)return'date-overdue';
  if(diff<=7)return'date-red';
  return'';
}
// Checklist items with an appointment attached read as appointments: "Coming up" rather
// than "Due soon", and "Passed" rather than "OVERDUE".
function taskDueLabel(t){
  const isAppt=!!(t && Array.isArray(t.appointments) && t.appointments.length);
  return dueDateLabel(t.dueDate, t.done, 'COMPLETE', null, isAppt?{soon:'Coming up', over:'Passed', soonStyle:'color:var(--gold-deep)', overStyle:'color:var(--muted)'}:null);
}
function dueDateLabel(d,paid,completedLabel='PAID',fmtFn,words){
  if(!d)return'';
  const today=new Date();today.setHours(0,0,0,0);
  const due=new Date(d+'T00:00:00');
  const diff=(due-today)/(86400000);
  const label=(fmtFn||fmtDate)(d);
  if(paid)return`<span style="color:var(--muted)">${label} &mdash; <strong>${completedLabel}</strong></span>`;
  if(diff<0)return words&&words.overStyle?`<span style="${words.overStyle}">${words.over} &mdash; ${label}</span>`:`<span class="date-overdue">${(words&&words.over)||'OVERDUE'} &mdash; ${label}</span>`;
  if(diff<=7)return words&&words.soonStyle?`<span style="${words.soonStyle}">${words.soon} &mdash; ${label}</span>`:`<span class="date-red">${(words&&words.soon)||'Due soon'} &mdash; ${label}</span>`;
  return`<span style="color:var(--muted)">${label}</span>`;
}
function initials(name){
  const n=(name||'?').trim();
  // Special case: +1 (Name) format
  if(n.startsWith('+1')) return '+1';
  return n.split(' ').map(w=>w[0]||'').join('').slice(0,2).toUpperCase()||'?';
}
function coupleDisplayName(name1, name2){
  // Wrap the second name in a nowrap span so, if the header wraps, the break
  // falls after the "&" and the second name stays together on the next line.
  const second = s => `<span style="white-space:nowrap">${s}</span>`;
  if(!name1 || !name2) return `${name1||''} &amp; ${second(name2||'')}`;
  const w1 = name1.trim().split(/\s+/);
  const w2 = name2.trim().split(/\s+/);
  // Longest common word-suffix: handles compound surnames like "De Capra".
  // Requires at least one word remaining as a given name after stripping.
  const minLen = Math.min(w1.length, w2.length);
  let suffixLen = 0;
  for(let s = 1; s < minLen; s++){
    if(w1.slice(-s).join(' ').toLowerCase() === w2.slice(-s).join(' ').toLowerCase()) suffixLen = s;
  }
  if(suffixLen > 0){
    const first1 = w1.slice(0, -suffixLen).join(' ');
    const first2 = w2.slice(0, -suffixLen).join(' ');
    const surname = w1.slice(-suffixLen).join(' ');
    return `${first1} &amp; ${second(first2 + ' ' + surname)}`;
  }
  return `${name1} &amp; ${second(name2)}`;
}

/* ── Dietary vocabulary (v177) — the ONE list. Allergy is a dietary key like the others;
   WHAT they're allergic to lives beside it on the guest: `g.allergens` (keys from ALLERGENS,
   Australia's common allergens, so the RSVP summary can count them for the caterer) and
   `g.allergyNote` (anything else, kept exactly as typed). Unticking Allergy keeps both, so an
   accidental untick loses nothing; every reader shows them only while 'allergy' is ticked. */
const DIET_KEYS=['vegetarian','pescatarian','vegan','halal','kosher','lactose','gluten','allergy','other'];
const DIET_LABELS={vegetarian:'Vegetarian',pescatarian:'Pescatarian',vegan:'Vegan',halal:'Halal',kosher:'Kosher',lactose:'Lactose intolerance',gluten:'Gluten intolerance',allergy:'Allergy',other:'Other'};
const ALLERGENS=[['peanuts','Peanuts'],['treenuts','Tree nuts'],['shellfish','Shellfish'],['fish','Fish'],['eggs','Eggs'],['milk','Milk'],['sesame','Sesame'],['soy','Soy'],['wheat','Wheat']];
/* The muted one-line summary on guest cards keeps its existing lower-case keys; only the
   allergy segment changes — it carries its detail and is red so it doesn't hide in the line. */
function _dietRawHtml(g){
  return (g&&g.dietary||[]).map(d=>d==='allergy'
    ? `<span class="diet-txt-al">${_escHtml(_dietWord(g,d,'paren').replace(/^Allergy/,'allergy'))}</span>`
    : d==='other' ? _escHtml(_dietWord(g,d,'paren').replace(/^Other/,'other'))
    : _escHtml(d)).join(', ');
}
function _allergenLabel(k){ const a=ALLERGENS.find(x=>x[0]===k); return a?a[1]:String(k||''); }
function _hasAllergy(g){ return !!(g && Array.isArray(g.dietary) && g.dietary.includes('allergy')); }
/* "Peanuts, Tree nuts, kiwi fruit" — chips first, then the typed note. '' when unspecified. */
function _allergyText(g){
  if(!g) return '';
  const a=(Array.isArray(g.allergens)?g.allergens:[]).map(_allergenLabel).filter(Boolean);
  const n=String(g.allergyNote||'').trim(); if(n) a.push(n);
  return a.join(', ');
}
/* What "Other" means for this guest — '' when unspecified. Shown only while Other is ticked. */
function _otherText(g){ return String(g&&g.dietOther||'').trim(); }
/* One dietary entry as words. Allergy and Other carry their detail:
   "Allergy · Peanuts" / "Allergy (Peanuts)", "Other · Halal" / "Other (Halal)". */
function _dietWord(g,d,sep){
  const t = d==='allergy' ? _allergyText(g) : d==='other' ? _otherText(g) : '';
  const L = DIET_LABELS[d]||String(d);
  return t ? (sep==='paren' ? L+' ('+t+')' : L+' · '+t) : L;
}
/* Free-typed diet words (CSV import, and older imported guests) → the app's keys.
   Recognised words become their tick-box; allergy mentions become Allergy + detail;
   anything else becomes Other with the words kept verbatim as its detail — so every
   entry lands on a tick-box, an icon and a count, and nothing typed is lost.
   Conservative on purpose: "dairy free" could be lactose or a milk allergy, so it stays
   as Other's words rather than being guessed into either. */
const _DIET_SYNONYMS={vegetarian:'vegetarian',veg:'vegetarian',veggie:'vegetarian',vego:'vegetarian',
  pescatarian:'pescatarian',pescetarian:'pescatarian',pesc:'pescatarian',peskatarian:'pescatarian',
  vegan:'vegan',
  halal:'halal',
  kosher:'kosher',kasher:'kosher',
  lactose:'lactose','lactose free':'lactose','lactose intolerant':'lactose','lactose intolerance':'lactose',
  gluten:'gluten','gluten free':'gluten','gluten intolerant':'gluten','gluten intolerance':'gluten',coeliac:'gluten',celiac:'gluten',
  allergy:'allergy',other:'other'};
function _normaliseDiet(entries){
  const dietary=[], al=[], oth=[];
  const add=k=>{ if(!dietary.includes(k)) dietary.push(k); };
  const strip=t=>t.replace(/\b(severe|mild|allergies|allergy|allergic|anaphylactic|anaphylaxis)\b|\bto\b|[:()]/gi,' ').replace(/\s+/g,' ').trim();
  (entries||[]).map(x=>String(x||'').trim()).filter(Boolean).forEach(t=>{
    const key=t.toLowerCase().replace(/[-_]/g,' ').replace(/\s+/g,' ').trim();
    if(_DIET_SYNONYMS[key]){ add(_DIET_SYNONYMS[key]); return; }
    if(/allerg|anaphyla/i.test(t)){ const d=strip(t); if(d) al.push(d); add('allergy'); return; }
    oth.push(t); add('other');
  });
  const r=_parseAllergyText(al.join(', '));
  // Keep the app's own tick-box order.
  dietary.sort((a,b)=>DIET_KEYS.indexOf(a)-DIET_KEYS.indexOf(b));
  return {dietary, allergens:r.allergens, allergyNote:r.note, dietOther:oth.join(', ')};
}
function _dietText(g){ return (g&&g.dietary||[]).map(d=>_dietWord(g,d,'paren')).join(', '); }
/* Free text → {allergens, note}. Only EXACT allergen names (singular or plural) become chips;
   everything else stays in the note verbatim. Deliberately conservative: guessing that "nuts"
   means tree nuts, or "dairy" means a milk allergy, is a guess about what someone can eat. */
function _parseAllergyText(str){
  const out={allergens:[], note:''}; const rest=[];
  String(str||'').split(/\s*(?:[,;\/&+]|\band\b)\s*/i).map(x=>x.trim()).filter(Boolean).forEach(tok=>{
    const t=tok.toLowerCase().replace(/\s+/g,' ');
    const hit=ALLERGENS.find(([k,l])=>{ const L=l.toLowerCase(); return t===L || t===L.replace(/s$/,'') || t+'s'===L || t===k; });
    if(hit){ if(!out.allergens.includes(hit[0])) out.allergens.push(hit[0]); }
    else rest.push(tok);
  });
  out.note=rest.join(', ');
  return out;
}
/* A submitted RSVP row can carry both the bare checkbox token ('allergy') and its free-text
   detail ('allergy:<note>') as two separate array entries — merge them into one token
   (detailed when a note was given) so a reader doesn't see a duplicate bare chip next to
   the detailed one, and so a tally doesn't count the same guest's allergy twice. */
function _mergeDietItems(items){
  const detail={};
  (items||[]).forEach(d=>{ if(d&&d.startsWith('allergy:'))detail.allergy=d.slice(8); else if(d&&d.startsWith('other:'))detail.other=d.slice(6); });
  const seen=new Set();const base=[];
  (items||[]).forEach(d=>{ if(!d||d.startsWith('allergy:')||d.startsWith('other:'))return; if(seen.has(d))return; seen.add(d); base.push(d); });
  // A detail can in principle arrive with no matching bare token (e.g. a legacy row) —
  // don't let it silently vanish, surface it as its own entry.
  if(detail.allergy&&!base.includes('allergy'))base.push('allergy');
  if(detail.other&&!base.includes('other'))base.push('other');
  return base.map(d=>{ if(d==='allergy'&&detail.allergy)return'allergy:'+detail.allergy; if(d==='other'&&detail.other)return'other:'+detail.other; return d; });
}
function dietIcons(diets){
  const svgMap={
    vegetarian:`<svg width="14" height="14" title="Vegetarian" viewBox="0 0 24 24"><path d="M13.4 21C11.6 13.6 12.9 7 18.8 3.2c1.5 5.9-.3 12.3-5.4 17.8z" fill="currentColor" stroke="none"/><path d="M12 20.2C8 20.6 3.6 17.9 2.6 12.4c4.8-1 8.8 1.2 9.4 7.8z" fill="currentColor" stroke="none"/></svg>`,
    pescatarian:`<svg width="12" height="12" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round" title="Pescatarian"><path d="M6 12C6 8.5 10 6 16 6.5C21 7 23 9.5 23 12C23 14.5 21 17 16 17.5C10 18 6 15.5 6 12Z"/><path d="M6 12L2 8M6 12L2 16"/><circle cx="18" cy="10.5" r="1.2" fill="currentColor" stroke="none"/></svg>`,
    halal:`<svg width="12" height="12" viewBox="0 0 24 24" title="Halal"><circle cx="12" cy="12" r="10.5" fill="none" stroke="currentColor" stroke-width="2"/><text x="12" y="15.5" font-size="10" text-anchor="middle" fill="currentColor" stroke="none" font-weight="bold" font-family="system-ui,sans-serif">حلال</text></svg>`,
    kosher:`<svg width="12" height="12" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round" title="Kosher"><path d="M12 3L19.8 16.5L4.2 16.5Z"/><path d="M19.8 7.5L12 21L4.2 7.5Z"/></svg>`,
    vegan:`<svg width="14" height="14" title="Vegan" viewBox="0 0 24 24"><path d="M2.6 6.2c3.6.9 6.3 4.6 7.5 11.6.2 1.2.6 2.1 1.3 2.1.7 0 1-.8 1.3-1.9C13.8 12.8 15 10.4 17 9c-2.5.5-4.2 2.4-5.4 5.6C10.4 9.7 7 6.4 2.6 6.2z" fill="currentColor" stroke="none"/><path d="M13.6 10.6c-.3-3.8 2.8-6.4 8.1-6.9-.2 4.7-2.6 7.7-6.8 8.1-.7 0-1.2-.4-1.3-1.2z" fill="currentColor" stroke="none"/></svg>`,
    lactose:`<svg width="14" height="14" title="Lactose intolerance" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2.3" stroke-linecap="round" stroke-linejoin="round"><g transform="translate(12 12) scale(.74) translate(-12 -12)"><g transform="translate(12 12) scale(-1.3 1.3) translate(-12 -11.8)" stroke-width="1.15"><path d="M8.6 4h7v3.6h-7z"/><path d="M9.2 7.6l1.5 3.4h6.8l-1.9-3.4"/><path d="M17.5 11v8.6h-6.4V11.2"/><path d="M6.5 19.6v-8.5l2.3-3.5 1.9 3.4v8.6z"/></g></g><g fill="none" stroke-linecap="round"><circle cx="12" cy="12" r="10.8" stroke="#e53935" stroke-width="1.9"/><line x1="4.4" y1="4.4" x2="19.6" y2="19.6" stroke="#e53935" stroke-width="1.9"/></g></svg>`,
    gluten:`<svg width="14" height="14" title="Gluten intolerance" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2.3" stroke-linecap="round" stroke-linejoin="round"><g transform="translate(12 12) scale(.74) translate(-12 -12)"><g transform="rotate(45 12 12)"><g fill="currentColor" stroke="none"><ellipse cx="8.6" cy="15.6" rx="1.7" ry="3.1" transform="rotate(-28 8.6 15.6)"/><ellipse cx="15.4" cy="15.6" rx="1.7" ry="3.1" transform="rotate(28 15.4 15.6)"/><ellipse cx="8.9" cy="10.4" rx="1.7" ry="3.1" transform="rotate(-28 8.9 10.4)"/><ellipse cx="15.1" cy="10.4" rx="1.7" ry="3.1" transform="rotate(28 15.1 10.4)"/><ellipse cx="9.6" cy="5.4" rx="1.5" ry="2.8" transform="rotate(-28 9.6 5.4)"/><ellipse cx="14.4" cy="5.4" rx="1.5" ry="2.8" transform="rotate(28 14.4 5.4)"/><ellipse cx="12" cy="3.2" rx="1.4" ry="2.4"/></g><path d="M12 8v14.5"/></g></g><g fill="none" stroke-linecap="round"><circle cx="12" cy="12" r="10.8" stroke="#e53935" stroke-width="1.9"/><line x1="4.4" y1="4.4" x2="19.6" y2="19.6" stroke="#e53935" stroke-width="1.9"/></g></svg>`,
    allergy:`<svg width="12" height="12" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2.2" stroke-linecap="round" stroke-linejoin="round" title="Allergy"><path d="M10.29 3.86L1.82 18a2 2 0 0 0 1.71 3h16.94a2 2 0 0 0 1.71-3L13.71 3.86a2 2 0 0 0-3.42 0z"/><line x1="12" y1="9" x2="12" y2="13"/><line x1="12" y1="17" x2="12.01" y2="17"/></svg>`,
    other:`<svg width="12" height="12" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round" title="Other dietary"><circle cx="12" cy="12" r="10"/><line x1="12" y1="8" x2="12" y2="12"/><line x1="12" y1="16" x2="12.01" y2="16"/></svg>`
  };
  return(diets||[]).map(d=>{const k=String(d).split(':')[0];return`<span class="dico dico-${k}${k==='allergy'?' diet-ico-al':''}" style="display:inline-flex;align-items:center">${svgMap[k]||''}</span>`;}).join('');
}
/* The bare <svg> for one need (for documents that bring their own css, e.g. the printed tracker). */
function dietSvg(k){ return dietIcons([k]).replace(/^<span[^>]*>|<\/span>$/g,''); }
/* One labelled, outlined tag per dietary need: its own colour + icon (css/app.css .dtag-*).
   `label` is plain text (escaped here). Use this wherever a need is named in words. */
function dietTag(d,label,iconOnly){
  const k=String(d).split(':')[0];
  return iconOnly
    ? `<span class="dtag dtag-${k} dtag-ico" title="${_escHtml(label)}" aria-label="${_escHtml(label)}">${dietIcons([k])}</span>`
    : `<span class="dtag dtag-${k}">${dietIcons([k])}${_escHtml(label)}</span>`;
}
/* For tight spots (table cells, small chips): icon only, name on hover/long-press. An allergy always keeps its words —
   what the guest is allergic to must never hide behind an icon. */
function dietTagCompact(d,label){ return dietTag(d,label,String(d).split(':')[0]!=='allergy'); }
function outstandingForItem(budgetId){
  const b=STATE.budget.items.find(x=>x.id===budgetId);
  if(!b)return 0;
  return calcBudgetBalance(b);
}
let openDropdown=null;

// ══════════════════════════════════════════════
