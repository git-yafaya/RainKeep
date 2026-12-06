// 模拟拾雨的动态分段：8 个线程各下一段，某段下完就把剩余最多的那段对半劈开接着下

const WORKER_SPEEDS = [1.0, 0.6, 1.4, 0.75, 1.2, 0.5, 1.3, 0.8];
const MIN_SPLIT = 0.01;
// 宣传片里那个 3.2 GB 视频的下载速度，调到在「自动分类」镜头前刚好下完
export const VLOG_SPEED = 0.00065;

// frames: 已经下载了多少帧；speed: 每个线程每帧下完全文件的比例；paused(frame) 为真时不前进
export function simulateSegments(frames, speed, paused = () => false) {
  const segments = WORKER_SPEEDS.map((rate, i) => ({
    start: i / WORKER_SPEEDS.length,
    end: (i + 1) / WORKER_SPEEDS.length,
    pos: i / WORKER_SPEEDS.length,
    rate,
  }));
  for (let frame = 0; frame < frames; frame++) {
    if (paused(frame)) continue;
    for (const segment of segments) {
      if (segment.pos >= segment.end) continue;
      segment.pos = Math.min(segment.end, segment.pos + segment.rate * speed);
      if (segment.pos < segment.end) continue;
      const largest = segments.reduce((a, b) => (b.end - b.pos > a.end - a.pos ? b : a));
      const remaining = largest.end - largest.pos;
      if (remaining < MIN_SPLIT) continue;
      const mid = largest.pos + remaining / 2;
      segments.push({ start: mid, end: largest.end, pos: mid, rate: segment.rate });
      largest.end = mid;
    }
  }
  const done = segments.reduce((sum, s) => sum + (s.pos - s.start), 0);
  return { segments, progress: Math.min(1, done) };
}
