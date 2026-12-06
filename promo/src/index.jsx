// 拾雨宣传片入口：30 秒 1080p，背景和主题铺在最底层，开场、主窗口、结尾互相叠化，配乐由 scripts/music.mjs 生成
import { AbsoluteFill, Composition, Html5Audio, Sequence, registerRoot, staticFile, useCurrentFrame } from 'remotion';
import { Captions, INTRO_END, Intro, MAIN_END, Main, Outro } from './scenes.jsx';
import { themeAt } from './theme.js';
import { CUT, FPS, TOTAL } from './timeline.js';
import { ThemeContext } from './ui.jsx';

function Promo() {
  const theme = themeAt(useCurrentFrame());
  return (
    <ThemeContext.Provider value={theme}>
      <AbsoluteFill style={{ background: theme.page }}>
        <Html5Audio src={staticFile('music.wav')} />
        <Sequence durationInFrames={INTRO_END}><Intro /></Sequence>
        <Sequence durationInFrames={MAIN_END}><Main /></Sequence>
        <Sequence durationInFrames={MAIN_END}><Captions /></Sequence>
        <Sequence from={CUT.outro}><Outro /></Sequence>
      </AbsoluteFill>
    </ThemeContext.Provider>
  );
}

function Root() {
  return <Composition id="Promo" component={Promo} durationInFrames={TOTAL} fps={FPS} width={1920} height={1080} />;
}

registerRoot(Root);
