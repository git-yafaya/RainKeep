// 自检分段模拟：各段首尾相接覆盖整个文件，进度单调增加，最终下完
import assert from 'node:assert/strict';
import { simulateSegments, VLOG_SPEED } from '../src/segments.js';
import { OFFLINE, SORT_LANDS, VLOG_IN } from '../src/timeline.js';

const speed = Number(process.argv[2] ?? VLOG_SPEED);
let last = 0;
let finished = -1;
for (let frame = 0; frame <= 600; frame++) {
  const { segments, progress } = simulateSegments(frame, speed, (f) => f + VLOG_IN >= OFFLINE[0] && f + VLOG_IN < OFFLINE[1]);
  assert.ok(progress >= last - 1e-9, `进度倒退：第 ${frame} 帧`);
  const sorted = [...segments].sort((a, b) => a.start - b.start);
  sorted.forEach((s, i) => {
    assert.ok(s.start <= s.pos && s.pos <= s.end + 1e-9, '段内位置越界');
    if (i > 0) assert.ok(Math.abs(sorted[i - 1].end - s.start) < 1e-9, '分段之间有缝或重叠');
  });
  assert.ok(Math.abs(sorted.at(-1).end - 1) < 1e-9 && sorted[0].start === 0, '分段没覆盖整个文件');
  if (finished < 0 && progress >= 1 - 1e-9) finished = frame;
  last = progress;
}
assert.ok(finished > 0, '600 帧内没下完');
assert.ok(VLOG_IN + finished <= SORT_LANDS[0] - 15, `视频第 ${VLOG_IN + finished} 帧才下完，赶不上飞进分类`);
console.log(`分段自检通过，第 ${finished} 帧下完，最终 ${simulateSegments(600, speed).segments.length} 段`);
