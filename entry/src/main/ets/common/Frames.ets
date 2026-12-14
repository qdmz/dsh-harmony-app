/**
 * SSE 帧 → 强类型对象。帧形状以宿主源码为准：
 *  - approval/requested / approval/resolved：lib/mobile/approvals.js cardFrame / resolvedFrame
 *  - question/requested / question/resolved：lib/mobile/questions.js cardFrame / resolvedFrame
 *  - session/live-steps：lib/mobile/stream.js + live-steps.js（{ full, turn, steps:[{key, step}] }）
 *  - session/question-reply：lib/mobile/question-reply.js（item 是一条 kind=question-reply 的消息）
 * 宿主形状随版本变，逐字段挑，认不出的字段丢掉，不让半截对象进 UI。
 */
import { ApprovalRequest, ChatMessage, QuestionItem, QuestionOption, QuestionRequest, TurnStep } from './Models';

function str(v: Object | undefined): string {
  return typeof v === 'string' ? v as string : '';
}

function rec(v: Object | undefined): Record<string, Object> | null {
  if (v !== undefined && v !== null && typeof v === 'object' && !Array.isArray(v)) {
    return v as Record<string, Object>;
  }
  return null;
}

export function frameType(payload: Record<string, Object>): string {
  return str(payload['type']);
}

export function parseApproval(p: Record<string, Object>): ApprovalRequest | null {
  const rpcId: string = str(p['rpcId']);
  const approvalId: string = str(p['approvalId']);
  const sessionId: string = str(p['sessionId']);
  if (!rpcId || !approvalId) {
    return null;
  }
  const a: ApprovalRequest = { sessionId: sessionId, rpcId: rpcId, approvalId: approvalId };
  if (str(p['toolName'])) {
    a.toolName = str(p['toolName']);
  }
  if (str(p['reason'])) {
    a.reason = str(p['reason']);
  }
  if (str(p['fact'])) {
    a.fact = str(p['fact']);
  }
  if (p['factHighlight'] === true) {
    a.factHighlight = true;
  }
  if (str(p['command'])) {
    a.command = str(p['command']);
  }
  return a;
}

function parseOptions(v: Object | undefined): QuestionOption[] {
  const out: QuestionOption[] = [];
  if (!Array.isArray(v)) {
    return out;
  }
  for (const item of v as Object[]) {
    if (typeof item === 'string') {
      const o: QuestionOption = { label: item as string, description: '' };
      out.push(o);
      continue;
    }
    const r: Record<string, Object> | null = rec(item);
    if (r !== null && str(r['label'])) {
      const o: QuestionOption = { label: str(r['label']), description: str(r['description']) };
      out.push(o);
    }
  }
  return out;
}

export function parseQuestion(p: Record<string, Object>): QuestionRequest | null {
  const rpcId: string = str(p['rpcId']);
  const raw: Object | undefined = p['questions'];
  if (!rpcId || !Array.isArray(raw)) {
    return null;
  }
  const questions: QuestionItem[] = [];
  for (const q of raw as Object[]) {
    const r: Record<string, Object> | null = rec(q);
    if (r === null || !str(r['id']) || typeof r['question'] !== 'string') {
      continue;
    }
    const intent: Record<string, Object> | null = rec(r['intent']);
    const item: QuestionItem = {
      id: str(r['id']),
      question: str(r['question']),
      header: str(r['header']),
      detail: str(r['detail']),
      options: parseOptions(r['options']),
      multiSelect: r['multiSelect'] === true,
      intentKind: intent !== null ? str(intent['kind']) : '',
      intentApprove: intent !== null ? str(intent['approve']) : ''
    };
    questions.push(item);
  }
  if (questions.length === 0) {
    return null;
  }
  const req: QuestionRequest = { sessionId: str(p['sessionId']), rpcId: rpcId, questions: questions };
  return req;
}

export interface LiveStepsFrame {
  full: boolean;
  turn: number;
  steps: TurnStep[];
  keys: string[];
}

export function parseLiveSteps(p: Record<string, Object>): LiveStepsFrame {
  const steps: TurnStep[] = [];
  const keys: string[] = [];
  const raw: Object | undefined = p['steps'];
  if (Array.isArray(raw)) {
    for (const entry of raw as Object[]) {
      const r: Record<string, Object> | null = rec(entry);
      if (r === null) {
        continue;
      }
      const sr: Record<string, Object> | null = rec(r['step']);
      if (sr === null) {
        continue;
      }
      const step: TurnStep = { kind: str(sr['kind']) === 'think' ? 'think' : 'tool' };
      if (str(sr['callId'])) {
        step.callId = str(sr['callId']);
      }
      if (str(sr['name'])) {
        step.name = str(sr['name']);
      }
      if (str(sr['summary'])) {
        step.summary = str(sr['summary']);
      }
      step.state = str(sr['state']) ? str(sr['state']) : 'running';
      if (typeof sr['index'] === 'number') {
        step.index = sr['index'] as number;
      }
      if (typeof sr['seq'] === 'number') {
        step.seq = sr['seq'] as number;
      }
      steps.push(step);
      keys.push(str(r['key']) ? str(r['key']) : `${steps.length}`);
    }
  }
  const f: LiveStepsFrame = {
    full: p['full'] === true,
    turn: typeof p['turn'] === 'number' ? p['turn'] as number : -1,
    steps: steps,
    keys: keys
  };
  return f;
}

/** 把增量 live-steps 帧并进已有清单（按 key 覆盖，新 key 追加）。 */
export function mergeLiveSteps(prevSteps: TurnStep[], prevKeys: string[], frame: LiveStepsFrame): LiveStepsFrame {
  if (frame.full) {
    return frame;
  }
  const steps: TurnStep[] = prevSteps.slice(0);
  const keys: string[] = prevKeys.slice(0);
  for (let i = 0; i < frame.steps.length; i++) {
    const at: number = keys.indexOf(frame.keys[i]);
    if (at >= 0) {
      steps[at] = frame.steps[i];
    } else {
      steps.push(frame.steps[i]);
      keys.push(frame.keys[i]);
    }
  }
  const merged: LiveStepsFrame = { full: false, turn: frame.turn, steps: steps, keys: keys };
  return merged;
}

/** session/question-reply 帧里的 item（一条 kind=question-reply 的消息）。 */
export function parseQuestionReply(p: Record<string, Object>): ChatMessage | null {
  const item: Record<string, Object> | null = rec(p['item']);
  if (item === null || !str(item['id'])) {
    return null;
  }
  return item as Object as ChatMessage;
}

/** assistant/chunk 帧里的文本增量（data.chunk.type === 'text-delta'）。 */
export function chunkText(p: Record<string, Object>): string {
  const data: Record<string, Object> | null = rec(p['data']);
  if (data === null) {
    return '';
  }
  const chunk: Record<string, Object> | null = rec(data['chunk']);
  if (chunk === null || chunk['type'] !== 'text-delta') {
    return '';
  }
  return str(chunk['text']);
}

/** 帧里的 seq（会话事件帧才有；心跳/卡片帧没有时回 -1）。 */
export function seqOf(p: Record<string, Object>): number {
  return typeof p['seq'] === 'number' ? p['seq'] as number : -1;
}
