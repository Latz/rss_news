## Animationshilfen: Easing, Annaeherung und Puls. Rein, deltazeit-basiert.
import std/math

func easeOutCubic*(progress: float32): float32 =
  ## Schnell starten, sanft auslaufen (t in 0..1).
  let remaining = 1.0'f32 - clamp(progress, 0.0'f32, 1.0'f32)
  1.0'f32 - remaining * remaining * remaining

func easeOutBack*(progress: float32): float32 =
  ## Leichtes Ueberschwingen am Ende ("Spross schiesst hervor").
  const overshoot = 1.70158'f32
  const overshootPlusOne = overshoot + 1.0'f32
  let remaining = clamp(progress, 0.0'f32, 1.0'f32) - 1.0'f32
  1.0'f32 + overshootPlusOne * remaining * remaining * remaining + overshoot * remaining * remaining

func approach*(current, target, rate, deltaSeconds: float32): float32 =
  ## Exponentielle Annaeherung (unabhaengig von der Framerate).
  current + (target - current) * (1.0'f32 - exp(-rate * deltaSeconds))

func lerp*(startValue, to, progress: float32): float32 = startValue + (to - startValue) * progress

func pulse*(time, freqHz, amplitude: float32, phase = 0.0'f32): float32 =
  ## Atmen: Skalierungsfaktor um 1.0 mit gegebener Frequenz und Amplitude.
  1.0'f32 + amplitude * sin(2.0'f32 * PI.float32 * freqHz * time + phase)
