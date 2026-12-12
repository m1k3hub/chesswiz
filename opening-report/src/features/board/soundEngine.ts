/*
 * soundEngine — zero-copyright Web Audio API synthesizer for chess board sounds.
 *
 * Synthesizes crisp, subtle woody/acoustic cues (move, capture, castle, check,
 * promote, lowTime, gameStart, gameEnd, premove). Never instantiates an
 * AudioContext before a user gesture, and safely no-ops in headless/jsdom/SSR
 * environments or when muted.
 */

export type BoardSoundKind =
  | 'move'
  | 'capture'
  | 'castle'
  | 'check'
  | 'promote'
  | 'lowTime'
  | 'gameStart'
  | 'gameEnd'
  | 'premove';

let audioCtx: AudioContext | null = null;
let gestureUnlocked = false;
let gestureListenerInstalled = false;

function getAudioContextCtor(): (typeof AudioContext) | null {
  if (typeof window === 'undefined') return null;
  const win = window as unknown as {
    AudioContext?: typeof AudioContext;
    webkitAudioContext?: typeof AudioContext;
  };
  return win.AudioContext || win.webkitAudioContext || null;
}

function ensureAudioContext(): AudioContext | null {
  if (!gestureUnlocked) return null;
  const Ctor = getAudioContextCtor();
  if (!Ctor) return null;
  if (!audioCtx) {
    try {
      audioCtx = new Ctor();
    } catch {
      return null;
    }
  }
  if (audioCtx.state === 'suspended') {
    try {
      const p = audioCtx.resume?.();
      if (p && typeof p.catch === 'function') p.catch(() => {});
    } catch {
      // Ignore autoplay errors in restricted contexts.
    }
  }
  return audioCtx;
}

/** Mark that a user gesture occurred so Web Audio playback is permitted. */
export function unlockBoardAudio(): void {
  gestureUnlocked = true;
}

/** Install lightweight once-per-session browser gesture listeners (idempotent). */
export function installAudioGestureListeners(): void {
  if (gestureListenerInstalled || typeof window === 'undefined') return;
  gestureListenerInstalled = true;
  const onGesture = () => {
    gestureUnlocked = true;
    window.removeEventListener('pointerdown', onGesture, true);
    window.removeEventListener('keydown', onGesture, true);
    window.removeEventListener('mousedown', onGesture, true);
    window.removeEventListener('touchstart', onGesture, true);
  };
  window.addEventListener('pointerdown', onGesture, true);
  window.addEventListener('keydown', onGesture, true);
  window.addEventListener('mousedown', onGesture, true);
  window.addEventListener('touchstart', onGesture, true);
}

/** Reset internal audio state (for deterministic unit testing). */
export function __resetSoundEngineForTests(): void {
  if (audioCtx && typeof audioCtx.close === 'function') {
    try {
      const p = audioCtx.close();
      if (p && typeof p.catch === 'function') p.catch(() => {});
    } catch {
      // Ignore close failures in test stubs.
    }
  }
  audioCtx = null;
  gestureUnlocked = false;
}

function playTone(
  ctx: AudioContext,
  startTime: number,
  freqStart: number,
  freqEnd: number,
  duration: number,
  gainPeak: number,
  type: OscillatorType = 'triangle',
): void {
  const osc = ctx.createOscillator();
  const gain = ctx.createGain();
  osc.type = type;
  osc.frequency.setValueAtTime(freqStart, startTime);
  if (freqEnd !== freqStart) {
    osc.frequency.exponentialRampToValueAtTime(Math.max(20, freqEnd), startTime + duration);
  }
  gain.gain.setValueAtTime(0.0001, startTime);
  gain.gain.linearRampToValueAtTime(gainPeak, startTime + 0.004);
  gain.gain.exponentialRampToValueAtTime(0.0001, startTime + duration);

  osc.connect(gain);
  gain.connect(ctx.destination);
  osc.start(startTime);
  osc.stop(startTime + duration + 0.01);
}

function playWoodNoise(
  ctx: AudioContext,
  startTime: number,
  duration: number,
  filterFreq: number,
  q: number,
  gainPeak: number,
): void {
  if (typeof ctx.createBuffer !== 'function' || typeof ctx.createBufferSource !== 'function') {
    return;
  }
  const sampleRate = ctx.sampleRate || 44100;
  const frameCount = Math.max(1, Math.floor(sampleRate * duration));
  const buffer = ctx.createBuffer(1, frameCount, sampleRate);
  const data = buffer.getChannelData(0);
  // Deterministic lightweight pseudo-noise burst with sharp exponential decay.
  let seed = 0x51a7;
  for (let i = 0; i < frameCount; i++) {
    seed = (seed * 16807) % 2147483647;
    const white = (seed / 2147483647) * 2 - 1;
    const env = Math.exp((-i / frameCount) * 6.5);
    data[i] = white * env;
  }

  const src = ctx.createBufferSource();
  src.buffer = buffer;

  const gain = ctx.createGain();
  gain.gain.setValueAtTime(gainPeak, startTime);
  gain.gain.exponentialRampToValueAtTime(0.0001, startTime + duration);

  if (typeof ctx.createBiquadFilter === 'function') {
    const filter = ctx.createBiquadFilter();
    filter.type = 'bandpass';
    filter.frequency.setValueAtTime(filterFreq, startTime);
    filter.Q.setValueAtTime(q, startTime);
    src.connect(filter);
    filter.connect(gain);
  } else {
    src.connect(gain);
  }
  gain.connect(ctx.destination);
  src.start(startTime);
  src.stop(startTime + duration + 0.01);
}

function playWoodThock(ctx: AudioContext, at: number, bright = false): void {
  const baseFreq = bright ? 215 : 175;
  const endFreq = bright ? 105 : 85;
  playTone(ctx, at, baseFreq, endFreq, 0.055, 0.22, 'triangle');
  playWoodNoise(ctx, at, 0.032, bright ? 1150 : 880, 1.4, 0.16);
}

/**
 * Play a synthesized board sound effect.
 * Returns true if audio nodes were scheduled, false if muted/unavailable.
 */
export function playBoardSound(kind: BoardSoundKind, enabled = true): boolean {
  if (!enabled) return false;
  const ctx = ensureAudioContext();
  if (!ctx) return false;

  try {
    const t = ctx.currentTime;
    switch (kind) {
      case 'move':
        playWoodThock(ctx, t, false);
        break;
      case 'capture':
        playTone(ctx, t, 260, 95, 0.075, 0.26, 'triangle');
        playWoodNoise(ctx, t, 0.055, 1650, 1.1, 0.28);
        break;
      case 'castle':
        playWoodThock(ctx, t, false);
        playWoodThock(ctx, t + 0.075, true);
        break;
      case 'check':
        playWoodThock(ctx, t, true);
        playTone(ctx, t + 0.015, 659.25, 659.25, 0.11, 0.14, 'sine');
        playTone(ctx, t + 0.055, 880.0, 880.0, 0.14, 0.12, 'triangle');
        break;
      case 'promote':
        playTone(ctx, t, 523.25, 523.25, 0.09, 0.14, 'triangle');
        playTone(ctx, t + 0.06, 659.25, 659.25, 0.09, 0.15, 'triangle');
        playTone(ctx, t + 0.12, 783.99, 783.99, 0.16, 0.16, 'sine');
        break;
      case 'lowTime':
        playTone(ctx, t, 1046.5, 920, 0.04, 0.14, 'sine');
        break;
      case 'gameStart':
        playTone(ctx, t, 440, 440, 0.1, 0.11, 'sine');
        playTone(ctx, t + 0.085, 554.37, 554.37, 0.16, 0.12, 'sine');
        break;
      case 'gameEnd':
        playTone(ctx, t, 523.25, 523.25, 0.12, 0.12, 'sine');
        playTone(ctx, t + 0.1, 392.0, 392.0, 0.22, 0.13, 'triangle');
        break;
      case 'premove':
        playTone(ctx, t, 340, 260, 0.03, 0.08, 'sine');
        break;
    }
    return true;
  } catch {
    return false;
  }
}

export function classifyMoveSound(opts: {
  san?: string;
  captured?: boolean;
  isCastle?: boolean;
  isCheck?: boolean;
  isPromotion?: boolean;
}): BoardSoundKind {
  const san = opts.san || '';
  if (opts.isCheck || san.endsWith('+') || san.endsWith('#')) return 'check';
  if (opts.isPromotion || san.includes('=')) return 'promote';
  if (opts.isCastle || san.startsWith('O-O')) return 'castle';
  if (opts.captured || san.includes('x')) return 'capture';
  return 'move';
}
