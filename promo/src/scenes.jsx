// 宣传片分镜：开场图标 → 一个连续机位的主窗口（接管浏览器、分段、断点续传、分类、文件夹同步、主题）→ 结尾
// 帧号都是整片的绝对帧（30fps），主窗口里的元素放在同一个「世界」坐标系里，靠镜头推拉平移
import { useCurrentFrame } from 'remotion';
import { simulateSegments, VLOG_SPEED } from './segments.js';
import { CLICK, CUT, DROP_HIT, OFFLINE, RENAME_COMMIT, SORT_LANDS, VLOG_IN } from './timeline.js';
import {
  AppIcon, AppWindow, CAT, Cursor, FileIcon, Flyer, FolderIcon, FONT, ITEM_H, PlainWindow, ROW_H, SIDEBAR, Sidebar, TaskRow, TOOLBAR_H,
  ease, indentOf, itemY, tint, useTheme,
} from './ui.jsx';

export const INTRO_END = CUT.main + 20;
export const MAIN_END = CUT.outro + 20;

const linear = (t) => t;

// ---------- 开场 ----------
export function Intro() {
  const frame = useCurrentFrame();
  const drop = ease(frame, [DROP_HIT - 22, DROP_HIT], [0, 1], (t) => t * t);
  const ripple = ease(frame, [DROP_HIT - 2, DROP_HIT + 30], [0, 1]);
  const title = ease(frame, [30, 48], [0, 1]);
  const sub = ease(frame, [38, 56], [0, 1]);
  const exit = ease(frame, [CUT.main, CUT.main + 18], [0, 1]);
  return (
    <div
      style={{
        position: 'absolute', inset: 0, display: 'flex', flexDirection: 'column', alignItems: 'center', justifyContent: 'center',
        fontFamily: FONT, opacity: 1 - exit, transform: `scale(${1 + exit * 0.4})`,
      }}
    >
      <AppIcon size={260} drop={drop} ripple={ripple} />
      <div style={{ fontSize: 96, fontWeight: 600, color: '#1d1d1f', marginTop: 44, letterSpacing: 8, opacity: title, transform: `translateY(${(1 - title) * 14}px)` }}>拾雨</div>
      <div style={{ fontSize: 34, color: '#6e6e73', marginTop: 10, opacity: sub }}>macOS 下载器</div>
    </div>
  );
}

// ---------- 镜头 ----------
const SCREEN_ANCHOR = { x: 960, y: 620 };
// [帧, 世界坐标 x, y, 缩放]：这个世界点放在画面锚点上
const CAMERA = [
  [CUT.main + 4, 550, 340, 1.05],
  [CUT.browser, 550, 340, 1.35],
  [CUT.browser + 18, -590, 280, 1.45],
  [CLICK + 6, -590, 280, 1.45],
  [CUT.segments, 520, 200, 1.5],
  [CUT.segments + 26, 600, 110, 2.1],
  [CUT.resume, 600, 110, 2.25],
  [CUT.categories, 600, 115, 2.05],
  [CUT.categories + 25, 520, 280, 1.4],
  [CUT.folder, 560, 280, 1.45],
  [CUT.themes, 560, 280, 1.45],
  [CUT.outro - 12, 550, 280, 1.5],
  [CUT.outro + 8, 550, 280, 0.6],
];

function cameraAt(frame) {
  const frames = CAMERA.map((k) => k[0]);
  const [x, y, scale] = [1, 2, 3].map((i) => ease(frame, frames, CAMERA.map((k) => k[i])));
  return `translate(${SCREEN_ANCHOR.x}px, ${SCREEN_ANCHOR.y}px) scale(${scale}) translate(${-x}px, ${-y}px)`;
}

// ---------- 字幕 ----------
const CAPTIONS = [
  { from: CUT.browser, to: CUT.segments, title: '接管浏览器下载', sub: '在浏览器里点下载，任务直接进入拾雨。' },
  { from: CUT.segments, to: CUT.resume, title: '多线程分段下载', sub: '一个文件分成多段，同时下载。' },
  { from: CUT.resume, to: CUT.categories, title: '断点续传', sub: '网络恢复后，从断点继续下载。' },
  { from: CUT.categories, to: CUT.folder, title: '自动分类', sub: '按你的习惯，把下完的文件归进分类。' },
  { from: CUT.folder, to: CUT.themes, title: '文件夹就是分类', sub: '在访达里改名或移动，拾雨同步更新。' },
  { from: CUT.themes, to: CUT.outro - 10, title: '主题', sub: null },
];

export function Captions() {
  const frame = useCurrentFrame();
  const T = useTheme();
  const caption = CAPTIONS.find((c) => frame >= c.from && frame < c.to);
  if (!caption) return null;
  const t = Math.min(ease(frame, [caption.from, caption.from + 10], [0, 1]), ease(frame, [caption.to - 8, caption.to], [1, 0]));
  return (
    <div style={{ position: 'absolute', top: 64, width: '100%', textAlign: 'center', fontFamily: FONT, opacity: t, transform: `translateY(${(1 - t) * 14}px)` }}>
      <div style={{ fontSize: 64, fontWeight: 600, color: T.text, letterSpacing: 1 }}>{caption.title}</div>
      <div style={{ fontSize: 30, color: T.text2, marginTop: 14 }}>{caption.sub ?? T.name}</div>
    </div>
  );
}

// ---------- 主窗口里的任务 ----------
const WIN = { w: 1100, h: 560, sidebar: 210 };
const VLOG_GB = 3.2;
const vlogState = (frame) =>
  simulateSegments(Math.max(0, frame - VLOG_IN), VLOG_SPEED, (f) => f + VLOG_IN >= OFFLINE[0] && f + VLOG_IN < OFFLINE[1]);
// 视频下完的帧，自动分类镜头从这里接上
const VLOG_DONE = (() => {
  let frame = VLOG_IN;
  while (vlogState(frame).progress < 1) frame++;
  return frame;
})();

const DOWNLOADS = [
  { id: 'pdf', ext: 'PDF', color: CAT.doc, name: '机器学习讲义.pdf', size: 12, speed: 0.9, from: 0.03, target: 'study' },
  { id: 'mp3', ext: 'MP3', color: CAT.audio, name: '播客第12期.mp3', size: 54, speed: 3.6, from: 0.05, target: 'audio' },
  { id: 'png', ext: 'PNG', color: CAT.image, name: '首页设计稿.png', size: 6.8, speed: 1.2, from: 0.08, target: 'design' },
];
const ALBUM = { ext: 'ZIP', color: CAT.archive, name: '相册备份.zip', meta: '1.2 GB' };
const FLIGHT = 15;
// 四个文件按这个顺序飞进分类，各自落在 SORT_LANDS 的拍点上
const SORT_ORDER = ['video', 'design', 'audio', 'study'];
const landAt = (target) => SORT_LANDS[SORT_ORDER.indexOf(target)];
const doneAt = (target) => landAt(target) - FLIGHT - 2;
if (VLOG_DONE > landAt('video') - FLIGHT) throw new Error(`视频第 ${VLOG_DONE} 帧才下完，赶不上飞进分类的拍点`);
const GLOW = 30;

const rowCenter = (rowY) => ({ x: WIN.sidebar + 32, y: TOOLBAR_H + rowY + ROW_H / 2 });
const sidebarSpot = (id) => ({ x: indentOf(SIDEBAR.find((s) => s.id === id).level) + 40, y: itemY[id] + ITEM_H / 2 });
const jitter = (frame, seed) => Math.sin(frame / 4 + seed) * 0.06;

function vlogMeta(frame, progress) {
  const done = (progress * VLOG_GB).toFixed(1);
  if (progress >= 1) return `${VLOG_GB} GB`;
  if (frame >= OFFLINE[0] && frame < OFFLINE[1]) return `网络中断，正在重试… · ${done} / ${VLOG_GB} GB`;
  const speed = 46.2 * (1 + jitter(frame, 0));
  const seconds = Math.round(((1 - progress) * VLOG_GB * 1024) / speed);
  return `${speed.toFixed(1)} MB/s · 剩余 ${Math.floor(seconds / 60)} 分 ${seconds % 60} 秒 · ${done} / ${VLOG_GB} GB`;
}

// ---------- 浏览器 ----------
const BROWSER = { x: -900, y: 60, w: 620, h: 440 };
const PAGE_FILES = [
  { ext: 'MP4', color: CAT.video, name: '旅行vlog-4K.mp4', size: '3.2 GB' },
  { ext: 'JPG', color: CAT.image, name: '海边日落.jpg', size: '8.4 MB' },
  { ext: 'MP3', color: CAT.audio, name: '海浪白噪音.mp3', size: '22 MB' },
];
const FILE_ROW_TOP = 150;
const FILE_ROW_H = 52;
const BUTTON = { w: 84, h: 28 };

function Browser({ frame }) {
  const T = useTheme();
  const pressed = frame >= CLICK && frame < CLICK + 6;
  const url = (
    <div style={{ flex: 1, height: 24, borderRadius: 7, background: T.seg, fontSize: 12, color: T.text2, display: 'flex', alignItems: 'center', justifyContent: 'center' }}>
      drive.example.com/travel
    </div>
  );
  return (
    <PlainWindow x={BROWSER.x} y={BROWSER.y} width={BROWSER.w} height={BROWSER.h} title={url}>
      <div style={{ padding: '22px 30px', color: T.text }}>
        <div style={{ fontSize: 24, fontWeight: 600 }}>旅行素材</div>
        <div style={{ fontSize: 13, color: T.text2, marginTop: 6 }}>3 个文件</div>
      </div>
      {PAGE_FILES.map((file, i) => (
        <div
          key={file.name}
          style={{
            position: 'absolute', left: 30, right: 30, top: FILE_ROW_TOP + i * FILE_ROW_H, height: FILE_ROW_H,
            borderTop: `1px solid ${T.line}`, display: 'flex', alignItems: 'center', gap: 12,
          }}
        >
          <FileIcon ext={file.ext} color={file.color} size={28} />
          <div style={{ fontSize: 14, color: T.text }}>{file.name}</div>
          <div style={{ fontSize: 12, color: T.text2 }}>{file.size}</div>
          <div
            style={{
              marginLeft: 'auto', width: BUTTON.w, height: BUTTON.h, borderRadius: 7, fontSize: 13,
              display: 'flex', alignItems: 'center', justifyContent: 'center',
              background: i === 0 ? T.accent : T.seg, color: i === 0 ? '#fff' : T.text,
              transform: `scale(${i === 0 && pressed ? 0.92 : 1})`,
            }}
          >
            下载
          </div>
        </div>
      ))}
    </PlainWindow>
  );
}
// 第一行的「下载」按钮贴着行右侧，行左右各留 30
const buttonCenter = { x: BROWSER.x + BROWSER.w - 30 - BUTTON.w / 2, y: BROWSER.y + FILE_ROW_TOP + FILE_ROW_H / 2 };

// ---------- 访达 ----------
const FINDER = { x: 540, y: 150, w: 500, h: 200 };
const RENAME = { in: CUT.folder + 2, select: 660, edit: 666, typed: [672, 677, 682], commit: RENAME_COMMIT, out: CUT.themes - 8 };
const NEW_NAME = '视觉稿';
const FINDER_ROWS = [
  { folder: true, name: '设计稿' },
  { ext: 'PDF', color: CAT.doc, name: '需求说明.pdf' },
  { ext: 'XLS', color: '#34c759', name: '排期表.xlsx' },
];

function Finder({ frame }) {
  const T = useTheme();
  const offset = ease(frame, [RENAME.in, RENAME.in + 18, RENAME.out, RENAME.out + 16], [720, 0, 0, 720]);
  if (offset >= 720) return null;
  const selected = frame >= RENAME.select;
  const editing = frame >= RENAME.edit && frame < RENAME.commit;
  const typed = RENAME.typed.filter((at) => frame >= at).length;
  const folderName = frame >= RENAME.commit ? NEW_NAME : typed > 0 ? NEW_NAME.slice(0, typed) : '设计稿';
  const title = <div style={{ fontSize: 13, fontWeight: 600, color: T.text }}>项目 A</div>;
  return (
    <div style={{ position: 'absolute', inset: 0, transform: `translateX(${offset}px)` }}>
      <PlainWindow x={FINDER.x} y={FINDER.y} width={FINDER.w} height={FINDER.h} title={title}>
        <div style={{ padding: '8px 16px 4px', fontSize: 11, color: T.text3 }}>名称</div>
        {FINDER_ROWS.map((row, i) => {
          const active = i === 0 && selected && !editing;
          return (
            <div
              key={row.name}
              style={{
                height: 32, margin: '0 8px', padding: '0 8px', borderRadius: 6, display: 'flex', alignItems: 'center', gap: 10,
                background: active ? T.accent : 'transparent', color: active ? '#fff' : T.text, fontSize: 13,
              }}
            >
              {row.folder ? <FolderIcon /> : <FileIcon ext={row.ext} color={row.color} size={20} />}
              {i === 0 && editing ? (
                <div style={{ padding: '1px 4px', borderRadius: 4, background: T.window, boxShadow: `0 0 0 2px ${tint(T.accent, 60)}` }}>
                  <span style={{ background: typed === 0 ? tint(T.accent, 30) : 'transparent' }}>{folderName}</span>
                  <span style={{ display: 'inline-block', width: 1.5, height: 14, marginLeft: 1, verticalAlign: -2, background: typed > 0 ? T.text : 'transparent' }} />
                </div>
              ) : (i === 0 ? folderName : row.name)}
            </div>
          );
        })}
      </PlainWindow>
    </div>
  );
}

// ---------- 主窗口镜头 ----------
export function Main() {
  const frame = useCurrentFrame();
  const T = useTheme();
  const opacity = ease(frame, [CUT.main + 4, CUT.main + 24, CUT.outro - 12, CUT.outro + 6], [0, 1, 1, 0]);

  const vlog = vlogState(frame);
  const vlogInsert = ease(frame, [VLOG_IN - 2, VLOG_IN + 12], [0, 1]);
  const offline = frame >= OFFLINE[0] && frame < OFFLINE[1];

  const flights = [
    { ext: 'MP4', color: CAT.video, rowY: 0, target: 'video' },
    ...DOWNLOADS.map((d, i) => ({ ...d, rowY: (i + vlogInsert) * ROW_H })),
  ].map((f) => ({ ...f, t: ease(frame, [landAt(f.target) - FLIGHT, landAt(f.target)], [0, 1]), landed: landAt(f.target) }));

  const highlight = {};
  flights.forEach((f) => {
    if (frame >= f.landed) highlight[f.target] = { amount: ease(frame, [f.landed, f.landed + GLOW], [1, 0]), color: f.color };
  });
  if (frame >= RENAME.commit) highlight.design = { amount: ease(frame, [RENAME.commit, RENAME.commit + GLOW], [1, 0]), color: T.accent };

  const cursorMove = ease(frame, [196, CLICK - 4], [0, 1]);
  const cursorStart = { x: BROWSER.x + 380, y: BROWSER.y + 380 };
  const cursor = {
    x: cursorStart.x + (buttonCenter.x - 6 - cursorStart.x) * cursorMove,
    y: cursorStart.y + (buttonCenter.y - 4 - cursorStart.y) * cursorMove,
  };

  return (
    <div style={{ position: 'absolute', inset: 0, opacity }}>
      <div style={{ position: 'absolute', left: 0, top: 0, transformOrigin: '0 0', transform: cameraAt(frame) }}>
        <Browser frame={frame} />
        <div style={{ position: 'absolute', left: 0, top: 0 }}>
          <AppWindow width={WIN.w} height={WIN.h} sidebarWidth={WIN.sidebar} sidebar={<Sidebar highlight={highlight} names={frame >= RENAME.commit ? { design: NEW_NAME } : {}} />}>
            {vlogInsert > 0 && (
              <TaskRow
                ext="MP4" color={CAT.video} name="旅行vlog-4K.mp4" opacity={vlogInsert}
                progress={vlog.progress} segments={vlog.segments} dim={offline}
                barHeight={ease(frame, [300, 316, 500, 514], [3, 6, 6, 3])}
                meta={vlogMeta(frame, vlog.progress)}
              />
            )}
            {DOWNLOADS.map((d, i) => {
              const progress = ease(frame, [CUT.main + 4, doneAt(d.target)], [d.from, 1], linear);
              const meta = progress < 1
                ? `${(d.speed * (1 + jitter(frame, i + 1))).toFixed(1)} MB/s · ${(progress * d.size).toFixed(1)} / ${d.size} MB`
                : `${d.size} MB`;
              return <TaskRow key={d.id} ext={d.ext} color={d.color} name={d.name} progress={progress} meta={meta} y={(i + vlogInsert) * ROW_H} />;
            })}
            <TaskRow {...ALBUM} progress={1} y={(DOWNLOADS.length + vlogInsert) * ROW_H} />
          </AppWindow>
        </div>
        <Finder frame={frame} />
        <Flyer ext="MP4" color={CAT.video} from={buttonCenter} to={rowCenter(0)} t={ease(frame, [CLICK + 4, VLOG_IN], [0, 1])} lift={140} />
        {flights.map((f) => (
          <Flyer key={f.target} ext={f.ext} color={f.color} from={rowCenter(f.rowY)} to={sidebarSpot(f.target)} t={f.t} lift={60} endScale={0.5} />
        ))}
        {frame >= 190 && frame < CLICK + 10 && <Cursor x={cursor.x} y={cursor.y} />}
      </div>
    </div>
  );
}

// ---------- 结尾 ----------
export function Outro() {
  const frame = useCurrentFrame();
  const icon = ease(frame, [0, 20], [0, 1]);
  const ripple = ease(frame, [8, 44], [0, 1]);
  const text = ease(frame, [16, 36], [0, 1]);
  const link = ease(frame, [30, 50], [0, 1]);
  const drift = ease(frame, [20, 100], [1, 1.04], linear);
  return (
    <div
      style={{
        position: 'absolute', inset: 0, display: 'flex', flexDirection: 'column', alignItems: 'center', justifyContent: 'center',
        fontFamily: FONT, transform: `scale(${drift})`,
      }}
    >
      <div style={{ opacity: icon, transform: `scale(${0.7 + icon * 0.3})` }}><AppIcon size={220} ripple={ripple} /></div>
      <div style={{ fontSize: 80, fontWeight: 600, color: '#1d1d1f', marginTop: 40, opacity: text, transform: `translateY(${(1 - text) * 14}px)` }}>拾雨 Rainkeep</div>
      <div style={{ fontSize: 32, color: '#6e6e73', marginTop: 14, opacity: text }}>macOS 下载器 · 免费开源</div>
      <div style={{ fontSize: 28, color: '#007aff', marginTop: 36, opacity: link }}>github.com/git-yafaya/RainKeep</div>
    </div>
  );
}
