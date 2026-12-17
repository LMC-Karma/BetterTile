(() => {
  // Menu
  const bar = document.querySelector('.bar-inner');
  const menuBtn = document.querySelector('.menu-btn');
  const nav = document.getElementById('site-nav');
  const setMenu = (open) => {
    bar.classList.toggle('open', open);
    menuBtn.setAttribute('aria-expanded', String(open));
    menuBtn.setAttribute('aria-label', open ? 'Close menu' : 'Menu');
  };
  // The nav sits before Download in the DOM (the desktop order), so on open focus moves to the first
  // link: Tab then walks the links, Download and the Menu button. Escape returns to the button.
  menuBtn.addEventListener('click', () => {
    const open = menuBtn.getAttribute('aria-expanded') !== 'true';
    setMenu(open);
    if (open) nav.querySelector('a').focus();
  });
  nav.addEventListener('click', (e) => { if (e.target.closest('a')) setMenu(false); });
  // Focus that leaves the bar (Tab past the Menu button, Shift+Tab past the brand) closes the menu.
  bar.addEventListener('focusout', (e) => {
    if (e.relatedTarget && !bar.contains(e.relatedTarget) && menuBtn.getAttribute('aria-expanded') === 'true') setMenu(false);
  });
  // A tap or click outside the bar closes the menu too (a press on a non-focusable spot moves no focus).
  document.addEventListener('pointerdown', (e) => {
    if (menuBtn.getAttribute('aria-expanded') === 'true' && !bar.contains(e.target)) setMenu(false);
  });
  document.addEventListener('keydown', (e) => {
    if (e.key === 'Escape' && menuBtn.getAttribute('aria-expanded') === 'true') { setMenu(false); menuBtn.focus(); }
  });
  menuBtn.hidden = false; // shown only once its handler is attached
  const $ = (s,root=document) => root.querySelector(s)
  const all = (s,root=document) => [...root.querySelectorAll(s)]
  const reduce = matchMedia('(prefers-reduced-motion: reduce)')
  const floatBar=()=>$('.bar').classList.toggle('floating',scrollY>14)
  addEventListener('scroll',floatBar,{passive:true})
  floatBar()

  const dock=$('.dock'), toolbar=$('.transport'), choices=all('[data-pick]')
  const screen=$('.screen'), videos=all('video')
  const frame=v=>v.closest('.media-frame')
  const button=v=>$('.play',frame(v))
  const visible=v=>{
    const r=v.getBoundingClientRect()
    return !v.closest('[inert]') && r.height>0 && r.bottom>78 && r.top<innerHeight
  }
  let active=$('video',screen), chosen=null, autoplay=!reduce.matches
  let centered=null, pausedSlide=null
  // The rail reports only a settled slide. The player owns all play/pause
  // decisions so the overview and the feature can never compete for playback.
  $('#slides')?.addEventListener('centerchange',event=>{
    if(centered===event.detail)return
    if(centered){
      centered.pause()
      if(chosen===centered)chosen=null
    }
    centered=event.detail
    if(centered && centered!==pausedSlide)pausedSlide=null
    viewport()
  })
  const sync=v=>{
    const btn=button(v)
    const label=v.paused ? btn.dataset.labelPlay : btn.dataset.labelPause
    btn.dataset.state=v.paused?'paused':'playing'
    btn.setAttribute('aria-label',label)
    if(v===active){
      toolbar.dataset.running=String(!v.paused)
      toolbar.setAttribute('aria-label',label)
      toolbar.title=label
    }
  }
  function start(v){
    videos.forEach(other=>{if(other!==v&&!other.paused)other.pause()})
    // WebKit can leave a newly selected file idle with no metadata.
    if(v.readyState===0 && v.paused && v.networkState!==v.NETWORK_LOADING)v.load()
    v.play().catch(()=>sync(v))
  }
  function toggle(v){
    autoplay=false
    if(v===centered)pausedSlide=v.paused?null:v
    if(v.paused){chosen=v;start(v)}
    else{chosen=null;v.pause()}
  }
  function viewport(){
    if(document.hidden){videos.forEach(v=>v.pause());return}
    if(chosen&&(chosen.ended||!visible(chosen))){chosen.pause();chosen=null}
    if(chosen){if(chosen.paused)start(chosen);return}
    if(centered && !centered.ended && centered!==pausedSlide && !reduce.matches){
      const rect=centered.getBoundingClientRect()
      const visibleHeight=Math.min(innerHeight,rect.bottom)-Math.max(78,rect.top)
      if(visibleHeight>=Math.min(rect.height,innerHeight-78)*.5 && visible(centered)){
        if(centered.paused)start(centered)
        return
      }
      if(!centered.paused)centered.pause()
    }
    if(!autoplay)return
    const r=active.getBoundingClientRect()
    const area=Math.min(innerHeight,r.bottom)-Math.max(78,r.top)
    if(area>Math.min(130,r.height*.42)){
      if(active.paused)start(active)
    } else if(!active.paused)active.pause()
  }
  videos.forEach(v=>{
    const btn=button(v)
    v.controls=false;btn.hidden=false
    for(const e of ['play','pause'])v.addEventListener(e,()=>sync(v))
    btn.addEventListener('click',()=>toggle(v))
    v.addEventListener('click',()=>toggle(v))
    sync(v)
  })
  toolbar.addEventListener('click',()=>toggle(active))
  function indicator(){
    const selected=$('.picker [aria-pressed=true]'),slider=$('.picker i')
    slider.hidden=!selected
    if(!selected)return
    slider.style.width=selected.offsetWidth+'px'
    slider.style.transform='translateX('+selected.offsetLeft+'px)'
  }

  // Keep the pane boundaries still. Only the light on the glass changes.
  let light
  function glow(){
    if(reduce.matches)return
    if(light?.playState==='running')return
    light=$('.east i:nth-child(2)').animate(
      [{filter:'brightness(1)'},{filter:'brightness(1.19)',offset:.36},{filter:'brightness(1)'}],
      {duration:580,easing:'ease-in-out'})
  }
  const panels=all(':scope > article',screen)
  function select(key,user=false){
    const block=panels.find(panel=>panel.id===key)
    if(!block)return
    const next=$('video',block), changed=next!==active
    if(changed){active.pause();chosen=null}
    active=next
    for(const panel of panels)panel.inert=panel!==block
    for(const b of choices)b.setAttribute('aria-pressed',String(b.dataset.pick===key))
    indicator();sync(next)
    if(user){
      if(changed){
        glow()
        const glyph=$('.picker [aria-pressed=true] svg')
        if(!reduce.matches){
          const mid={linked:'translateX(2px)',adaptive:'scale(1.11)',wheel:'rotate(45deg)',tabbed:'translateY(-3px)',tour:'scale(1.1)'}
          glyph.getAnimations().forEach(a=>a.cancel())
          glyph.animate([{transform:'none'},{transform:mid[key],offset:.45},{transform:key==='wheel'?'rotate(90deg)':'none'}],{duration:420,easing:'ease-in-out'})
        }
      }
      autoplay=false;chosen=next
      if(!visible(next)||dock.getBoundingClientRect().top<74){
        dock.scrollIntoView({behavior:'instant',block:'start'})
        toolbar.focus({preventScroll:true})
      }
      start(next)
    }
  }

  function route(){
    const target=document.getElementById(location.hash.slice(1))
    const block=target?.closest('.screen>article')
    if(block){
      select(block.id)
      dock.scrollIntoView({behavior:'instant',block:'start'})
      viewport()
    }
  }
  choices.forEach(b=>b.addEventListener('click',()=>select(b.dataset.pick,true)))
  dock.hidden=false
  select(choices[0].dataset.pick);route()
  new IntersectionObserver(([entry])=>{
    $('.stage').classList.toggle('away',!entry.isIntersecting)
  },{rootMargin:'-78px 0px 0px'}).observe(dock)
  new ResizeObserver(indicator).observe($('.picker'))
  document.fonts.ready.then(indicator)
  addEventListener('hashchange',route)
  document.addEventListener('visibilitychange',viewport)
  const io=new IntersectionObserver(viewport,{threshold:[0,.01,.1,.2,.28,.4,.5,.7,1],rootMargin:'-78px 0px 0px'})
  videos.forEach(v=>io.observe(v))
  reduce.addEventListener('change',()=>{
    if(reduce.matches){
      light?.cancel()
      if(centered && chosen!==centered)centered.pause()
      if(autoplay)active.pause()
      autoplay=false
    }
  })
})()
