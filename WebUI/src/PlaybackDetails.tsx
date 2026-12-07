import { useId, useState } from 'react';
import type { ReactNode } from 'react';
import { ChevronDown } from 'lucide-react';
import './playback-details.css';

type Chapter = { id: string | number; time: string; title: string; jump: () => void };

export function PlaybackDetails({chapters, details, actions}: {
  chapters?: Chapter[]; details?: ReactNode; actions?: ReactNode;
}) {
  const id = useId();
  const [open, setOpen] = useState<'plays' | 'details' | null>(chapters?.length ? 'plays' : null);
  const playsID = id + '-plays';
  const detailsID = id + '-details';

  function toggle(section: 'plays' | 'details') {
    setOpen(current => current === section ? null : section);
  }

  return <div className="playback-details">
    <div className="playback-bar">
      {!!chapters?.length && <button type="button" className="playback-section-toggle" aria-expanded={open === 'plays'}
        aria-controls={playsID} onClick={() => toggle('plays')}>Plays <ChevronDown size={14} aria-hidden="true"/></button>}
      {details && <button type="button" className="playback-section-toggle" aria-expanded={open === 'details'}
        aria-controls={detailsID} onClick={() => toggle('details')}>Details <ChevronDown size={14} aria-hidden="true"/></button>}
      {actions && <div className="playback-bar-actions">{actions}</div>}
    </div>
    {!!chapters?.length && <ol id={playsID} className="playback-chapters" aria-label="Plays" hidden={open !== 'plays'}>
      {chapters.map(({id: chapterID, time, title, jump}) => <li key={chapterID}>
        <button type="button" className="playback-chapter" onClick={jump}>
          <span className="playback-chapter-time">{time}</span><span>{title}</span>
        </button>
      </li>)}
    </ol>}
    {details && <div id={detailsID} className="playback-secondary" hidden={open !== 'details'}>
      {details}
    </div>}
  </div>;
}
