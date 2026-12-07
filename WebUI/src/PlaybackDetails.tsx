import { ChevronDown, FileVideo } from 'lucide-react';
import type { ReactNode } from 'react';
import './playback-details.css';

export function PlaybackDetails({children, sidebar}: {children: ReactNode; sidebar?: ReactNode}) {
  return <div className="playback-details">
    <div className={sidebar ? 'playback-details-grid' : 'playback-details-single'}>
      <div className="playback-details-column">{children}</div>
      {sidebar && <div className="playback-details-column">{sidebar}</div>}
    </div>
  </div>;
}

export function PlaybackPanel({title, icon, aside, children}: {
  title: string; icon?: ReactNode; aside?: ReactNode; children: ReactNode;
}) {
  return <section className="playback-panel">
    <div className="playback-panel-heading"><h3>{icon}{title}</h3>{aside}</div>
    {children}
  </section>;
}

export function PlaybackFile({path}: {path: string}) {
  return <details className="playback-file">
    <summary><FileVideo size={16} aria-hidden="true"/> Saved file <ChevronDown size={15} aria-hidden="true"/></summary>
    <code>{path}</code>
  </details>;
}
