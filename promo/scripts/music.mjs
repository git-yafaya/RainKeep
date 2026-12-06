// 合成宣传片配乐：120 BPM 钢琴感琶音像雨滴，每个镜头切换换和弦并重拍低音，画面里的动作配一声高音
// 时间都取自 src/timeline.js，和画面共用同一张时间表
import { writeFileSync, mkdirSync } from 'node:fs';
import assert from 'node:assert/strict';
import {
  BPM, CLICK, CUT, DROP_HIT, FPS, OFFLINE, RENAME_COMMIT, SORT_LANDS, THEME_SWITCHES, TOTAL, VLOG_IN,
} from '../src/timeline.js';

const SAMPLE_RATE = 44100;
const SECONDS = TOTAL / FPS;
const BEAT = 60 / BPM;
const EIGHTH = BEAT / 2;
const FADE_IN = 0.5;
const FADE_OUT = 2;
const PEAK = 0.8;
const sec = (frame) => frame / FPS;

// MIDI 音高，第一个是根音
const CHORD = {
  Cmaj7: [48, 55, 59, 64, 67],
  Am7: [45, 52, 55, 60, 64],
  Fmaj7: [41, 48, 52, 57, 60],
  G6: [43, 50, 55, 59, 64],
};
// 每个镜头一个和弦，切镜头就换
const SECTIONS = [
  [CUT.intro, 'Fmaj7'],
  [CUT.main, 'Cmaj7'],
  [CUT.browser, 'Am7'],
  [CUT.segments, 'Fmaj7'],
  [CUT.resume, 'G6'],
  [CUT.categories, 'Cmaj7'],
  [CUT.folder, 'Am7'],
  [CUT.themes, 'Fmaj7'],
  [CUT.outro, 'Cmaj7'],
].map(([frame, name], i, all) => ({ start: sec(frame), end: sec(all[i + 1]?.[0] ?? TOTAL), chord: CHORD[name] }));
const chordAt = (time) => SECTIONS.findLast((s) => time >= s.start).chord;

const total = Math.round(SAMPLE_RATE * SECONDS);
const left = new Float32Array(total);
const right = new Float32Array(total);
const hz = (midi) => 440 * 2 ** ((midi - 69) / 12);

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

// 和弦垫底 + 切镜头的重拍低音
SECTIONS.forEach(({ start, end, chord }, i) => {
  chord.slice(1).forEach((midi) => addNote({ start, length: end - start + 0.4, midi, gain: 0.045, attack: 0.25, decay: 5 }));
  addNote({ start, length: 1.2, midi: chord[0] - 12, gain: i === 0 ? 0.12 : 0.22, attack: 0.01, decay: 0.7, harmonics: [1, 0.35] });
  // 段内每两拍再补一个轻低音
  for (let t = start + BEAT * 2; t < end - 0.01; t += BEAT * 2) {
    addNote({ start: t, length: BEAT * 2, midi: chord[0] - 12, gain: 0.11, attack: 0.02, decay: 0.8, harmonics: [1, 0.3] });
  }
});

// 八分音符琶音：主窗口出现后开始，断网时停住，结尾前收住
const offline = [sec(OFFLINE[0]), sec(OFFLINE[1])];
for (let step = Math.round(sec(CUT.main) / EIGHTH); step * EIGHTH < sec(CUT.outro) - 0.01; step++) {
  const time = step * EIGHTH;
  if (time >= offline[0] && time < offline[1]) continue;
  const chord = chordAt(time);
  addNote({
    start: time, length: 1.4, midi: chord[1 + ((step * 3) % 4)] + 12,
    gain: step % 2 ? 0.07 : 0.095, pan: step % 2 ? 0.35 : 0.65, decay: 0.4, harmonics: [1, 0.25, 0.08],
  });
}

// 画面动作的点缀：一声明亮的高音，像雨滴落下
const HITS = [DROP_HIT, CLICK, VLOG_IN, OFFLINE[1], ...SORT_LANDS, RENAME_COMMIT, ...THEME_SWITCHES, CUT.outro];
HITS.forEach((frame, i) => {
  const time = sec(frame);
  const chord = chordAt(time);
  addNote({ start: time, length: 1.6, midi: chord[1 + (i % 4)] + 24, gain: 0.09, pan: i % 2 ? 0.4 : 0.6, decay: 0.5, harmonics: [1, 0.4, 0.12] });
});

let peak = 0;
for (let i = 0; i < total; i++) {
  const t = i / SAMPLE_RATE;
  const fade = Math.min(1, t / FADE_IN, (SECONDS - t) / FADE_OUT);
  left[i] *= fade;
  right[i] *= fade;
  peak = Math.max(peak, Math.abs(left[i]), Math.abs(right[i]));
}
assert.ok(peak > 0 && Number.isFinite(peak), '配乐是空的或含有无效采样');
// 镜头切换必须落在拍点上，否则画面和节拍会错开
Object.entries(CUT).forEach(([name, frame]) => {
  const beats = sec(frame) / BEAT;
  assert.ok(Math.abs(beats - Math.round(beats)) < 1e-9, `镜头 ${name}（第 ${frame} 帧）没落在拍点上`);
});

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
console.log(`music.wav: ${SECONDS}s, ${BPM} BPM, ${SECTIONS.length} 段和弦, ${HITS.length} 个点缀`);
