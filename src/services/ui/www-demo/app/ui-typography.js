/** Validated script-aware typography, compiled from the Lua toolkit.
 * No external font downloads and no arbitrary font or CSS declarations.
 * Candidate profile changes are workshop-only until reviewed.
 */
const ROLES=['heading','body','label','supporting'];
const PROFILES=['latin','han','arabic'];
const FONTS={
  'system-latin':'system-ui,-apple-system,"Segoe UI",sans-serif',
  'system-han':'"PingFang SC","Microsoft YaHei","Noto Sans CJK SC",system-ui,sans-serif',
  'system-arabic':'"Noto Naskh Arabic","Noto Sans Arabic","Geeza Pro",system-ui,sans-serif',
};
const LOCALES={'en-GB':'latin',fr:'latin',sw:'latin','zh-Hans':'han',ar:'arabic'};
function fields(value,allowed,where){
  if(!value||typeof value!=='object'||Array.isArray(value)||Object.keys(value).some(key=>!allowed.includes(key))||
    allowed.some(key=>!Object.hasOwn(value,key)))throw Error(`Invalid typography ${where}`);
}
function percentage(n,min,max,where){
  if(!Number.isInteger(n)||n<min||n>max)throw Error(`Invalid typography ${where}`);
}
export function validateTypography(t){
  if(t?.schema!=='devicecode.ui.typography-profile/1'||t.default!=='latin')
    throw Error('Unsupported typography profile');
  if(JSON.stringify(t.roles)!==JSON.stringify(ROLES))throw Error('Invalid typography roles');
  fields(t.locale_profiles,Object.keys(LOCALES),'locale map');
  for(const [locale,profile] of Object.entries(LOCALES))
    if(t.locale_profiles[locale]!==profile)throw Error(`Invalid typography locale ${locale}`);
  fields(t.profiles,PROFILES,'profiles');
  fields(t.candidate_size_percent,PROFILES,'candidate');
  for(const profile of PROFILES){
    const definition=t.profiles[profile];
    fields(definition,['font','roles'],profile);
    if(!FONTS[definition.font]||definition.font!==`system-${profile}`)
      throw Error(`Invalid typography font ${profile}`);
    fields(definition.roles,ROLES,`${profile} roles`);
    fields(t.candidate_size_percent[profile],ROLES,`${profile} candidate`);
    for(const role of ROLES){
      const entry=definition.roles[role];
      fields(entry,['size_percent','line_height_percent'],`${profile}.${role}`);
      percentage(entry.size_percent,90,120,`${profile}.${role}.size`);
      percentage(entry.line_height_percent,110,210,`${profile}.${role}.line-height`);
      percentage(t.candidate_size_percent[profile][role],90,120,`${profile}.${role}.candidate`);
    }
  }
  fields(t.workshop,['modes','text_size_percent','sample_keys'],'workshop');
  if(JSON.stringify(t.workshop.modes)!==JSON.stringify(['baseline','candidate'])||
     JSON.stringify(t.workshop.text_size_percent)!==JSON.stringify([100,150,200]))
    throw Error('Invalid typography workshop settings');
  fields(t.workshop.sample_keys,[...ROLES,'fallback'],'sample keys');
  for(const key of Object.values(t.workshop.sample_keys))
    if(typeof key!=='string'||!/^bandwidth\.typography\.sample\.[a-z_]+$/.test(key))
      throw Error('Invalid typography sample key');
  return t;
}

export function resolveTypography(t,locale,{mode='baseline',textSizePercent=100}={}){
  validateTypography(t);
  if(!t.workshop.modes.includes(mode))throw Error('Unsupported typography experiment');
  if(!t.workshop.text_size_percent.includes(textSizePercent))throw Error('Unsupported text enlargement');
  const profile=t.locale_profiles[locale]??t.default;
  const tokens=t.profiles[profile];
  const css={'--ui-typography-font-stack':FONTS[tokens.font],
    '--ui-text-size-scale':String(textSizePercent/100)};
  for(const role of ROLES){
    const baseline=tokens.roles[role];
    const size=mode==='candidate'?t.candidate_size_percent[profile][role]:baseline.size_percent;
    css[`--ui-type-${role}-scale`]=String(size/100);
    css[`--ui-type-${role}-leading`]=String(baseline.line_height_percent/100);
  }
  return {profile,css};
}

// A partially translated catalogue must not falsely mark its English fallback
// as Chinese or Arabic. This metadata changes only presentation, not policy.
export function messageLocale(locale,translatedKeys,key){
  return translatedKeys?.includes(key)?locale:'en-GB';
}
