## Szene: Kamera (Zoom/Pan), Viewport-Culling, Hit-Testing. Reine Logik ohne Win32/D2D.
import std/[algorithm, math]
import graph

type
  Camera* = object
    ## Bildschirmposition = (Welt * zoom) + offset (alles in DIPs).
    zoom*: float32
    offsetX*, offsetY*: float32

const
  MinZoom* = 0.05'f32
  MaxZoom* = 40.0'f32

func initCamera*(viewW, viewH: float32): Camera =
  ## Kamera mit Weltursprung in der Fenstermitte.
  Camera(zoom: 1, offsetX: viewW / 2, offsetY: viewH / 2)

func worldToScreen*(camera: Camera, wx, wy: float32): (float32, float32) =
  (wx * camera.zoom + camera.offsetX, wy * camera.zoom + camera.offsetY)

func screenToWorld*(camera: Camera, sx, sy: float32): (float32, float32) =
  ((sx - camera.offsetX) / camera.zoom, (sy - camera.offsetY) / camera.zoom)

func zoomAt*(camera: Camera, factor, anchorX, anchorY: float32): Camera =
  ## Zoomt um `factor`, sodass der Weltpunkt unter dem Anker stehen bleibt.
  result = camera
  result.zoom = clamp(camera.zoom * factor, MinZoom, MaxZoom)
  let k = result.zoom / camera.zoom
  result.offsetX = anchorX - (anchorX - camera.offsetX) * k
  result.offsetY = anchorY - (anchorY - camera.offsetY) * k

func pan*(camera: Camera, dx, dy: float32): Camera =
  result = camera
  result.offsetX += dx
  result.offsetY += dy

func visibleAt*(camera: Camera, x, y, radius, viewW, viewH: float32): bool =
  ## Viewport-Culling: ist ein Kreis (Weltkoordinaten) im sichtbaren Bereich?
  let (sx, sy) = camera.worldToScreen(x, y)
  let hitRadius = radius * camera.zoom
  sx + hitRadius >= 0 and sx - hitRadius <= viewW and sy + hitRadius >= 0 and sy - hitRadius <= viewH

func fitCamera*(graph: Graph, viewW, viewH: float32): Camera =
  ## Kamera, die den gesamten Graphen (mit Rand) ins Fenster einpasst.
  if graph.nodes.len == 0: return initCamera(viewW, viewH)
  var minX, minY = high(float32)
  var maxX, maxY = low(float32)
  for n in graph.nodes:
    minX = min(minX, n.x)
    maxX = max(maxX, n.x)
    minY = min(minY, n.y)
    maxY = max(maxY, n.y)
  let w = max(maxX - minX, 1.0'f32) * 1.15'f32
  let h = max(maxY - minY, 1.0'f32) * 1.15'f32
  result.zoom = clamp(min(viewW / w, viewH / h), MinZoom, 2.0'f32)
  result.offsetX = viewW / 2 - (minX + maxX) / 2 * result.zoom
  result.offsetY = viewH / 2 - (minY + maxY) / 2 * result.zoom

func nearestNode*(graph: Graph, camera: Camera, sx, sy, maxDist: float32): int =
  ## Index des Knotens, der dem Bildschirmpunkt am naechsten liegt (Hit-Test
  ## gegen Knotenpositionen, nicht gegen Pixel); -1 wenn keiner innerhalb `maxDist`.
  result = -1
  var best = maxDist * maxDist
  for i, n in graph.nodes:
    let (px, py) = n.shownPos
    let (x, y) = camera.worldToScreen(px, py)
    let d2 = (x - sx) * (x - sx) + (y - sy) * (y - sy)
    if d2 <= best:
      best = d2
      result = i

const FruitHitScale* = 0.9'f32  ## Trefferradius relativ zum Fruchtkoerper

func fruitAt*(graph: Graph, camera: Camera, sx, sy: float32): int =
  ## Index des Fruchtkoerpers unter dem Bildschirmpunkt, sonst -1. Klickbar ist nur,
  ## was auch gezeichnet wird (Fruchtkoerper, nicht kompostiert).
  let (wx, wy) = camera.screenToWorld(sx, sy)
  for i, cluster in graph.clusters:
    if cluster.isFruit and cluster.rot < 0.85'f32:
      let radius = cluster.fruitRadius * FruitHitScale
      if (cluster.cx - wx) * (cluster.cx - wx) + (cluster.cy - wy) * (cluster.cy - wy) <= radius * radius:
        return i
  -1

proc rankedClusters*(graph: Graph): seq[int] =
  ## Cluster-Indizes (Fruchtkoerper, nicht verrottet) nach "Aktivitaet" absteigend:
  ## aktuelle, grosse und beachtete Themen zuerst. Basis fuer den Auto-Zoom.
  var scored: seq[(float32, int)]
  for i, camera in graph.clusters:
    if not camera.isFruit or camera.rot >= 0.85'f32: continue
    let score = (camera.activity + 0.05'f32) * sqrt(camera.members.len.float32) + 0.1'f32 * camera.attention
    scored.add (-score, i)  # negativ: aufsteigend sortieren = absteigend nach Score
  scored.sort()
  for (_, i) in scored: result.add i

func fitCluster*(graph: Graph, clusterIndex: int, viewW, viewH: float32, minZoom = 0.9'f32): Camera =
  ## Kamera, die einen Cluster samt Rand einpasst (mindestens `minZoom`, damit
  ## die Labels lesbar sind).
  let camera = graph.clusters[clusterIndex]
  var minX, minY = high(float32)
  var maxX, maxY = low(float32)
  for member in camera.members:
    minX = min(minX, graph.nodes[member].x)
    maxX = max(maxX, graph.nodes[member].x)
    minY = min(minY, graph.nodes[member].y)
    maxY = max(maxY, graph.nodes[member].y)
  let w = max(maxX - minX, 60.0'f32) * 1.8'f32
  let h = max(maxY - minY, 60.0'f32) * 1.8'f32
  result.zoom = clamp(min(viewW / w, viewH / h), minZoom, 4.0'f32)
  result.offsetX = viewW / 2 - (minX + maxX) / 2 * result.zoom
  result.offsetY = viewH / 2 - (minY + maxY) / 2 * result.zoom
