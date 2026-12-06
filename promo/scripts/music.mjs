// 合成宣传片配乐：钢琴感的琶音像雨滴，底下垫和弦与低音，纯代码生成，无版权问题
import { writeFileSync, mkdirSync } from 'node:fs';
import assert from 'node:assert/strict';

const SAMPLE_RATE = 44100;
const SECONDS = 30;
const BPM = 100;
const BEAT = 60 / BPM;
const BAR = BEAT * 4;
const FADE_IN = 1;
const FADE_OUT = 3;
const PEAK = 0.8;

// Cmaj7 → Am7 → Fmaj7 → G6，MIDI 音高
const CHORDS = [
  [48, 55, 59, 64, 67],
  [45, 52, 55, 60, 64],
  [41, 48, 52, 57, 60],
  [43, 50, 55, 59, 64],
];

const total = SAMPLE_RATE * SECONDS;
const left = new Float32Array(total);
const right = new Float32Array(total);
const hz = (midi) => 440 * 2 ** ((midi - 69) / 12);

// 固定种子，每次生成同一首
let seed = 7;
const random = () => ((seed = (seed * 16807) % 2147483647) / 2147483647);

function addNote({ start, length, midi, gain, pan = 0.5, attack = 0.005, decay, harmonics = [1] }) {
  const from = Math.floor(start * SAMPLE_RATE);
  const to = Math.min(total, Math.floor((start + length) * SAMPLE_RATE));
  const freq = hz(midi);
  for (let i = from; i < to; i++) {
    const t = (i - from) / SAMPLE_RATE;
    const envelope = Math.min(1, t / attack) * Math.exp(-t / decay) * Math.min(1, (length - t) / 0.05);
    let sample = 0;
    harmonics.forEach((level, n) => { sample += level * Math.sin(2 * Math.PI * freq * (n + 1) * t); });
    left[i] += sample * envelope * gain * (1 - pan);
    right[i] += sample * envelope * gain * pan;
  }
}

const bars = Math.ceil(SECONDS / BAR);
for (let bar = 0; bar < bars; bar++) {
  const chord = CHORDS[bar % CHORDS.length];
  const barStart = bar * BAR;
  // 和弦垫底：慢起慢落
  chord.slice(1).forEach((midi) => addNote({ start: barStart, length: BAR + 0.4, midi, gain: 0.05, attack: 0.6, decay: 4 }));
  // 低音落在第 1、3 拍
  [0, 2].forEach((beat) => addNote({ start: barStart + beat * BEAT, length: BEAT * 2, midi: chord[0] - 12, gain: 0.16, attack: 0.02, decay: 0.9, harmonics: [1, 0.3] }));
  // 八分音符琶音，左右轮流，偶尔跳一个高音当雨滴
  if (bar === 0) continue;
  for (let step = 0; step < 8; step++) {
    const tone = chord[1 + ((step * 3) % 4)] + 12;
    const drop = random() < 0.18 ? 12 : 0;
    addNote({
      start: barStart + step * (BEAT / 2),
      length: 1.6,
      midi: tone + drop,
      gain: drop ? 0.07 : 0.1,
      pan: step % 2 ? 0.35 : 0.65,
      decay: 0.45,
      harmonics: [1, 0.25, 0.08],
    });
  }
}

let peak = 0;
for (let i = 0; i < total; i++) {
  const t = i / SAMPLE_RATE;
  const fade = Math.min(1, t / FADE_IN, (SECONDS - t) / FADE_OUT);
  left[i] *= fade;
  right[i] *= fade;
  peak = Math.max(peak, Math.abs(left[i]), Math.abs(right[i]));
}
assert.ok(peak > 0 && Number.isFinite(peak), '配乐是空的或含有无效采样');

// 16 位立体声 WAV
const data = Buffer.alloc(total * 4);
for (let i = 0; i < total; i++) {
  data.writeInt16LE(Math.round((left[i] / peak) * PEAK * 32767), i * 4);
  data.writeInt16LE(Math.round((right[i] / peak) * PEAK * 32767), i * 4 + 2);
}
const header = Buffer.alloc(44);
header.write('RIFF', 0);
header.writeUInt32LE(36 + data.length, 4);
header.write('WAVEfmt ', 8);
header.writeUInt32LE(16, 16);
header.writeUInt16LE(1, 20);
header.writeUInt16LE(2, 22);
header.writeUInt32LE(SAMPLE_RATE, 24);
header.writeUInt32LE(SAMPLE_RATE * 4, 28);
header.writeUInt16LE(4, 32);
header.writeUInt16LE(16, 34);
header.write('data', 36);
header.writeUInt32LE(data.length, 40);

mkdirSync(new URL('../public/', import.meta.url), { recursive: true });
writeFileSync(new URL('../public/music.wav', import.meta.url), Buffer.concat([header, data]));
assert.equal(header.length + data.length, 44 + SAMPLE_RATE * SECONDS * 4);
console.log(`music.wav: ${SECONDS}s, 峰值已归一到 ${PEAK}`);
