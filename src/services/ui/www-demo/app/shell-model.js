/** Pure interpretation of the validated Lua-compiled shell manifest. */
export const ENTRY_VARIANTS = Object.freeze([
  'information-and-sign-in', 'information-only', 'sign-in-only', 'minimal',
]);
const AUTH_ACTIONS = ['language-entry','notification-entry','account-entry'];
const ENTRY_SECTIONS = new Set(['network-information','help']);

export function validateShell(manifest) {
  if (manifest?.schema !== 'devicecode.ui.shell-manifest/2') throw Error('Unsupported shell manifest');
  if (manifest.shell?.schema !== 'devicecode.ui.application-shell/2') throw Error('Missing shell contract');
  if (manifest.navigation?.schema !== 'devicecode.ui.primary-navigation/2') throw Error('Missing navigation contract');
  if (manifest.theme?.schema !== 'devicecode.ui.theme/1') throw Error('Missing theme contract');
  if (manifest.shell.navigation !== manifest.navigation.id) throw Error('Navigation reference mismatch');
  const actions=manifest.shell.header?.actions;
  if (!Array.isArray(actions) || actions.length!==AUTH_ACTIONS.length ||
      actions.some((id,i)=>id!==AUTH_ACTIONS[i])) throw Error('Invalid authenticated header action contract');
  const entry=manifest.shell.entry;
  if (entry?.navigation!=='none' || entry?.layout!=='single-scroll' ||
      entry?.sign_in_behavior!=='focused-view' ||
      JSON.stringify(entry.header?.without_sign_in)!==JSON.stringify(['language-entry']) ||
      JSON.stringify(entry.header?.with_sign_in)!==JSON.stringify(['language-entry','sign-in-entry'])) {
    throw Error('Invalid unauthenticated entry contract');
  }
  const examples=entry.examples || {};
  if (Object.keys(examples).length !== ENTRY_VARIANTS.length) throw Error('Invalid entry variant count');
  for (const [id,hasSignIn,hasInformation] of [
    ['information-and-sign-in',true,true], ['information-only',false,true],
    ['sign-in-only',true,false], ['minimal',false,false],
  ]) {
    const example=examples[id];
    // Lua's empty table can encode as {} (or be omitted by some encoders),
    // although the contract declares an empty information list. Normalise
    // only the two known no-information examples, never non-empty objects.
    if (!hasInformation && example && (example.information === undefined ||
        (example.information && !Array.isArray(example.information) &&
          typeof example.information==='object' && Object.keys(example.information).length===0))) {
      example.information=[];
    }
    if (!example || example.sign_in!==hasSignIn || !Array.isArray(example.information) ||
        example.information.some(part=>!ENTRY_SECTIONS.has(part)) ||
        new Set(example.information).size!==example.information.length ||
        (example.information.length>0)!==hasInformation) throw Error(`Invalid entry example: ${id}`);
  }
  const all=new Set();
  for (const item of manifest.navigation.destinations || []) {
    if (!item.id || all.has(item.id)) throw Error('Duplicate or missing destination');
    all.add(item.id);
  }
  const navExamples=manifest.navigation.examples;
  if (Object.keys(navExamples||{}).length!==1 ||
      !Array.isArray(navExamples.authenticated) || !navExamples.authenticated.length ||
      new Set(navExamples.authenticated).size!==navExamples.authenticated.length ||
      navExamples.authenticated.some(id=>!all.has(id))) throw Error('Invalid authenticated destinations');
  return manifest;
}

export function entryDescription(manifest, context) {
  if (!ENTRY_VARIANTS.includes(context)) throw Error(`Unknown entry composition: ${context}`);
  return manifest.shell.entry.examples[context];
}

export function headerActions(manifest, context) {
  if (context==='authenticated') return manifest.shell.header.actions;
  if (context==='development') return ['language-entry'];
  const example=entryDescription(manifest,context);
  return manifest.shell.entry.header[example.sign_in ? 'with_sign_in' : 'without_sign_in'];
}

export function destinations(manifest, context) {
  if (context !== 'authenticated' && context !== 'development') {
    entryDescription(manifest,context); // Validate the context, but expose no navigation.
    return [];
  }
  const byId=new Map(manifest.navigation.destinations.map(x=>[x.id,x]));
  return manifest.navigation.examples.authenticated.map(id=>byId.get(id));
}

export function defaultDestination(manifest, context, prior) {
  const offered=destinations(manifest,context);
  return offered.find(x=>x.id===prior)?.id || offered[0]?.id || null;
}

export function cssTheme(manifest) {
  const result={};
  for (const [name,value] of Object.entries(manifest.theme.css_variables||{})) {
    if (!/^--[a-z][a-z0-9-]*$/.test(name) ||
        !(/^#[0-9A-Fa-f]{6}$/.test(value) || /^\d{1,3}px$/.test(value))) {
      throw Error(`Unsafe theme token: ${name}`);
    }
    result[name]=value;
  }
  return result;
}
