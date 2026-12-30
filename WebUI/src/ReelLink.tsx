import { createContext, useContext } from 'react';
import type { ComponentProps } from 'react';

export const ReelNavigation = createContext<(id: string) => void>(() => {});
export const reelLink = (id: string) => '#daily-reels?reel=' + encodeURIComponent(id);

export function ReelLink({id, onClick, ...props}: Omit<ComponentProps<'a'>, 'href'> & {id: string}) {
  const open = useContext(ReelNavigation);
  return <a {...props} href={reelLink(id)} aria-haspopup="dialog" onClick={event => {
    onClick?.(event);
    if (event.defaultPrevented || event.button !== 0 || event.metaKey || event.ctrlKey || event.shiftKey || event.altKey) return;
    event.preventDefault();
    open(id);
  }}/>;
}
