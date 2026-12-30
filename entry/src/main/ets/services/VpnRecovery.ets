import { appManager } from '@kit.AbilityKit';
import { connection, vpnExtension } from '@kit.NetworkKit';
import { APP_BUNDLE_NAME, RuntimeVpnState } from '../model/Types';
import { storageService } from './StorageService';
import { recordControl, setVpnFaultListener } from './VpnDiagnostics';

// A VPN disappearing can also be a user action. Only retry an abandoned
// running session, never one for which the extension wrote a clean stop.
export async function vpnProcessGone(state: RuntimeVpnState): Promise<boolean> {
  if (!state.vpnPid || state.vpnPid <= 0) { return false; }
  try {
    const processes = await appManager.getRunningProcessInformation();
    return processes.length > 0 && processes.every(p => p.pid !== state.vpnPid &&
      p.processName !== APP_BUNDLE_NAME + ':vpn');
  } catch (err) { return false; }
}

async function networkReady(): Promise<boolean> {
  try {
    const nets = await connection.getAllNets();
    let physical = false;
    for (const net of nets) {
      const caps = await connection.getNetCapabilities(net);
      if (caps.bearerTypes.includes(connection.NetBearType.BEARER_VPN)) { return false; }
      if (caps.networkCap?.includes(connection.NetCap.NET_CAPABILITY_INTERNET)) { physical = true; }
    }
    return physical;
  } catch (err) { return false; }
}

export class VpnRecovery {
  private observer: connection.NetConnection | null = null;
  private timer: number = -1;
  private pending: Promise<void> | null = null;
  private lastRequest: number = 0;
  private attemptedSession: number = 0;
  private allowed: () => boolean = () => false;

  enable(allowed: () => boolean): void {
    this.allowed = allowed;
    setVpnFaultListener((pid: number, time: number, stopped: boolean) => {
      if (!stopped) { this.schedule(pid, time); return; }
      // A cleanup can race netLost. Suppress both that event and the
      // periodic fallback for this session, not a later one reusing its PID.
      const state = storageService.loadVpnState();
      if (state.running && state.vpnPid === pid && time >= state.startedAt) {
        this.attemptedSession = state.startedAt;
      }
    });
    if (this.observer) { return; }
    try {
      const observer = connection.createNetConnection({
        netCapabilities: { bearerTypes: [connection.NetBearType.BEARER_VPN], networkCap: [] }
      });
      observer.on('netLost', () => this.schedule(0, Date.now()));
      this.observer = observer;
      observer.register(err => {
        if (err && this.observer === observer) { this.observer = null; }
      });
    } catch (err) { this.observer = null; }
  }

  disable(): void {
    this.allowed = () => false;
    setVpnFaultListener();
    if (this.timer >= 0) { clearTimeout(this.timer); this.timer = -1; }
    if (this.observer) {
      try { this.observer.unregister(() => {}); } catch (err) {}
      this.observer = null;
    }
  }

  async settle(): Promise<void> {
    if (this.pending) { await this.pending; }
  }

  // Called only while the OS grants task keeping. If the tunnel ended
  // normally or our single attempt failed, release the task on this tick.
  checkBackground(): boolean {
    if (!this.allowed() || this.pending || this.timer >= 0) { return true; }
    const state = storageService.loadVpnState();
    if (!state.running || !state.desiredRunning || !state.vpnPid ||
      state.startedAt === this.attemptedSession) { return false; }
    this.beginCheck(state);
    return true;
  }

  private schedule(pid: number, time: number): void {
    if (!this.allowed() || this.pending || this.timer >= 0) { return; }
    const state = storageService.loadVpnState();
    if (!state.running || !state.desiredRunning || !state.vpnPid || time < state.startedAt ||
      (pid > 0 && pid !== state.vpnPid)) { return; }
    this.timer = setTimeout(() => {
      this.timer = -1;
      this.beginCheck(state);
    }, 900);
  }

  private beginCheck(state: RuntimeVpnState): void {
    this.pending = this.recover(state).catch(() => {
      recordControl('BG_DENIED');
    }).finally(() => { this.pending = null; });
  }

  private async recover(state: RuntimeVpnState): Promise<void> {
    if (!this.allowed() || state.startedAt === this.attemptedSession ||
      Date.now() - this.lastRequest < 60000 || !(await vpnProcessGone(state)) || !(await networkReady())) { return; }
    const current = storageService.loadVpnState();
    if (!this.allowed() || state.startedAt === this.attemptedSession ||
      !current.running || !current.desiredRunning || current.startedAt !== state.startedAt ||
      current.vpnPid !== state.vpnPid || !storageService.loadPreferences().autoRestart ||
      !storageService.loadNetworkSettings().routeSystemTraffic) { return; }
    this.lastRequest = Date.now();
    this.attemptedSession = state.startedAt;
    recordControl('BG_REQUEST');
    // Let the extension own startup. Never tear down a late or unconfirmed
    // tunnel from the background, and keep the foreground fallback on denial.
    try {
      await vpnExtension.startVpnExtensionAbility({ bundleName: APP_BUNDLE_NAME, abilityName: 'ClashVpnExtAbility' });
    } catch (err) {
      recordControl('BG_DENIED');
      return;
    }
    for (let i = 0; i < 12; i++) {
      await new Promise<void>(resolve => setTimeout(resolve, 500));
      const next = storageService.loadVpnState();
      if (!next.desiredRunning) { return; }
      if (next.running && next.startedAt !== state.startedAt) {
        recordControl('BG_RESTORED');
        return;
      }
    }
    recordControl('BG_PENDING');
  }
}
