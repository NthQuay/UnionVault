// ── Landing page "See it in action" demo cards ──────────────────────────────
// Two live DOM recreations (an RSVP modal, a dashboard notification), looping
// on their own timelines. Not screenshots, not video — see css/demo-cards.css
// for why. Runs only when both card roots exist (the landing page), so this
// file is a no-op everywhere else it's loaded from sw.js's SHELL cache.
(function(){
  const sleep = ms => new Promise(r => setTimeout(r, ms));

  // ── RSVP card ──
  function initRsvpCard(root){
    const $ = id => root.querySelector('#'+id);
    const sleepable = true;

    async function typeText(el, text, speed){
      el.textContent = '';
      for(const ch of text){ el.textContent += ch; await sleep(speed); }
    }
    function showScene(id){
      root.querySelectorAll('.rc-scene').forEach(s => s.classList.toggle('on', s.id===id));
    }

    function reset(){
      showScene('sceneSearch');
      $('rcInputText').textContent='';
      $('rcGroupLbl').classList.remove('on');
      $('rcGroupCard').classList.remove('on');
      $('rcContact').classList.remove('on');
      $('rcNext1').classList.remove('ready');
      [1,2,3].forEach(n=>{ $('gYes'+n).classList.remove('yes'); $('gSub'+n).textContent='Tap ✓ or ✗'; $('gSub'+n).classList.remove('yes'); });
      $('rcNext2').classList.remove('ready');
      $('hcBox').classList.remove('on');
      $('dietGrid').classList.remove('on');
      $('dietVegBox').classList.remove('on');
      $('rcPhoneText').textContent=''; $('rcEmailText').textContent=''; $('rcSongText').textContent='';
      $('rcNext3').classList.remove('ready');
      ['rcStep1','rcStep2','rcStep3'].forEach((id,i)=>{ const el=$(id); el.classList.remove('done'); el.classList.toggle('active', i===0); el.querySelector('.rc-dot').textContent=String(i+1); });
      $('rcLine1').classList.remove('fill'); $('rcLine2').classList.remove('fill');
      $('sceneConfirm').classList.remove('on');
    }
    async function playOnce(){
      reset();
      {
        await sleep(500);
        await typeText($('rcInputText'), 'Young', 140);
        await sleep(350);
        $('rcGroupLbl').classList.add('on');
        $('rcGroupCard').classList.add('on');
        await sleep(250);
        $('rcContact').classList.add('on');
        $('rcNext1').classList.add('ready');
        await sleep(900);

        showScene('sceneAttend');
        await sleep(500);
        for(const n of [1,2,3]){
          $('gYes'+n).classList.add('yes');
          $('gSub'+n).textContent='✓ Attending';
          $('gSub'+n).classList.add('yes');
          await sleep(520);
        }
        await sleep(250);
        $('rcNext2').classList.add('ready');
        await sleep(700);

        $('rcStep1').classList.remove('active'); $('rcStep1').classList.add('done');
        $('rcStep1').querySelector('.rc-dot').textContent='✓';
        $('rcLine1').classList.add('fill');
        $('rcStep2').classList.add('active');
        showScene('sceneDining');
        await sleep(550);
        $('hcBox').classList.add('on');
        await sleep(500);
        $('dietGrid').classList.add('on');
        await sleep(650);
        $('dietVegBox').classList.add('on');
        await sleep(750);

        $('rcStep2').classList.remove('active'); $('rcStep2').classList.add('done');
        $('rcStep2').querySelector('.rc-dot').textContent='✓';
        $('rcLine2').classList.add('fill');
        $('rcStep3').classList.add('active');
        showScene('sceneDetails');
        await sleep(500);
        await typeText($('rcPhoneText'), '0400 000 000', 70);
        await sleep(300);
        await typeText($('rcEmailText'), 'matilda.young@email.com', 45);
        await sleep(300);
        await typeText($('rcSongText'), 'Mr Brightside', 80);
        await sleep(300);
        $('rcNext3').classList.add('ready');
        await sleep(900);

        $('rcStep3').classList.remove('active'); $('rcStep3').classList.add('done');
        $('rcStep3').querySelector('.rc-dot').textContent='✓';
        await sleep(250);
        showScene('sceneConfirm');
        $('sceneConfirm').classList.add('on');
        await sleep(2200);

        await sleep(250);
      }
    }
    return {reset, playOnce};
  }

  // ── Dashboard notification card ──
  // Response-summary donut mirrors the real in-app widget (js/rsvp.js
  // rsvpSummaryBody / _rsvpAnimateSummaryTo): same geometry, same tween.
  function initDashCard(root){
    const $ = id => root.querySelector('#'+id);
    const TOTAL = 112;
    const C = 2*Math.PI*15.9;

    function setDonut(attending, declined, animate){
      const aLen = attending/TOTAL*C, dLen = declined/TOTAL*C;
      const attendEl = $('dcDonutAttend'), declineEl = $('dcDonutDecline');
      attendEl.style.transition = animate ? 'stroke-dasharray .9s cubic-bezier(.22,.8,.3,1)' : 'none';
      declineEl.style.transition = animate ? 'stroke-dasharray .9s cubic-bezier(.22,.8,.3,1), stroke-dashoffset .9s cubic-bezier(.22,.8,.3,1)' : 'none';
      attendEl.setAttribute('stroke-dasharray', `${aLen.toFixed(2)} ${(C-aLen).toFixed(2)}`);
      declineEl.setAttribute('stroke-dasharray', `${dLen.toFixed(2)} ${(C-dLen).toFixed(2)}`);
      declineEl.setAttribute('stroke-dashoffset', `${(C*0.25 - aLen).toFixed(2)}`);
    }
    function tweenNumber(el, from, to, duration, suffix){
      const start = performance.now();
      (function step(now){
        const t = Math.min(1, (now-start)/duration);
        const eased = 1 - Math.pow(1-t, 3);
        el.textContent = Math.round(from + (to-from)*eased) + (suffix||'');
        if(t<1) requestAnimationFrame(step);
      })(start);
    }

    const DELTA_ICON = '<svg width="10" height="10" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="3" stroke-linecap="round" stroke-linejoin="round"><line x1="12" y1="19" x2="12" y2="5"/><polyline points="5 12 12 5 19 12"/></svg>';

    // Mirrors the real "Response update" modal (_openRsvpSummaryModal): the
    // banner fires, then the donut pops up over the card already empty (0%)
    // and counts all the way up to the real numbers, then a "+1" badge marks
    // whichever row moved — not a chart sitting there nudging by 1%.
    function reset(){
      setDonut(0, 0, false);
      $('dcDonutPct').textContent='0%';
      $('dcRateLine').textContent='0%';
      $('dcRowAttendN').textContent='0'; $('dcRowAttendPct').textContent='0%';
      $('dcRowDeclineN').textContent='0'; $('dcRowDeclinePct').textContent='0%';
      $('dcRowAwaitN').textContent='0'; $('dcRowAwaitPct').textContent='0%';
      $('dcDeltaAttend').classList.remove('on');
      $('dcDeltaAttend').innerHTML='';
      $('dcModalOverlay').classList.remove('on');
      $('dcToast').classList.remove('on');
    }
    async function playOnce(){
      reset();
      {
        await sleep(1600);

        $('dcToast').classList.add('on');
        await sleep(450);

        $('dcModalOverlay').classList.add('on');
        await sleep(150);
        setDonut(63, 9, true);
        tweenNumber($('dcDonutPct'), 0, 64, 900, '%');
        tweenNumber($('dcRateLine'), 0, 64, 900, '%');
        tweenNumber($('dcRowAttendN'), 0, 63, 900, '');
        tweenNumber($('dcRowAttendPct'), 0, 56, 900, '%');
        tweenNumber($('dcRowDeclineN'), 0, 9, 900, '');
        tweenNumber($('dcRowDeclinePct'), 0, 8, 900, '%');
        tweenNumber($('dcRowAwaitN'), 0, 40, 900, '');
        tweenNumber($('dcRowAwaitPct'), 0, 36, 900, '%');
        await sleep(950);

        $('dcDeltaAttend').innerHTML = DELTA_ICON + '+1';
        $('dcDeltaAttend').classList.add('on');
        await sleep(1800);

        $('dcModalOverlay').classList.remove('on');
        await sleep(300);
        $('dcToast').classList.remove('on');
        await sleep(600);
      }
    }
    return {reset, playOnce};
  }

  // ── Seating plan card ──
  // Simplified on purpose to two tables: (1) Ella is dragged onto Table 2
  // next to Taylor — conflict, Actions menu, pick a fix — then (2) Harrison
  // is dragged away from Thomas at Table 2 to Table 6, which is what
  // actually triggers the separated alert (not a static label).
  function initSeatCard(root){
    const $ = id => root.querySelector('#'+id);
    const card = root;

    function centerOf(el){
      const r = el.getBoundingClientRect(), a = card.getBoundingClientRect();
      return { x: r.left - a.left + r.width/2, y: r.top - a.top + r.height/2 };
    }
    function placeGhost(el, pt, withTransition){
      el.style.transition = withTransition ? '' : 'none';
      el.style.left = (pt.x - 15) + 'px';
      el.style.top = (pt.y - 15) + 'px';
      if(!withTransition) void el.offsetWidth; // force reflow before re-enabling transition
    }
    // The alert row's text wraps to a different number of lines depending on
    // its content, so the Actions button never sits at a fixed offset — read
    // its real position each time instead of guessing a top/right value.
    function positionActionsMenu(btn, menu){
      const br = btn.getBoundingClientRect(), cr = card.getBoundingClientRect();
      menu.style.left = (br.right - cr.left - menu.offsetWidth) + 'px';
      menu.style.top = (br.bottom - cr.top + 8) + 'px';
    }

    function reset(){
      $('spTable2Circle').classList.remove('conflict');
      $('spTable2Badge').classList.remove('on');
      $('spTable2Count').textContent='4/6';
      $('spTable6Count').textContent='3/6';
      $('spFlagTaylor').classList.remove('on');
      $('spFlagElla').classList.remove('on');
      $('spSeatEllaDot').classList.add('sp-seat-empty');
      $('spSeatEllaDot').textContent='';
      $('spSeatEllaLabel').classList.remove('on');
      $('spEllaDotB').classList.add('sp-seat-empty');
      $('spEllaDotB').textContent='';
      $('spEllaLabelB').classList.remove('on');
      $('spHarrisonDotA').parentElement.classList.remove('gone');
      $('spHarrisonDotA').textContent='HR';
      $('spHarrisonDotB').classList.add('sp-seat-empty');
      $('spHarrisonDotB').textContent='';
      $('spHarrisonLabelB').classList.remove('on');
      $('spGuestRowElla').classList.remove('gone');
      $('spGuestAvatarElla').classList.remove('sp-guest-avatar-hidden');
      $('spGuestlistTitle').classList.remove('empty');
      $('spAlerts').classList.remove('on');
      $('spConflictRow').classList.remove('on');
      $('spSepRow').classList.remove('on');
      $('spActionsMenu').classList.remove('on');
      $('spActionsBtn').classList.remove('tapped');
      $('spActionMove6').classList.remove('tapped');
      $('spSepActionsMenu').classList.remove('on');
      $('spSepActionsBtn').classList.remove('tapped');
      $('spSepActionMove2').classList.remove('tapped');
      $('spFlagThomas').classList.remove('on');
      $('spFlagHarrisonB').classList.remove('on');
      $('spAlertsBadge').textContent='0';
      $('spAlertsSub').textContent='';
      $('spDragGhost').classList.remove('on');
    }
    async function playOnce(){
      reset();
      {
        await sleep(1700);

        // ── drag 1: Ella, from the unassigned list onto the seat next to Taylor ──
        const ghost = $('spDragGhost');
        ghost.textContent='EK';
        placeGhost(ghost, centerOf($('spGuestAvatarElla')), false);
        ghost.classList.add('on');
        $('spGuestAvatarElla').classList.add('sp-guest-avatar-hidden');
        await sleep(200);

        placeGhost(ghost, centerOf($('spSeatEllaDot')), true);
        await sleep(950);

        ghost.classList.remove('on');
        $('spSeatEllaDot').classList.remove('sp-seat-empty');
        $('spSeatEllaDot').textContent='EK';
        $('spSeatEllaLabel').classList.add('on');
        $('spGuestRowElla').classList.add('gone');
        $('spGuestlistTitle').classList.add('empty');
        $('spTable2Count').textContent='5/6';
        await sleep(350);

        // flagged — right there on the table
        $('spTable2Circle').classList.add('conflict');
        $('spTable2Badge').classList.add('on');
        $('spFlagTaylor').classList.add('on');
        $('spFlagElla').classList.add('on');
        $('spAlerts').classList.add('on');
        $('spAlertsBadge').textContent='1';
        $('spAlertsSub').textContent='1 conflict';
        $('spConflictRow').classList.add('on');
        await sleep(1500);

        // tap "Actions"
        $('spActionsBtn').classList.add('tapped');
        positionActionsMenu($('spActionsBtn'), $('spActionsMenu'));
        $('spActionsMenu').classList.add('on');
        await sleep(900);

        // tap "Move Ella King → Table 6"
        $('spActionMove6').classList.add('tapped');
        await sleep(650);

        $('spActionsMenu').classList.remove('on');
        $('spActionsBtn').classList.remove('tapped');
        await sleep(300);

        // resolved — Ella's seat at Table 2 empties, she appears at Table 6
        $('spTable2Circle').classList.remove('conflict');
        $('spTable2Badge').classList.remove('on');
        $('spFlagTaylor').classList.remove('on');
        $('spFlagElla').classList.remove('on');
        $('spSeatEllaDot').classList.add('sp-seat-empty');
        $('spSeatEllaDot').textContent='';
        $('spSeatEllaLabel').classList.remove('on');
        $('spTable2Count').textContent='4/6';
        $('spEllaDotB').classList.remove('sp-seat-empty');
        $('spEllaDotB').textContent='EK';
        $('spEllaLabelB').classList.add('on');
        $('spTable6Count').textContent='4/6';
        $('spAlerts').classList.remove('on');
        $('spConflictRow').classList.remove('on');
        await sleep(1800);

        // ── drag 2: Harrison, away from Thomas at Table 2, over to Table 6 ──
        const harrisonDotA = $('spHarrisonDotA');
        ghost.textContent='HR';
        placeGhost(ghost, centerOf(harrisonDotA), false);
        ghost.classList.add('on');
        harrisonDotA.parentElement.classList.add('gone');
        await sleep(200);

        placeGhost(ghost, centerOf($('spHarrisonDotB')), true);
        await sleep(950);

        ghost.classList.remove('on');
        $('spHarrisonDotB').classList.remove('sp-seat-empty');
        $('spHarrisonDotB').textContent='HR';
        $('spHarrisonLabelB').classList.add('on');
        $('spTable2Count').textContent='3/6';
        $('spTable6Count').textContent='5/6';
        await sleep(350);

        // separated — Thomas stayed at Table 2, Harrison just left it
        $('spAlerts').classList.add('on');
        $('spAlertsBadge').textContent='1';
        $('spAlertsSub').textContent='1 separated';
        $('spSepRow').classList.add('on');
        $('spFlagThomas').classList.add('on');
        $('spFlagHarrisonB').classList.add('on');
        await sleep(1500);

        // tap "Actions" on the separated alert
        $('spSepActionsBtn').classList.add('tapped');
        positionActionsMenu($('spSepActionsBtn'), $('spSepActionsMenu'));
        $('spSepActionsMenu').classList.add('on');
        await sleep(900);

        // tap "Move Harrison Robinson → Table 2"
        $('spSepActionMove2').classList.add('tapped');
        await sleep(650);

        $('spSepActionsMenu').classList.remove('on');
        $('spSepActionsBtn').classList.remove('tapped');
        await sleep(300);

        // resolved — Harrison's seat at Table 6 empties, he reappears at Table 2 next to Thomas
        $('spFlagThomas').classList.remove('on');
        $('spFlagHarrisonB').classList.remove('on');
        $('spHarrisonDotB').classList.add('sp-seat-empty');
        $('spHarrisonDotB').textContent='';
        $('spHarrisonLabelB').classList.remove('on');
        $('spTable6Count').textContent='4/6';
        harrisonDotA.parentElement.classList.remove('gone');
        $('spTable2Count').textContent='4/6';
        $('spAlerts').classList.remove('on');
        $('spSepRow').classList.remove('on');
        await sleep(1800);

        await sleep(600);
      }
    }
    return {reset, playOnce};
  }

  // ── Spotlight orchestrator ──
  // All three cards used to run their own infinite loop independently, so on
  // a desktop screen (all three in view, not scrolled past one at a time like
  // on a phone) three unrelated things were always moving at once. This runs
  // exactly one of them at a time; the other two sit dimmed on their reset
  // frame and wait their turn.
  async function runSpotlight(cards){
    while(true){
      for(const c of cards){
        cards.forEach(o => o.outer.classList.toggle('resting', o !== c));
        await c.ctrl.playOnce();
        c.ctrl.reset();
        await sleep(400);
      }
    }
  }

  document.addEventListener('DOMContentLoaded', function(){
    const rc = document.getElementById('demoRsvpCard');
    const dcFrame = document.getElementById('demoDashFrame');
    const sp = document.getElementById('demoSeatCard');
    if(!rc || !dcFrame || !sp) return;
    const cards = [
      {outer: rc.closest('.dcard-demo'), ctrl: initRsvpCard(rc)},
      {outer: dcFrame.closest('.dcard-demo'), ctrl: initDashCard(dcFrame)},
      {outer: sp.closest('.dcard-demo'), ctrl: initSeatCard(sp)},
    ];
    runSpotlight(cards);
  });
})();
