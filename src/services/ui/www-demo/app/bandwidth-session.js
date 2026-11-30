/** Canonical bandwidth policy for the product and component workbench. */
import {POLICY_SCHEMA,newDraft,validatePolicy} from './bandwidth-model.js';
export function initialBandwidthDraft(bundle,resource,{locale='en-GB',layout='phone'}={}) {
  const policy=resource?.intent?.bandwidth;
  if(policy?.schema!==POLICY_SCHEMA)throw Error('Missing canonical bandwidth policy');
  validatePolicy(bundle,policy);
  return newDraft(bundle,policy,{locale,layout});
}
export function canonicalIntent(bundle,draft) {
  validatePolicy(bundle,draft.policy);
  return structuredClone(draft.policy);
}
