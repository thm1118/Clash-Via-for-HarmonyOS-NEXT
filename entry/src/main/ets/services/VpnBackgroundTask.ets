import { common, wantAgent, WantAgent } from '@kit.AbilityKit';
import { backgroundTaskManager } from '@kit.BackgroundTasksKit';
import { BusinessError, deviceInfo } from '@kit.BasicServicesKit';
import { APP_BUNDLE_NAME } from '../model/Types';
import { notificationService } from './NotificationService';
import { recordControl } from './VpnDiagnostics';

// Only the UI owns this task. Approval and cancellation must never start,
// restart or stop the tunnel. Serialize platform calls across quick toggles.
export class VpnBackgroundTask {
  private uiContext: common.UIAbilityContext | null = null;
  private queue: Promise<void> = Promise.resolve();
  private wanted: boolean = false;
  private background: boolean = false;
  private dismissed: boolean = false;
  private generation: number = 0;
  private agent: Promise<WantAgent | null> | null = null;
  private running: boolean = false;
  private requesting: boolean = false;
  private listening: boolean = false;
  private timer: number = -1;
  private check: () => void = () => {};

  init(context: common.UIAbilityContext): void {
    if (this.uiContext === context) { return; }
    this.uiContext = context;
    if (!this.listening && deviceInfo.sdkApiVersion >= 15) {
      try {
        backgroundTaskManager.on('continuousTaskCancel', (info: backgroundTaskManager.ContinuousTaskCancelInfo) => {
          if (!this.running && !this.requesting) { return; }
          this.running = false;
          this.requesting = false;
          this.stopChecks();
          // Do not recreate a dismissed task on the next lifecycle change.
          this.dismissed = true;
          recordControl('TASK_CANCELLED', info.reason);
        });
        this.listening = true;
      } catch (err) {}
    }
  }

  enable(check: () => void): void {
    this.check = check;
    if (!this.uiContext || this.wanted) { return; }
    this.wanted = true;
    // Prepare only the click target while visible. No task, timer or
    // notification is created until EntryAbility enters the background.
    this.agent = this.prepareAgent();
    if (this.background) { this.request(); }
  }

  setBackground(background: boolean): void {
    if (this.background === background) { return; }
    this.background = background;
    if (background) { this.request(); }
    else { this.release(); }
  }

  private request(): void {
    if (!this.wanted || this.dismissed) { return; }
    const generation = ++this.generation;
    this.queue = this.queue.then(() => this.start(generation));
  }

  private async prepareAgent(): Promise<WantAgent | null> {
    try {
      return await wantAgent.getWantAgent({
        wants: [{ bundleName: APP_BUNDLE_NAME, abilityName: 'EntryAbility' }],
        actionType: wantAgent.OperationType.START_ABILITY,
        requestCode: 8123,
        wantAgentFlags: [wantAgent.WantAgentFlags.UPDATE_PRESENT_FLAG]
      });
    } catch (err) { return null; }
  }

  private async start(generation: number): Promise<void> {
    const context = this.uiContext;
    if (!context || generation !== this.generation || !this.background || this.dismissed || this.running) { return; }
    if (deviceInfo.sdkApiVersion < 21 && deviceInfo.deviceType !== '2in1' && deviceInfo.deviceType !== 'pc') {
      recordControl('TASK_UNSUPPORTED');
      return;
    }
    try {
      const agent = await this.agent ?? await this.prepareAgent();
      if (generation !== this.generation || context !== this.uiContext) { return; }
      if (!agent) { recordControl('TASK_DENIED'); return; }
      this.requesting = true;
      await backgroundTaskManager.startBackgroundRunning(context, backgroundTaskManager.BackgroundMode.TASK_KEEPING, agent);
      if (!this.requesting) { return; }
      this.running = true;
      // A late grant still needs the queued stop, but never a stale timer.
      if (generation !== this.generation || context !== this.uiContext) { return; }
      recordControl('TASK_ON');
      // Fallback for missed OS events. No controller polling or network traffic.
      this.timer = setInterval(() => this.check(), 60000);
    } catch (err) {
      recordControl('TASK_DENIED', (err as BusinessError).code);
    } finally {
      this.requesting = false;
    }
  }

  private stopChecks(): void {
    if (this.timer >= 0) { clearInterval(this.timer); this.timer = -1; }
  }

  disable(): void {
    this.check = () => {};
    if (!this.wanted && !this.running) { return; }
    this.wanted = false;
    this.dismissed = false;
    this.agent = null;
    this.release();
  }

  private release(): void {
    this.generation++;
    this.stopChecks();
    const context = this.uiContext;
    this.queue = this.queue.then(async () => {
      if (!this.running || !context) { return; }
      this.stopChecks();
      this.running = false;
      try {
        await backgroundTaskManager.stopBackgroundRunning(context);
        recordControl('TASK_OFF');
      } catch (err) {
        recordControl('TASK_STOP_FAILED', (err as BusinessError).code);
      }
    });
  }

  destroy(): void {
    this.disable();
    this.background = false;
    this.uiContext = null;
  }

  async clearNotifications(): Promise<void> {
    this.disable();
    await notificationService.clearVpnNotices();
  }
}

export const vpnBackgroundTask = new VpnBackgroundTask();
