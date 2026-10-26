## Verrottungslogik: ALIVE -> FADING -> ROTTING -> COMPOSTED. Rein.
##
## Ein Artikel verrottet, wenn sein Cluster `rotDays` Tage lang keinen neuen
## Beitrag bekommt (Einzelartikel: seit seiner eigenen Veroeffentlichung).
## Aufmerksamkeit ("Duenger") verlaengert die Frist: je Einheit ein Tag.
import graph

type
  AgeState* = enum
    asAlive, asFading, asRotting, asComposted

const
  SecondsPerDay = 86400.0
  FadingBelow = 0.40'f32    ## rot < 0.40  -> FADING
  RottingBelow = 0.85'f32   ## rot < 0.85  -> ROTTING, danach COMPOSTED
  ActiveWindowHours = 48.0  ## so lange gilt ein Cluster als "aktiv" (Puls)
  MaxBonusDays = 10.0
  TestRotHours = (when defined(normalRot): 0.0 else: 4.0)   ## TESTWEISE: Frist in Stunden statt `rotDays` Tagen; 0 = normal (-d:normalRot, die Tests bauen so)

func attentionScore*(clicks: int, seconds: float): float32 =
  ## Duenger-Wert aus Klicks und Lesezeit (60 s Lesen = 1 Klick).
  float32(clicks.float + seconds / 60.0)

func rotLevel*(idleSec: int64, attention: float32, rotDays: int): float32 =
  ## Verrottungsgrad 0..1: 0 bis zum Ablauf der Frist, danach linear ueber
  ## weitere `2 * rotDays` Tage. Aufmerksamkeit verschiebt den Beginn.
  let rotAfterDays = if TestRotHours > 0: TestRotHours / 24.0 else: max(rotDays, 1).float
  let bonus = min(attention.float, MaxBonusDays)
  let idleDays = max(idleSec, 0).float / SecondsPerDay - bonus
  clamp(float32((idleDays - rotAfterDays) / (2.0 * rotAfterDays)), 0.0'f32, 1.0'f32)

func ageState*(rot: float32): AgeState =
  ## Diskreter Zustand zu einem Verrottungsgrad.
  if rot <= 0.0'f32: asAlive
  elif rot < FadingBelow: asFading
  elif rot < RottingBelow: asRotting
  else: asComposted

func activityLevel*(idleSec: int64): float32 =
  ## Aktualitaet 0..1 (1 = gerade erst, 0 = aelter als das Aktivitaetsfenster).
  clamp(1.0'f32 - float32(max(idleSec, 0).float / 3600.0 / ActiveWindowHours),
    0.0'f32, 1.0'f32)

proc applyAging*(graph: var Graph, now: int64, rotDays: int) =
  ## Setzt `rot` aller Knoten und Cluster; `rotShown` startet gleich `rot`.
  for cluster in graph.clusters.mitems:
    let idle = now - cluster.latest
    cluster.rot = rotLevel(idle, cluster.attention, rotDays)
    cluster.activity = activityLevel(idle)
  for n in graph.nodes.mitems:
    if n.cluster >= 0:
      n.rot = graph.clusters[n.cluster].rot
    else:
      n.rot = rotLevel(now - n.published, n.attention, rotDays)
    n.rotShown = n.rot
