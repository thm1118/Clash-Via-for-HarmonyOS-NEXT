import { ProfileItem, ProxyNode, ProxyProviderItem, RuleProviderItem } from '../model/Types';

export interface AlertGroup {
  title: string;
  codes: string[];
}

// Highest severity first. Stable codes are also used for persisted opt-outs.
export const ALERT_GROUPS: AlertGroup[] = [
  { title: 'alertError', codes: ['expiredHint', 'quotaHint', 'noNodes', 'proxySource', 'ruleSource', 'allTimeout', 'updateFailures'] },
  { title: 'alertWarn', codes: ['expirySoon', 'quotaLow', 'dnsV6', 'dnsLoop', 'dnsOverride', 'skipCert'] },
  { title: 'alertInfo', codes: ['needsV6', 'udpOff', 'customRoute', 'largeProfile', 'boundNetwork'] }
];

export function collectAlerts(p: ProfileItem, hints: string, live: string[], muted: string[], now: number): string[] {
  const found = new Set<string>(hints.split(','));
  if (p.active) { live.forEach((key: string) => { found.add(key); }); }
  if (p.expire > 0) {
    const left = p.expire * 1000 - now;
    if (left <= 0) { found.add('expiredHint'); }
    else if (left <= 3 * 86400000) { found.add('expirySoon'); }
  }
  if (p.total > 0) {
    const left = p.total - p.download - p.upload;
    if (left <= 0) { found.add('quotaHint'); }
    else if (left <= p.total / 10) { found.add('quotaLow'); }
  }
  if (p.type === 'url' && (p.refreshFailures ?? 0) >= 2) { found.add('updateFailures'); }
  const out: string[] = [];
  for (const group of ALERT_GROUPS) {
    for (const key of group.codes) {
      if (found.has(key) && muted.indexOf(key) < 0) { out.push(key); }
    }
  }
  return out;
}

const NON_SERVERS: string[] = ['selector', 'urltest', 'fallback', 'loadbalance', 'relay', 'direct',
  'reject', 'rejectdrop', 'reject-drop', 'pass', 'dns', 'compatible', 'unknown'];

function allTestsFailed(nodes: Record<string, ProxyNode>): boolean {
  let tested = false;
  for (const key of Object.keys(nodes)) {
    const node = nodes[key];
    if (NON_SERVERS.indexOf(node.type.toLowerCase()) >= 0) { continue; }
    // Zero means untested. Never infer a failure from a partial group test.
    if (node.delay !== -1) { return false; }
    tested = true;
  }
  return tested;
}

// Retain only small summaries, never a second node list or API response.
export class ProfileSignals {
  private failedProxies: Set<string> = new Set<string>();
  private failedRules: Set<string> = new Set<string>();
  private emptyProxies: boolean = false;
  private emptyRules: boolean = false;
  private timedOut: boolean = false;

  nodes(map: Record<string, ProxyNode>): void {
    this.timedOut = allTestsFailed(map);
  }

  providers(proxies: ProxyProviderItem[], rules: RuleProviderItem[]): void {
    this.emptyProxies = proxies.some((p: ProxyProviderItem) => p.proxyCount === 0);
    this.emptyRules = rules.some((p: RuleProviderItem) => p.ruleCount === 0);
  }

  updated(rule: boolean, name: string, ok: boolean): void {
    const failures = rule ? this.failedRules : this.failedProxies;
    if (ok) { failures.delete(name); } else { failures.add(name); }
  }

  codes(): string[] {
    const out: string[] = [];
    if (this.emptyProxies || this.failedProxies.size > 0) { out.push('proxySource'); }
    if (this.emptyRules || this.failedRules.size > 0) { out.push('ruleSource'); }
    if (this.timedOut) { out.push('allTimeout'); }
    return out;
  }
}
