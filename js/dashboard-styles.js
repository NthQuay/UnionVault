// ══════════════════════════════════════════════
// DASHBOARD LAYOUT STYLES — Settings > Appearance > Dashboard layout
//   classic  : the original widget dashboard (drag, pair, hide) — default
//   editorial: big countdown, hairline rows
//   bento    : hero tile, progress rings, budget tile
//   timeline : stat pills + "coming up" timeline
// The choice lives in STATE.settings.dashStyle (synced with the other settings).
// The three new layouts show the headline numbers and what is due next; the widget editor stays on Classic.
// ══════════════════════════════════════════════
const DASH_STYLES=[['classic','Classic'],['editorial','Editorial'],['bento','Bento'],['timeline','Timeline']];

function setDashStyle(v){
  STATE.settings.dashStyle = DASH_STYLES.some(s=>s[0]===v) ? v : 'classic';
  if(STATE.settings.dashStyle!=='classic') dashEditMode=false;
  saveToStorage();
  navigate(_currentPage==='settings' ? 'settings' : 'dashboard');
}

// Small chip row: shown at the top of the new layouts, and in Classic's edit bar.
function _dashStyleChips(cur){
  return `<div class="dx-chips" role="group" aria-label="Dashboard layout">`
    + DASH_STYLES.map(([id,label])=>`<button type="button" class="dx-chip${cur===id?' on':''}" aria-pressed="${cur===id}" onclick="setDashStyle('${id}')">${label}</button>`).join('')
    + `</div>`;
}

function _dxRing(pct,label){
  const p=Math.max(0,Math.min(100,pct));
  return `<div class="dx-ring" style="--p:${p}" role="img" aria-label="${_escHtml(label)}"><span>${_escHtml(label)}</span></div>`;
}

function _dxUpcoming(ctx,n){
  return ctx.upcoming.slice(0,n);
}

function _dxJump(){
  const l=[['checklist','Checklist'],['seating','Seating'],['vendors','Vendors'],['timeline','Timelines'],['rsvp-mgr','RSVP &amp; Invites'],['website','Website']];
  return `<div class="dx-sec">Jump to</div><div class="dx-jump">${l.map(([p,t])=>`<button type="button" onclick="navigate('${p}')">${t}</button>`).join('')}</div>`;
}

function _dxDaysBlock(ctx){
  if(ctx.totalDays===null) return {n:'—',cap:'Set your date in Event Details'};
  return {n:ctx.totalDays,cap:ctx.totalDays===1?'day to go':'days to go'};
}

// Wrap a hero block. When the couple has a hero photo (set in Classic > Edit Layout) it is shown behind
// the block, with the same darken/lighten tone and text colours Classic uses.
function _dxHero(ctx,cls,inner){
  if(!ctx.heroImg) return `<div class="${cls}">${inner}</div>`;
  return `<div class="${cls} dx-photo" style="--dxi:${ctx.hInk};--dxm:${ctx.hMuted};--dxg:${ctx.hGold}">${ctx.heroImg}<div class="dx-pi">${inner}</div></div>`;
}

function _dashAltHtml(style,ctx){
  const names=`${_escHtml(ctx.p1)} <i>&amp;</i> ${_escHtml(ctx.p2)}`;
  const d=_dxDaysBlock(ctx);
  const dateLine=ctx.dateLine?_escHtml(ctx.dateLine):'';
  const guestPct=ctx.total?Math.round(ctx.attending/ctx.total*100):0;
  const budgetPct=ctx.budgetTotal?Math.round(ctx.totalCost/ctx.budgetTotal*100):0;
  const money=ctx.budgetTotal?`${fmt(ctx.totalPaid)}`:`${fmt(ctx.totalPaid)}`;
  const budgetOf=ctx.budgetTotal?`of ${fmt(ctx.budgetTotal)} budget`:'paid so far';
  const up=_dxUpcoming(ctx,style==='timeline'?5:4);
  const taskRows=up.length
    ? up.map(i=>`<div class="dx-task" onclick="navigate('checklist')"><span class="dx-dot"></span><div><div>${_escHtml(i.text)}</div>${i.dueDate?`<small>${taskDueLabel(i)}</small>`:''}</div></div>`).join('')
    : `<div class="dx-empty">All caught up</div>`;
  const chips=_dashStyleChips(style);

  if(style==='editorial') return `<div class="dx dx-ed">${chips}
    ${_dxHero(ctx,'dx-hero',`<div class="dx-cap">Counting down to</div>
      <div class="dx-big">${d.n}</div>
      <div class="dx-cap">${d.cap}</div>
      <div class="dx-names">${names}</div>
      ${dateLine?`<div class="dx-date">${dateLine}</div>`:''}`)}
    <button type="button" class="dx-row" onclick="navigate('guests')"><span><b>Guests</b><small>${ctx.attending} confirmed · ${ctx.awaiting} awaiting reply</small></span><span class="dx-val">${ctx.attending}<small> / ${ctx.total}</small></span><span class="dx-bar"><i style="width:${guestPct}%"></i></span></button>
    <button type="button" class="dx-row" onclick="navigate('budget')"><span><b>Budget</b><small>${budgetOf}</small></span><span class="dx-val">${money}</span><span class="dx-bar"><i style="width:${Math.min(100,budgetPct)}%"></i></span></button>
    <button type="button" class="dx-row" onclick="navigate('checklist')"><span><b>Tasks</b><small>${ctx.checkTotal-ctx.checkDone} still to do</small></span><span class="dx-val">${ctx.checkDone}<small> / ${ctx.checkTotal}</small></span><span class="dx-bar"><i style="width:${ctx.pct}%"></i></span></button>
    <div class="dx-sec">Next up</div>${taskRows}${_dxJump()}</div>`;

  if(style==='bento') return `<div class="dx dx-bn">${chips}
    <div class="dx-grid">
      ${_dxHero(ctx,'dx-tile dx-w dx-hg',`<div><div class="dx-hn">${names}</div>${dateLine?`<small>${dateLine}</small>`:''}</div><div class="dx-hd"><div class="dx-n">${d.n}</div><small>${d.cap}</small></div>`)}
      <button type="button" class="dx-tile dx-c" onclick="navigate('guests')"><div class="dx-lab">Guests</div>${_dxRing(guestPct,String(ctx.attending))}<p>of ${ctx.total} confirmed</p></button>
      <button type="button" class="dx-tile dx-c" onclick="navigate('checklist')"><div class="dx-lab">Tasks</div>${_dxRing(ctx.pct,ctx.pct+'%')}<p>${ctx.checkDone} of ${ctx.checkTotal} done</p></button>
      <button type="button" class="dx-tile dx-w" onclick="navigate('budget')"><div class="dx-lab">Budget</div><div class="dx-money">${money} <small>${budgetOf}</small></div><div class="dx-bar"><i style="width:${Math.min(100,budgetPct)}%"></i></div></button>
      <div class="dx-tile dx-w"><div class="dx-lab">Needs attention</div>${up.length?up.map(i=>`<button type="button" class="dx-pill" onclick="navigate('checklist')">${_escHtml(i.text)}</button>`).join(''):'<div class="dx-empty">All caught up</div>'}${ctx.awaiting>0?`<button type="button" class="dx-pill" onclick="navigate('guests')">${ctx.awaiting} RSVPs outstanding</button>`:''}</div>
    </div>${_dxJump()}</div>`;

  // timeline
  const pay=(ctx.budgetDue||[]).slice(0,2).map(p=>{
    const days=Math.round(p.diff);
    const when=p.overdue?'Overdue':days===0?'Due today':days===1?'Due tomorrow':`In ${days} days`;
    return `<div class="dx-ev" onclick="navigate('budget')"><span class="dx-when${p.overdue?' late':''}">${when}</span><b>${_escHtml(p.label)}</b>${p.amount>0?`<small>${fmt(p.amount)}</small>`:''}</div>`;
  }).join('');
  const ev=up.map(i=>`<div class="dx-ev" onclick="navigate('checklist')"><span class="dx-when">${i.dueDate?taskDueLabel(i):'To do'}</span><b>${_escHtml(i.text)}</b></div>`).join('');
  return `<div class="dx dx-tl">${chips}
    ${_dxHero(ctx,'dx-th',`<div class="dx-names">${names}</div>
    <div class="dx-sub">${d.n===('—')?d.cap:`${d.n} ${d.cap}`}${dateLine?` · ${dateLine}`:''}</div>`)}
    <div class="dx-strip">
      <button type="button" class="dx-pl" onclick="navigate('guests')"><b>${ctx.attending}/${ctx.total}</b><small>guests in</small></button>
      <button type="button" class="dx-pl" onclick="navigate('budget')"><b>${budgetPct}%</b><small>budget used</small></button>
      <button type="button" class="dx-pl" onclick="navigate('checklist')"><b>${ctx.checkDone}/${ctx.checkTotal}</b><small>tasks done</small></button>
    </div>
    <div class="dx-sec">Coming up</div>
    <div class="dx-line">${pay}${ev||(pay?'':'<div class="dx-empty">All caught up</div>')}</div>${_dxJump()}</div>`;
}
