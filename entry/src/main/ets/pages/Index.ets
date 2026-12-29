import { AmbaClient, DeviceInfo, DlControl, DvrFile, SdInfo, TakePhotoResult } from '../common/AmbaClient';
import { WifiHelper } from '../common/WifiHelper';
import { AppLog, LogEntry } from '../common/AppLog';
import { common } from '@kit.AbilityKit';
import { promptAction, window } from '@kit.ArkUI';
import { BusinessError, pasteboard } from '@kit.BasicServicesKit';
import { photoAccessHelper } from '@kit.MediaLibraryKit';
import { fileIo } from '@kit.CoreFileKit';
import { IjkMediaPlayer, OnPreparedListener, OnErrorListener } from '@ohos/ijkplayer';

const PRIMARY: string = '#3BE8B0';        // 科技绿：主强调色
const ON_ACCENT: string = '#04150F';      // 绿底上的深色文字
const CARD: string = '#101010';           // 卡片底色
const CARD_ALT: string = '#181818';       // 次级卡片 / 按钮底色
const GRAY: string = '#8E8E8E';           // 次级文字
const LIGHT_GRAY: string = '#C9C9C9';     // 正文辅助
const DIVIDER: string = '#1C1C1C';        // 分割线
const INACTIVE: string = '#6C6C6C';       // 未选中 tab
const LINE: string = 'rgba(255,255,255,0.10)';  // 描边
const CHIP: string = 'rgba(255,255,255,0.06)';  // 胶囊底色

interface DateGroup {
  date: string;
  files: DvrFile[];
}

/** @Builder 按引用传参用（按值传参不会随状态刷新） */
interface RowArgs {
  label: string;
  value: string;
}

interface MetricArgs {
  value: string;
  label: string;
}

interface SensOptionArgs {
  value: string;
  label: string;
  selected: boolean;
}

/** 待写入相册的媒体资源：句柄必须在 SaveButton 授权窗口内取得 */
interface SaveTarget {
  name: string;
  devicePath: string;
  uri: string;
  fd: number;
}

@Entry
@Component
struct Index {
  private client: AmbaClient = new AmbaClient();
  private ctx: common.UIAbilityContext | null = null;
  private player: IjkMediaPlayer | null = null;
  private xcContext: object | null = null;

  @State tab: number = 0;
  @State status: string = '未连接';
  @State connected: boolean = false;
  @State connecting: boolean = false;
  @State deviceInfo: DeviceInfo = {};
  @State sdInfo: SdInfo = {};
  @State resolution: string = '';
  @State sdShort: string = '存储卡';
  @State rtspUrl: string = 'rtsp://192.168.42.1/ch1/sub/av_stream';
  @State latestName: string = '';
  @State latestThumb: string = '';
  @State albumKind: number = 0;
  @State albumFiles: DvrFile[] = [];
  @State groups: DateGroup[] = [];
  @State albumLoading: boolean = false;
  @State albumTotal: number = 0;
  @State editMode: boolean = false;
  @State selectedNames: string[] = [];
  @State downloadingName: string = '';
  @State playerState: string = 'idle';
  @State playerError: string = '';
  @State isFullscreen: boolean = false;
  @State captureBusy: boolean = false;
  @State recordBusy: boolean = false;
  @State previewVisible: boolean = false;
  @State previewName: string = '';
  @State previewPath: string = '';
  @State previewIsVideo: boolean = false;
  @State previewIndex: number = 0;
  @State previewTotal: number = 0;
  @State saving: boolean = false;
  @State savePercent: number = 0;
  @State saveReceived: number = 0;
  @State saveTotal: number = 0;
  @State previewPlaying: boolean = true;
  private saveControl: DlControl | null = null;
  @State helpVisible: boolean = false;
  @State wifiHintVisible: boolean = false;
  @State wifiHintSsid: string = '';
  /** 当前连接热点名（改密码要用） */
  @State curSsid: string = '';
  /** 设备设置项（录像时录音默认关闭） */
  @State micOn: boolean = false;
  @State sens: string = '';
  /** 灵敏度可选档位（设备 msg 9 返回，默认原生四档） */
  @State sensOpts: string[] = ['high', 'mid', 'low', 'off'];
  /** 设置弹窗：'' | 'pwd' | 'sens' | 'format' */
  @State setDlg: string = '';
  @State pwdInput: string = '';
  @State setBusy: boolean = false;
  /** 运行日志 */
  @State logVisible: boolean = false;
  @State logs: LogEntry[] = [];
  @State logOnlyErr: boolean = false;
  private wifi: WifiHelper = new WifiHelper();
  private videoController: VideoController = new VideoController();
  private tabsController: TabsController = new TabsController();
  /** 启动时是否已经自动弹过 Wi-Fi 提示，避免反复弹窗 */
  private hintAutoShown: boolean = false;

  aboutToAppear(): void {
    this.ctx = getContext(this) as common.UIAbilityContext;
    AppLog.instance().init(this.ctx as common.UIAbilityContext);
    this.client.onState = (s: string): void => {
      this.status = s;
      AppLog.instance().info('Conn', s);
      if (s.indexOf('已连接') >= 0) {
        this.connected = true;
      } else if (s.indexOf('断开') >= 0 || s.indexOf('错误') >= 0) {
        this.markDisconnected();
      }
    };
    this.rtspUrl = this.client.liveUrl;
    this.client.onReconnected = (): void => {
      this.connected = true;
      this.loadAll();
    };
    this.startupConnect();
  }

  /** 应用进入时先看当前 Wi-Fi：不是记录仪热点就直接提示，是就静默尝试连接 */
  async startupConnect(): Promise<void> {
    const ssid: string = await this.wifi.linkedSsid();
    this.curSsid = ssid;
    if (!this.wifi.isDvrSsid(ssid)) {
      this.status = '未连接';
      this.wifiHintSsid = ssid;
      this.hintAutoShown = true;
      this.wifiHintVisible = true;
      return;
    }
    await this.tryAutoConnect();
  }

  /** 从系统 WLAN 设置返回时再判断一次：连上记录仪热点就自动连设备 */
  onPageShow(): void {
    if (this.connected || this.connecting || !this.hintAutoShown) {
      return;
    }
    this.recheckWifiAfterReturn();
  }

  private async recheckWifiAfterReturn(): Promise<void> {
    const ssid: string = await this.wifi.linkedSsid();
    this.wifiHintSsid = ssid;
    this.curSsid = ssid;
    if (this.wifi.isDvrSsid(ssid)) {
      this.wifiHintVisible = false;
      await this.doConnect();
    }
  }

  aboutToDisappear(): void {
    this.releasePlayer();
    this.client.close().catch(() => {
    });
  }

  onBackPress(): boolean {
    if (this.previewVisible) {
      this.closePreview();
      return true;
    }
    if (this.isFullscreen) {
      this.exitFullscreen();
      return true;
    }
    return false;
  }

  // ---------------- 连接 / 数据 ----------------

  /** 记录仪名称：优先后台返回的型号，其次当前热点名 */
  deviceName(): string {
    const t: string | undefined = this.deviceInfo.camera_type;
    if (t !== undefined && t.length > 0) {
      return t;
    }
    if (this.curSsid.length > 0 && this.wifi.isDvrSsid(this.curSsid)) {
      return this.curSsid;
    }
    return '记录仪';
  }

  /** 分辨率/图像质量：未连接时未知 */
  resolutionText(): string {
    return this.resolution.length > 0 ? this.resolution : '未知';
  }

  /** 紧急录像灵敏度：设备值 high/mid/low/off → 高/中/低/关闭（原生 utils/t.java 映射） */
  sensLabel(value: string): string {
    const v: string = value.toLowerCase();
    if (v === 'high' || v === '2') {
      return '高';
    }
    if (v === 'mid' || v === 'middle' || v === '1') {
      return '中';
    }
    if (v === 'low' || v === '0') {
      return '低';
    }
    if (v === 'off' || v === 'close') {
      return '关闭';
    }
    return value;
  }

  /** 当前灵敏度是否等于某个选项（忽略大小写） */
  isSens(value: string): boolean {
    return this.sens.length > 0 && this.sens.toLowerCase() === value.toLowerCase();
  }

  /** 紧急录像灵敏度显示文本 */
  sensText(): string {
    return this.sens.length > 0 ? this.sensLabel(this.sens) : '未知';
  }

  /** 拉取设备支持的灵敏度档位（msg 9），失败用原生固件的四档 */
  async loadSensOptions(): Promise<void> {
    let opts: string[] = [];
    try {
      opts = await this.client.getParamOptions('g_sensor_sensitity');
    } catch (err) {
      opts = [];
    }
    if (opts.length === 0) {
      opts = ['high', 'mid', 'low', 'off'];
    }
    this.sensOpts = opts;
    AppLog.instance().info('Params', 'sens options=' + opts.join(',') + ' current=' + this.sens);
  }

  /** 设备回的开关值：on/ON/1/true 都算开 */
  private isOnText(value: string): boolean {
    const v: string = value.toLowerCase();
    return v === 'on' || v === '1' || v === 'true';
  }

  // ---------------- 记录仪设置（msg 2 / 12 / 1552） ----------------

  private requireConnected(): boolean {
    if (!this.connected) {
      this.toast('请先连接记录仪');
      return false;
    }
    return true;
  }

  openSetDialog(kind: string): void {
    if (!this.requireConnected()) {
      return;
    }
    this.pwdInput = '';
    this.setBusy = false;
    this.setDlg = kind;
    if (kind === 'sens') {
      this.loadSensOptions();
    }
  }

  /** 录像时录音开关（原生键 sound_switch，值 on/off） */
  async toggleMic(on: boolean): Promise<void> {
    if (!this.connected) {
      return;
    }
    const next: boolean = on;
    this.micOn = next;
    const ok: boolean = await this.client.setParamOnOff('sound_switch', next);
    if (!ok) {
      this.micOn = !next;
      this.toast('设备未接受该设置，请重试');
      return;
    }
    this.toast(next ? '已开启录像录音' : '已关闭录像录音');
  }

  /** 保存紧急录像灵敏度（设备值 high/mid/low/off，小写为主，兜底大写） */
  async pickSensitivity(value: string): Promise<void> {
    if (this.setBusy) {
      return;
    }
    this.setBusy = true;
    try {
      const ok: boolean = await this.client.setParamChecked('g_sensor_sensitity',
        [value, value.toUpperCase()]);
      if (!ok) {
        this.toast('设备未接受该设置，请重试');
        return;
      }
      this.sens = value;
      this.setDlg = '';
      this.toast('灵敏度已设为 ' + this.sensLabel(value));
    } finally {
      this.setBusy = false;
    }
  }

  /** 保存记录仪 Wi-Fi 密码 */
  async submitWifiPassword(): Promise<void> {
    if (this.setBusy) {
      return;
    }
    if (this.pwdInput.length < 8) {
      this.toast('密码至少 8 位');
      return;
    }
    if (this.curSsid.length === 0) {
      this.toast('未读取到当前热点名，请先连接记录仪 Wi-Fi');
      return;
    }
    this.setBusy = true;
    try {
      await this.client.setWifi(this.curSsid, this.pwdInput, 0);
      this.setDlg = '';
      this.toast('密码已提交，记录仪可能重启热点');
    } catch (err) {
      this.toast('设置失败：' + (err as Error).message);
    } finally {
      this.setBusy = false;
    }
  }

  /** 格式化 TF 卡（二次确认后执行） */
  async doFormatSd(): Promise<void> {
    if (this.setBusy) {
      return;
    }
    this.setBusy = true;
    try {
      await this.client.formatSd();
      this.setDlg = '';
      this.toast('已下发格式化指令，请稍后刷新存储信息');
      this.sdInfo = await this.client.getSdInfo();
    } catch (err) {
      this.toast('格式化失败：' + (err as Error).message);
    } finally {
      this.setBusy = false;
    }
  }

  // ---------------- 运行日志 ----------------

  openLogs(): void {
    this.logVisible = true;
    this.refreshLogs();
  }

  refreshLogs(): void {
    const all: LogEntry[] = AppLog.instance().all();
    const out: LogEntry[] = [];
    for (let i = 0; i < all.length; i++) {
      if (this.logOnlyErr && all[i].level !== 'E' && all[i].level !== 'W') {
        continue;
      }
      out.push(all[i]);
    }
    this.logs = out;
  }

  toggleLogFilter(): void {
    this.logOnlyErr = !this.logOnlyErr;
    this.refreshLogs();
  }

  copyLogs(): void {
    const text: string = AppLog.instance().dump(this.logOnlyErr);
    if (text.length === 0) {
      this.toast('暂无日志');
      return;
    }
    try {
      const data = pasteboard.createData(pasteboard.MIMETYPE_TEXT_PLAIN, text);
      pasteboard.getSystemPasteboard().setData(data).then(() => {
        this.toast('日志已复制到剪贴板');
      }).catch(() => {
        this.toast('复制失败');
      });
    } catch (err) {
      this.toast('复制失败');
    }
  }

  clearLogs(): void {
    AppLog.instance().clear();
    this.logs = [];
    this.toast('日志已清空');
  }

  async tryAutoConnect(): Promise<void> {
    if (this.connected || this.connecting) {
      return;
    }
    this.connecting = true;
    this.status = '正在检测设备…';
    try {
      await this.client.connect(2500);
      this.connected = true;
      this.rtspUrl = this.client.liveUrl;
      await this.loadAll();
    } catch (err) {
      this.connected = false;
      this.status = '未连接';
    } finally {
      this.connecting = false;
    }
  }

  async doConnect(): Promise<void> {
    if (this.connecting) {
      return;
    }
    this.connecting = true;
    this.status = '连接中…';
    try {
      await this.client.connect(6000);
      this.connected = true;
      this.rtspUrl = this.client.liveUrl;
      await this.loadAll();
      this.toast('设备连接成功');
    } catch (err) {
      this.connected = false;
      this.status = '连接失败';
      this.toast('连接失败：' + (err as Error).message);
    } finally {
      this.connecting = false;
    }
  }

  /** 连接断开：清掉旧数据，避免界面显示过期内容 */
  private markDisconnected(): void {
    this.connected = false;
    this.deviceInfo = {};
    this.sdInfo = {};
    this.resolution = '';
    this.sens = '';
    this.micOn = false;
    this.albumFiles = [];
    this.groups = [];
    this.sdShort = '存储卡';
  }

  async doDisconnect(): Promise<void> {
    this.releasePlayer();
    await this.client.close();
    this.connected = false;
    this.status = '已断开';
    this.markDisconnected();
  }

  async loadAll(): Promise<void> {
    try {
      this.deviceInfo = await this.client.getDeviceInfo();
      await this.client.refreshDirs();
      this.sdInfo = await this.client.getSdInfo();
      await this.loadParamsSummary();
      await this.loadLatest();
      await this.loadAlbum();
    } catch (err) {
      this.toast('读取设备信息失败：' + (err as Error).message);
    }
  }

  async loadParamsSummary(): Promise<void> {
    let resText: string = '';
    let micOn: boolean = this.micOn;
    let sens: string = '';
    try {
      const params = await this.client.getAllParams();
      for (let i = 0; i < params.length; i++) {
        // 原生键：video_resolution / sound_switch / g_sensor_sensitity
        const res = params[i]['video_resolution'];
        if (res !== undefined && res.length > 0) {
          resText = res;
        }
        const sound = params[i]['sound_switch'];
        if (sound !== undefined && sound.length > 0) {
          micOn = this.isOnText(sound);
        }
        const sensVal = params[i]['g_sensor_sensitity'];
        if (sensVal !== undefined && sensVal.length > 0) {
          sens = sensVal;
        }
      }
      AppLog.instance().info('Params', 'n=' + params.length + ' res=' + resText +
        ' sound=' + (micOn ? 'on' : 'off') + ' sens=' + sens);
    } catch (err) {
    }
    this.resolution = resText;
    this.micOn = micOn;
    this.sens = sens;
    if (this.sdInfo.total_space !== undefined && this.sdInfo.total_space > 0) {
      this.sdShort = '存储卡 ' + this.fmtGb(this.sdInfo.total_space);
    } else if (this.sdInfo.total_space === -1) {
      this.sdShort = '存储卡缺失';
    } else {
      this.sdShort = '存储卡异常';
    }
  }

  async loadLatest(): Promise<void> {
    try {
      const part = await this.client.getFileList('normal', 0);
      if (part.length > 0) {
        this.latestName = part[0].name;
        this.latestThumb = this.client.thumbUrl(part[0]);
      } else {
        this.latestName = '';
        this.latestThumb = '';
      }
    } catch (err) {
    }
  }

  async loadAlbum(): Promise<void> {
    this.albumLoading = true;
    try {
      const kindStr = this.albumKind === 1 ? 'event' : (this.albumKind === 2 ? 'image' : 'normal');
      const all: DvrFile[] = [];
      let offset = 0;
      for (let page = 0; page < 10; page++) {
        const part = await this.client.getFileList(kindStr, offset);
        for (let i = 0; i < part.length; i++) {
          all.push(part[i]);
        }
        this.albumTotal = this.client.lastTotal;
        if (part.length < 20 || all.length >= this.albumTotal) {
          break;
        }
        offset += 20;
      }
      this.albumFiles = all;
      this.buildGroups();
    } catch (err) {
      this.toast('读取列表失败：' + (err as Error).message);
    } finally {
      this.albumLoading = false;
    }
  }

  buildGroups(): void {
    const out: DateGroup[] = [];
    for (let i = 0; i < this.albumFiles.length; i++) {
      const f = this.albumFiles[i];
      const date = this.fileDate(f.name);
      if (out.length === 0 || out[out.length - 1].date !== date) {
        const g: DateGroup = { date: date, files: [] };
        out.push(g);
      }
      out[out.length - 1].files.push(f);
    }
    this.groups = out;
  }

  async download(f: DvrFile): Promise<void> {
    if (this.downloadingName.length > 0) {
      this.toast('正在下载，请稍候');
      return;
    }
    this.downloadingName = f.name;
    this.toast('开始下载：' + f.name);
    try {
      const dir = this.ctx !== null ? (this.ctx as common.UIAbilityContext).filesDir : '';
      const savePath = dir + '/' + f.name;
      const bytes = await this.client.download(f.path, savePath);
      this.toast('已保存 ' + this.fmtSize(bytes) + '：' + f.name);
    } catch (err) {
      this.toast('下载失败：' + (err as Error).message);
    } finally {
      this.downloadingName = '';
    }
  }

  async downloadSelected(): Promise<void> {
    const names = this.selectedNames;
    for (let i = 0; i < names.length; i++) {
      for (let j = 0; j < this.albumFiles.length; j++) {
        if (this.albumFiles[j].name === names[i]) {
          await this.download(this.albumFiles[j]);
        }
      }
    }
    this.selectedNames = [];
    this.editMode = false;
  }

  toggleSelect(name: string): void {
    const next: string[] = [];
    let found = false;
    for (let i = 0; i < this.selectedNames.length; i++) {
      if (this.selectedNames[i] === name) {
        found = true;
      } else {
        next.push(this.selectedNames[i]);
      }
    }
    if (!found) {
      next.push(name);
    }
    this.selectedNames = next;
  }

  isSelected(name: string): boolean {
    for (let i = 0; i < this.selectedNames.length; i++) {
      if (this.selectedNames[i] === name) {
        return true;
      }
    }
    return false;
  }

  // ---------------- 预览 / 保存到相册 ----------------

  isVideoName(name: string): boolean {
    return name.toLowerCase().endsWith('.mp4');
  }

  imageExt(name: string): string {
    const i = name.lastIndexOf('.');
    let ext = i >= 0 ? name.substring(i + 1).toLowerCase() : 'jpg';
    if (ext === 'jpeg') {
      ext = 'jpg';
    }
    if (ext !== 'jpg' && ext !== 'png' && ext !== 'heic') {
      ext = 'jpg';
    }
    return ext;
  }

  openPreview(f: DvrFile): void {
    let idx = 0;
    for (let i = 0; i < this.albumFiles.length; i++) {
      if (this.albumFiles[i].name === f.name) {
        idx = i;
        break;
      }
    }
    this.previewIndex = idx;
    this.previewTotal = this.albumFiles.length;
    this.previewName = f.name;
    this.previewPath = f.path;
    this.previewIsVideo = this.isVideoName(f.name);
    this.previewPlaying = true;
    this.previewVisible = true;
  }

  closePreview(): void {
    try {
      this.videoController.stop();
    } catch (e) {
    }
    this.previewPlaying = false;
    this.previewVisible = false;
  }

  previewPrev(): void {
    if (this.previewIndex <= 0 || this.albumFiles.length === 0) {
      return;
    }
    this.previewIndex = this.previewIndex - 1;
    const f = this.albumFiles[this.previewIndex];
    this.previewName = f.name;
    this.previewPath = f.path;
    this.previewIsVideo = this.isVideoName(f.name);
    this.previewPlaying = true;
  }

  previewNext(): void {
    if (this.previewIndex >= this.albumFiles.length - 1) {
      return;
    }
    this.previewIndex = this.previewIndex + 1;
    const f = this.albumFiles[this.previewIndex];
    this.previewName = f.name;
    this.previewPath = f.path;
    this.previewIsVideo = this.isVideoName(f.name);
    this.previewPlaying = true;
  }

  /** 停掉预览播放，释放设备端唯一的下载连接（否则保存要等播放结束才有带宽/连接） */
  private stopPreviewPlayback(): void {
    this.previewPlaying = false;
    try {
      this.videoController.pause();
      this.videoController.stop();
    } catch (e) {
    }
  }

  /** 取消正在进行的保存 */
  cancelSave(): void {
    if (this.saveControl !== null) {
      this.saveControl.cancelled = true;
      this.toast('已取消保存');
    }
  }

  /** 相册标题：去掉扩展名并剔除媒体库不允许的字符，否则 createAsset 会报参数错误 */
  private albumTitle(name: string): string {
    const dot: number = name.lastIndexOf('.');
    let base: string = dot > 0 ? name.substring(0, dot) : name;
    base = base.replace(/[\\/:*?"'`<>|{}\[\]]/g, '_');
    while (base.indexOf('..') >= 0) {
      base = base.replace('..', '_');
    }
    if (base.length === 0) {
      base = 'photo';
    }
    if (base.length > 96) {
      base = base.substring(0, 96);
    }
    return 'LynkCo_' + base;
  }

  private logSaveError(step: string, err: Error): void {
    const be = err as BusinessError;
    const code: number = be.code !== undefined ? be.code : -1;
    const msg: string = be.message !== undefined ? be.message : 'unknown error';
    AppLog.instance().error('Save', step + ' failed, code=' + code + ', msg=' + msg);
  }

  /**
   * 第一步：创建媒体资源并取得写入句柄。
   *
   * SaveButton 的临时授权只在点击后的一小段窗口内有效（API 19 及之前 10s，API 20 起 1 分钟），
   * 且“调用媒体库接口获取文件句柄”这一步必须在窗口内完成。设备文件（尤其视频）可能要下载
   * 几十秒甚至更久，所以必须先 createAsset 拿句柄，再下载写入；句柄到手后写入不再受时长限制。
   */
  private async prepareAlbumTarget(name: string, devicePath: string, isVideo: boolean): Promise<SaveTarget | null> {
    if (this.ctx === null) {
      return null;
    }
    const ctx = this.ctx as common.UIAbilityContext;
    try {
      const ph = photoAccessHelper.getPhotoAccessHelper(ctx);
      const ext: string = isVideo ? 'mp4' : this.imageExt(name);
      const uri: string = await ph.createAsset(
        isVideo ? photoAccessHelper.PhotoType.VIDEO : photoAccessHelper.PhotoType.IMAGE,
        ext,
        { title: this.albumTitle(name) });
      const file: fileIo.File = await fileIo.open(uri, fileIo.OpenMode.READ_WRITE);
      return { name: name, devicePath: devicePath, uri: uri, fd: file.fd };
    } catch (err) {
      this.logSaveError('createAsset ' + name, err as Error);
      return null;
    }
  }

  /** 第二步：下载设备文件并写入已创建的媒体资源；失败时尽量清掉相册里的半成品 */
  private async fillAlbumTarget(t: SaveTarget): Promise<boolean> {
    let ok: boolean = false;
    const ctr: DlControl = new DlControl();
    this.saveControl = ctr;
    this.savePercent = 0;
    this.saveReceived = 0;
    this.saveTotal = 0;
    try {
      const bytes = await this.client.downloadToFd(t.devicePath, t.fd,
        (received: number, total: number) => {
          this.saveReceived = received;
          this.saveTotal = total;
          this.savePercent = total > 0 ? Math.floor(received * 100 / total) : 0;
        }, ctr);
      ok = bytes > 0;
    } catch (err) {
      this.logSaveError('download ' + t.name, err as Error);
    } finally {
      this.saveControl = null;
      try {
        await fileIo.close(t.fd);
      } catch (err) {
        this.logSaveError('close ' + t.name, err as Error);
        ok = false;
      }
    }
    if (!ok && this.ctx !== null) {
      try {
        await photoAccessHelper.MediaAssetChangeRequest.deleteAssets(
          this.ctx as common.UIAbilityContext, [t.uri]);
      } catch (err) {
        // 清理失败不影响本次结果上报，仅保留日志
        this.logSaveError('delete ' + t.name, err as Error);
      }
    }
    return ok;
  }

  /** 下载到应用沙箱后写入系统相册（需在 SaveButton 授权窗口内调用） */
  private async saveOneToAlbum(name: string, devicePath: string, isVideo: boolean): Promise<boolean> {
    // 视频正在预览播放时，播放器占着设备唯一的下载连接，必须先停播再下载
    if (isVideo) {
      this.stopPreviewPlayback();
      await this.wait(300);
    }
    const target = await this.prepareAlbumTarget(name, devicePath, isVideo);
    if (target === null) {
      if (isVideo) {
        this.previewPlaying = true;
      }
      return false;
    }
    const ok = await this.fillAlbumTarget(target);
    if (isVideo) {
      this.previewPlaying = true;
    }
    return ok;
  }

  async onSaveCurrent(): Promise<void> {
    if (this.saving || this.previewPath.length === 0) {
      return;
    }
    this.saving = true;
    try {
      const ok = await this.saveOneToAlbum(this.previewName, this.previewPath, this.previewIsVideo);
      this.toast(ok ? '已保存到相册' : '保存失败，请重试');
    } finally {
      this.saving = false;
    }
  }

  async onSaveSelected(): Promise<void> {
    if (this.saving) {
      return;
    }
    const picked: DvrFile[] = [];
    for (let i = 0; i < this.albumFiles.length; i++) {
      if (this.isSelected(this.albumFiles[i].name)) {
        picked.push(this.albumFiles[i]);
      }
    }
    if (picked.length === 0) {
      this.toast('请先选择要保存的文件');
      return;
    }
    this.saving = true;
    try {
      // 一次点击只换到一段授权窗口：先把所有媒体资源（句柄）建好，再慢慢下载写入。
      // 若系统严格按“一次点击一次授权”实现，这里只有前若干个能建成功，
      // 其余项保持选中状态，用户再点一次按钮即可继续保存，不会丢文件。
      const targets: SaveTarget[] = [];
      for (let i = 0; i < picked.length; i++) {
        const t = await this.prepareAlbumTarget(picked[i].name, picked[i].path, this.isVideoName(picked[i].name));
        if (t !== null) {
          targets.push(t);
        }
      }
      if (targets.length === 0) {
        this.toast('未获得相册写入授权，请再次点击保存按钮');
        return;
      }
      const done: string[] = [];
      for (let i = 0; i < targets.length; i++) {
        const r = await this.fillAlbumTarget(targets[i]);
        if (r) {
          done.push(targets[i].name);
        }
      }
      // 只把没存成功的留在选中态，下一次点击继续处理它们
      const remain: string[] = [];
      for (let i = 0; i < this.selectedNames.length; i++) {
        if (!this.containsName(done, this.selectedNames[i])) {
          remain.push(this.selectedNames[i]);
        }
      }
      this.selectedNames = remain;
      if (remain.length === 0) {
        this.editMode = false;
        this.toast('已保存 ' + done.length + ' 个文件到相册');
      } else if (done.length === 0) {
        this.toast('保存失败，还有 ' + remain.length + ' 个未保存，请再次点击重试');
      } else {
        this.toast('已保存 ' + done.length + ' 个，还有 ' + remain.length + ' 个，请再次点击继续');
      }
    } finally {
      this.saving = false;
    }
  }

  private containsName(names: string[], name: string): boolean {
    for (let i = 0; i < names.length; i++) {
      if (names[i] === name) {
        return true;
      }
    }
    return false;
  }

  // ---------------- 记录仪 Wi-Fi（判断当前热点 / 引导去系统设置） ----------------

  private wait(ms: number): Promise<void> {
    return new Promise<void>((resolve: (value: void) => void) => {
      setTimeout(() => {
        resolve();
      }, ms);
    });
  }

  /**
   * 「连接设备」统一入口：
   * 已经连着记录仪热点（LYNCCO_* 等）→ 直接连设备；
   * 否则弹提示，引导用户去系统 WLAN 手动连接（三方应用读不到系统已保存的 Wi-Fi，也没法代连）。
   */
  async connectDevice(): Promise<void> {
    if (this.connected || this.connecting) {
      return;
    }
    const ssid: string = await this.wifi.linkedSsid();
    this.curSsid = ssid;
    if (this.wifi.isDvrSsid(ssid)) {
      this.toast('已连接记录仪热点 ' + ssid);
      await this.doConnect();
      return;
    }
    this.wifiHintSsid = ssid;
    this.wifiHintVisible = true;
  }

  /** 打开系统「WLAN」设置页，让用户自己连记录仪热点 */
  async openWlanSettings(): Promise<void> {
    if (this.ctx === null) {
      this.toast('请手动打开 设置 → WLAN');
      return;
    }
    const ctx = this.ctx as common.UIAbilityContext;
    try {
      // 设置应用的 WLAN 页：skill 要求 action=viewData + uri scheme=wifi_entry
      await ctx.startAbility({
        bundleName: 'com.huawei.hmos.settings',
        abilityName: 'com.huawei.hmos.settings.MainAbility',
        action: 'ohos.want.action.viewData',
        uri: 'wifi_entry'
      });
    } catch (err) {
      this.logSaveError('open wlan settings', err as Error);
      try {
        await ctx.startAbility({
          bundleName: 'com.huawei.hmos.settings',
          abilityName: 'com.huawei.hmos.settings.MainAbility'
        });
      } catch (err2) {
        this.toast('请手动打开 设置 → WLAN');
      }
    }
  }

  // ---------------- 实时播放器（ijkplayer） ----------------

  startPlayer(): void {
    if (!this.connected || this.xcContext === null) {
      return;
    }
    if (this.playerState === 'loading' || this.playerState === 'playing') {
      return;
    }
    this.playerState = 'loading';
    this.playerError = '';
    const p = IjkMediaPlayer.getInstance();
    this.player = p;
    try {
      p.release();
    } catch (e) {
    }
    p.setContext(this.xcContext, 'dvr_live');
    p.native_setup();
    // RTSP over TCP + 弱网/直播参数
    p.setOption(IjkMediaPlayer.OPT_CATEGORY_FORMAT, 'rtsp_transport', 'tcp');
    p.setOption(IjkMediaPlayer.OPT_CATEGORY_FORMAT, 'timeout', '5000000');
    p.setOption(IjkMediaPlayer.OPT_CATEGORY_FORMAT, 'connect_timeout', '5000000');
    p.setOption(IjkMediaPlayer.OPT_CATEGORY_PLAYER, 'infbuf', '1');
    p.setOption(IjkMediaPlayer.OPT_CATEGORY_PLAYER, 'max_cached_duration', '3000');
    p.setOptionLong(IjkMediaPlayer.OPT_CATEGORY_PLAYER, 'framedrop', '1');

    const page = this;
    const onPrepared: OnPreparedListener = {
      onPrepared: () => {
        page.playerState = 'playing';
        page.playerError = '';
      }
    };
    const onError: OnErrorListener = {
      onError: (what: number, extra: number) => {
        page.playerState = 'error';
        page.playerError = 'what=' + what + ', extra=' + extra;
      }
    };
    p.setOnPreparedListener(onPrepared);
    p.setOnErrorListener(onError);
    p.setMessageListener();
    p.setDataSource(this.rtspUrl);
    p.prepareAsync();
    p.start();
  }

  stopPlayer(clearContext: boolean): void {
    if (this.player !== null) {
      try {
        this.player.stop();
        this.player.release();
      } catch (e) {
      }
      this.player = null;
    }
    this.playerState = 'idle';
    this.playerError = '';
    if (clearContext) {
      this.xcContext = null;
    }
  }

  releasePlayer(): void {
    this.stopPlayer(true);
  }

  retryPlayer(): void {
    this.stopPlayer(false);
    this.startPlayer();
  }

  // ---------------- 全屏 / 横屏 ----------------

  async enterFullscreen(): Promise<void> {
    if (!this.connected) {
      this.toast('请先连接设备');
      return;
    }
    this.isFullscreen = true;
    if (this.ctx === null) {
      return;
    }
    try {
      const win = await window.getLastWindow(this.ctx);
      await win.setPreferredOrientation(window.Orientation.LANDSCAPE);
      await win.setWindowLayoutFullScreen(true);
      await win.setWindowSystemBarEnable([]);
    } catch (err) {
      this.toast('横屏切换失败：' + (err as Error).message);
    }
  }

  async exitFullscreen(): Promise<void> {
    this.isFullscreen = false;
    if (this.ctx === null) {
      return;
    }
    try {
      const win = await window.getLastWindow(this.ctx);
      await win.setPreferredOrientation(window.Orientation.PORTRAIT);
      await win.setWindowLayoutFullScreen(false);
      await win.setWindowSystemBarEnable(['status', 'navigation']);
    } catch (err) {
    }
  }

  // ---------------- 抓拍 / 紧急视频 ----------------

  async doCapture(): Promise<void> {
    if (!this.connected) {
      this.toast('请先连接设备');
      return;
    }
    if (this.captureBusy) {
      return;
    }
    this.captureBusy = true;
    try {
      const r: TakePhotoResult = await this.client.capture();
      const rval = r.rval !== undefined ? r.rval : -1;
      if (rval === 0) {
        this.toast('抓拍成功');
        const t = r.thumbnailUrl !== undefined ? r.thumbnailUrl : (r.url !== undefined ? r.url : '');
        if (t.length > 0) {
          this.latestThumb = this.client.deviceUrl(t);
          this.latestName = '刚刚拍摄';
        }
        if (this.albumKind === 2) {
          await this.loadAlbum();
        }
      } else {
        this.toast('抓拍失败（rval=' + rval + '）');
      }
    } catch (err) {
      this.toast('抓拍失败：' + (err as Error).message);
    } finally {
      this.captureBusy = false;
    }
  }

  async doEmergencyRecord(): Promise<void> {
    if (!this.connected) {
      this.toast('请先连接设备');
      return;
    }
    if (this.recordBusy) {
      return;
    }
    this.recordBusy = true;
    try {
      const r = await this.client.emergencyRecord();
      const rval = r.rval !== undefined ? r.rval : -1;
      if (rval === 0) {
        this.toast('已保存紧急视频');
        await this.loadLatest();
        if (this.albumKind === 1) {
          await this.loadAlbum();
        }
      } else {
        this.toast('紧急视频失败（rval=' + rval + '）');
      }
    } catch (err) {
      this.toast('紧急视频失败：' + (err as Error).message);
    } finally {
      this.recordBusy = false;
    }
  }

  // ---------------- 工具 ----------------

  toast(msg: string): void {
    promptAction.showToast({ message: msg, duration: 2500 });
  }

  fmt(v: string | number | undefined): string {
    if (v === undefined) {
      return '-';
    }
    if (typeof v === 'string') {
      return v;
    }
    return (v as number).toString();
  }

  /** SD 健康状态：设备可能返回 unknow */
  healthText(): string {
    const h: string | undefined = this.sdInfo.health_status;
    if (h === undefined || h.length === 0) {
      return '-';
    }
    const low: string = h.toLowerCase();
    if (low === 'unknow' || low === 'unknown') {
      return '未知';
    }
    return h;
  }

  fmtGb(mb: number): string {
    return (mb / 1024).toFixed(0) + 'G';
  }

  /** 容量展示：未知或无效值显示 -- */
  capText(mb: number | undefined): string {
    if (mb === undefined || mb <= 0) {
      return '--';
    }
    if (mb >= 1024) {
      return this.fmtGb(mb);
    }
    return mb + 'M';
  }

  fmtSize(bytes: number): string {
    if (bytes >= 1024 * 1024) {
      return (bytes / 1024 / 1024).toFixed(1) + ' MB';
    }
    if (bytes >= 1024) {
      return (bytes / 1024).toFixed(0) + ' KB';
    }
    return bytes + ' B';
  }

  fileTime(name: string): string {
    const parts = name.split('_');
    if (parts.length >= 3) {
      const d = parts[1];
      const t = parts[2];
      if (d.length === 8 && t.length >= 6) {
        return d.substring(4, 6) + '-' + d.substring(6, 8) + ' ' +
          t.substring(0, 2) + ':' + t.substring(2, 4) + ':' + t.substring(4, 6);
      }
    }
    return name;
  }

  fileDate(name: string): string {
    const parts = name.split('_');
    if (parts.length >= 2) {
      const d = parts[1];
      if (d.length === 8) {
        return d.substring(0, 4) + '-' + d.substring(4, 6) + '-' + d.substring(6, 8);
      }
    }
    return '未知日期';
  }

  showHelp(): void {
    this.helpVisible = true;
  }

  copyRtsp(): void {
    const data = pasteboard.createData(pasteboard.MIMETYPE_TEXT_PLAIN, this.rtspUrl);
    pasteboard.getSystemPasteboard().setData(data).then(() => {
      this.toast('已复制 RTSP 地址');
    }).catch(() => {
      this.toast('复制失败');
    });
  }

  // ---------------- UI builders ----------------

  /** 原生 Tabs 底栏子项：选中态为绿色图标胶囊 + 绿色文字 */
  @Builder TabItem(idx: number, icon: Resource, label: string) {
    Column({ space: 3 }) {
      Row() {
        Image(icon)
          .width(21)
          .height(21)
          .fillColor(this.tab === idx ? PRIMARY : INACTIVE)
      }
      .width(44)
      .height(26)
      .borderRadius(13)
      .backgroundColor(this.tab === idx ? 'rgba(59,232,176,0.14)' : Color.Transparent)
      .justifyContent(FlexAlign.Center)

      Text(label)
        .fontSize(10)
        .fontColor(this.tab === idx ? PRIMARY : INACTIVE)
    }
    .width('100%')
    .height('100%')
    .justifyContent(FlexAlign.Center)
  }

  /** 切换 Tab：同步 @State 与 TabsController，并补齐数据加载 */
  goTab(idx: number): void {
    this.tab = idx;
    try {
      this.tabsController.changeIndex(idx);
    } catch (e) {
    }
    if (idx === 1 && this.connected && this.albumFiles.length === 0) {
      this.loadAlbum();
    }
  }

  @Builder ActionBtn(label: string, icon: Resource, cb: () => void) {
    Column({ space: 8 }) {
      Row() {
        Image(icon)
          .width(26)
          .height(26)
          .fillColor(Color.White)
      }
      .width(56)
      .height(56)
      .borderRadius(28)
      .backgroundColor(CHIP)
      .border({ width: 1, color: LINE })
      .justifyContent(FlexAlign.Center)

      Text(label)
        .fontSize(10)
        .fontColor(LIGHT_GRAY)
    }
    .onClick(cb)
  }

  switchAlbumKind(idx: number): void {
    if (this.albumKind === idx) {
      return;
    }
    this.albumKind = idx;
    this.editMode = false;
    this.selectedNames = [];
    this.loadAlbum();
  }

  @Builder AlbumTab(idx: number, label: string) {
    Column({ space: 5 }) {
      Text(label)
        .fontSize(14)
        .fontWeight(this.albumKind === idx ? FontWeight.Medium : FontWeight.Normal)
        .fontColor(this.albumKind === idx ? Color.White : GRAY)
        .padding({ top: 6, bottom: 2 })
      Row()
        .width(this.albumKind === idx ? 18 : 0)
        .height(2)
        .backgroundColor(PRIMARY)
        .borderRadius(1)
    }
    .padding({ bottom: 4 })
    .onClick(() => {
      this.switchAlbumKind(idx);
    })
  }

  @Builder SectionTitle(title: string) {
    Row({ space: 6 }) {
      Row()
        .width(2)
        .height(11)
        .borderRadius(1)
        .backgroundColor(PRIMARY)
      Text(title)
        .fontSize(12)
        .fontColor(GRAY)
    }
    .width('100%')
    .padding({ left: 16, top: 18, bottom: 8 })
  }

  @Builder InfoRow($$: RowArgs) {
    Row() {
      Text($$.label)
        .fontSize(15)
        .fontColor(Color.White)
      Blank()
      Text($$.value)
        .fontSize(13)
        .fontColor(LIGHT_GRAY)
        .maxLines(1)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
        .layoutWeight(1)
        .textAlign(TextAlign.End)
      Text('›')
        .fontSize(16)
        .fontColor('#4A4A4A')
        .margin({ left: 6 })
    }
    .width('100%')
    .height(50)
    .padding({ left: 16, right: 14 })
  }

  /** 大号数字指标（对应参考页的四宫格） */
  @Builder Metric($$: MetricArgs) {
    Column({ space: 4 }) {
      Text($$.value)
        .fontSize(22)
        .fontWeight(FontWeight.Medium)
        .fontColor(Color.White)
        .maxLines(1)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
      Text($$.label)
        .fontSize(11)
        .fontColor(GRAY)
    }
    .layoutWeight(1)
    .alignItems(HorizontalAlign.Center)
  }

  /** 卡片内的快捷操作（图标 + 文字） */
  @Builder QuickAction(icon: Resource, label: string, cb: () => void) {
    Column({ space: 6 }) {
      Image(icon)
        .width(22)
        .height(22)
        .fillColor(Color.White)
      Text(label)
        .fontSize(11)
        .fontColor(LIGHT_GRAY)
    }
    .layoutWeight(1)
    .onClick(cb)
  }

  @Builder VideoSurface() {
    Stack({ alignContent: Alignment.Center }) {
      XComponent({
        id: 'dvr_live',
        type: XComponentType.SURFACE,
        libraryname: 'ijkplayer_napi'
      })
        .onLoad((context: object) => {
          this.xcContext = context;
          this.startPlayer();
        })
        .onDestroy(() => {
          this.releasePlayer();
        })
        .width('100%')
        .height('100%')

      if (this.playerState !== 'playing') {
        Column({ space: 8 }) {
          if (this.playerState === 'error') {
            Text('实时画面加载失败')
              .fontSize(13)
              .fontColor(LIGHT_GRAY)
            Text(this.playerError)
              .fontSize(10)
              .fontColor('#777777')
              .padding({ left: 24, right: 24 })
            Button('重试')
              .height(30)
              .fontSize(12)
              .backgroundColor('rgba(255,255,255,0.15)')
              .fontColor(Color.White)
              .onClick(() => {
                this.retryPlayer();
              })
          } else {
            LoadingProgress()
              .width(32)
              .height(32)
              .color(PRIMARY)
            Text('正在连接视频流…')
              .fontSize(12)
              .fontColor(LIGHT_GRAY)
          }
        }
        .width('100%')
        .height('100%')
        .justifyContent(FlexAlign.Center)
      }
    }
    .width('100%')
    .height('100%')
    .backgroundColor(Color.Black)
  }

  @Builder CameraPage() {
    Column() {
      // 顶栏（全屏时隐藏）
      if (!this.isFullscreen) {
        Stack({ alignContent: Alignment.Center }) {
          Row({ space: 7 }) {
            Row()
              .width(6)
              .height(6)
              .borderRadius(3)
              .backgroundColor(this.connected ? PRIMARY : INACTIVE)
            Text(this.deviceName())
              .fontSize(17)
              .fontColor(Color.White)
              .fontWeight(FontWeight.Medium)
              .maxLines(1)
              .textOverflow({ overflow: TextOverflow.Ellipsis })
              .constraintSize({ maxWidth: '52%' })
          }
          Row({ space: 18 }) {
            Blank()
            Image($r('app.media.ic_help'))
              .width(22)
              .height(22)
              .fillColor(Color.White)
              .onClick(() => {
                this.showHelp();
              })
            Image($r('app.media.ic_settings'))
              .width(22)
              .height(22)
              .fillColor(Color.White)
              .onClick(() => {
                this.goTab(2);
              })
          }
          .width('100%')
          .padding({ left: 16, right: 16 })
        }
        .width('100%')
        .height(56)
      }

      // 状态条：分辨率 / 存储卡 / 全屏
      if (!this.isFullscreen) {
        Row({ space: 8 }) {
          Row({ space: 4 }) {
            Text(this.resolutionText())
              .fontSize(12)
              .fontColor(PRIMARY)
          }
          .padding({ left: 9, right: 9, top: 3, bottom: 3 })
          .borderRadius(6)
          .backgroundColor(CHIP)
          .border({ width: 1, color: LINE })

          Row({ space: 4 }) {
            Image($r('app.media.ic_sd'))
              .width(14)
              .height(14)
              .fillColor(Color.White)
            Text(this.sdShort)
              .fontSize(12)
              .fontColor(LIGHT_GRAY)
          }
          .padding({ left: 9, right: 9, top: 3, bottom: 3 })
          .borderRadius(6)
          .backgroundColor(CHIP)
          .border({ width: 1, color: LINE })

          Blank()

          Image($r('app.media.ic_volume'))
            .width(20)
            .height(20)
            .fillColor(Color.White)
          Image($r('app.media.ic_fullscreen'))
            .width(20)
            .height(20)
            .fillColor(Color.White)
            .onClick(() => {
              if (this.connected) {
                this.enterFullscreen();
              } else {
                this.toast('请先连接设备');
              }
            })
        }
        .width('100%')
        .height(44)
        .padding({ left: 10, right: 10 })
      }

      // 画面 + 底部操作
      Stack({ alignContent: Alignment.Bottom }) {
        if (!this.connected) {
          Column({ space: 12 }) {
            Image($r('app.media.ic_wifi'))
              .width(56)
              .height(56)
              .fillColor(PRIMARY)
            Text('设备 Wi-Fi')
              .fontSize(18)
              .fontColor(Color.White)
              .fontWeight(FontWeight.Medium)
            Text('请先在系统设置中连接记录仪 Wi-Fi')
              .fontSize(13)
              .fontColor(LIGHT_GRAY)
            Text('LYNCCO_* / 初始密码 1234567890')
              .fontSize(12)
              .fontColor(LIGHT_GRAY)
            Button(this.connecting ? '连接中…' : '连接设备')
              .width(180)
              .height(44)
              .borderRadius(22)
              .backgroundColor(this.connecting ? CARD_ALT : PRIMARY)
              .fontColor(this.connecting ? LIGHT_GRAY : ON_ACCENT)
              .fontSize(15)
              .fontWeight(FontWeight.Medium)
              .enabled(!this.connecting)
              .onClick(() => {
                this.connectDevice();
              })
            Row({ space: 18 }) {
              Text('使用说明')
                .fontSize(13)
                .fontColor(PRIMARY)
                .onClick(() => {
                  this.showHelp();
                })
              Text('重试连接')
                .fontSize(13)
                .fontColor(LIGHT_GRAY)
                .onClick(() => {
                  this.tryAutoConnect();
                })
            }
          }
          .width('100%')
          .height('100%')
          .justifyContent(FlexAlign.Center)
        } else if (this.isFullscreen) {
          this.VideoSurface()
        } else {
          Column() {
            Column() {
              this.VideoSurface()
            }
            .width('100%')
            .aspectRatio(16 / 9)
          }
          .width('100%')
          .height('100%')
          .justifyContent(FlexAlign.Center)
        }

        Column({ space: 10 }) {
          if (!this.isFullscreen) {
            Row({ space: 10 }) {
              if (this.latestThumb.length > 0) {
                Image(this.latestThumb)
                  .width(84)
                  .height(50)
                  .objectFit(ImageFit.Cover)
                  .borderRadius(4)
                  .backgroundColor('#222222')
                Column({ space: 2 }) {
                  Text('最新拍摄')
                    .fontSize(11)
                    .fontColor(LIGHT_GRAY)
                  Text(this.fileTime(this.latestName))
                    .fontSize(11)
                    .fontColor(Color.White)
                }
                .alignItems(HorizontalAlign.Start)
                .layoutWeight(1)
              } else {
                Text(this.albumLoading ? '正在读取文件…' : '当前无拍摄文件')
                  .fontSize(12)
                  .fontColor('#7D7D7D')
                Blank()
              }
              Text('刷新')
                .fontSize(12)
                .fontColor(PRIMARY)
                .onClick(() => {
                  this.loadAll();
                })
            }
            .width('100%')
            .padding({ left: 16, right: 16 })
          }

          Row({ space: 40 }) {
            this.ActionBtn(this.captureBusy ? '抓拍中…' : '抓拍', $r('app.media.ic_capture'), () => {
              this.doCapture();
            })
            this.ActionBtn(this.recordBusy ? '录制中…' : '紧急视频', $r('app.media.ic_emergency'), () => {
              this.doEmergencyRecord();
            })
            this.ActionBtn('回放', $r('app.media.ic_play'), () => {
              this.goTab(1);
            })
          }
          .width('100%')
          .justifyContent(FlexAlign.Center)
          .margin({ top: 8 })

          if (this.isFullscreen) {
            Row() {
              Blank()
              Text('退出全屏')
                .fontSize(12)
                .fontColor(Color.White)
                .padding({ left: 12, right: 12, top: 6, bottom: 6 })
                .backgroundColor('rgba(0,0,0,0.45)')
                .borderRadius(4)
                .onClick(() => {
                  this.exitFullscreen();
                })
            }
            .width('100%')
            .padding({ right: 16, bottom: 12 })
          } else {
            Row() {
            }
            .height(60)
          }
        }
        .width('100%')
      }
      .width('100%')
      .layoutWeight(1)
      .backgroundColor('#000000')
    }
    .width('100%')
    .height('100%')
    .layoutWeight(1)
    .backgroundColor('#000000')
  }

  @Builder AlbumCell(f: DvrFile) {
    Column() {
      Stack({ alignContent: Alignment.BottomStart }) {
        Image(this.client.thumbUrl(f))
          .width('100%')
          .height('100%')
          .objectFit(ImageFit.Cover)
          .backgroundColor('#1A1A1A')
        if (this.isVideoName(f.name)) {
          Row() {
            Image($r('app.media.ic_play'))
              .width(24)
              .height(24)
              .fillColor('rgba(255,255,255,0.9)')
          }
          .width('100%')
          .height('100%')
          .justifyContent(FlexAlign.Center)
        }
        Text(this.fileTime(f.name))
          .fontSize(9)
          .fontColor(Color.White)
          .backgroundColor('rgba(0,0,0,0.55)')
          .padding({ left: 3, right: 3, top: 1, bottom: 1 })
          .margin({ left: 3, bottom: 3 })
          .borderRadius(2)
        if (this.editMode) {
          Row() {
            Blank()
            Image($r('app.media.ic_check'))
              .width(14)
              .height(14)
              .fillColor(Color.White)
              .padding(3)
              .borderRadius(10)
              .backgroundColor(this.isSelected(f.name) ? PRIMARY : 'rgba(0,0,0,0.35)')
          }
          .width('100%')
          .alignItems(VerticalAlign.Top)
          .padding({ right: 4, top: 4 })
        }
      }
      .width('100%')
      .height('100%')
      .borderRadius(4)
      .clip(true)
      .border({ width: this.isSelected(f.name) ? 1.5 : 0, color: PRIMARY })
      .onClick(() => {
        if (this.editMode) {
          this.toggleSelect(f.name);
        } else {
          this.openPreview(f);
        }
      })
    }
    .width('33.33%')
    .height(92)
    .padding(2)
  }

  @Builder AlbumPage() {
    Column() {
      Row() {
        Text('图库')
          .fontSize(17)
          .fontColor(Color.White)
          .fontWeight(FontWeight.Medium)
        Blank()
        Text(this.editMode ? '完成' : '编辑')
          .fontSize(13)
          .fontColor(PRIMARY)
          .onClick(() => {
            this.editMode = !this.editMode;
            if (!this.editMode) {
              this.selectedNames = [];
            }
          })
      }
      .width('100%')
      .height(56)
      .padding({ left: 16, right: 16 })

      Row({ space: 28 }) {
        this.AlbumTab(0, '普通录像')
        this.AlbumTab(1, '紧急视频')
        this.AlbumTab(2, '图片')
      }
      .width('100%')
      .height(40)
      .padding({ left: 16 })

      if (this.albumLoading) {
        Column({ space: 8 }) {
          LoadingProgress()
            .width(28)
            .height(28)
            .color(PRIMARY)
          Text('加载中…')
            .fontSize(12)
            .fontColor(GRAY)
        }
        .width('100%')
        .layoutWeight(1)
        .justifyContent(FlexAlign.Center)
      } else if (this.albumFiles.length === 0) {
        Column({ space: 10 }) {
          Image($r('app.media.ic_photo'))
            .width(46)
            .height(46)
            .fillColor('#2C2C2C')
          Text(this.connected ? '暂无文件' : '无法读取数据，请连接设备')
            .fontSize(13)
            .fontColor(GRAY)
        }
        .width('100%')
        .layoutWeight(1)
        .justifyContent(FlexAlign.Center)
      } else {
        List() {
          ForEach(this.groups, (g: DateGroup) => {
            ListItem() {
              Column() {
                Row({ space: 6 }) {
                  Row()
                    .width(2)
                    .height(10)
                    .borderRadius(1)
                    .backgroundColor(PRIMARY)
                  Text(g.date)
                    .fontSize(13)
                    .fontWeight(FontWeight.Medium)
                    .fontColor(Color.White)
                  Blank()
                  Text(g.files.length + ' 个文件')
                    .fontSize(11)
                    .fontColor(GRAY)
                }
                .width('100%')
                .height(34)
                .padding({ left: 10, right: 10 })

                Flex({ wrap: FlexWrap.Wrap }) {
                  ForEach(g.files, (f: DvrFile) => {
                    this.AlbumCell(f)
                  }, (f: DvrFile) => f.name)
                }
                .width('100%')
              }
              .width('100%')
            }
          }, (g: DateGroup) => g.date)
        }
        .width('100%')
        .layoutWeight(1)
        .scrollBar(BarState.Off)
        .padding({ bottom: this.editMode ? 0 : 58 })
      }

      if (this.editMode) {
        Row() {
          Text(this.saving ? '正在保存到相册…' : ('已选择 ' + this.selectedNames.length + ' 项'))
            .fontSize(13)
            .fontColor(Color.White)
          Blank()
          SaveButton({
            icon: SaveIconStyle.FULL_FILLED,
            text: SaveDescription.SAVE_TO_GALLERY,
            buttonType: ButtonType.Capsule
          })
            .iconSize(16)
            .fontSize(16)
            .height(40)
            .fontColor(ON_ACCENT)
            .backgroundColor(PRIMARY)
            .onClick((event: ClickEvent, result: SaveButtonOnClickResult) => {
              if (result === SaveButtonOnClickResult.SUCCESS) {
                this.onSaveSelected();
              } else {
                this.toast('未获得保存授权');
              }
            })
        }
        .width('100%')
        .height(58)
        .padding({ left: 16, right: 16 })
        .backgroundColor(CARD)
        .border({ width: { top: 1 }, color: DIVIDER })
        .margin({ bottom: 58 })
      }
    }
    .width('100%')
    .height('100%')
    .layoutWeight(1)
    .backgroundColor('#000000')
  }

  @Builder StatLine($$: RowArgs) {
    Row({ space: 4 }) {
      Text($$.label)
        .fontSize(12)
        .fontColor(GRAY)
      Text($$.value)
        .fontSize(12)
        .fontColor(LIGHT_GRAY)
        .maxLines(1)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
    }
  }

  @Builder MePage() {
    Scroll() {
      Column() {
        // 头部：标题 + 版本 + 右侧状态胶囊
        Column({ space: 13 }) {
          Row() {
            Column({ space: 5 }) {
              Text('领克记录仪')
                .fontSize(22)
                .fontWeight(FontWeight.Bold)
                .fontColor(Color.White)
              Text('行车记录仪 · 协议测试版 v1.1.0')
                .fontSize(12)
                .fontColor(GRAY)
            }
            .alignItems(HorizontalAlign.Start)
            .layoutWeight(1)

            Text(this.connected ? '已连接' : (this.connecting ? '连接中…' : '连接设备'))
              .fontSize(12)
              .fontWeight(FontWeight.Medium)
              .fontColor(ON_ACCENT)
              .padding({ left: 16, right: 16, top: 9, bottom: 9 })
              .borderRadius(18)
              .backgroundColor(PRIMARY)
              .onClick(() => {
                if (!this.connected && !this.connecting) {
                  this.connectDevice();
                }
              })
          }
          .width('100%')

          Row({ space: 18 }) {
            this.StatLine({ label: '状态', value: this.connected ? '已连接' : '未连接' })
            this.StatLine({ label: '分辨率', value: this.resolutionText() })
            this.StatLine({ label: '固件', value: this.fmt(this.deviceInfo.firm_ver) })
          }
          .width('100%')
        }
        .width('100%')
        .padding({ left: 16, right: 16, top: 22, bottom: 18 })

        // 指标 + 快捷入口
        Column() {
          Row() {
            this.Metric({ value: this.capText(this.sdInfo.total_space), label: '总容量' })
            this.Metric({ value: this.capText(this.sdInfo.free_space), label: '剩余空间' })
            this.Metric({ value: this.healthText(), label: '健康状态' })
            this.Metric({ value: this.fmt(this.sdInfo.residual_life), label: '剩余寿命' })
          }
          .width('100%')
          .padding({ top: 18, bottom: 16 })

          Divider().color(DIVIDER).margin({ left: 12, right: 12 })

          Row() {
            this.QuickAction($r('app.media.ic_wifi'), '连接', () => {
              this.connectDevice();
            })
            this.QuickAction($r('app.media.ic_tab_album'), '图库', () => {
              this.goTab(1);
            })
            this.QuickAction($r('app.media.ic_capture'), '抓拍', () => {
              this.doCapture();
            })
            this.QuickAction($r('app.media.ic_help'), '帮助', () => {
              this.showHelp();
            })
          }
          .width('100%')
          .padding({ top: 14, bottom: 16 })
        }
        .backgroundColor(CARD)
        .borderRadius(4)
        .margin({ left: 16, right: 16 })

        this.SectionTitle('记录仪设置')
        Column() {
          this.InfoRow({ label: '记录仪名称', value: this.connected ? this.deviceName() : '未知' })
          Divider().color(DIVIDER).margin({ left: 16 })
          this.InfoRow({ label: '图像质量', value: this.connected ? this.resolutionText() : '未知' })
          Divider().color(DIVIDER).margin({ left: 16 })
          Row() {
            Text('录像时录音')
              .fontSize(15)
              .fontColor(this.connected ? Color.White : '#6A6A6A')
            Blank()
            Toggle({ type: ToggleType.Switch, isOn: this.micOn })
              .selectedColor(PRIMARY)
              .enabled(this.connected)
              .onChange((isOn: boolean) => {
                this.toggleMic(isOn);
              })
          }
          .width('100%')
          .height(50)
          .padding({ left: 16, right: 14 })

          Divider().color(DIVIDER).margin({ left: 16 })
          Row() {
            Text('紧急录像灵敏度')
              .fontSize(15)
              .fontColor(this.connected ? Color.White : '#6A6A6A')
            Blank()
            Text(this.connected ? this.sensText() : '未知')
              .fontSize(13)
              .fontColor(LIGHT_GRAY)
            Text('›')
              .fontSize(16)
              .fontColor('#4A4A4A')
              .margin({ left: 6 })
          }
          .width('100%')
          .height(50)
          .padding({ left: 16, right: 14 })
          .onClick(() => {
            this.openSetDialog('sens');
          })

          Divider().color(DIVIDER).margin({ left: 16 })
          Row() {
            Text('记录仪密码')
              .fontSize(15)
              .fontColor(this.connected ? Color.White : '#6A6A6A')
            Blank()
            Text('••••••')
              .fontSize(13)
              .fontColor(LIGHT_GRAY)
            Text('›')
              .fontSize(16)
              .fontColor('#4A4A4A')
              .margin({ left: 6 })
          }
          .width('100%')
          .height(50)
          .padding({ left: 16, right: 14 })
          .onClick(() => {
            this.openSetDialog('pwd');
          })

          Divider().color(DIVIDER).margin({ left: 16 })
          Row() {
            Text('格式化 TF 卡')
              .fontSize(15)
              .fontColor(this.connected ? '#FF8A80' : '#6A6A6A')
            Blank()
            Text('›')
              .fontSize(16)
              .fontColor('#4A4A4A')
          }
          .width('100%')
          .height(50)
          .padding({ left: 16, right: 14 })
          .onClick(() => {
            this.openSetDialog('format');
          })
        }
        .backgroundColor(CARD)
        .borderRadius(4)
        .margin({ left: 16, right: 16 })

        this.SectionTitle('设备信息')
        Column() {
          this.InfoRow({ label: '连接状态', value: this.status })
          Divider().color(DIVIDER).margin({ left: 16 })
          this.InfoRow({ label: '设备型号', value: this.fmt(this.deviceInfo.camera_type) })
          Divider().color(DIVIDER).margin({ left: 16 })
          this.InfoRow({ label: '固件版本', value: this.fmt(this.deviceInfo.firm_ver) })
          Divider().color(DIVIDER).margin({ left: 16 })
          this.InfoRow({ label: '硬件版本', value: this.fmt(this.deviceInfo.hardware_ver) })
          Divider().color(DIVIDER).margin({ left: 16 })
          this.InfoRow({ label: '序列号', value: this.fmt(this.deviceInfo.serial_num) })
          Divider().color(DIVIDER).margin({ left: 16 })
          this.InfoRow({ label: '参数版本', value: this.fmt(this.deviceInfo.param_version) })
        }
        .backgroundColor(CARD)
        .borderRadius(4)
        .margin({ left: 16, right: 16 })

        this.SectionTitle('连接')
        Column() {
          this.InfoRow({ label: '设备地址', value: '192.168.42.1:7878' })
          Divider().color(DIVIDER).margin({ left: 16 })
          Row() {
            Text('RTSP 地址')
              .fontSize(15)
              .fontColor(Color.White)
            Blank()
            Text(this.rtspUrl)
              .fontSize(12)
              .fontColor(GRAY)
              .maxLines(1)
              .textOverflow({ overflow: TextOverflow.Ellipsis })
              .layoutWeight(1)
              .textAlign(TextAlign.End)
            Text('复制')
              .fontSize(12)
              .fontColor(PRIMARY)
              .margin({ left: 10 })
              .onClick(() => {
                this.copyRtsp();
              })
          }
          .width('100%')
          .height(50)
          .padding({ left: 16, right: 14 })
          Divider().color(DIVIDER).margin({ left: 16 })
          Row({ space: 10 }) {
            Button(this.connected ? '已连接' : (this.connecting ? '连接中…' : '连接设备'))
              .height(38)
              .fontSize(13)
              .backgroundColor(PRIMARY)
              .fontColor(ON_ACCENT)
              .enabled(!this.connected && !this.connecting)
              .onClick(() => {
                this.connectDevice();
              })
            Button('断开')
              .height(38)
              .fontSize(13)
              .backgroundColor(CARD_ALT)
              .fontColor(this.connected ? Color.White : '#5A5A5A')
              .enabled(this.connected)
              .onClick(() => {
                this.doDisconnect();
              })
            Button('刷新')
              .height(38)
              .fontSize(13)
              .backgroundColor(CARD_ALT)
              .fontColor(Color.White)
              .onClick(() => {
                this.loadAll();
              })
          }
          .width('100%')
          .padding({ left: 16, right: 16, top: 12, bottom: 14 })
        }
        .backgroundColor(CARD)
        .borderRadius(4)
        .margin({ left: 16, right: 16 })

        this.SectionTitle('关于')
        Column() {
          this.InfoRow({ label: '通信协议', value: '领克 S1 · Amba TCP 7878' })
          Divider().color(DIVIDER).margin({ left: 16 })
          this.InfoRow({ label: '媒体协议', value: 'RTSP(ijkplayer) + HTTP 下载' })
          Divider().color(DIVIDER).margin({ left: 16 })
          this.InfoRow({ label: '版本', value: '1.1.0' })
        }
        .backgroundColor(CARD)
        .borderRadius(4)
        .margin({ left: 16, right: 16 })

        this.SectionTitle('诊断')
        Column() {
          Row() {
            Text('运行日志')
              .fontSize(15)
              .fontColor(Color.White)
            Blank()
            Text(AppLog.instance().all().length + ' 条')
              .fontSize(12)
              .fontColor(GRAY)
            Text('›')
              .fontSize(16)
              .fontColor('#4A4A4A')
              .margin({ left: 6 })
          }
          .width('100%')
          .height(50)
          .padding({ left: 16, right: 14 })
          .onClick(() => {
            this.openLogs();
          })
        }
        .backgroundColor(CARD)
        .borderRadius(4)
        .margin({ left: 16, right: 16 })

        Text('提示：先连接记录仪 Wi-Fi，再回到「记录仪」页连接设备')
          .fontSize(11)
          .fontColor('#5E5E5E')
          .width('100%')
          .padding({ left: 16, right: 16, top: 18, bottom: 28 })
      }
      .width('100%')
      .padding({ bottom: 82 })
    }
    .width('100%')
    .layoutWeight(1)
    .backgroundColor('#000000')
    .scrollBar(BarState.Off)
  }

  @Builder HelpStep(idx: string, text: string) {
    Row({ space: 10 }) {
      Row() {
        Text(idx)
          .fontSize(11)
          .fontWeight(FontWeight.Medium)
          .fontColor(ON_ACCENT)
      }
      .width(20)
      .height(20)
      .borderRadius(10)
      .backgroundColor(PRIMARY)
      .justifyContent(FlexAlign.Center)

      Text(text)
        .fontSize(13)
        .fontColor(LIGHT_GRAY)
        .layoutWeight(1)
        .lineHeight(19)
    }
    .width('100%')
    .alignItems(VerticalAlign.Top)
    .padding({ top: 7, bottom: 7 })
  }

  @Builder HelpDialogOverlay() {
    Stack({ alignContent: Alignment.Center }) {
      Column({ space: 10 }) {
        Row() {
          Row({ space: 6 }) {
            Row()
              .width(2)
              .height(12)
              .borderRadius(1)
              .backgroundColor(PRIMARY)
            Text('使用说明')
              .fontSize(16)
              .fontWeight(FontWeight.Medium)
              .fontColor(Color.White)
          }

          Blank()
          Text('关闭')
            .fontSize(13)
            .fontColor(GRAY)
            .onClick(() => {
              this.helpVisible = false;
            })
        }
        .width('100%')

        Text('按下面 4 步连上记录仪')
          .fontSize(11)
          .fontColor(GRAY)
          .width('100%')

        Column() {
          this.HelpStep('1', '打开系统设置 → WLAN')
          this.HelpStep('2', '连接记录仪热点（LYNCCO_* 等，初始密码 1234567890）')
          this.HelpStep('3', '提示「无法上网」时选择「保持连接」')
          this.HelpStep('4', '回到本应用点「连接设备」')
        }
        .width('100%')
        .padding({ top: 4, bottom: 4 })

        Divider().color(DIVIDER)

        Text('连接成功后即可查看实时画面、抓拍、紧急视频与图库。')
          .fontSize(12)
          .fontColor(LIGHT_GRAY)
          .width('100%')
          .lineHeight(18)

        Button('知道了')
          .width('100%')
          .height(42)
          .borderRadius(21)
          .fontSize(14)
          .fontWeight(FontWeight.Medium)
          .backgroundColor(PRIMARY)
          .fontColor(ON_ACCENT)
          .margin({ top: 4 })
          .onClick(() => {
            this.helpVisible = false;
          })
      }
      .width('88%')
      .padding(18)
      .borderRadius(14)
      .backgroundColor('#141414')
      .border({ width: 1, color: LINE })
    }
    .width('100%')
    .height('100%')
    .backgroundColor('rgba(0,0,0,0.65)')
  }

  @Builder SensOption($$: SensOptionArgs) {
    Row() {
      Text($$.label)
        .fontSize(15)
        .fontColor(Color.White)
      Blank()
      if ($$.selected) {
        Text('✓')
          .fontSize(15)
          .fontColor(PRIMARY)
      }
    }
    .width('100%')
    .height(46)
    .padding({ left: 12, right: 12 })
    .borderRadius(8)
    .backgroundColor($$.selected ? 'rgba(59,232,176,0.12)' : Color.Transparent)
    .onClick(() => {
      this.pickSensitivity($$.value);
    })
  }

  @Builder SettingDialogOverlay() {
    Stack({ alignContent: Alignment.Center }) {
      Column({ space: 12 }) {
        if (this.setDlg === 'pwd') {
          Row() {
            Row({ space: 6 }) {
              Row()
                .width(2)
                .height(12)
                .borderRadius(1)
                .backgroundColor(PRIMARY)
              Text('记录仪密码')
                .fontSize(16)
                .fontWeight(FontWeight.Medium)
                .fontColor(Color.White)
            }

            Blank()
            Text('关闭')
              .fontSize(13)
              .fontColor(GRAY)
              .onClick(() => {
                this.setDlg = '';
              })
          }
          .width('100%')

          Text('修改热点「' + this.curSsid + '」的密码，至少 8 位。修改后热点会重启，需要用新密码重新连接。')
            .fontSize(12)
            .fontColor(LIGHT_GRAY)
            .width('100%')
            .lineHeight(18)

          TextInput({ placeholder: '新密码', text: this.pwdInput })
            .type(InputType.Password)
            .height(42)
            .fontSize(13)
            .backgroundColor(CARD_ALT)
            .fontColor(Color.White)
            .placeholderColor('#6E6E6E')
            .borderRadius(6)
            .onChange((value: string) => {
              this.pwdInput = value;
            })

          Row({ space: 10 }) {
            Button('取消')
              .layoutWeight(1)
              .height(42)
              .fontSize(14)
              .backgroundColor(CARD_ALT)
              .fontColor(LIGHT_GRAY)
              .onClick(() => {
                this.setDlg = '';
              })
            Button(this.setBusy ? '提交中…' : '保存')
              .layoutWeight(1)
              .height(42)
              .fontSize(14)
              .backgroundColor(PRIMARY)
              .fontColor(ON_ACCENT)
              .enabled(!this.setBusy)
              .onClick(() => {
                this.submitWifiPassword();
              })
          }
          .width('100%')
        } else if (this.setDlg === 'sens') {
          Row() {
            Row({ space: 6 }) {
              Row()
                .width(2)
                .height(12)
                .borderRadius(1)
                .backgroundColor(PRIMARY)
              Text('紧急录像灵敏度')
                .fontSize(16)
                .fontWeight(FontWeight.Medium)
                .fontColor(Color.White)
            }

            Blank()
            Text('关闭')
              .fontSize(13)
              .fontColor(GRAY)
              .onClick(() => {
                this.setDlg = '';
              })
          }
          .width('100%')

          Column() {
            ForEach(this.sensOpts, (v: string) => {
              this.SensOption({ value: v, label: this.sensLabel(v), selected: this.isSens(v) })
            }, (v: string) => v)
          }
          .width('100%')
        } else if (this.setDlg === 'format') {
          Row() {
            Row({ space: 6 }) {
              Row()
                .width(2)
                .height(12)
                .borderRadius(1)
                .backgroundColor('#FF8A80')
              Text('格式化 TF 卡')
                .fontSize(16)
                .fontWeight(FontWeight.Medium)
                .fontColor(Color.White)
            }

            Blank()
            Text('关闭')
              .fontSize(13)
              .fontColor(GRAY)
              .onClick(() => {
                this.setDlg = '';
              })
          }
          .width('100%')

          Text('格式化会清空存储卡内全部录像与图片，且无法恢复。确定要继续吗？')
            .fontSize(12)
            .fontColor(LIGHT_GRAY)
            .width('100%')
            .lineHeight(18)

          Row({ space: 10 }) {
            Button('取消')
              .layoutWeight(1)
              .height(42)
              .fontSize(14)
              .backgroundColor(CARD_ALT)
              .fontColor(LIGHT_GRAY)
              .onClick(() => {
                this.setDlg = '';
              })
            Button(this.setBusy ? '格式化中…' : '格式化')
              .layoutWeight(1)
              .height(42)
              .fontSize(14)
              .backgroundColor('#E5484D')
              .fontColor(Color.White)
              .enabled(!this.setBusy)
              .onClick(() => {
                this.doFormatSd();
              })
          }
          .width('100%')
        }
      }
      .width('88%')
      .padding(18)
      .borderRadius(14)
      .backgroundColor('#141414')
      .border({ width: 1, color: LINE })
    }
    .width('100%')
    .height('100%')
    .backgroundColor('rgba(0,0,0,0.65)')
  }

  @Builder WifiHintOverlay() {
    Stack({ alignContent: Alignment.Center }) {
      Column({ space: 12 }) {
        Row() {
          Row({ space: 6 }) {
            Row()
              .width(2)
              .height(12)
              .borderRadius(1)
              .backgroundColor(PRIMARY)
            Text('先连接记录仪 Wi-Fi')
              .fontSize(16)
              .fontWeight(FontWeight.Medium)
              .fontColor(Color.White)
          }

          Blank()
          Text('关闭')
            .fontSize(13)
            .fontColor(GRAY)
            .onClick(() => {
              this.wifiHintVisible = false;
            })
        }
        .width('100%')

        Row({ space: 6 }) {
          Text('当前 Wi-Fi')
            .fontSize(12)
            .fontColor(GRAY)
          Text(this.wifiHintSsid.length > 0 ? this.wifiHintSsid : '未连接')
            .fontSize(12)
            .fontColor(PRIMARY)
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
            .layoutWeight(1)
        }
        .width('100%')

        Text('它不是记录仪热点。请在系统 WLAN 中连接以 LYNCCO_ 开头的记录仪热点（初始密码 1234567890），再回来点「连接设备」。')
          .fontSize(12)
          .fontColor(LIGHT_GRAY)
          .width('100%')
          .lineHeight(18)

        Button('去 WLAN 设置')
          .width('100%')
          .height(42)
          .borderRadius(21)
          .fontSize(14)
          .fontWeight(FontWeight.Medium)
          .backgroundColor(PRIMARY)
          .fontColor(ON_ACCENT)
          .margin({ top: 2 })
          .onClick(() => {
            this.wifiHintVisible = false;
            this.openWlanSettings();
          })

        Row({ space: 18 }) {
          Text('仍要尝试连接')
            .fontSize(12)
            .fontColor(GRAY)
            .onClick(() => {
              this.wifiHintVisible = false;
              this.doConnect();
            })
        }
        .width('100%')
        .justifyContent(FlexAlign.Center)
        .padding({ top: 2 })
      }
      .width('88%')
      .padding(18)
      .borderRadius(14)
      .backgroundColor('#141414')
      .border({ width: 1, color: LINE })
    }
    .width('100%')
    .height('100%')
    .backgroundColor('rgba(0,0,0,0.65)')
  }

  @Builder LogRow(e: LogEntry) {
    Row({ space: 6 }) {
      Text(e.time)
        .fontSize(10)
        .fontColor('#6E6E6E')
      Text(e.level)
        .fontSize(10)
        .fontWeight(FontWeight.Medium)
        .fontColor(e.level === 'E' ? '#FF8A80' : (e.level === 'W' ? '#FFC46B' : (e.level === 'P' ? PRIMARY : '#9A9A9A')))
      Text(e.tag)
        .fontSize(10)
        .fontColor('#7D7D7D')
      Text(e.msg)
        .fontSize(11)
        .fontColor(e.level === 'E' ? '#FFB4AB' : LIGHT_GRAY)
        .layoutWeight(1)
        .maxLines(6)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
    }
    .width('100%')
    .alignItems(VerticalAlign.Top)
    .padding({ left: 12, right: 12, top: 3, bottom: 3 })
  }

  @Builder LogOverlay() {
    Column() {
      Row({ space: 12 }) {
        Row({ space: 6 }) {
          Row()
            .width(2)
            .height(12)
            .borderRadius(1)
            .backgroundColor(PRIMARY)
          Text('运行日志')
            .fontSize(16)
            .fontWeight(FontWeight.Medium)
            .fontColor(Color.White)
        }

        Blank()
        Text(this.logOnlyErr ? '全部' : '只看异常')
          .fontSize(12)
          .fontColor(PRIMARY)
          .onClick(() => {
            this.toggleLogFilter();
          })
        Text('刷新')
          .fontSize(12)
          .fontColor(PRIMARY)
          .onClick(() => {
            this.refreshLogs();
          })
        Text('复制')
          .fontSize(12)
          .fontColor(PRIMARY)
          .onClick(() => {
            this.copyLogs();
          })
        Text('清空')
          .fontSize(12)
          .fontColor('#FF8A80')
          .onClick(() => {
            this.clearLogs();
          })
        Text('关闭')
          .fontSize(13)
          .fontColor(GRAY)
          .onClick(() => {
            this.logVisible = false;
          })
      }
      .width('100%')
      .height(52)
      .padding({ left: 12, right: 12 })
      .backgroundColor('#101010')

      if (this.logs.length === 0) {
        Column({ space: 8 }) {
          Text('暂无日志')
            .fontSize(13)
            .fontColor(GRAY)
          Text('连接记录仪后，协议收发与异常会记录在这里')
            .fontSize(11)
            .fontColor('#5E5E5E')
        }
        .width('100%')
        .layoutWeight(1)
        .justifyContent(FlexAlign.Center)
      } else {
        List({ space: 0 }) {
          ForEach(this.logs, (e: LogEntry, idx: number) => {
            ListItem() {
              this.LogRow(e)
            }
          }, (e: LogEntry, idx: number) => idx + '_' + e.time + '_' + e.tag)
        }
        .width('100%')
        .layoutWeight(1)
        .scrollBar(BarState.Auto)
      }

      Text('文件：' + AppLog.instance().logPath())
        .fontSize(10)
        .fontColor('#5E5E5E')
        .width('100%')
        .maxLines(1)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
        .padding({ left: 12, right: 12, top: 6, bottom: 8 })
        .backgroundColor('#101010')
    }
    .width('100%')
    .height('100%')
    .backgroundColor('#0A0A0A')
  }

  @Builder PreviewOverlay() {
    Stack({ alignContent: Alignment.Center }) {
      Column() {
        // 顶栏：返回 / 文件名 / 保存到相册
        Row({ space: 8 }) {
          Image($r('app.media.ic_back'))
            .width(24)
            .height(24)
            .fillColor(Color.White)
            .onClick(() => {
              this.closePreview();
            })
          Text(this.previewName)
            .fontSize(12)
            .fontColor(Color.White)
            .layoutWeight(1)
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
          SaveButton({
            icon: SaveIconStyle.FULL_FILLED,
            text: SaveDescription.SAVE_TO_GALLERY,
            buttonType: ButtonType.Capsule
          })
            .iconSize(16)
            .fontSize(16)
            .height(40)
            .fontColor(ON_ACCENT)
            .backgroundColor(PRIMARY)
            .onClick((event: ClickEvent, result: SaveButtonOnClickResult) => {
              if (result === SaveButtonOnClickResult.SUCCESS) {
                this.onSaveCurrent();
              } else {
                this.toast('未获得保存授权');
              }
            })
        }
        .width('100%')
        .padding({ left: 12, right: 12, top: 8, bottom: 8 })
        .backgroundColor('#80000000')

        // 画面区：视频原生播控条只出现在这一层内部，不会再和下方切换条重叠
        Stack({ alignContent: Alignment.Center }) {
          if (this.previewIsVideo && this.previewPlaying && !this.saving) {
            Video({
              src: this.client.deviceUrl(this.previewPath),
              controller: this.videoController
            })
              .autoPlay(true)
              .controls(true)
              .width('100%')
              .height('100%')
              .objectFit(ImageFit.Contain)
          } else if (this.previewIsVideo) {
            // 保存时先卸载播放器，释放设备端的下载连接
            Column({ space: 10 }) {
              Text('▶')
                .fontSize(34)
                .fontColor(this.saving ? '#4A4A4A' : LIGHT_GRAY)
              Text(this.saving ? '正在下载，暂停播放' : '点击继续播放')
                .fontSize(12)
                .fontColor(GRAY)
            }
            .width('100%')
            .height('100%')
            .justifyContent(FlexAlign.Center)
            .onClick(() => {
              if (!this.saving) {
                this.previewPlaying = true;
              }
            })
          } else {
            Image(this.client.deviceUrl(this.previewPath))
              .width('100%')
              .height('100%')
              .objectFit(ImageFit.Contain)
          }
        }
        .width('100%')
        .layoutWeight(1)

        // 切换条：独立一层，和视频控件分开
        Row({ space: 24 }) {
          Text('‹')
            .fontSize(30)
            .fontColor(this.previewIndex > 0 ? Color.White : '#555555')
            .onClick(() => {
              this.previewPrev();
            })
          Text((this.previewIndex + 1) + ' / ' + this.previewTotal)
            .fontSize(12)
            .fontColor(Color.White)
          Text('›')
            .fontSize(30)
            .fontColor(this.previewIndex < this.previewTotal - 1 ? Color.White : '#555555')
            .onClick(() => {
              this.previewNext();
            })
        }
        .width('100%')
        .height(58)
        .justifyContent(FlexAlign.Center)
        .backgroundColor('#80000000')
      }
      .width('100%')
      .height('100%')

      if (this.saving) {
        Column({ space: 10 }) {
          Text('正在保存到相册')
            .fontSize(13)
            .fontColor(Color.White)
          Text(this.saveTotal > 0 ? (this.savePercent + '%') : this.fmtSize(this.saveReceived))
            .fontSize(22)
            .fontWeight(FontWeight.Medium)
            .fontColor(PRIMARY)
          Progress({ value: this.savePercent, total: 100, type: ProgressType.Linear })
            .width(170)
            .color(PRIMARY)
            .backgroundColor('#2A2A2A')
            .style({ strokeWidth: 4 })
          if (this.saveTotal > 0) {
            Text(this.fmtSize(this.saveReceived) + ' / ' + this.fmtSize(this.saveTotal))
              .fontSize(11)
              .fontColor(GRAY)
          }
          Text('取消')
            .fontSize(12)
            .fontColor('#B0B0B0')
            .padding({ top: 2 })
            .onClick(() => {
              this.cancelSave();
            })
        }
        .width(220)
        .padding({ top: 18, bottom: 14 })
        .borderRadius(14)
        .backgroundColor('#CC000000')
        .border({ width: 1, color: LINE })
      }
    }
    .width('100%')
    .height('100%')
    .backgroundColor(Color.Black)
  }

  build() {
    Stack() {
      Tabs({ barPosition: BarPosition.End, index: this.tab, controller: this.tabsController }) {
        TabContent() {
          this.CameraPage()
        }
        .tabBar(this.TabItem(0, $r('app.media.ic_tab_camera'), '记录仪'))

        TabContent() {
          this.AlbumPage()
        }
        .tabBar(this.TabItem(1, $r('app.media.ic_tab_album'), '图库'))

        TabContent() {
          this.MePage()
        }
        .tabBar(this.TabItem(2, $r('app.media.ic_tab_me'), '我的'))
      }
      .barMode(BarMode.Fixed)
      .scrollable(false)
      .animationDuration(240)
      .barHeight(this.isFullscreen ? 0 : 58, true)
      .barOverlap(true)
      .barBackgroundColor('#E6000000')
      .barBackgroundBlurStyle(BlurStyle.COMPONENT_THICK)
      .divider(null)
      .onChange((index: number) => {
        this.tab = index;
        if (index === 1 && this.connected && this.albumFiles.length === 0) {
          this.loadAlbum();
        }
      })
      .width('100%')
      .height('100%')
      .backgroundColor('#000000')

      if (this.previewVisible) {
        this.PreviewOverlay()
      }

      if (this.helpVisible) {
        this.HelpDialogOverlay()
      }

      if (this.wifiHintVisible) {
        this.WifiHintOverlay()
      }

      if (this.setDlg.length > 0) {
        this.SettingDialogOverlay()
      }

      if (this.logVisible) {
        this.LogOverlay()
      }
    }
    .width('100%')
    .height('100%')
    .backgroundColor('#000000')
  }
}
