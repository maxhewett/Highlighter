import { useEffect, useState } from 'react';
import { LoaderCircle, VolumeX, X } from 'lucide-react';

// Only the selected item streams. The cover stays in place while the first frame loads.
export function Teaser({src, title, stop}: {src: string; title: string; stop: () => void}) {
  const [playing, setPlaying] = useState(false);
  const [elapsed, setElapsed] = useState(0);
  const [error, setError] = useState(false);
  useEffect(() => {
    function onKey(event: KeyboardEvent) {
      if (event.key === 'Escape') stop();
    }
    document.addEventListener('keydown', onKey);
    return () => document.removeEventListener('keydown', onKey);
  }, [stop]);
  return <div className="teaser" data-playing={playing}>
    {!error && <video src={src} muted autoPlay playsInline aria-label={'Silent preview of ' + title}
      onPlaying={() => setPlaying(true)}
      onTimeUpdate={event => {
        const time = event.currentTarget.currentTime;
        if (time >= 10) stop();
        else setElapsed(time);
      }}
      onEnded={stop} onError={() => { setPlaying(false); setError(true); }}/>}
    <div className="teaser-control">
      <button type="button" onClick={stop} aria-label="Stop preview"><X size={16}/></button>
      {error ? <span role="status">Preview unavailable</span> : !playing ?
        <span role="status"><LoaderCircle className="spin" size={15}/>Loading</span> :
        <span><VolumeX size={15}/><progress aria-label="Preview" value={elapsed} max={10}/></span>}
    </div>
  </div>;
}
