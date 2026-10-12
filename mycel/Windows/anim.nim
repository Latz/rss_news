## Animationshilfen: Easing, Annaeherung und Puls. Rein, deltazeit-basiert.
import std/math

func easeOutCubic*(t: float32): float32 =
  ## Schnell starten, sanft auslaufen (t in 0..1).
  let u = 1.0'f32 - clamp(t, 0.0'f32, 1.0'f32)
  1.0'f32 - u * u * u

func easeOutBack*(t: float32): float32 =
  ## Leichtes Ueberschwingen am Ende ("Spross schiesst hervor").
  const c1 = 1.70158'f32
  const c3 = c1 + 1.0'f32
  let u = clamp(t, 0.0'f32, 1.0'f32) - 1.0'f32
  1.0'f32 + c3 * u * u * u + c1 * u * u

func approach*(current, target, rate, dt: float32): float32 =
  ## Exponentielle Annaeherung (unabhaengig von der Framerate).
  current + (target - current) * (1.0'f32 - exp(-rate * dt))

func lerp*(a, b, t: float32): float32 = a + (b - a) * t

func pulse*(time, freqHz, amplitude: float32, phase = 0.0'f32): float32 =
  ## Atmen: Skalierungsfaktor um 1.0 mit gegebener Frequenz und Amplitude.
  1.0'f32 + amplitude * sin(2.0'f32 * PI.float32 * freqHz * time + phase)
