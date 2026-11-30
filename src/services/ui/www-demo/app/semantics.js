/** Pure interpretation of versioned semantic descriptions (no DOM or network). */
export const DETAIL_ORDER = Object.freeze(['essential', 'standard', 'detailed', 'diagnostic']);

export function atPath(resource, field) {
  return String(field).split('.').reduce((obj, key) => obj != null && Object.hasOwn(obj, key) ? obj[key] : undefined, resource);
}

export function clone(value) {
  return typeof structuredClone === 'function' ? structuredClone(value) : JSON.parse(JSON.stringify(value));
}

export function networkItems(resources) {
  return Object.entries(resources)
    .filter(([key]) => key.startsWith('local-network/'))
    .map(([key, value]) => ({key, ...value}));
}

export function assertModel(catalogue, ui, resources) {
  if (catalogue?.schema !== 'devicecode.ui.resource-catalogue/1') throw Error('Unrecognised catalogue');
  if (ui?.schema !== 'devicecode.ui.description/1') throw Error('Unrecognised UI description');
  if (typeof resources !== 'object' || !resources) throw Error('Missing resources');
  for (const [name, view] of Object.entries(ui.views ?? {})) {
    const type = catalogue.types[view.resource];
    if (!type) throw Error(`${name}: unknown resource type`);
    for (const path of [...(view.fields ?? []), ...(view.inputs ?? []), ...(view.sections ?? []).flatMap(s => s.fields ?? [])]) {
      if (!Object.hasOwn(type.fields, path)) throw Error(`${name}: unknown field ${path}`);
    }
    if (view.operation && !type.operations?.[view.operation]) throw Error(`${name}: unknown operation`);
    if (view.operation && view.inputs.some(p => !type.operations[view.operation].inputs.includes(p))) throw Error(`${name}: input not declared in operation`);
  }
  for (const composition of ui.compositions) {
    for (const region of composition.regions) {
      const view = ui.views[region.view];
      if (!view) throw Error(`${composition.id}: unknown view ${region.view}`);
      if (composition.when.surface === 'public-network') {
        const fields = catalogue.types[view.resource].fields;
        if ([...(view.fields || []), ...(view.inputs || []), ...(view.sections || []).flatMap(s => s.fields ?? [])]
          .some(f => fields[f].exposure !== 'public-candidate')) {
          throw Error(`${composition.id}: privileged field in public surface`);
        }
      }
    }
  }
  return true;
}

/** Space determines composition, *not* detail. A wallboard is a chosen task. */
export function selectComposition(ui, {mode = 'manage', space = 'narrow', surface = 'management'} = {}) {
  const match = ui.compositions.find(c => c.when.mode === mode &&
    c.when.surface === surface && (c.when.space === space || c.when.space === 'any'));
  if (!match) throw Error(`No composition for ${mode}/${surface}/${space}`);
  return match;
}

export function sectionsFor(view, level) {
  const max = DETAIL_ORDER.indexOf(level);
  return (view.sections || []).filter(s => DETAIL_ORDER.indexOf(s.detail) <= max);
}

export function fieldDefinition(catalogue, resourceType, path) {
  const def = catalogue.types?.[resourceType]?.fields?.[path];
  if (!def) throw Error(`Unknown field: ${resourceType}.${path}`);
  return def;
}

export function formatField(value, def, messages, locale = 'en-GB') {
  if (value == null) return messages['ui.not_available'] || 'Not available';
  if (def.type === 'enum') return messages[def.value_label_keys?.[value]] || String(value);
  if (def.type === 'integer' || def.type === 'number') {
    const n = new Intl.NumberFormat(locale).format(value);
    return def.unit === 'kbit/s' ? `${n} kbit/s` : def.unit === 'kB' ? `${n} kB` : n;
  }
  if (Array.isArray(value)) return value.join(', ');
  if (typeof value === 'object') return Object.keys(value).length ? '…' : '—';
  return String(value);
}

