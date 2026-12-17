import React from "react";
import { AbsoluteFill, Composition, Img, Sequence, interpolate, staticFile, useCurrentFrame, useVideoConfig } from "remotion";

const SHOTS = Array.from({ length: 12 }, (_, i) => ({
  image: `slides/slide-${String(i + 1).padStart(2, "0")}.png`,
  start: i * 5,
  end: (i + 1) * 5,
  fullFrame: i % 4 === 0,
  motion: ["scroll-down", "zoom-out", "scroll-up", "zoom-in"][i % 4],
}));

const Shot: React.FC<{ s: (typeof SHOTS)[number] }> = ({ s }) => {
  const frame = useCurrentFrame();
  const { durationInFrames } = useVideoConfig();
  const t = interpolate(frame, [0, durationInFrames], [0, 1], { extrapolateLeft: "clamp", extrapolateRight: "clamp" });
  const y = s.motion === "scroll-down" ? -220 * t : s.motion === "scroll-up" ? -220 * (1 - t) : 0;
  const scale = s.motion === "zoom-in" ? 1 + 0.1 * t : s.motion === "zoom-out" ? 1.08 - 0.08 * t : 1;

  if (s.fullFrame) {
    const x = s.motion === "scroll-down" ? -110 * (2 * t - 1) : 0;
    return (
      <AbsoluteFill style={{ backgroundColor: "black", overflow: "hidden" }}>
        <Img
          src={staticFile(s.image)}
          style={{ width: 2140, height: 1080, objectFit: "cover", transform: `translate(${x}px, 0px) scale(${scale})` }}
        />
      </AbsoluteFill>
    );
  }
  return (
    <AbsoluteFill style={{ backgroundColor: "black", overflow: "hidden" }}>
      <Img
        src={staticFile(s.image)}
        style={{
          position: "absolute", width: "100%", height: "100%", objectFit: "cover",
          filter: "blur(48px) brightness(0.68) saturate(0.85)", transform: "scale(1.15)",
        }}
      />
      <Img
        src={staticFile(s.image)}
        style={{
          position: "absolute", width: 860, left: (1920 - 860) / 2, top: 0,
          boxShadow: "0 0 60px rgba(0,0,0,0.5)",
          transform: `translate(0px, ${y}px) scale(${scale})`,
        }}
      />
    </AbsoluteFill>
  );
};

const Bench60s: React.FC = () => (
  <AbsoluteFill style={{ backgroundColor: "black" }}>
    {SHOTS.map((s, i) => (
      <Sequence key={i} from={s.start * 30} durationInFrames={(s.end - s.start) * 30}>
        <Shot s={s} />
      </Sequence>
    ))}
  </AbsoluteFill>
);

export const Root: React.FC = () => (
  <Composition id="Bench60s" component={Bench60s} durationInFrames={1800} fps={30} width={1920} height={1080} />
);
