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
  // The demo cards below the carousel play one after the other while their section is on the screen.
  const groups=all('.cards').map(node=>({videos:all('video',node),card:null,held:false}))
  const groupOf=v=>groups.find(group=>group.videos.includes(v))
  const onScreen=v=>{
    const r=v.getBoundingClientRect()
    return Math.min(innerHeight,r.bottom)-Math.max(78,r.top)>=Math.min(r.height,innerHeight-78)*.6
  }
  // True when a card plays, so nothing else does.
  function playCards(){
    let playing=false
    for(const group of groups){
      const shown=group.videos.filter(onScreen)
      if(playing || !shown.length || reduce.matches || group.held){
        if(group.card && !group.card.paused)group.card.pause()
        if(!shown.length){group.card=null;group.held=false}
        continue
      }
      const {card}=group
      if(!card || !shown.includes(card)){card?.pause();group.card=shown[0]}
      else if(card.ended){group.card=shown[(shown.indexOf(card)+1)%shown.length];group.card.currentTime=0}
      if(group.card.paused)start(group.card)
      playing=true
    }
    return playing
  }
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
    const group=groupOf(v)
    if(group){group.held=!v.paused;group.card=v}
    if(v.paused){chosen=v;start(v)}
    else{chosen=null;v.pause()}
  }
  function viewport(){
    hush()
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
    if(playCards() || !autoplay)return
    const r=active.getBoundingClientRect()
    const area=Math.min(innerHeight,r.bottom)-Math.max(78,r.top)
    if(area>Math.min(130,r.height*.42)){
      if(active.paused)start(active)
    } else if(!active.paused)active.pause()
  }
  videos.forEach(v=>{
    const btn=button(v)
    v.controls=false;btn.hidden=false
    if(groupOf(v)){v.loop=false;v.addEventListener('ended',viewport)}
    for(const e of ['play','pause'])v.addEventListener(e,()=>sync(v))
    btn.addEventListener('click',()=>toggle(v))
    v.addEventListener('click',()=>toggle(v))
    sync(v)
  })
  toolbar.addEventListener('click',()=>toggle(active))
  // Only the overview has sound. It starts muted, and a press on this button is the only way to turn
  // sound on. Leaving the overview, the page or the tab mutes it again, so scrolling back stays silent.
  const tour=$('#tour video'), sound=$('.sound')
  const syncSound=()=>{
    sound.dataset.state=tour.muted?'off':'on'
    sound.setAttribute('aria-label',tour.muted?'Turn sound on':'Turn sound off')
  }
  const hush=()=>{if(!tour.muted&&(document.hidden||tour!==active||!visible(tour)))tour.muted=true}
  sound.addEventListener('click',()=>{
    tour.muted=!tour.muted
    if(!tour.muted&&tour.paused)toggle(tour)
    syncSound() // loading the film drops a waiting volumechange event
  })
  tour.addEventListener('volumechange',syncSound)
  tour.addEventListener('pause',hush)
  document.addEventListener('visibilitychange',hush)
  sound.hidden=false;syncSound()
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
    active=next;hush()
    for(const panel of panels)panel.inert=panel!==block
    for(const b of choices)b.setAttribute('aria-pressed',String(b.dataset.pick===key))
    indicator();sync(next)
    if(user){
      if(changed){
        glow()
        const glyph=$('.picker [aria-pressed=true] svg')
        if(!reduce.matches){
          const mid={linked:'translateX(2px)',adaptive:'scale(1.11)',wheel:'rotate(45deg)',tabbed:'translateY(-3px)',tour:'scale(1.1)',workspaces:'rotate(90deg)'}
          const end={wheel:'rotate(90deg)',workspaces:'rotate(180deg)'}
          glyph.getAnimations().forEach(a=>a.cancel())
          glyph.animate([{transform:'none'},{transform:mid[key],offset:.45},{transform:end[key]??'none'}],{duration:420,easing:'ease-in-out'})
        }
      }
      autoplay=false;chosen=next
      // The play button sits below the film on small screens.
      const bottom=Math.max(next.getBoundingClientRect().bottom,button(next).getBoundingClientRect().bottom)
      if(dock.getBoundingClientRect().top<78 || bottom>innerHeight){
        dock.scrollIntoView({behavior:visible(next)?'auto':'instant',block:'start'})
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
      // On a phone the carousel can be in view too. The linked demo plays until it leaves the screen.
      if(!reduce.matches)chosen=active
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
      for(const {card} of groups)if(card && chosen!==card)card.pause()
      if(autoplay){active.pause();chosen=null}
      autoplay=false
    }
  })
})()
