// 宣传片共用的界面零件：照 prototype/index.html 画图标、窗口、侧栏和任务行，颜色跟着当前主题走
import { createContext, useContext } from 'react';
import { Easing, interpolate } from 'remotion';

export const ThemeContext = createContext(null);
export const useTheme = () => useContext(ThemeContext);

// 分类色不随主题变
export const CAT = {
  video: '#a463f2', audio: '#ff375f', image: '#ff9f0a', doc: '#007aff', archive: '#a2845e', installer: '#636366',
};
export const FONT = '-apple-system, "SF Pro Text", "PingFang SC", "Helvetica Neue", sans-serif';
export const TOOLBAR_H = 52;
export const ROW_H = 58;

const EASE = Easing.bezier(0.3, 0.7, 0.2, 1);
const CLAMP = { extrapolateLeft: 'clamp', extrapolateRight: 'clamp' };

// 原型同款缓动，超出区间时停在两端；frames/values 可以是多段关键帧
export const ease = (frame, frames, values, easing = EASE) => interpolate(frame, frames, values, { ...CLAMP, easing });

export const tint = (color, percent) => `color-mix(in oklab, ${color} ${percent}%, transparent)`;
const windowShadow = (T) => `0 0 0 .5px ${T.edge}, 0 20px 60px ${T.drop}`;

// 应用图标：水滴落下（drop 0→1），水面荡开（ripple 0→1）
export function AppIcon({ size, drop = 1, ripple = 1 }) {
  return (
    <svg width={size} height={size} viewBox="100 100 824 824" style={{ filter: 'drop-shadow(0 18px 40px rgba(0,0,0,.16))' }}>
      <defs>
        <clipPath id="icon-shape"><rect x="100" y="100" width="824" height="824" rx="186" /></clipPath>
      </defs>
      <rect x="100" y="100" width="824" height="824" rx="186" fill="#ffffff" />
      <g clipPath="url(#icon-shape)" fill="none" stroke="#1d1d1f" strokeLinecap="round" strokeLinejoin="round">
        <path
          d="M512 290 C462 368 382 460 382 568 a130 130 0 0 0 260 0 C642 460 562 368 512 290 Z"
          strokeWidth="60"
          transform={`translate(0 ${(1 - drop) * -520})`}
        />
        <path d="M262 750 A250 46 0 0 0 762 750" strokeWidth="60" pathLength="1" strokeDasharray="1" strokeDashoffset={1 - ripple} />
        {ripple > 0 && ripple < 1 && (
          <ellipse cx="512" cy="760" rx={250 + ripple * 160} ry={46 + ripple * 30} strokeWidth="14" opacity={(1 - ripple) * 0.5} />
        )}
      </g>
    </svg>
  );
}

// 文件图标：圆角方块，扩展名大写，分类色字 + 同色 14% 淡底
export function FileIcon({ ext, color, size = 32 }) {
  return (
    <div
      style={{
        width: size, height: size, borderRadius: size * 0.22, flexShrink: 0,
        background: tint(color, 14), color, fontWeight: 700, fontSize: size * 0.3,
        display: 'flex', alignItems: 'center', justifyContent: 'center', letterSpacing: 0.2,
      }}
    >
      {ext}
    </div>
  );
}

export function FolderIcon({ size = 20 }) {
  return (
    <svg width={size} height={size * 0.8} viewBox="0 0 20 16">
      <path d="M1 3 a2 2 0 0 1 2-2 h4.5 l2 2 H17 a2 2 0 0 1 2 2 v8 a2 2 0 0 1-2 2 H3 a2 2 0 0 1-2-2 Z" fill="#5ac8fa" />
      <path d="M1 6 h18 v7 a2 2 0 0 1-2 2 H3 a2 2 0 0 1-2-2 Z" fill="#7fd6fb" />
    </svg>
  );
}

export function TrafficLights() {
  return (
    <div style={{ display: 'flex', gap: 8 }}>
      {['#ff5f57', '#febc2e', '#28c840'].map((color) => (
        <div key={color} style={{ width: 12, height: 12, borderRadius: 6, background: color }} />
      ))}
    </div>
  );
}

function Segmented() {
  const T = useTheme();
  return (
    <div style={{ display: 'flex', background: T.seg, borderRadius: 7, padding: 2, fontSize: 12 }}>
      {['全部', '进行中', '已完成'].map((label, i) => (
        <div
          key={label}
          style={{
            padding: '3px 12px', borderRadius: 5, color: T.text,
            background: i === 0 ? T.segOn : 'transparent',
            boxShadow: i === 0 ? `0 0 0 .5px ${T.edge}, 0 1px 2px ${T.edge}` : 'none',
          }}
        >
          {label}
        </div>
      ))}
    </div>
  );
}

// 普通窗口外壳（浏览器、访达）：标题栏 + 内容
export function PlainWindow({ x, y, width, height, title, children }) {
  const T = useTheme();
  return (
    <div style={{ position: 'absolute', left: x, top: y, width, height, borderRadius: 12, background: T.window, boxShadow: windowShadow(T), overflow: 'hidden', fontFamily: FONT }}>
      <div style={{ height: 40, background: T.sidebar, borderBottom: `1px solid ${T.line}`, display: 'flex', alignItems: 'center', gap: 16, padding: '0 14px' }}>
        <TrafficLights />
        {title}
      </div>
      {children}
    </div>
  );
}

// 拾雨主窗口：左侧栏 + 工具栏 + 列表区
export function AppWindow({ width, height, sidebarWidth, sidebar, children }) {
  const T = useTheme();
  return (
    <div style={{ width, height, borderRadius: 12, overflow: 'hidden', background: T.window, boxShadow: windowShadow(T), display: 'flex', fontFamily: FONT }}>
      <div style={{ width: sidebarWidth, background: T.sidebar, borderRight: `1px solid ${T.line}`, position: 'relative', flexShrink: 0 }}>
        <div style={{ position: 'absolute', top: 20, left: 18 }}><TrafficLights /></div>
        {sidebar}
      </div>
      <div style={{ flex: 1, position: 'relative' }}>
        <div style={{ height: TOOLBAR_H, display: 'flex', alignItems: 'center', gap: 14, padding: '0 16px', borderBottom: `1px solid ${T.line}` }}>
          <div style={{ fontSize: 15, fontWeight: 600, color: T.text }}>全部</div>
          <Segmented />
          <div style={{ marginLeft: 'auto', fontSize: 22, fontWeight: 300, color: T.text2 }}>+</div>
        </div>
        <div style={{ position: 'absolute', top: TOOLBAR_H, left: 0, right: 0, bottom: 0, overflow: 'hidden' }}>{children}</div>
      </div>
    </div>
  );
}

// 侧栏分类树：「全部」挂 7 个内置类型，自定义分类最多三级
export const SIDEBAR = [
  { id: 'all', name: '全部', level: 0 },
  { id: 'video', name: '视频', level: 1 },
  { id: 'audio', name: '音频', level: 1 },
  { id: 'image', name: '图片', level: 1 },
  { id: 'doc', name: '文档', level: 1 },
  { id: 'archive', name: '压缩包', level: 1 },
  { id: 'installer', name: '安装包', level: 1 },
  { id: 'other', name: '其他', level: 1 },
  { id: 'work', name: '工作', level: 0, gap: true },
  { id: 'proj', name: '项目 A', level: 1 },
  { id: 'design', name: '设计稿', level: 2 },
  { id: 'study', name: '学习', level: 0, gap: true },
];
export const ITEM_H = 26;
const SIDEBAR_TOP = 52;
export const indentOf = (level) => 14 + level * 16;

export const itemY = (() => {
  const positions = {};
  let y = SIDEBAR_TOP;
  SIDEBAR.forEach((item) => {
    if (item.gap) y += 10;
    positions[item.id] = y;
    y += ITEM_H;
  });
  return positions;
})();

// highlight: { [分类 id]: { amount: 0~1, color } }；names: 改过名的分类
export function Sidebar({ highlight = {}, names = {} }) {
  const T = useTheme();
  return SIDEBAR.map((item) => {
    const y = itemY[item.id];
    const glow = highlight[item.id];
    const background = glow?.amount > 0 ? tint(glow.color, 22 * glow.amount) : item.id === 'all' ? T.selected : 'transparent';
    return (
      <div key={item.id}>
        {item.level > 0 && (
          <div
            style={{
              position: 'absolute', left: indentOf(item.level - 1) + 6, top: y - ITEM_H / 2 + 4, width: 8, height: ITEM_H / 2 + 2,
              borderLeft: `1.5px solid ${T.tree}`, borderBottom: `1.5px solid ${T.tree}`, borderBottomLeftRadius: 6,
            }}
          />
        )}
        <div style={{ position: 'absolute', left: 8, right: 8, top: y, height: ITEM_H, borderRadius: 6, background }} />
        <div
          style={{
            position: 'absolute', left: indentOf(item.level) + 6, top: y, height: ITEM_H, display: 'flex', alignItems: 'center',
            fontSize: 13, fontWeight: item.level === 0 ? 600 : 400, color: T.text,
          }}
        >
          {names[item.id] ?? item.name}
        </div>
      </div>
    );
  });
}

// 进度条：普通任务一整条；分段任务按段画已下部分，段与段之间留缝
function ProgressBar({ progress, segments, height, dim }) {
  const T = useTheme();
  const fill = { position: 'absolute', top: 0, bottom: 0, background: T.accent, opacity: dim ? 0.4 : 1 };
  return (
    <div style={{ position: 'relative', height, borderRadius: height / 2, background: T.track, margin: '5px 0 4px', overflow: 'hidden' }}>
      {segments
        ? segments.map((s) => (
          <div key={s.start}>
            <div style={{ ...fill, left: `${s.start * 100}%`, width: `${(s.pos - s.start) * 100}%` }} />
            {s.start > 0 && <div style={{ position: 'absolute', top: 0, bottom: 0, left: `calc(${s.start * 100}% - 1px)`, width: 2, background: T.window }} />}
          </div>
        ))
        : <div style={{ ...fill, left: 0, width: `${progress * 100}%`, borderRadius: height / 2 }} />}
    </div>
  );
}

// 任务行：文件名 → 进度条 → 灰色小字
export function TaskRow({ ext, color, name, progress, meta, y = 0, opacity = 1, segments, barHeight = 3, dim = false }) {
  const T = useTheme();
  const downloading = progress < 1;
  return (
    <div
      style={{
        position: 'absolute', left: 0, right: 0, top: y, height: ROW_H, opacity,
        display: 'flex', alignItems: 'center', gap: 12, padding: '0 16px', borderBottom: `1px solid ${T.line}`,
      }}
    >
      <FileIcon ext={ext} color={color} />
      <div style={{ flex: 1, minWidth: 0 }}>
        <div style={{ fontSize: 13, color: T.text }}>{name}</div>
        {downloading && <ProgressBar progress={progress} segments={segments} height={barHeight} dim={dim} />}
        <div style={{ fontSize: 11.5, color: T.text2, marginTop: downloading ? 0 : 3, fontVariantNumeric: 'tabular-nums' }}>{meta}</div>
      </div>
    </div>
  );
}

// 文件图标沿弧线从 from 飞到 to，t 为 0~1
export function Flyer({ ext, color, from, to, t, lift = 80, endScale = 1 }) {
  if (t <= 0 || t >= 1) return null;
  const x = from.x + (to.x - from.x) * t;
  const y = from.y + (to.y - from.y) * t - Math.sin(Math.PI * t) * lift;
  const scale = 1 + (endScale - 1) * t;
  return (
    <div style={{ position: 'absolute', left: x - 16, top: y - 16, transform: `scale(${scale})`, filter: 'drop-shadow(0 6px 12px rgba(0,0,0,.18))' }}>
      <FileIcon ext={ext} color={color} />
    </div>
  );
}

export function Cursor({ x, y }) {
  return (
    <svg width="22" height="30" viewBox="0 0 22 30" style={{ position: 'absolute', left: x, top: y, filter: 'drop-shadow(0 2px 3px rgba(0,0,0,.3))' }}>
      <path d="M2 2 L2 24 L8 18 L12 28 L16 26 L12 17 L20 17 Z" fill="#000" stroke="#fff" strokeWidth="1.5" strokeLinejoin="round" />
    </svg>
  );
}
