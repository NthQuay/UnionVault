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

    async function runLoop(){
      while(true){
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
        ['rcStep1','rcStep2','rcStep3'].forEach((id,i)=>{ const el=$(id); el.classList.remove('done'); el.classList.toggle('active', i===0); el.querySelector('.rc-dot').textContent=String(i+1); });
        $('rcLine1').classList.remove('fill'); $('rcLine2').classList.remove('fill');
        $('sceneConfirm').classList.remove('on');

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
        await sleep(1400);

        $('rcStep2').classList.remove('active'); $('rcStep2').classList.add('done');
        $('rcStep2').querySelector('.rc-dot').textContent='✓';
        $('rcLine2').classList.add('fill');
        $('rcStep3').classList.add('active');
        await sleep(350);
        showScene('sceneConfirm');
        $('sceneConfirm').classList.add('on');
        await sleep(2200);

        await sleep(250);
      }
    }
    runLoop();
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
    async function runLoop(){
      while(true){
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
    runLoop();
  }

  document.addEventListener('DOMContentLoaded', function(){
    const rc = document.getElementById('demoRsvpCard');
    const dcFrame = document.getElementById('demoDashFrame');
    if(rc) initRsvpCard(rc);
    if(dcFrame) initDashCard(dcFrame);
  });
})();
