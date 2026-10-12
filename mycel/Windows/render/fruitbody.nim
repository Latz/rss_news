## Fruchtkoerper: leuchtender Knoten ueber dem Cluster-Schwerpunkt.
##
## Der Glow ist ein Radial-Gradient-Brush (je Farbton vorberechnet in `d2d`); ein
## Gaussian-Blur-Effekt braeuchte einen Offscreen-Durchgang und wurde bewusst
## durch den Gradient ersetzt. Der Fruchtkoerper "atmet": Frequenz und Amplitude
## wachsen mit der Aktualitaet des Clusters; verrottende Cluster verblassen.
import ../[anim, graph, scene]
import ../win32/d2d

const
  BaseFreqHz = 0.20'f32
  ExtraFreqHz = 0.55'f32     ## zusaetzliche Frequenz bei voller Aktualitaet
  Amplitude = 0.07'f32
  GlowScale = 1.9'f32        ## Glow-Radius relativ zum Fruchtkoerper
  CompostedAt = 0.85'f32

proc drawFruitBodies*(gfx: Gfx, g: Graph, cam: Camera, viewW, viewH, time: float32) =
  ## Zeichnet alle sichtbaren Fruchtkoerper (Welt-Transform muss gesetzt sein).
  for c in g.clusters:
    if not c.isFruit or c.rot >= CompostedAt: continue
    let alive = 1.0'f32 - c.rot
    let freq = BaseFreqHz + ExtraFreqHz * c.activity
    let phase = hash01(c.key) * 6.2831853'f32
    let breathe = pulse(time, freq, Amplitude * (0.4'f32 + 0.6'f32 * c.activity) * alive, phase)
    let r = c.fruitRadius * breathe
    if not cam.visibleAt(c.cx, c.cy, r * GlowScale, viewW, viewH): continue
    let hue = c.clusterHue
    if c.rot > 0.05'f32:
      # verrottend: gedaempfter, braeunlicher Glow (Bucket um Orange)
      gfx.fillGlow(1, c.cx, c.cy, r * GlowScale, 0.55'f32 * alive)
    else:
      gfx.fillGlow(int(hue * GlowBuckets.float32), c.cx, c.cy, r * GlowScale, 0.7'f32)
    var core = hsv(hue, 0.30'f32 * alive, 1.0'f32 - 0.45'f32 * c.rot, 0.9'f32 * alive)
    if c.rot > 0.05'f32: core = hsv(0.08'f32, 0.45'f32, 0.7'f32 - 0.3'f32 * c.rot, 0.8'f32 * alive)
    gfx.setColor(core)
    gfx.fillEllipse(c.cx, c.cy, r * 0.42'f32, r * 0.42'f32)
