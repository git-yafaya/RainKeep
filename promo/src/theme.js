// 宣传片配色：照 prototype/index.html 的五套主题，按时间表在主题之间渐变
import { interpolateColors } from 'remotion';
import { THEME_RESET, THEME_SWITCHES } from './timeline.js';

const THEMES = {
  light: {
    name: '浅色', page: '#e9e9ed', window: '#ffffff', sidebar: '#f5f5f7', text: '#1d1d1f', text2: '#6e6e73', text3: '#a1a1a6',
    line: 'rgba(0, 0, 0, 0.07)', tree: 'rgba(0, 0, 0, 0.16)', selected: 'rgba(0, 0, 0, 0.07)', track: 'rgba(0, 0, 0, 0.07)',
    accent: '#007aff', seg: 'rgba(0, 0, 0, 0.05)', segOn: '#ffffff', edge: 'rgba(0, 0, 0, 0.12)', drop: 'rgba(0, 0, 0, 0.18)',
  },
  dark: {
    name: '深色', page: '#0e0e10', window: '#1e1e20', sidebar: '#252527', text: '#f5f5f7', text2: '#98989d', text3: '#636366',
    line: 'rgba(255, 255, 255, 0.07)', tree: 'rgba(255, 255, 255, 0.16)', selected: 'rgba(255, 255, 255, 0.09)', track: 'rgba(255, 255, 255, 0.09)',
    accent: '#0a84ff', seg: 'rgba(255, 255, 255, 0.06)', segOn: '#3a3a3c', edge: 'rgba(255, 255, 255, 0.1)', drop: 'rgba(0, 0, 0, 0.6)',
  },
  rainforest: {
    name: '热带雨林', page: '#08130e', window: '#11211a', sidebar: '#0d1b14', text: '#e4f1e8', text2: '#97b5a3', text3: '#5b7867',
    line: 'rgba(228, 241, 232, 0.08)', tree: 'rgba(228, 241, 232, 0.18)', selected: 'rgba(80, 210, 140, 0.16)', track: 'rgba(228, 241, 232, 0.1)',
    accent: '#3fcf8e', seg: 'rgba(228, 241, 232, 0.07)', segOn: '#23402f', edge: 'rgba(228, 241, 232, 0.1)', drop: 'rgba(0, 0, 0, 0.6)',
  },
  orange: {
    name: '初夏橙皮', page: '#f1e2d0', window: '#fffaf3', sidebar: '#fbefdf', text: '#3b2a1c', text2: '#8a6a50', text3: '#c2a284',
    line: 'rgba(120, 70, 20, 0.1)', tree: 'rgba(120, 70, 20, 0.22)', selected: 'rgba(244, 115, 33, 0.15)', track: 'rgba(120, 70, 20, 0.1)',
    accent: '#f47321', seg: 'rgba(120, 70, 20, 0.07)', segOn: '#ffffff', edge: 'rgba(120, 70, 20, 0.14)', drop: 'rgba(120, 70, 20, 0.2)',
  },
  gardenia: {
    name: '雨后栀子', page: '#dfe5e1', window: '#fbfbf7', sidebar: '#f0f3ee', text: '#26302b', text2: '#69766f', text3: '#a3aea8',
    line: 'rgba(40, 60, 50, 0.08)', tree: 'rgba(40, 60, 50, 0.18)', selected: 'rgba(94, 140, 120, 0.15)', track: 'rgba(40, 60, 50, 0.08)',
    accent: '#5e8c78', seg: 'rgba(40, 60, 50, 0.05)', segOn: '#ffffff', edge: 'rgba(40, 60, 50, 0.12)', drop: 'rgba(40, 60, 50, 0.18)',
  },
};

const FADE = 8;
// 从第 at 帧开始用 FADE 帧渐变到该主题
export const THEME_SCHEDULE = [
  { at: 0, theme: 'light' },
  ...['dark', 'rainforest', 'orange', 'gardenia'].map((theme, i) => ({ at: THEME_SWITCHES[i], theme })),
  { at: THEME_RESET, theme: 'light' },
];

export function themeAt(frame) {
  const index = THEME_SCHEDULE.findLastIndex((step) => frame >= step.at);
  const current = THEMES[THEME_SCHEDULE[index].theme];
  const t = Math.min(1, (frame - THEME_SCHEDULE[index].at) / FADE);
  if (index === 0 || t >= 1) return current;
  const previous = THEMES[THEME_SCHEDULE[index - 1].theme];
  const mixed = { name: t < 0.5 ? previous.name : current.name };
  for (const key of Object.keys(current)) {
    if (key !== 'name') mixed[key] = interpolateColors(t, [0, 1], [previous[key], current[key]]);
  }
  return mixed;
}
