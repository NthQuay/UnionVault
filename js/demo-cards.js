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
  function initDashCard(root){
    const $ = id => root.querySelector('#'+id);

    async function runLoop(){
      while(true){
        $('dcToast').classList.remove('on');
        $('dcAttendStat').classList.remove('pulse');
        $('dcAttendVal').textContent='62';
        $('dcAttendSub').textContent='55% confirmed';
        await sleep(1600);

        $('dcToast').classList.add('on');
        await sleep(450);
        $('dcAttendStat').classList.add('pulse');
        $('dcAttendVal').textContent='63';
        $('dcAttendSub').textContent='56% confirmed';
        await sleep(2600);

        $('dcToast').classList.remove('on');
        await sleep(600);
      }
    }
    runLoop();
  }

  document.addEventListener('DOMContentLoaded', function(){
    const rc = document.getElementById('demoRsvpCard');
    const dc = document.getElementById('demoDashCard');
    if(rc) initRsvpCard(rc);
    if(dc) initDashCard(dc);
  });
})();
