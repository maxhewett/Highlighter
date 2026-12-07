const status = document.querySelector('#passkey-status');
const signIn = document.querySelector('#use-passkey');
const enroll = document.querySelector('#create-passkey');
const hint = document.querySelector('#passkey-hint');
const invite = new URLSearchParams(location.hash.slice(1)).get('invite');
const enrolling = location.pathname === '/phone/enroll';

if (enrolling) {
  history.replaceState(null, '', '/phone/enroll');
  signIn.hidden = true;
  enroll.hidden = false;
  document.querySelector('#access-code-form')?.closest('details')?.setAttribute('hidden', '');
  hint.textContent = 'Create a passkey for the Highlighter account you were invited to.';
}

if (!isSecureContext || !globalThis.PublicKeyCredential || !navigator.credentials) {
  signIn.disabled = enroll.disabled = true;
  status.textContent = 'Open the trusted HTTPS address in a browser that supports passkeys.';
} else if (enrolling && !invite) {
  enroll.disabled = true;
  status.textContent = 'Open the invitation link from the host Mac.';
}

function decode(value) {
  const base64 = value.replace(/-/g, '+').replace(/_/g, '/');
  return Uint8Array.from(atob(base64.padEnd(Math.ceil(base64.length / 4) * 4, '=')), char => char.charCodeAt(0));
}

function encode(bytes) {
  return btoa(Array.from(new Uint8Array(bytes), byte => String.fromCharCode(byte)).join(''))
    .replace(/\+/g, '-').replace(/\//g, '_').replace(/=+$/, '');
}

async function request(path, body) {
  const response = await fetch('/phone/passkeys/' + path, {
    method: 'POST', headers: {'Content-Type': 'application/json'}, body: JSON.stringify(body),
  });
  if (!response.ok) {
    const details = await response.json().catch(() => null);
    throw new Error(details?.reason || 'Highlighter could not complete the passkey request.');
  }
  if (response.status !== 204) return response.json();
}

async function usePasskey() {
  const action = enrolling ? 'enroll' : 'sign-in';
  signIn.disabled = enroll.disabled = true;
  status.textContent = 'Waiting for your passkey…';
  try {
    const {ceremony, options} = await request(action + '/options', enrolling ? {invite} : {});
    options.challenge = decode(options.challenge);
    if (enrolling) {
      options.user.id = decode(options.user.id);
      if (options.excludeCredentials) options.excludeCredentials = options.excludeCredentials.map(item => ({...item, id: decode(item.id)}));
    } else if (options.allowCredentials) {
      options.allowCredentials = options.allowCredentials.map(item => ({...item, id: decode(item.id)}));
    }
    const key = enrolling ? await navigator.credentials.create({publicKey: options})
      : await navigator.credentials.get({publicKey: options});
    if (!key) throw new Error('The passkey request was cancelled.');
    const authenticator = key.response;
    const response = {clientDataJSON: encode(authenticator.clientDataJSON)};
    if (enrolling) {
      response.attestationObject = encode(authenticator.attestationObject);
    } else {
      response.authenticatorData = encode(authenticator.authenticatorData);
      response.signature = encode(authenticator.signature);
      if (authenticator.userHandle) response.userHandle = encode(authenticator.userHandle);
    }
    await request(action + '/finish', {
      ceremony, credential: {id: key.id, rawId: encode(key.rawId), type: key.type, response},
    });
    location.replace('/');
  } catch (error) {
    status.textContent = error.name === 'NotAllowedError' ? 'The passkey prompt was cancelled or timed out.' : error.message;
    signIn.disabled = enroll.disabled = false;
  }
}

signIn.addEventListener('click', usePasskey);
enroll.addEventListener('click', usePasskey);
