(() => {
  if (document.querySelector('.dock')?.hidden) return
  const section = document.querySelector('#library')
  const rail = section.querySelector('#slides')
  const slides = Array.from(rail.children)
  const videos = slides.map(slide => slide.querySelector('video'))
  const controls = section.querySelector('.rail-controls')
  const dots = Array.from(controls.querySelectorAll('.rail-dot'))
  const toggle = controls.querySelector('.rail-toggle')
  const status = section.querySelector('[role=status]')
  const motion = matchMedia('(prefers-reduced-motion: reduce)')
  const last = slides.length - 1
  const clamp = i => Math.max(0, Math.min(i, last))
  let current = -1
  let target = null
  let playOnArrival = null
  let points = []
  let drag = null
  let timer, frame
  let moving = false

  // CSS centers the interior cards. Only the ends stop at the page gutters.
  function measure() {
    const box = rail.getBoundingClientRect()
    const limit = rail.scrollWidth - rail.clientWidth
    points = slides.map(slide => {
      const r = slide.getBoundingClientRect()
      return Math.max(0, Math.min(limit, rail.scrollLeft + r.x + r.width/2 - box.x - box.width/2))
    })
  }
  function nearest() {
    return points.reduce((best, x, i) =>
      Math.abs(x-rail.scrollLeft) < Math.abs(points[best]-rail.scrollLeft) ? i : best, 0)
  }
  function report(video, play = false) {
    // Older players also listen here and expect a video or null.
    rail.dispatchEvent(new CustomEvent('centerchange', {detail:video}))
    if (play) rail.dispatchEvent(new CustomEvent('playonarrival', {detail:video}))
  }
  // Sample playback itself so seeking, buffering and pauses cannot
  // put the indicator ahead of the clip. Only the active film needs a frame.
  function paint() {
    const video = videos[current]
    const fraction = video.duration > 0 ? Math.min(1,video.currentTime/video.duration) : 0
    dots[current].querySelector('b').style.transform = 'scaleX('+fraction+')'
    if (!moving && !video.paused && !video.ended && !document.hidden && !motion.matches) {
      frame = requestAnimationFrame(paint)
    }
  }
  function sync() {
    const video = videos[current]
    const replay = video.ended && (current===last || motion.matches)
    const mode = replay ? 'replay' : video.paused ? 'play' : 'pause'
    toggle.dataset.mode = mode
    toggle.setAttribute('aria-label', mode[0].toUpperCase()+mode.slice(1)+' carousel')
    cancelAnimationFrame(frame)
    paint()
  }
  function land(index) {
    moving = false
    target = null
    if (current !== index) {
      current = index
      for (const [i, slide] of slides.entries()) {
        if (i!==index && slide.contains(document.activeElement)) rail.focus({preventScroll:true})
        slide.inert = i!==index
        dots[i].setAttribute('aria-current',String(i===index))
      }
      status.textContent = dots[index].getAttribute('aria-label')
      if (videos[index].readyState) videos[index].currentTime = 0
    }
    const play = index === playOnArrival
    playOnArrival = null
    report(videos[index], play)
    sync()
  }
  function depart() {
    if (moving) return
    moving = true
    cancelAnimationFrame(frame)
    report(null)
  }
  // Wait for native snapping or a programmatic move to settle before playing.
  function settle() {
    clearTimeout(timer)
    timer = setTimeout(() => {
      if (drag?.active) return
      measure() // a resize can move the slides before the observer below reports it
      const index = target ?? nearest()
      if (target!==null && Math.abs(rail.scrollLeft-points[index])>2) {
        rail.scrollTo({left:points[index],behavior:'instant'})
      }
      if (Math.abs(rail.scrollLeft-points[index])<=2) land(index)
    }, 130)
  }
  function go(index, instant = false, play = false) {
    clearTimeout(timer)
    target = clamp(index)
    // Only an ended clip or Replay can ask the destination to start.
    playOnArrival = play ? target : null
    const left = points[target]
    if (Math.abs(left-rail.scrollLeft)<=1 && !moving) {
      land(target)
      return
    }
    depart()
    const animate = !instant && !motion.matches && Math.abs(target-current)<=1
    rail.scrollTo({left,behavior:animate?'smooth':'instant'})
    settle()
  }
  rail.addEventListener('scroll', () => {
    depart()
    settle()
  }, {passive:true})
  function revealFilm() {
    const rect = videos[current].getBoundingClientRect()
    if (rect.top < 78 || rect.bottom > innerHeight) {
      rail.scrollIntoView({block:'center',behavior:motion.matches?'instant':'smooth'})
    }
  }
  for (const [index,video] of videos.entries()) {
    video.loop = false
    for (const type of ['playing','pause','seeked','loadedmetadata']) {
      video.addEventListener(type, () => { if (index===current) sync() })
    }
    video.addEventListener('ended', () => {
      if (index!==current || moving) return
      sync()
      if (!motion.matches && index<last) go(index+1,false,true)
    })
    dots[index].onclick = () => {
      revealFilm()
      if (index===current && !moving) {
        video.currentTime = 0
        if (video.paused && !motion.matches) video.click()
      } else go(index)
    }
  }
  toggle.onclick = () => {
    if (videos[current].paused) revealFilm()
    if (videos[current].ended && current===last && !motion.matches) go(0,true,true)
    else if (!moving) videos[current].click()
  }
  function resetPlayback() {
    playOnArrival = null
    sync()
  }
  document.addEventListener('visibilitychange',resetPlayback)
  motion.addEventListener('change',resetPlayback)
  section.addEventListener('keydown', event => {
    if (event.altKey || event.metaKey || event.ctrlKey || event.target.closest('video, input, a')) return
    const index = target ?? current
    const dest = {ArrowLeft:index-1, ArrowRight:index+1, Home:0, End:last}[event.key]
    if (typeof dest!=='number') return
    revealFilm()
    event.preventDefault()
    go(dest)
    if (dots.includes(event.target)) dots[clamp(dest)].focus({preventScroll:true})
  })

  // Touch and trackpads use native scrolling. A mouse can drag or select a neighbor.
  rail.addEventListener('wheel',event=>{
    if (event.deltaX || event.shiftKey) target = playOnArrival = null
  },{passive:true})
  rail.addEventListener('pointerdown', event => {
    target = playOnArrival = null
    if (event.pointerType!=='mouse' || event.button || event.target.closest('button')) return
    drag = {x:event.clientX, left:rail.scrollLeft, index:current}
  })
  rail.addEventListener('pointermove', event => {
    if (!drag || !(event.buttons & 1)) return
    const distance = drag.x-event.clientX
    if (Math.abs(distance)<7 && !drag.active) return
    if (!drag.active) {
      drag.active = true
      rail.classList.add('dragging')
      rail.setPointerCapture(event.pointerId)
    }
    rail.scrollLeft = drag.left+distance
  })
  function finishDrag(event) {
    if (drag?.active) {
      const distance = drag.x-event.clientX
      rail.classList.remove('dragging')
      go(drag.index+(Math.abs(distance)>56 ? Math.sign(distance) : 0))
    } else if (drag && event.target===rail && event.type==='pointerup') {
      const rect = slides[current].getBoundingClientRect()
      if (event.clientX<rect.left) go(current-1)
      if (event.clientX>rect.right) go(current+1)
    }
    drag = null
  }
  window.addEventListener('pointerup',finishDrag)
  window.addEventListener('pointercancel',finishDrag)
  function followLink() {
    const slide = document.getElementById(location.hash.slice(1))?.closest('.slide')
    if (!slide) return false
    go(slides.indexOf(slide),true)
    section.scrollIntoView({behavior:'instant',block:'start'})
    return true
  }
  controls.hidden = false
  measure()
  land(0)
  if (!followLink()) go(0,true)
  window.addEventListener('hashchange',followLink)
  // Styles that arrive late can resize the slides while the rail keeps its width. They also move the
  // whole page, so follow the link in the address once more, unless the visitor has already moved.
  let unstyled = rail.scrollWidth<=rail.clientWidth
  for (const type of ['wheel','touchstart','pointerdown','keydown']) {
    window.addEventListener(type,() => { unstyled = false },{once:true,passive:true,capture:true})
  }
  const layout = () => [rail.clientWidth, rail.scrollWidth, slides[0].offsetWidth].join()
  let size = layout()
  const resized = new ResizeObserver(() => {
    if (size===layout()) return
    size = layout()
    measure()
    go(target ?? current,true)
    if (unstyled && rail.scrollWidth>rail.clientWidth) {
      unstyled = false
      window.dispatchEvent(new Event('hashchange')) // script.js follows links to the main player
    }
  })
  for (const box of [rail, ...slides]) resized.observe(box)
})()
