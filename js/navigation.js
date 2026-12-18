// NAVIGATION
// ══════════════════════════════════════════════
let _currentPage='dashboard';
function navigate(page){
  try{ if(typeof _inspoNormalise==='function') _inspoNormalise(); }catch(e){}
  // Invitations folded into the RSVP & Invites page.
  if(page==='invitation') page='rsvp-mgr';
  // Communications is reached from Settings and from RSVP & Invites: remember which, for its Back button.
  if(page==='comms' && _currentPage && _currentPage!=='comms'){
    window._commsBackTo=_currentPage;
    try{ sessionStorage.setItem('uv_comms_back',_currentPage); }catch(_){}
  }
  // Paid-page gate: signed-in free users cannot access premium pages
  if(_sbSession && typeof _uvIsPaid==='function' && !_uvIsPaid() && typeof _UV_PAID_PAGES!=='undefined' && _UV_PAID_PAGES.has(page)){
    _uvShowUpgradeModal(page); return;
  }
  // If we're re-rendering the SAME page (e.g. a budget toggle/edit calls navigate('budget')
  // to refresh in place), remember the scroll position so the view doesn't jump to the top.
  // A genuine page change scrolls to top as before. An explicit scrollIntoView that runs
  // after the render (in a setTimeout) still wins, so "jump to item" actions are unaffected.
  const _samePageRefresh = (page===_currentPage);
  let _prevScrollTop = 0;
  if(_samePageRefresh){ const _sc=document.getElementById('main-content'); if(_sc) _prevScrollTop=_sc.scrollTop; }
  // Persist the full state on every navigation
  saveToStorage();
  // Leaving the checklist page closes the Archived sub-page so returning later
  // lands on the normal checklist, not the archive.
  if(page!=='checklist') _clArchivedView=false;
  // Leaving Vendors drops any open vendor detail page so coming back later lands on the list.
  if(page!=='vendors' && typeof _vendorDetailId!=='undefined') _vendorDetailId=null;
  // Always land on the topic grid when reached via the sidebar/elsewhere; a tip's own
  // "next topic" link changes _tipsOpenCat and re-navigates to the SAME page, which this
  // leaves alone (only resets when actually leaving/arriving from somewhere else).
  if(page!=='tips') _tipsOpenCat=null;
  // The NEW-import badges are a transient post-import highlight; clear them once the
  // user leaves the Guests page (re-imports repopulate the set).
  if(page!=='guests' && _newlyImportedIds.size) _newlyImportedIds=new Set();
  // The suggestion bar now persists for a 5-minute window (owned by its timer),
  // surviving navigation away from and back to Guests. Only the timer, an explicit
  // dismiss, Apply, or Not-now clears it — not a page change. Drag state is still
  // reset on leaving so a half-finished drag never lingers.
  if(page!=='guests' && typeof _grLoose!=='undefined'){ _grLoose=[]; _grDragActive=false; _grDrag=null; }
  // A seat-drag "ghost" pip is appended to <body> and follows the pointer; if a drag is
  // interrupted by a page change (pointerup never reaches our handler), the ghost can be
  // orphaned and appear stuck on screen. Sweep up any stray ghost and reset the floor
  // drag state on every navigation so nothing lingers across pages.
  if(typeof _floorClearStrayGhosts==='function') _floorClearStrayGhosts();
  document.querySelectorAll('.nav-item button').forEach(b=>b.classList.remove('active'));
  if(_currentPage==='vault' && page!=='vault' && typeof _vaultLeave==='function') _vaultLeave();
  _currentPage=page;
  const nb=document.getElementById('nav-'+page);
  if(nb)nb.classList.add('active');
  applyMobileNav();
  // In hamburger/drawer mode, close the off-canvas drawer after picking an item.
  // In icon-sidebar mode, leave the sidebar exactly as the user set it —
  // it only collapses when the chevron toggle is clicked.
  if(window.innerWidth<=900 && !document.body.classList.contains('icon-sidebar')){
    document.getElementById('sidebar').classList.add('collapsed');
    document.getElementById('sidebar-overlay').classList.remove('visible');
  }
  const titles={dashboard:'Dashboard',details:'Event Details',timeline:'Timelines',guests:'Guest List','rsvp-mgr':'RSVP & Invites',
    checklist:'Checklist',calendar:'Calendar',budget:'Budget',vendors:'Vendors',seating:'Seating Plan',inspo:'Inspiration',
    visionboard:'Vision Board',wishingwell:'Wishing Well',invitation:'RSVP & Invites',settings:'Settings',events:'Events',website:'Website',vault:'Vault',comms:'Communications',tips:'Wedding Tips Library'};
  const eyebrows={dashboard:'Overview',details:'Your Event',timeline:'Schedule',guests:'Guests','rsvp-mgr':'Guests',
    checklist:'Planning',calendar:'Planning',budget:'Finances',vendors:'Suppliers',seating:'Layout',inspo:'Create',
    visionboard:'Aesthetic',wishingwell:'Gifts',invitation:'Guests',settings:'Preferences',events:'Celebrations',website:'Guests',vault:'Private',comms:'Templates',tips:'Guides'};
  document.getElementById('topbar-title').textContent=titles[page]||page;
  const eb=document.getElementById('topbar-eyebrow');
  if(eb) eb.textContent=eyebrows[page]||'';
  updateTopbarSub();
  const c=document.getElementById('main-content');
  if(c) c.setAttribute('data-page', page);
  const actions=document.getElementById('topbar-actions');
  actions.innerHTML='';
  actions.style.flexWrap='';
  actions.style.alignItems='';
  try{
  if(page==='dashboard') renderDashboard(c,actions);
  else if(page==='details') renderDetails(c,actions);
  else if(page==='timeline') renderTimeline(c,actions);
  else if(page==='guests') renderGuests(c,actions);
  else if(page==='rsvp-mgr') renderRsvpMgr(c,actions);
  else if(page==='events') renderEvents(c,actions);
  else if(page==='checklist') renderChecklist(c,actions);
  else if(page==='calendar') renderCalendar(c,actions);
  else if(page==='budget') renderBudget(c,actions);
  else if(page==='vendors') renderVendors(c,actions);
  else if(page==='seating') renderSeating(c,actions);
  else if(page==='inspo') renderInspo(c,actions);
  else if(page==='visionboard') renderVisionboard(c,actions);
  else if(page==='wishingwell') renderWishingWell(c,actions);
  else if(page==='website') renderWebsite(c,actions);
  else if(page==='vault') renderVault(c,actions);
  else if(page==='invitation') renderInvitation(c,actions);
  else if(page==='settings') renderSettings(c,actions);
  else if(page==='comms') renderComms(c,actions);
  else if(page==='tips') renderTips(c,actions);
  }catch(e){
    console.error('Page "'+page+'" failed to render:',e);
    if(c) c.innerHTML=`<div style="max-width:560px;margin:60px auto;padding:20px;text-align:center;color:var(--muted);font-size:13px;line-height:1.6"><div style="font-family:'Cormorant Garamond',serif;font-size:22px;color:var(--ink);margin-bottom:8px">This page couldn't be shown</div>Something in your data tripped this page up. Reloading usually helps. If it keeps happening, please send us this message:<div style="margin-top:10px;font-family:monospace;font-size:11.5px;background:var(--surface);border:1px solid var(--border);border-radius:8px;padding:8px 10px;text-align:left;word-break:break-word">${String(e&&e.message||e).replace(/[<>&]/g,'')}</div></div>`;
  }
  _updateBudgetNavBadge();
  _updateChecklistNavBadge();
  _updateSeatingNavBadge();
  if(page==='rsvp-mgr'){
    _markRsvpViewed();
    // Just arrived via a live-update banner/badge click: the in-page card
    // already rendered with the real current stats (no stale "before" state
    // left in it) — instead, pop the large centred modal so the "before" is
    // what it opens showing, then animates to "after" right in the centre
    // of the screen, where it can't be missed.
    if(typeof _rsvpPendingAnimFrom!=='undefined' && _rsvpPendingAnimFrom){
      const fromStats=_rsvpPendingAnimFrom; _rsvpPendingAnimFrom=null;
      if(typeof _openRsvpSummaryModal==='function') _openRsvpSummaryModal(fromStats, rsvpStats());
    }
  }else if(typeof _fetchRsvpBadgeCount==='function'){_fetchRsvpBadgeCount();}
  // Restore the pre-render scroll position on a same-page refresh so an in-place change
  // (budget toggle, amount edit, etc.) keeps the user where they were instead of jumping
  // to the top. Done after the new content is in the DOM so the scroll height exists.
  if(_samePageRefresh && _prevScrollTop){
    const _sc=document.getElementById('main-content');
    if(_sc) _sc.scrollTop=_prevScrollTop;
  }
}

function toggleSidebar(){
  const sidebar=document.getElementById('sidebar');
  const overlay=document.getElementById('sidebar-overlay');
  const isIconMode=document.body.classList.contains('icon-sidebar');
  const isMobile=window.innerWidth<=900;

  if(isIconMode){
    sidebar.classList.toggle('collapsed');
    try{localStorage.setItem('uv_sb_desktop',sidebar.classList.contains('collapsed')?'icon':'full');}catch(_){}
  } else {
    sidebar.classList.toggle('collapsed');
    if(isMobile){
      overlay.classList.toggle('visible',!sidebar.classList.contains('collapsed'));
      try{localStorage.setItem('uv_sb_mobile',sidebar.classList.contains('collapsed')?'closed':'open');}catch(_){}
    }
  }
}

function updateTopbarSub(){
  const p1=STATE.event.partner1||'Partner 1';
  const p2=STATE.event.partner2||'Partner 2';
  const el=document.getElementById('topbar-sub');
  if(el) el.textContent='';
  document.getElementById('sidebar-couple-names').textContent=`${p1} & ${p2}`;
}

// ══════════════════════════════════════════════

// ══════════════════════════════════════════════
// PHONE MENU STYLE — Settings > Appearance > Phone menu: 'bottom' (bottom tab bar, default) or 'drawer'
// (side menu). Phones only; the desktop sidebar is untouched. Stored in STATE.settings, so it syncs.
// ══════════════════════════════════════════════
// Publish the bar's real height as --bn-h so the page above it reserves exactly that much room.
function _bnMeasure(){
  const bar=document.getElementById('bottom-nav'); if(!bar) return;
  const h=bar.offsetHeight; if(h>0) document.documentElement.style.setProperty('--bn-h',h+'px');
}
function applyMobileNav(){
  // Bottom bar is the default; only an explicit choice of 'drawer' (Settings > Appearance > Phone menu) turns it off.
  const bottom = !(STATE.settings && STATE.settings.mobileNav==='drawer');
  document.body.classList.toggle('mnav-bottom', bottom);
  const bar=document.getElementById('bottom-nav'); if(!bar) return;
  _bnMeasure();
  if(!window._bnObs && window.ResizeObserver){ window._bnObs=new ResizeObserver(_bnMeasure); window._bnObs.observe(bar); window.addEventListener('resize',_bnMeasure); }
  const main=['dashboard','guests','rsvp-mgr','checklist','budget','vendors'];
  const cur = main.includes(_currentPage) ? _currentPage : 'more';
  bar.querySelectorAll('button[data-bn]').forEach(b=>{
    const on = b.dataset.bn===cur;
    b.classList.toggle('active',on);
    if(on) b.setAttribute('aria-current','page'); else b.removeAttribute('aria-current');
  });
}
function setMobileNav(mode){
  STATE.settings.mobileNav = (mode==='drawer') ? 'drawer' : 'bottom';
  // Close an open drawer so switching styles never leaves the overlay stuck on screen.
  const sb=document.getElementById('sidebar'), ov=document.getElementById('sidebar-overlay');
  if(window.innerWidth<=900 && sb && !document.body.classList.contains('icon-sidebar')){
    sb.classList.add('collapsed'); if(ov) ov.classList.remove('visible');
    try{localStorage.setItem('uv_sb_mobile','closed');}catch(_){}
  }
  applyMobileNav();
  saveToStorage();
  navigate('settings');
}
