const isFullID = (value: string) => /.+#[0-9]{4}$/.test(value);
export const hudHandle = (value: string) => value.replace(/#[0-9]{4}$/, '').trim();
const folded = (value: string) => value.trim().toLowerCase();

export function lookupChoices(saved: string[], known: string[], hints: string[]) {
  const distinct = new Map<string, string>();
  for (const id of [...known, ...saved]) {
    if (isFullID(id) && !distinct.has(folded(id))) distinct.set(folded(id), id);
  }
  const ids = [...distinct.values()];
  const explicit = known.find(isFullID);
  const inferred = ids.filter(id => hints.some(name => folded(name) === folded(hudHandle(id))));
  return {ids, preferred: explicit ?? (inferred.length === 1 ? inferred[0] : ids.length === 1 ? ids[0] : '')};
}

export function PlayerLookupField({ids, value, onChange, disabled}: {
  ids: string[]; value: string; onChange: (value: string) => void; disabled: boolean;
}) {
  return ids.length ? <label>Player<select name="embarkID" required value={value} disabled={disabled}
    onChange={event => onChange(event.target.value)}>
    <option value="">Choose a saved player</option>
    {ids.map(id => <option key={id} value={id}>{id}</option>)}
  </select></label> : <label>Embark ID<input name="embarkID" required value={value} disabled={disabled}
    onChange={event => onChange(event.target.value)} placeholder="Name#1234" maxLength={80}/></label>;
}
