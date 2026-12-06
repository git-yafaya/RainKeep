// 宣传片时间表：画面和配乐共用，镜头切换都落在 120 BPM 的拍点上（每拍 15 帧）
export const FPS = 30;
export const TOTAL = 900;
export const BPM = 120;
export const BEAT_FRAMES = (FPS * 60) / BPM;

// 每个镜头开始的帧
export const CUT = {
  intro: 0,
  main: 60,
  browser: 180,
  segments: 300,
  resume: 420,
  categories: 510,
  folder: 630,
  themes: 720,
  outro: 810,
};
// 开场水滴落进水面的帧
export const DROP_HIT = 26;
// 断网的帧区间
export const OFFLINE = [440, 472];
// 主题切换的帧，每拍换一套
export const THEME_SWITCHES = [735, 750, 765, 780];
// 结尾前换回浅色
export const THEME_RESET = 800;
// 镜头里的动作也踩拍：点下载、文件落进列表、四个文件依次飞进分类、改名回车
export const CLICK = 225;
export const VLOG_IN = 270;
export const SORT_LANDS = [540, 555, 570, 585];
export const RENAME_COMMIT = 690;
