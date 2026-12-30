// The quiet pages: the notch at the top of the screen, with Peek hanging from it and watching the pointer.
// It keeps the look you picked on the landing page. As you read on, the notch and Peek slide away with the page.
import { PeekView, FINISHES } from '/peek.js';
import { Island, NOTCH } from '/island.js';
import '/world.js';

const now = () => performance.now() / 1000, clamp = (x, a, b) => Math.min(Math.max(x, a), b);
const reduced = matchMedia('(prefers-reduced-motion: reduce)').matches;
const kept = localStorage.getItem('nsg-finish-v3');
const finish = FINISHES[kept] ? kept : 'gummy';
document.dispatchEvent(new CustomEvent('nsg:look', { detail: finish }));

const isl = new Island(document.getElementById('island'), 1);
const canvas = document.getElementById('pagePeek');
const NOTCH_Y = 0.12;
const view = new PeekView(canvas, { finish, unitsW: 4.4, unitsH: 3.9, notchY: NOTCH_Y, state: 'idle' });
let U = 44;
const place = () => {
  const s = clamp(innerWidth / 1200, 0.9, 1.1);
  isl.setScale(s); isl.set('', { kind: 'notch' }); isl.snap();
  U = 44 * s;
  view.resize(4.4 * U, 3.9 * U, Math.min(devicePixelRatio || 1, 2));
  canvas.style.top = (NOTCH.h * s - NOTCH_Y * U - 2) + 'px';
};
place(); addEventListener('resize', place);
addEventListener('pointermove', e => {
  const r = canvas.getBoundingClientRect();
  view.gazeTarget = [clamp((e.clientX - r.left - r.width / 2) / 400, -1, 1) * 0.14, clamp((e.clientY - r.top - r.height * 0.3) / 400, -1, 1) * -0.1];
  view.gazeMix = 1;
}, { passive: true });

const stage = document.querySelector('.stage');
const slide = () => { canvas.style.transform = `translateY(${-Math.min(scrollY, 400)}px)`; };
addEventListener('scroll', slide, { passive: true }); slide();
setTimeout(() => { if (!reduced) view.puppet.play('wave', now()); }, 1400);
requestAnimationFrame(() => document.body.classList.add('ready'));
// one still frame is enough for reduced motion; nothing is drawn once Peek has scrolled away
const frame = () => { if (scrollY < 400 && !document.hidden) view.draw(now()); if (!reduced) requestAnimationFrame(frame); };
requestAnimationFrame(frame);
if (reduced) setTimeout(frame, 600);
