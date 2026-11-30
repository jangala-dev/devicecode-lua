/** Dev-only Devicecode UI bridge. Never substitute fixtures for authorised data. */

const API = '/api/ui/demo';
async function exchange(path, {method = 'GET', payload} = {}) {
  const res = await fetch(`${API}/${path}`, {
    method, credentials:'same-origin', cache:'no-store',
    headers:payload === undefined ? {} : {'Content-Type':'application/json'},
    body:payload === undefined ? undefined : JSON.stringify(payload),
  });
  const data = await res.json().catch(() => ({}));
  if (!res.ok || data.ok !== true) {
    const error = new Error(data.error || `HTTP ${res.status}`);
    error.status = res.status;
    throw error;
  }
  return data.result;
}
export const snapshot = () => exchange('snapshot');
export const control = payload => exchange('control', {method:'POST',payload});
export const submit = payload => exchange('submit', {method:'POST',payload});
export const submitCanonical = (resource,expected_revision,policy) =>
  submit({resource,expected_revision,bandwidth:policy});
export const submitRouting = (expected_revision,routing) =>
  submit({operation:'internet.routing.configure',resource:'internet-routing-policy/default',expected_revision,routing});
export async function login(password) {
  const response=await fetch('/api/login',{method:'POST',credentials:'same-origin',cache:'no-store',
    headers:{'Content-Type':'application/json'},body:JSON.stringify({username:'demo',password})});
  if (!response.ok) throw Error('Authentication failed. Check DEVICECODE_DEMO_PASSWORD.');
  return response.json();
}
export async function logout() { await fetch('/api/session',{method:'DELETE',credentials:'same-origin',cache:'no-store'}); }
export function checkProjection(data) {
  if (data?.schema !== 'devicecode.ui-mockup.authorised-view/1' || data.simulated!==true ||
      !data.resources || typeof data.resources!=='object' ||
      !Number.isSafeInteger(data.version)) throw Error('Unexpected Devicecode projection');
  return data;
}
export function liveStream({onSnapshot,onLost,onDenied}) {
  let stopped=false,ws=null,wait=1200,timer=null;
  let lastVersion=-1;
  const reconnect=()=>{
    if (stopped) return;
    clearTimeout(timer);
    timer=setTimeout(async () => {
      if (stopped) return;
      try { onSnapshot(checkProjection(await snapshot())); connect(); }
      catch(err){ if(err.status===401||err.status===403){onDenied?.(err);stop();}
        else {onLost?.(err);reconnect();} }
    },wait);
    wait=Math.min(wait*1.6,10000);
  };
  function connect(){
    if (stopped) return;
    try {
      const url=new URL(`${API}/stream`,location.href);
      url.protocol=location.protocol==='https:'?'wss:':'ws:';
      ws=new WebSocket(url.href);
      ws.onopen=()=>{wait=1200;};
      ws.onmessage=event=>{
        try {
          const msg=JSON.parse(event.data);
          if(msg.protocol!=='devicecode.ui-mockup.stream/1'||msg.type!=='snapshot') throw Error('Wrong stream contract');
          const data=checkProjection(msg.value);
          if(data.version>=lastVersion){lastVersion=data.version;onSnapshot(data);}
        } catch(err){onLost?.(err);}
      };
      ws.onclose=()=>{if(!stopped){onLost?.(new Error('Live connection interrupted'));reconnect();}};
      ws.onerror=()=>{};
    } catch(err){onLost?.(err);reconnect();}
  }
  function stop(){stopped=true;clearTimeout(timer);if(ws){ws.onclose=null;ws.onmessage=null;ws.close();}}
  connect();
  return stop;
}
