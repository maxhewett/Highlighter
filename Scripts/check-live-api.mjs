// Optional Node 22+ integration check. Runs against a local, populated server.
const base = process.argv[2] ?? 'http://127.0.0.1:8797';
const request = async (path, method = 'GET') => {
  const response = await fetch(`${base}/api/v1/${path}`, {method});
  if (!response.ok) throw new Error(`${path}: HTTP ${response.status}`);
  return response.json();
};
const library = await request('library');
const recording = library.recordings.find(item => item.state === 'ready');
if (!recording) throw new Error('Import a recording before running this check');
const socket = new WebSocket(`${base.replace(/^http/, 'ws')}/api/v1/changes`);
const messages = [];
socket.addEventListener('message', event => messages.push(JSON.parse(event.data)));
let changed = false;
try {
  await new Promise((resolve, reject) => {
    const timeout = setTimeout(() => reject(new Error('WebSocket open timed out')), 5000);
    socket.addEventListener('open', () => {clearTimeout(timeout); resolve();}, {once:true});
    socket.addEventListener('error', () => {clearTimeout(timeout); reject(new Error('WebSocket failed'));}, {once:true});
  });
  await new Promise(resolve => setTimeout(resolve, 2000));
  if (messages.length) throw new Error('Idle server sent unnecessary invalidations');
  const update = new Promise((resolve, reject) => {
    const timeout = setTimeout(() => reject(new Error('Change notification timed out')), 5000);
    socket.addEventListener('message', event => {clearTimeout(timeout); resolve(JSON.parse(event.data));}, {once:true});
  });
  await request(`recordings/${recording.id}/favorite?value=${!recording.favorite}`, 'POST');
  changed = true;
  const event = await update;
  if (event.type !== 'library.updated' || !event.timestamp) throw new Error('Invalid change event');
  const updated = await request(`recordings/${recording.id}`);
  if (updated.favorite !== !recording.favorite) throw new Error('Favorite did not persist');
  const htmlResponse = await fetch(base);
  const html = await htmlResponse.text();
  const script = html.match(/src="([^"]+\.js)"/);
  if (!htmlResponse.ok || !script) throw new Error('Production WebUI index is missing');
  const scriptResponse = await fetch(new URL(script[1], base));
  if (!scriptResponse.ok || !(await scriptResponse.text()).length) throw new Error('Production JS is missing');
  console.log(JSON.stringify({checks:['WebSocket handshake','idle notifications suppressed','favorite persistence','change event','production HTML and JS'], recordings:library.recordings.length}, null, 2));
} finally {
  if (changed) await request(`recordings/${recording.id}/favorite?value=${recording.favorite}`, 'POST');
  socket.close();
}
