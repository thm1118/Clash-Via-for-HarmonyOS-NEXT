import { common } from '@kit.AbilityKit';
import { AppLocaleStrings, ThemePalette } from '../model/Types';
import { Archive, exportBackup, hasBackupSettings, previewBackup, restoreBackup } from '../services/BackupService';
import { GlassSurface } from './Glass';

@Component
export struct BackupPanel {
  @Prop strings: AppLocaleStrings;
  @Prop palette: ThemePalette;
  @Prop running: boolean;
  onRestoring: (active: boolean) => void = () => {};
  onRestored: (withSettings: boolean) => void = () => {};
  @State private password: string = '';
  @State private repeat: string = '';
  @State private mode: string = '';
  @State private message: string = '';
  @State private summary: string = '';
  @State private busy: boolean = false;
  @State private withSettings: boolean = false;
  @State private canChooseScope: boolean = false;
  private preview: Archive | null = null;

  private reset(mode: string): void {
    this.mode = mode;
    this.withSettings = mode === 'export';
    this.canChooseScope = mode === 'export';
    this.password = '';
    this.repeat = '';
    this.summary = '';
    this.preview = null;
    this.message = '';
  }

  aboutToDisappear(): void {
    this.reset('');
  }

  private async submit(): Promise<void> {
    if (this.busy || (this.mode === 'import' && this.running)) { return; }
    this.message = '';
    this.busy = true;
    try {
      const ctx = this.getUIContext().getHostContext() as common.UIAbilityContext;
      if (this.mode === 'export') {
        if (!await exportBackup(ctx, this.password, this.withSettings)) { return; }
      } else if (!this.preview) {
        const data = await previewBackup(ctx, this.password);
        if (!data || this.mode !== 'import') { return; }
        this.preview = data;
        this.canChooseScope = hasBackupSettings(data) && data.profiles.length > 0;
        this.withSettings = data.profiles.length === 0;
        this.password = '';
        this.summary = 'Clash Via  v' + data.version + '  ·  ' + new Date(data.created).toLocaleString() +
          '\n' + this.strings.navProfiles + '  ' + data.profiles.length + '  ·  ' +
          data.profiles.slice(0, 6).map((p) => p.name).join(' / ') + (data.profiles.length > 6 ? ' …' : '');
        return;
      } else {
        this.onRestoring(true);
        try {
          const withSettings = this.withSettings;
          await restoreBackup(ctx, this.preview, withSettings);
          this.onRestored(withSettings);
        } finally {
          this.onRestoring(false);
        }
      }
      this.reset('');
      this.message = this.strings.extra['done'];
    } catch (err) {
      this.message = (err as Error).message === 'emptyProfiles' ?
        this.strings.emptyProfilesTitle : this.strings.extra['failed'];
    } finally {
      this.busy = false;
    }
  }

  @Builder
  scopeOption(full: boolean) {
    Row({ space: 8 }) {
      Radio({ value: full ? 'all' : 'profiles', group: 'backupScope' })
        .checked(this.withSettings === full)
        .radioStyle({ checkedBackgroundColor: this.palette.accent })
        .width(20).height(20)
        .onChange((checked: boolean) => {
          if (checked && !this.busy) { this.withSettings = full; }
        })
      Text(this.strings.extra[full ? 'profilesWithSettings' : 'onlyProfiles'])
        .fontSize(14).fontColor(this.palette.textPrimary).layoutWeight(1)
    }
    .width('100%').constraintSize({ minHeight: 44 }).padding({ left: 8, right: 12, top: 4, bottom: 4 })
    .borderRadius(14)
    .backgroundColor(this.withSettings === full ? this.palette.accentSoft : this.palette.bgInput)
    .enabled(!this.busy)
    .onClick(() => { this.withSettings = full; })
  }

  build() {
    Column({ space: 12 }) {
      Text(this.strings.extra['backup']).fontSize(16).fontWeight(600).fontColor(this.palette.textPrimary)
      Text(this.strings.extra['backupHint']).fontSize(13).fontColor(this.palette.textSecondary)
      if (this.mode === '') {
        Row({ space: 10 }) {
          Button(this.strings.extra['exportData']).layoutWeight(1).fontSize(14)
            .labelStyle({ maxLines: 2, minFontSize: 10, maxFontSize: 14 })
            .backgroundColor(this.palette.bgChipActive).fontColor(this.palette.accent)
            .onClick(() => this.reset('export'))
          Button(this.strings.extra['importData']).layoutWeight(1).fontSize(14)
            .labelStyle({ maxLines: 2, minFontSize: 10, maxFontSize: 14 })
            .backgroundColor(this.palette.bgChipActive).fontColor(this.palette.accent)
            .onClick(() => this.reset('import'))
        }.width('100%')
      } else {
        if (this.mode === 'import' && this.summary.length > 0) {
          Text(this.summary).fontColor(this.palette.textPrimary).fontSize(14).lineHeight(22)
        }
        if (this.canChooseScope) {
          Column({ space: 6 }) {
            this.scopeOption(false)
            this.scopeOption(true)
          }.width('100%')
        } else if (this.summary.length > 0) {
          Text(this.strings.extra[this.withSettings ? 'profilesWithSettings' : 'onlyProfiles'])
            .fontColor(this.palette.textPrimary).fontSize(14).fontWeight(500)
        }
        if (this.summary.length === 0) {
          TextInput({ text: this.password, placeholder: this.strings.extra['password'] })
            .type(InputType.Password).enableAutoFill(false).maxLength(128).enabled(!this.busy)
            .fontColor(this.palette.textPrimary).backgroundColor(this.palette.bgInput)
            .onChange((value: string) => { this.password = value; })
          if (this.mode === 'export') {
            TextInput({ text: this.repeat, placeholder: this.strings.extra['repeat'] })
              .type(InputType.Password).enableAutoFill(false).maxLength(128).enabled(!this.busy)
              .fontColor(this.palette.textPrimary).backgroundColor(this.palette.bgInput)
              .onChange((value: string) => { this.repeat = value; })
          }
        }
        if (this.mode === 'import' && this.summary.length > 0) {
          Text(this.strings.extra[this.withSettings ? 'replace' : 'replaceProfiles'])
            .fontSize(13).fontColor(this.palette.danger)
        }
        if (this.mode === 'import' && this.running) {
          Text(this.strings.extra['stopBeforeImport']).fontSize(13).fontColor(this.palette.danger)
        }
        Row({ space: 10 }) {
          Button(this.strings.cancel).layoutWeight(1).backgroundColor(this.palette.bgInput)
            .labelStyle({ maxLines: 2, minFontSize: 10, maxFontSize: 14 })
            .fontColor(this.palette.textPrimary).enabled(!this.busy).onClick(() => this.reset(''))
          Button(this.busy ? '…' : (this.summary ? this.strings.confirm :
            this.strings.extra[this.mode === 'import' ? 'choose' : 'exportData']))
            .layoutWeight(1).backgroundColor(this.palette.accent)
            .labelStyle({ maxLines: 2, minFontSize: 10, maxFontSize: 14 })
            .enabled(!this.busy && (this.summary.length > 0 || this.password.length >= 8) &&
              (this.mode === 'export' ? this.password === this.repeat : !this.running))
            .onClick(() => { this.submit(); })
        }.width('100%')
      }
      if (this.message.length > 0) {
        Text(this.message).fontSize(13).fontColor(this.palette.textSecondary)
      }
    }.alignItems(HorizontalAlign.Start).width('100%').padding(16).borderRadius(18)
    .attributeModifier(new GlassSurface(this.palette))
  }
}
