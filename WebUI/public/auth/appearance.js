(() => {
  const root = document.documentElement;
  const appearanceKey = 'highlighter.appearance';
  const colorKey = 'highlighter.color';
  const dark = matchMedia('(prefers-color-scheme: dark)');
  const colors = ['system', 'light', 'dark'];
  function read(key) {
    try { return localStorage.getItem(key); } catch { return null; }
  }
  function save(key, value) {
    try { localStorage.setItem(key, value); } catch { /* The current page still updates. */ }
  }
  root.dataset.theme = read(appearanceKey) === 'afterimage' ? 'afterimage' : 'classic';
  function savedColor() {
    const stored = read(colorKey);
    return colors.includes(stored) ? stored : 'system';
  }
  let preference = savedColor();

  function applyColor() {
    const color = preference === 'system' ? (dark.matches ? 'dark' : 'light') : preference;
    root.dataset.color = color;
    root.dataset.colorPreference = preference;
    document.querySelectorAll('[data-color-preference-control]').forEach(control => { control.value = preference; });
    document.querySelector('meta[name="theme-color"]')?.setAttribute('content',
      root.dataset.theme === 'afterimage' ? (color === 'dark' ? '#921F2B' : '#A71E2C') : '#111114');
  }
  applyColor();
  dark.addEventListener('change', applyColor);
  window.addEventListener('DOMContentLoaded', applyColor);
  window.addEventListener('storage', event => {
    if (event.key === colorKey || event.key === null) {
      preference = savedColor();
      applyColor();
    }
    if (event.key === appearanceKey || event.key === null) {
      root.dataset.theme = read(appearanceKey) === 'afterimage' ? 'afterimage' : 'classic';
      applyColor();
      document.dispatchEvent(new Event('highlighter-appearance'));
    }
  });

  document.addEventListener('change', event => {
    const control = event.target;
    if (!(control instanceof HTMLSelectElement) || !control.matches('[data-color-preference-control]') ||
        !colors.includes(control.value)) return;
    preference = control.value;
    save(colorKey, preference);
    applyColor();
  });

  document.addEventListener('click', event => {
    const button = event.target instanceof Element && event.target.closest('[data-appearance-toggle]');
    if (!button) return;
    const theme = root.dataset.theme === 'afterimage' ? 'classic' : 'afterimage';
    root.dataset.theme = theme;
    save(appearanceKey, theme);
    applyColor();
    document.dispatchEvent(new Event('highlighter-appearance'));
  });
})();
