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
  document.documentElement.classList.add('js')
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
    // The rail still scrolls when the optional carousel script is missing.
    const rail=v.closest('#slides')?.getBoundingClientRect()
    return !v.closest('[inert]') && r.height>0 && r.bottom>78 && r.top<innerHeight
      && r.right>Math.max(0,rail?.left??0) && r.left<Math.min(innerWidth,rail?.right??innerWidth)
  }
  const share=$('.share-mac')
  if(share){
    const fallback=$('input',share), copy=$('.copy-link',share)
    share.hidden=false
    copy.addEventListener('click',async()=>{
      const url=$('.hero [data-download]').href
      const status=$('[role=status]',share)
      try{
        await navigator.clipboard.writeText(url)
        fallback.hidden=true
        status.textContent='Link copied. Open it on your Mac.'
      }catch{
        fallback.value=url
        fallback.hidden=false
        fallback.focus()
        fallback.select()
        status.textContent='Copy the selected link and open it on your Mac.'
      }
    })
  }

  let active=$('video',screen), centered=null
  const tour=$('#tour video'), sound=$('.sound')
  const poster=v=>{
    if(v.dataset.poster && !v.hasAttribute('poster'))v.poster=v.dataset.poster
  }
  const railPosters=v=>{
    const slide=v.closest('.slide')
    for(const item of [slide?.previousElementSibling,slide,slide?.nextElementSibling]){
      const film=item?.querySelector('video')
      if(film)poster(film)
    }
  }
  // The other five main panels overlap. Only selecting one needs its poster.
  const near=new IntersectionObserver(entries=>{
    for(const {target,isIntersecting} of entries)if(isIntersecting){
      if(target===centered)railPosters(target)
      else poster(target)
      near.unobserve(target)
    }
  },{rootMargin:'600px 0px'})
  // A visit to the top needs one poster. Start looking farther ahead
  // when the visitor scrolls, or right away on a landing farther down.
  const watchPosters=()=>{
    for(const v of videos)if(!screen.contains(v))near.observe(v)
  }
  if(scrollY || $('#slides').getBoundingClientRect().top<innerHeight)watchPosters()
  else{
    addEventListener('scroll',watchPosters,{once:true,passive:true})
    addEventListener('resize',watchPosters,{once:true})
  }
  // A user can start the carousel. Only the next film in that sequence
  // continues automatically. A page load, a hash or scrolling never starts it.
  const rail=$('#slides')
  rail.addEventListener('centerchange',event=>{
    if(centered!==event.detail)centered?.pause()
    centered=event.detail
    if(centered && !document.hidden && visible(centered))railPosters(centered)
  })
  rail.addEventListener('playonarrival',event=>{
    if(centered && centered===event.detail && !document.hidden && !reduce.matches && visible(centered))start(centered)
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
  function pauseOthers(v){
    videos.forEach(other=>{if(other!==v && !other.paused)other.pause()})
  }
  function start(v){
    pauseOthers(v)
    $('.media-error',frame(v))?.remove()
    poster(v)
    // WebKit can leave a newly selected file idle with no metadata.
    if(v.error || (v.readyState===0 && v.paused && v.networkState!==v.NETWORK_LOADING))v.load()
    v.play().catch(error=>{
      sync(v)
      if(error.name!=='AbortError' && error.name!=='NotAllowedError')unavailable(v)
    })
  }
  function unavailable(v){
    v.pause()
    sync(v)
    if(v===tour)tour.muted=true
    const container=frame(v)
    if($('.media-error',container))return
    const error=document.createElement('p')
    error.className='media-error'
    if(!container.closest('[aria-live]'))error.setAttribute('role','status')
    error.textContent='Video unavailable. Try Play again.'
    container.append(error)
    if(v===tour){
      // A failed source can disable the native timeline. Reuse Play in
      // the Sound button's place on phones, where the toolbar is hidden.
      const focused=document.activeElement===sound
      sound.hidden=true
      button(v).hidden=false
      if(focused)button(v).focus({preventScroll:true})
    }
  }
  function toggle(v){
    if(v.paused)start(v)
    else v.pause()
  }
  function viewport(){
    for(const v of videos){
      if(!v.paused && (document.hidden || !visible(v)))v.pause()
    }
    hush()
  }
  videos.forEach(v=>{
    const btn=button(v)
    // Retain the tour's native timeline, keyboard controls and full screen.
    v.controls=v===tour
    btn.hidden=v===tour
    v.addEventListener('play',()=>{pauseOthers(v);sync(v)})
    v.addEventListener('playing',()=>{
      $('.media-error',frame(v))?.remove()
      if(v===tour){
        sound.hidden=false
        if(document.activeElement===btn){
          v.focus({preventScroll:true})
          if(document.activeElement!==v)sound.focus({preventScroll:true})
        }
        btn.hidden=true
      }
    })
    v.addEventListener('pause',()=>sync(v))
    v.addEventListener('error',()=>unavailable(v))
    // With nested sources, the last source can fail without a video error.
    v.querySelector('source:last-of-type')?.addEventListener('error',()=>unavailable(v))
    btn.addEventListener('click',()=>toggle(v))
    if(v!==tour)v.addEventListener('click',()=>toggle(v))
    sync(v)
  })
  toolbar.addEventListener('click',()=>toggle(active))
  // Only the tour has sound. Moving away always mutes it again.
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
    if(changed)active.pause()
    active=next;poster(next);hush()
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
      // The play button sits below the film on small screens.
      const bottom=Math.max(next.getBoundingClientRect().bottom,button(next).getBoundingClientRect().bottom)
      if(dock.getBoundingClientRect().top<78 || bottom>innerHeight){
        dock.scrollIntoView({behavior:visible(next)?'auto':'instant',block:'start'})
      }
      if(!reduce.matches)start(next)
    }
  }

  function route(){
    const target=document.getElementById(location.hash.slice(1))
    if(target?.matches('.faq-list details'))target.open=true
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
  // Following the same fragment again does not fire hashchange.
  for(const link of all('a[href^="#"]'))link.addEventListener('click',()=>{
    if(link.hash===location.hash)route()
  })
  document.addEventListener('visibilitychange',viewport)
  const io=new IntersectionObserver(viewport,{threshold:[0,.01,.1,.2,.28,.4,.5,.7,1],rootMargin:'-78px 0px 0px'})
  videos.forEach(v=>io.observe(v))
  reduce.addEventListener('change',()=>{
    if(reduce.matches){light?.cancel();pauseOthers(null)}
  })
})()
