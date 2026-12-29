(() => {
  const heading = document.querySelector('#hero-title')
  // Start with the real glyph metrics, including on a cold load.
  const begin = () => document.body.classList.add('motion-ready')
  document.fonts.load('790 1em FunnelText', heading.textContent).then(begin, begin)

  // Re-arm only after an element leaves the viewport. Scroll reversals
  // inside the viewport and horizontal carousel gestures do not replay it.
  const reduced = matchMedia('(prefers-reduced-motion: reduce)')
  // Preserve the native summary and keyboard behavior. Keep the answer
  // available during collapse, and reverse from its current height on a retap.
  for (const item of document.querySelectorAll('.faq-list details')) {
    const summary = item.querySelector('summary')
    let transition
    summary.addEventListener('click', event => {
      if (reduced.matches) return
      event.preventDefault()
      const opening = !item.open || item.hasAttribute('data-closing')
      const start = item.getBoundingClientRect().height
      transition?.cancel()
      item.open = opening
      const end = item.getBoundingClientRect().height
      item.open = true
      item.toggleAttribute('data-closing', !opening)
      item.setAttribute('data-animating', '')
      transition = item.animate([{height:start+'px'}, {height:end+'px'}], {
        duration:opening ? 360 : 310, easing:'cubic-bezier(.22,.7,.26,1)'
      })
      transition.onfinish = () => {
        item.open = opening
        item.removeAttribute('data-animating')
        item.removeAttribute('data-closing')
        transition = null
      }
    })
    reduced.addEventListener('change', () => transition?.finish())
  }

  const running = new Map()
  const outside = new Set()
  const accents = document.querySelectorAll(
    '.hero .action, .screen .caption, .library h2, .library .directory, .group-head, .card, .trust-head, ' +
    '.facts > div, #install-title, .steps > li, .faq-head, .closing-icon, #closing-title'
  )
  function watchScroll() {
    exits.disconnect()
    observer.disconnect()
    outside.clear()
    for (const animation of running.values()) animation.cancel()
    running.clear()
    if (!reduced.matches) accents.forEach(node => {
      exits.observe(node)
      observer.observe(node)
    })
  }
  // Keep the two boundaries farther apart than the largest translation.
  // Otherwise the motion can send its own target back across the threshold.
  const exits = new IntersectionObserver(entries => {
    for (const {target, isIntersecting} of entries) {
      if (isIntersecting) continue
      outside.add(target)
      running.get(target)?.cancel()
      running.delete(target)
    }
  }, {rootMargin:'-64px 0px 0px'})
  const observer = new IntersectionObserver(entries => {
    const entering = entries.filter(({target, isIntersecting}) =>
      isIntersecting && outside.delete(target) && !target.closest('[inert]')
    )
    entering.forEach(({target:node, boundingClientRect:rect, rootBounds}, i) => {
      const direction = rect.top + rect.height/2 < (rootBounds?.top ?? 0) + (rootBounds?.height ?? innerHeight)/2 ? -1 : 1
      const icon = node.matches('.closing-icon')
      const small = node.matches('.directory, .action, .caption, .card')
      const distance = direction * (small ? 12 : 19)
      const lift = 'cubic-bezier(.21,.6,.31,1)'
      const land = 'cubic-bezier(.4,0,.32,1)'
      const frames = icon ? [
        {scale:'.83', rotate:'-4deg',easing:lift}, {scale:'1.04', rotate:'1deg', offset:.68,easing:land}, {scale:'1', rotate:'0deg'}
      ] : [
        {translate:'0 '+distance+'px',opacity:small ? .84 : .62,easing:lift},
        {translate:'0 '+(-direction*(small ? 1 : 2))+'px',opacity:1,offset:.68,easing:land},
        {translate:'0 0',opacity:1}
      ]
      const animation = node.animate(frames, {
        duration:icon ? 680 : small ? 510 : 590, delay:Math.min(i, 3)*45,
        fill:'backwards',id:'scroll-accent'
      })
      running.set(node, animation)
      animation.onfinish = () => running.delete(node)
    })
  }, {rootMargin:'-104px 0px -40px'})
  reduced.addEventListener('change',watchScroll)
  watchScroll()
})()
