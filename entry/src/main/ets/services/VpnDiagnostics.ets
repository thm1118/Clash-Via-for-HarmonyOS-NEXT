import { process } from '@kit.ArkTS';
import { deviceInfo } from '@kit.BasicServicesKit';
import { hidebug, hiAppEvent } from '@kit.PerformanceAnalysisKit';
import clashNative from 'libclash_napi.so';
import { APP_BUNDLE_NAME, AppLocaleStrings } from '../model/Types';
import { storageService, DiagnosticEntry, DiagnosticSource } from './StorageService';

interface ExitDetail {
  pid?: string;
  process_name?: string;
  process_state?: string;
  pss?: string;
  rss?: string;
}

interface SystemFault {
  time?: number;
  pid?: number;
  reason?: string;
  crash_type?: string;
  last_exit_detail_info?: ExitDetail | string;
}

// Never persist a system event object, error text or profile data.
const labels: Record<string, string> = {
  'MEMORY_TREND': 'VPN 运行中内存采样',
  'TASK_ON': '后台任务保持已启用', 'TASK_OFF': '后台任务保持已释放',
  'TASK_DENIED': '系统未批准任务保持，沿用普通恢复',
  'TASK_UNSUPPORTED': '此系统不支持任务保持，沿用普通恢复',
  'TASK_CANCELLED': '系统取消任务保持', 'TASK_STOP_FAILED': '释放任务保持失败',
  'MEMORY_SAMPLE': 'VPN 内存采样', 'MEMORY_LOW': 'VPN 收到低内存告警',
  'MEMORY_CRITICAL': 'VPN 收到严重内存告警', 'UI_TRIM': '界面收到内存告警，释放缓存',
  'BG_REQUEST': '后台请求恢复 VPN', 'BG_DENIED': '后台恢复请求失败，等待前台重试',
  'BG_RESTORED': '后台恢复已建立新隧道', 'BG_PENDING': '后台恢复尚未确认',
  'VPN_UP': 'VPN 已建立', 'CORE_UP': '仅内核已启动', 'POWER_CHANGED': '耗电优化已切换',
  'STOP_REQUEST': '主动断开', 'ROUTING_RESTART': '分应用变更，重启 VPN',
  'START_ABORT': '启动检查失败，停止服务', 'START_ERROR': '扩展启动失败',
  'STOPPED': 'VPN 扩展按请求退出', 'EXT_DESTROYED': 'VPN 扩展退出，未收到应用停止请求',
  'UNREACHABLE': '未检测到 VPN，内核无响应', 'RECOVERING': '尝试自动恢复',
  'RECOVERED': '自动恢复成功', 'RECOVERY_FAILED': '自动恢复失败',
  'APP_KILLED': '系统终止进程', 'APP_CRASH': '应用崩溃', 'APP_FREEZE': '应用无响应',
  'RESOURCE_OVERLIMIT': '资源超限', 'WATCH_FAILED': '系统事件订阅失败'
};

const reasons: Record<string, string> = {
  'LowMemoryKill': '系统内存不足', 'OomKiller': '系统内存不足', 'CPUHighload': '后台 CPU 负载过高',
  'UserRequest': '用户清理', 'ThreadKiller': '线程数超限', 'NativeCrash': '原生代码崩溃',
  'JsError': '脚本异常'
};

function record(source: DiagnosticSource, event: string, saving?: boolean, session: number = 0): void {
  storageService.appendDiagnostic(source, {
    time: Date.now(), event: event, pid: process.pid, saving: saving, session: session
  });
}

export function recordTunnel(event: string, session: number, saving?: boolean): void {
  record('vpn', event, saving, session);
}

export function recordControl(event: string, code?: number): void {
  storageService.appendDiagnostic('ui', {
    time: Date.now(), event: event, pid: process.pid, taskCode: Number.isInteger(code) ? code : undefined
  });
}

function kb(value: string | undefined): number | undefined {
  const size = Number(value);
  return Number.isFinite(size) && size > 0 ? Math.round(size) : undefined;
}

export async function recordMemory(event: string, session: number, saving?: boolean): Promise<void> {
  if (!storageService.processLogEnabled) { return; }
  const row: DiagnosticEntry = { time: Date.now(), event: event, pid: process.pid, session: session,
    saving: saving, vpn: true };
  try {
    const h = clashNative.queryHeap();
    row.objectsKb = h.objectsKb;
    row.liveKb = h.liveKb;
    row.freeKb = h.freeKb;
    row.trims = h.trims;
  } catch (err) {}
  try {
    row.availableKb = Number(hidebug.getSystemMemInfo().availableMem);
    const mem = deviceInfo.sdkApiVersion >= 20 ? await hidebug.getAppNativeMemInfoAsync() : hidebug.getAppNativeMemInfo();
    row.pssKb = Number(mem.pss);
    row.rssKb = Number(mem.rss);
    const privateKb = Number(mem.privateClean) + Number(mem.privateDirty);
    if (Number.isFinite(privateKb)) { row.privateKb = privateKb; }
  } catch (err) {}
  storageService.appendDiagnostic('vpn', row);
}

let faultListener: ((pid: number, time: number, stopped: boolean) => void) | undefined = undefined;
export function setVpnFaultListener(listener?: (pid: number, time: number, stopped: boolean) => void): void {
  faultListener = listener;
}

function recordFault(info: hiAppEvent.AppEventInfo): void {
  const fault = info.params as SystemFault;
  if (!fault || !fault.time || !Number.isFinite(fault.time) || !labels[info.name]) { return; }
  let exit: ExitDetail | undefined = undefined;
  try {
    const detail = fault.last_exit_detail_info;
    exit = typeof detail === 'string' ? JSON.parse(detail) as ExitDetail : detail;
  } catch (err) {}
  const pid = Number(exit?.pid ?? fault.pid ?? 0);
  const code = info.name === 'APP_KILLED' ? fault.reason : fault.crash_type;
  storageService.appendDiagnostic('os', {
    time: fault.time, event: info.name, pid: Number.isInteger(pid) && pid > 0 ? pid : 0,
    vpn: exit?.process_name === APP_BUNDLE_NAME + ':vpn',
    pssKb: kb(exit?.pss), rssKb: kb(exit?.rss),
    processState: exit?.process_state !== undefined && /^[A-Za-z0-9_ -]{1,40}$/.test(String(exit.process_state))
      ? String(exit.process_state) : undefined,
    reason: typeof code === 'string' && /^[A-Za-z0-9_]{1,64}$/.test(code) ? code : ''
  });
  if (faultListener && pid > 0 && (info.name === 'APP_CRASH' || info.name === 'APP_KILLED')) {
    faultListener(pid, fault.time, code === 'UserRequest' || code === 'aaForceStop');
  }
}

let watching = false;
export function watchVpnFaults(): void {
  if (watching) { return; }
  try {
    const names = [hiAppEvent.event.APP_CRASH, hiAppEvent.event.APP_FREEZE, hiAppEvent.event.RESOURCE_OVERLIMIT];
    if (deviceInfo.sdkApiVersion >= 20) { names.push(hiAppEvent.event.APP_KILLED); }
    hiAppEvent.addWatcher({
      name: 'viaVpnDiagnostics',
      appEventFilters: [{ domain: hiAppEvent.domain.OS, names: names }],
      onReceive: (domain: string, groups: hiAppEvent.AppEventGroup[]): void => {
        for (const group of groups) {
          for (const info of group.appEventInfos) { recordFault(info); }
        }
      }
    });
    watching = true;
  } catch (err) {
    recordControl('WATCH_FAILED');
  }
}

function pad(value: number): string {
  return value.toString().padStart(2, '0');
}

export function diagnosticLines(locale: string, strings: AppLocaleStrings): string[] {
  const rows = storageService.readDiagnostics('vpn').concat(storageService.readDiagnostics('ui'),
    storageService.readDiagnostics('os'));
  rows.sort((a: DiagnosticEntry, b: DiagnosticEntry) => b.time - a.time);
  return rows.map((row: DiagnosticEntry): string => {
    const d = new Date(row.time);
    const date = pad(d.getMonth() + 1) + '-' + pad(d.getDate()) + ' ' +
      pad(d.getHours()) + ':' + pad(d.getMinutes()) + ':' + pad(d.getSeconds());
    const t: Record<string, string> = strings.extra ?? {};
    const name = t[row.event] ?? (locale === 'zh-Hans' ? labels[row.event] ?? row.event : row.event);
    let line = date + '  ' + name;
    if (row.reason) {
      const reason = t[row.reason] ?? (locale === 'zh-Hans' ? reasons[row.reason] : '');
      line += ' · ' + (reason ? reason + ' (' + row.reason + ')' : row.reason);
    }
    if (row.pid) { line += (row.vpn ? ' · VPN PID ' : ' · PID ') + row.pid; }
    if (row.taskCode !== undefined) { line += ' · ' + (t['diagCode'] ?? 'Code') + ' ' + row.taskCode; }
    if (row.event === 'APP_KILLED' && (row.pssKb || row.rssKb)) {
      line += ' · ' + (t['diagExit'] ?? (locale === 'zh-Hans' ? '系统退出上报' : 'OS exit report'));
    }
    if (row.pssKb) { line += ' · PSS ' + (row.pssKb / 1024).toFixed(1) + ' MiB'; }
    if (row.rssKb) { line += ' · RSS ' + (row.rssKb / 1024).toFixed(1) + ' MiB'; }
    if (row.privateKb !== undefined) {
      line += ' · ' + (t['diagPrivate'] ?? (locale === 'zh-Hans' ? '私有驻留' : 'Private RSS')) + ' ' + (row.privateKb / 1024).toFixed(1) + ' MiB';
    }
    if (row.objectsKb !== undefined && row.liveKb !== undefined && row.freeKb !== undefined) {
      line += ' · ' + (t['diagHeap'] ?? (locale === 'zh-Hans' ? 'Go 堆' : 'Go heap')) + ' ' + (row.objectsKb / 1024).toFixed(1) +
        ' · ' + (t['diagLive'] ?? (locale === 'zh-Hans' ? '上次 GC 存活' : 'GC live')) + ' ' + (row.liveKb / 1024).toFixed(1) +
        ' · ' + (t['diagFree'] ?? (locale === 'zh-Hans' ? '空闲' : 'free')) + ' ' + (row.freeKb / 1024).toFixed(1) + ' MiB' +
        ' · ' + (t['diagTrims'] ?? (locale === 'zh-Hans' ? '主动回收' : 'trims')) + ' ' + (row.trims ?? 0);
    }
    if (row.availableKb) {
      line += ' · ' + (t['diagAvail'] ?? (locale === 'zh-Hans' ? '系统可用' : 'MemAvailable')) + ' ' + Math.round(row.availableKb / 1024) + ' MiB';
    }
    if (row.processState) { line += ' · ' + (t['diagState'] ?? 'State') + ' ' + row.processState; }
    if (row.saving !== undefined) {
      line += ' · ' + (t['powerSaving'] ?? 'Power saving') + ' ' + (row.saving ? strings.enabled : strings.disabled);
    }
    if (row.session && row.time - row.session >= 1000) { line += ' · +' + Math.floor((row.time - row.session) / 1000) + 's'; }
    return line;
  });
}
