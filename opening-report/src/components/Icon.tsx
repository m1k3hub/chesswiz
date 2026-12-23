// Small inline paths keep the controls independent of font and emoji support.
const paths = {
  sun: 'M12 2v2m0 16v2M2 12h2m16 0h2M5 5l1.4 1.4M17.6 17.6L19 19M5 19l1.4-1.4M17.6 6.4L19 5 M17 12a5 5 0 1 1-10 0 5 5 0 1 1 10 0',
  moon: 'M21 13a9 9 0 1 1-10-10 8 8 0 0 0 10 10Z',
  friend: 'M14 8a4 4 0 1 1-8 0 4 4 0 1 1 8 0M3 20v-2c0-3 3-4 7-4s7 1 7 4v2M19 6v6m-3-3h6',
  computer: 'M5 7h14a2 2 0 0 1 2 2v9a2 2 0 0 1-2 2H5a2 2 0 0 1-2-2V9a2 2 0 0 1 2-2ZM12 7V3h-2M8 12v2m8-2v2M1 12v3m22-3v3',
  plus: 'M12 4v16M4 12h16',
  book: 'M12 6C9 4 5 4 2 5v14c3-1 7-1 10 1 3-2 7-2 10-1V5c-3-1-7-1-10 1v14',
  prev: 'M15 5l-7 7 7 7',
  next: 'M9 5l7 7-7 7',
  open: 'M6 18 18 6M7 6h11v11',
  Bullet: 'M4 11 14 2c4-1 7 0 8 0 0 4 0 6-2 9l-8 8ZM9 7l8 8M3 16l-1 1m5 2-3 3',
  Blitz: 'M14 2 4 14h7l-1 8 10-13h-7Z',
  Rapid: 'M21 13a9 9 0 1 1-18 0 9 9 0 1 1 18 0M12 8v5l3 2M10 1h4',
  Classical: 'M5 2h14M5 22h14M7 2v5l5 5 5-5V2M7 22v-5l5-5 5 5v5M8 6h8M9 20h6',
  sliders: 'M4 7h7m5 0h4M4 17h3m5 0h8M16 7a2.5 2.5 0 1 1-5 0 2.5 2.5 0 1 1 5 0M12 17a2.5 2.5 0 1 1-5 0 2.5 2.5 0 1 1 5 0',
  tv: 'M4 4h16q2 0 2 2v11q0 2-2 2H4q-2 0-2-2V6q0-2 2-2ZM8 22h8M10 8l5 3.5-5 3.5Z',
  lock: 'M5 10h14v11H5zM8 10V7a4 4 0 0 1 8 0v3',
  flip: 'M7 21V3l-4 4m4-4 4 4m6-4v18l-4-4m4 4 4-4',
};

export default function Icon({ name, size = 20 }: { name: keyof typeof paths; size?: number }) {
  return (
    <svg width={size} height={size} viewBox="0 0 24 24" fill="none" stroke="currentColor"
      strokeWidth="1.8" strokeLinecap="round" strokeLinejoin="round" aria-hidden="true">
      <path d={paths[name]} />
    </svg>
  );
}
