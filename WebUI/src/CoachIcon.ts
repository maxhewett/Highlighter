import { createLucideIcon } from 'lucide-react';

export const CoachIcon = createLucideIcon('Coach', [
  ['rect', {x: '3', y: '4', width: '18', height: '17', rx: '3', key: 'board'}],
  ['path', {d: 'M9 4V2h6v2M7 8l3 3m0-3-3 3', key: 'opponent'}],
  ['circle', {cx: '8', cy: '16', r: '1.5', key: 'player'}],
  ['path', {d: 'M12 16c3 0 4-2 4-7m-2.5 2 2.5-2.5 2.5 2.5', key: 'route'}],
]);
