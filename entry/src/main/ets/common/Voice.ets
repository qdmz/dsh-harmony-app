/**
 * 语音输入（1.0.6）。
 *
 * 两条路，设置里选（自动 / 电脑识别 / 手机识别）：
 *  - 电脑识别：GET /voice/capabilities 报告 enabled 且有 default 识别服务时，手机录 16 kHz / 16-bit /
 *    单声道 PCM（AudioCapturer），停下后打成 WAV、base64，POST /voice/transcribe 交给电脑上的 DSH。
 *  - 手机识别：同一段录音实时喂给系统语音识别引擎（@kit.CoreSpeechKit speechRecognizer，
 *    writeAudio 每块 1280 字节），边说边出半句。
 * 「自动」先看电脑能不能识别（能力表缓存 10 分钟），不能再用手机识别；「电脑识别」不可用时提示后回落手机识别。
 * 只申请麦克风权限（ohos.permission.MICROPHONE），被拒如实提示，不偷偷换别的方式。
 */
import common from '@ohos.app.ability.common';
import abilityAccessCtrl, { Permissions } from '@ohos.abilityAccessCtrl';
import audio from '@ohos.multimedia.audio';
import { speechRecognizer } from '@kit.CoreSpeechKit';
import { ApiClient } from './ApiClient';
import { ApiError, VoiceCaps } from './Models';
import { b64Encode } from './Bytes';
import { pcmToWav, transcribeText, voiceLangHint } from './Extras';
import { isEnglish, T, TF } from './I18n';

export const SETTING_VOICE_MODE: string = 'voice_mode';
export const VOICE_AUTO: string = 'auto';
export const VOICE_HOST: string = 'host';
export const VOICE_PHONE: string = 'phone';

const MIC: Permissions = 'ohos.permission.MICROPHONE';
const ASR_CHUNK: number = 1280;
const CAPS_TTL_MS: number = 600000;

let capsHost: string = '';
let capsAt: number = 0;
let capsCache: VoiceCaps | null = null;

/** 宿主语音能力（按宿主缓存 10 分钟；读不到当作不可用）。 */
export async function hostVoiceCaps(client: ApiClient, hostId: string): Promise<VoiceCaps | null> {
  if (capsCache !== null && capsHost === hostId && Date.now() - capsAt < CAPS_TTL_MS) {
    return capsCache;
  }
  try {
    capsCache = await client.getVoiceCaps();
  } catch (e) {
    capsCache = null;
  }
  capsHost = hostId;
  capsAt = Date.now();
  return capsCache;
}

export function invalidateVoiceCaps(): void {
  capsCache = null;
}

/** 麦克风权限：已授予直接 true；否则弹系统授权框。 */
export async function ensureMicPermission(ctx: common.UIAbilityContext): Promise<boolean> {
  const atManager: abilityAccessCtrl.AtManager = abilityAccessCtrl.createAtManager();
  try {
    const r = await atManager.requestPermissionsFromUser(ctx, [MIC]);
    return r.authResults.length > 0 && r.authResults[0] === 0;
  } catch (e) {
    return false;
  }
}

/** 系统识别引擎的回调转给 VoiceSession（用类实现接口，避免带方法的对象字面量）。 */
class AsrListener implements speechRecognizer.RecognitionListener {
  private owner: VoiceSession;

  constructor(owner: VoiceSession) {
    this.owner = owner;
  }

  onStart(sessionId: string, eventMessage: string): void {
  }

  onEvent(sessionId: string, eventCode: number, eventMessage: string): void {
  }

  onResult(sessionId: string, result: speechRecognizer.SpeechRecognitionResult): void {
    this.owner.onAsrPartial(result.result, result.isLast);
  }

  onComplete(sessionId: string, eventMessage: string): void {
    this.owner.onAsrComplete();
  }

  onError(sessionId: string, errorCode: number, errorMessage: string): void {
    this.owner.onAsrError(errorCode, errorMessage);
  }
}

export class VoiceCallbacks {
  /** 识别出的整段文字（追加到输入框）。 */
  onText: (text: string) => void = () => {
  };
  /** 状态行（录音中 / 识别中 / 半句回显），空串表示结束。 */
  onStatus: (text: string) => void = () => {
  };
  onListening: (on: boolean) => void = () => {
  };
  onToast: (text: string) => void = () => {
  };
}

/** 一次语音输入会话：start() 开始录，stop() 结束并出文字。同一时间只有一段。 */
export class VoiceSession {
  private ctx: common.UIAbilityContext;
  private client: ApiClient;
  private hostId: string;
  private cb: VoiceCallbacks;
  private capturer: audio.AudioCapturer | null = null;
  private chunks: Uint8Array[] = [];
  private total: number = 0;
  private useHost: boolean = false;
  private caps: VoiceCaps | null = null;
  private startedAt: number = 0;
  private tick: number = -1;
  private engine: speechRecognizer.SpeechRecognitionEngine | null = null;
  private asrSession: string = '';
  private asrPending: Uint8Array = new Uint8Array(0);
  private asrText: string = '';
  private active: boolean = false;

  constructor(ctx: common.UIAbilityContext, client: ApiClient, hostId: string, cb: VoiceCallbacks) {
    this.ctx = ctx;
    this.client = client;
    this.hostId = hostId;
    this.cb = cb;
  }

  isActive(): boolean {
    return this.active;
  }

  async start(mode: string): Promise<void> {
    if (this.active) {
      return;
    }
    const granted: boolean = await ensureMicPermission(this.ctx);
    if (!granted) {
      this.cb.onToast(T('voice_need_mic'));
      return;
    }
    this.useHost = false;
    if (mode !== VOICE_PHONE) {
      this.caps = await hostVoiceCaps(this.client, this.hostId);
      this.useHost = this.caps !== null && this.caps.available;
      if (!this.useHost && mode === VOICE_HOST) {
        this.cb.onToast(T('voice_host_unavailable_fallback'));
      }
    }
    if (!this.useHost) {
      const ok: boolean = await this.startEngine();
      if (!ok) {
        this.cb.onToast(T('voice_phone_unavailable'));
        return;
      }
    }
    const opened: boolean = await this.openCapturer();
    if (!opened) {
      this.cleanupEngine(true);
      this.cb.onToast(T('voice_mic_open_failed'));
      return;
    }
    this.active = true;
    this.cb.onListening(true);
    this.startedAt = Date.now();
    this.updateTick();
    this.tick = setInterval(() => {
      this.updateTick();
    }, 1000);
  }

  private maxSeconds(): number {
    return this.useHost && this.caps !== null ? this.caps.maxSeconds : 60;
  }

  private updateTick(): void {
    const sec: number = Math.floor((Date.now() - this.startedAt) / 1000);
    if (sec >= this.maxSeconds()) {
      void this.stop();
      return;
    }
    if (this.useHost) {
      this.cb.onStatus(TF('voice_recording_host', sec, this.maxSeconds()));
    } else if (!this.asrText) {
      this.cb.onStatus(TF('voice_recording_phone', sec));
    }
  }

  private async openCapturer(): Promise<boolean> {
    const streamInfo: audio.AudioStreamInfo = {
      samplingRate: audio.AudioSamplingRate.SAMPLE_RATE_16000,
      channels: audio.AudioChannel.CHANNEL_1,
      sampleFormat: audio.AudioSampleFormat.SAMPLE_FORMAT_S16LE,
      encodingType: audio.AudioEncodingType.ENCODING_TYPE_RAW
    };
    const capturerInfo: audio.AudioCapturerInfo = {
      source: audio.SourceType.SOURCE_TYPE_MIC,
      capturerFlags: 0
    };
    const options: audio.AudioCapturerOptions = { streamInfo: streamInfo, capturerInfo: capturerInfo };
    try {
      const cap: audio.AudioCapturer = await audio.createAudioCapturer(options);
      this.chunks = [];
      this.total = 0;
      cap.on('readData', (buf: ArrayBuffer) => {
        this.onAudio(new Uint8Array(buf.slice(0)));
      });
      await cap.start();
      this.capturer = cap;
      return true;
    } catch (e) {
      return false;
    }
  }

  private onAudio(bytes: Uint8Array): void {
    if (!this.active && this.capturer === null) {
      return;
    }
    if (this.useHost) {
      this.chunks.push(bytes);
      this.total += bytes.length;
      return;
    }
    this.feedEngine(bytes);
  }

  /* ── 手机识别（CoreSpeechKit） ─────────────────────────────────── */

  private async startEngine(): Promise<boolean> {
    try {
      const extra: Record<string, Object> = { 'locate': 'CN', 'recognizerMode': 'short' };
      const params: speechRecognizer.CreateEngineParams = { language: 'zh-CN', online: 1, extraParams: extra };
      const engine: speechRecognizer.SpeechRecognitionEngine = await speechRecognizer.createEngine(params);
      this.asrText = '';
      this.asrSession = 'dsh-' + Date.now();
      engine.setListener(new AsrListener(this));
      const audioInfo: speechRecognizer.AudioInfo = { audioType: 'pcm', sampleRate: 16000, soundChannel: 1, sampleBit: 16 };
      const startExtra: Record<string, Object> = { 'recognitionMode': 1, 'vadBegin': 2000, 'vadEnd': 3000, 'maxAudioDuration': 60000 };
      engine.startListening({ sessionId: this.asrSession, audioInfo: audioInfo, extraParams: startExtra });
      this.engine = engine;
      this.asrPending = new Uint8Array(0);
      return true;
    } catch (e) {
      this.engine = null;
      return false;
    }
  }

  private feedEngine(bytes: Uint8Array): void {
    const engine: speechRecognizer.SpeechRecognitionEngine | null = this.engine;
    if (engine === null) {
      return;
    }
    const merged: Uint8Array = new Uint8Array(this.asrPending.length + bytes.length);
    merged.set(this.asrPending, 0);
    merged.set(bytes, this.asrPending.length);
    let at: number = 0;
    try {
      while (merged.length - at >= ASR_CHUNK) {
        engine.writeAudio(this.asrSession, merged.slice(at, at + ASR_CHUNK));
        at += ASR_CHUNK;
      }
    } catch (e) {
      // 写失败由 onError 收尾
    }
    this.asrPending = merged.slice(at);
  }

  /** 引擎回调（AsrListener 调）：半句回显。 */
  onAsrPartial(text: string, last: boolean): void {
    this.asrText = text;
    if (last) {
      this.finishPhone(text);
    } else if (text) {
      this.cb.onStatus(text);
    }
  }

  onAsrComplete(): void {
    this.finishPhone(this.asrText);
  }

  onAsrError(code: number, message: string): void {
    this.cb.onToast(TF('voice_phone_error', message ? message : String(code)));
    this.finishPhone('');
  }

  finishPhone(text: string): void {
    if (this.engine === null) {
      return;
    }
    this.cleanupEngine(false);
    void this.closeCapturer();
    this.active = false;
    this.clearTick();
    this.cb.onStatus('');
    this.cb.onListening(false);
    const t: string = text.trim();
    if (t) {
      this.cb.onText(t);
    }
  }

  private cleanupEngine(cancel: boolean): void {
    const engine: speechRecognizer.SpeechRecognitionEngine | null = this.engine;
    this.engine = null;
    if (engine === null) {
      return;
    }
    try {
      if (cancel) {
        engine.cancel(this.asrSession);
      }
      engine.shutdown();
    } catch (e) {
      // 引擎已经收了
    }
  }

  /* ── 结束 ─────────────────────────────────────────────────────── */

  private clearTick(): void {
    if (this.tick >= 0) {
      clearInterval(this.tick);
      this.tick = -1;
    }
  }

  private async closeCapturer(): Promise<void> {
    const cap: audio.AudioCapturer | null = this.capturer;
    this.capturer = null;
    if (cap === null) {
      return;
    }
    try {
      await cap.stop();
    } catch (e) {
      // 已停
    }
    try {
      await cap.release();
    } catch (e) {
      // 已释放
    }
  }

  /** 结束录音：电脑识别 → 上传识别；手机识别 → 通知引擎收尾，等 onResult(isLast) / onComplete。 */
  async stop(): Promise<void> {
    if (!this.active) {
      return;
    }
    this.clearTick();
    await this.closeCapturer();
    if (!this.useHost) {
      const engine: speechRecognizer.SpeechRecognitionEngine | null = this.engine;
      if (engine !== null) {
        this.cb.onStatus(T('voice_phone_finishing'));
        try {
          engine.finish(this.asrSession);
        } catch (e) {
          this.finishPhone(this.asrText);
        }
        // 引擎迟迟不回：5 秒后按已有半句收尾
        setTimeout(() => {
          this.finishPhone(this.asrText);
        }, 5000);
      }
      return;
    }
    this.active = false;
    const pcm: Uint8Array = new Uint8Array(this.total);
    let at: number = 0;
    for (const c of this.chunks) {
      pcm.set(c, at);
      at += c.length;
    }
    this.chunks = [];
    this.total = 0;
    if (pcm.length < 16000) {
      this.cb.onStatus('');
      this.cb.onListening(false);
      this.cb.onToast(T('voice_too_short'));
      return;
    }
    this.cb.onStatus(T('voice_host_transcribing'));
    try {
      const lang: string = this.caps !== null ? voiceLangHint(this.caps, isEnglish()) : 'auto';
      const r: Record<string, Object> = await this.client.voiceTranscribe(b64Encode(pcmToWav(pcm)), lang);
      const text: string = transcribeText(r);
      if (text) {
        this.cb.onText(text);
      } else {
        this.cb.onToast(T('voice_no_text'));
      }
    } catch (e) {
      invalidateVoiceCaps();
      const msg: string = e instanceof ApiError ? e.userText() : (e as Error).message;
      this.cb.onToast(TF('voice_host_failed', msg));
    } finally {
      this.cb.onStatus('');
      this.cb.onListening(false);
    }
  }

  /** 页面离开：直接丢弃。 */
  dispose(): void {
    this.clearTick();
    this.active = false;
    this.cleanupEngine(true);
    void this.closeCapturer();
    this.chunks = [];
  }
}
