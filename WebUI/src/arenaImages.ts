// Arena artwork from Embark's official roadmap, shared by the library and recorded reels.
export function arenaImage(map: string | undefined): string | undefined {
  const slug = map?.toLowerCase().match(/[a-z0-9]+/g)?.join('-');
  if (!slug) return undefined;
  return '/embark/arenas/' + (slug === 'kyoto-1568' ? 'kyoto' : slug) + '.jpg';
}
