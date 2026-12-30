import { useLayoutEffect, useRef } from 'react';

// The links and buttons own selection. The pill follows their actual size, including wrapped rows.
export function TabPill({active}: {active: string}) {
  const ref = useRef<HTMLSpanElement>(null);
  useLayoutEffect(() => {
    const pill = ref.current;
    const group = pill?.parentElement;
    if (!pill || !group) return;
    const target = group.querySelector<HTMLElement>(':scope > [aria-current="page"], :scope > [aria-pressed="true"]');
    if (!target) {
      pill.hidden = true;
      return;
    }
    function position() {
      if (!pill || !target) return;
      pill.hidden = target.offsetWidth === 0;
      pill.style.width = target.offsetWidth + 'px';
      pill.style.height = target.offsetHeight + 'px';
      pill.style.translate = `${target.offsetLeft}px ${target.offsetTop}px`;
    }
    position();
    const observer = new ResizeObserver(position);
    observer.observe(group);
    for (const item of group.children) {
      if (item !== pill) observer.observe(item);
    }
    return () => observer.disconnect();
  }, [active]);
  return <span ref={ref} className="tab-pill" aria-hidden="true" hidden/>;
}
