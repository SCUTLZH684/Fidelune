// V2 · 从封面原始像素提取色相。读取内嵌图片，file:// 下无需联网或跨域权限。
const tintFromCover = (() => {
  const cache = new Map()
  const size = 32
  const canvas = document.createElement('canvas')
  canvas.width = canvas.height = size
  const context = canvas.getContext('2d', {willReadFrequently: true})
  function tones(image) {
    context.drawImage(image, 0, 0, size, size)
    const data = context.getImageData(0, 0, size, size).data
    // 色相按环形分布，降低纯黑、纯白和文字对主色的影响。
    const weights = new Float32Array(24)
    let color = 0
    for (let i=0; i<data.length; i+=4) {
      const r=data[i], g=data[i+1], b=data[i+2]
      const chroma=(Math.max(r,g,b)-Math.min(r,g,b))/255
      color += chroma
      if(chroma<.035) continue
      const angle = Math.atan2(Math.sqrt(3)*(g-b),2*r-g-b)
      const k = Math.round(angle*12/Math.PI)+24
      const weight = chroma * data[i+3]/255
      weights[k%24] += weight
      weights[(k+1)%24] += weight*.55
      weights[(k-1)%24] += weight*.55
    }
    const peak = weights.indexOf(Math.max(...weights))
    const offset = (weights[(peak+1)%24]-weights[(peak+23)%24])/(weights[peak]||1)
    const mean = color/(size*size)
    const h = mean<.04 ? 32 : (peak+offset*.72)*15
    const s = Math.min(38, 4+mean*86)
    // 黄绿与青色在相同 HSL 明度下更亮，压低其高光，保留白色控件的对比度。
    const trim = h>=45 && h<=192 ? s*.19 : 0
    return { '--bloom':'hsl('+h+' '+s+'% '+(48-trim)+'%)',
      '--body':'hsl('+h+' '+s*.88+'% '+(33-trim*.65)+'%)',
      '--shade':'hsl('+(h-7)+' '+s*.87+'% 18%)' }
  }
  return function tint(element, id) {
    if (!element || id == null || !context) return
    const paint = colors => {
      if (element.dataset.palette !== String(id) || !colors) return
      for (const [name,value] of Object.entries(colors)) element.style.setProperty(name,value)
    }
    id = Number(id)
    element.dataset.palette = id
    if (!cache.has(id)) {
      const cover = element.querySelector('.art')
      const src = cover && getComputedStyle(cover).backgroundImage.match(/^url\(["']?(data:image\/[^"')]+)["']?\)$/)
      if (!src) return
      const image = new Image()
      image.src = src[1]
      cache.set(id, image.decode().then(()=>tones(image)).catch(()=>null))
    }
    cache.get(id).then(paint)
  }
})()
