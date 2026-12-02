/**
 * 行级 diff（纯计算）：工具结果里的 `diffs[]` 只给 { path, oldText, newText }，
 * 统一视图要在手机上自己算。
 *
 * 算法：先剥掉公共前后缀，中段用 LCS 动态规划；中段过大（行数乘积超过 LCS_CELL_LIMIT）
 * 时退化为「中段整体删除 + 整体新增」，保证不卡 UI 线程。输出带上下文折叠的 hunk。
 */

export const DIFF_CONTEXT: string = ' ';
export const DIFF_ADD: string = '+';
export const DIFF_DEL: string = '-';
export const DIFF_HUNK: string = '@';

export interface DiffLine {
  kind: string;
  /** 旧文件行号（1 起；新增行为 0）。 */
  oldNo: number;
  /** 新文件行号（1 起；删除行为 0）。 */
  newNo: number;
  text: string;
  key: string;
}

export interface DiffResult {
  lines: DiffLine[];
  added: number;
  removed: number;
  /** 中段过大时退化为整段替换。 */
  coarse: boolean;
}

const LCS_CELL_LIMIT: number = 2000000;

function splitLines(text: string): string[] {
  if (text.length === 0) {
    return [];
  }
  const lines: string[] = text.split('\r\n').join('\n').split('\n');
  if (lines.length > 0 && lines[lines.length - 1] === '') {
    lines.pop();
  }
  return lines;
}

function line(kind: string, oldNo: number, newNo: number, text: string): DiffLine {
  const l: DiffLine = { kind: kind, oldNo: oldNo, newNo: newNo, text: text, key: '' };
  return l;
}

/** 计算完整（未折叠）的逐行操作序列。 */
function rawDiff(a: string[], b: string[]): DiffResult {
  const ops: DiffLine[] = [];
  let pre: number = 0;
  while (pre < a.length && pre < b.length && a[pre] === b[pre]) {
    pre++;
  }
  let suf: number = 0;
  while (suf < a.length - pre && suf < b.length - pre && a[a.length - 1 - suf] === b[b.length - 1 - suf]) {
    suf++;
  }
  for (let i = 0; i < pre; i++) {
    ops.push(line(DIFF_CONTEXT, i + 1, i + 1, a[i]));
  }
  const am: string[] = a.slice(pre, a.length - suf);
  const bm: string[] = b.slice(pre, b.length - suf);
  let added: number = 0;
  let removed: number = 0;
  let coarse: boolean = false;
  if (am.length * bm.length > LCS_CELL_LIMIT) {
    coarse = true;
    for (let i = 0; i < am.length; i++) {
      ops.push(line(DIFF_DEL, pre + i + 1, 0, am[i]));
      removed++;
    }
    for (let j = 0; j < bm.length; j++) {
      ops.push(line(DIFF_ADD, 0, pre + j + 1, bm[j]));
      added++;
    }
  } else {
    const n: number = am.length;
    const m: number = bm.length;
    // dp[i][j] = am[i..] 与 bm[j..] 的 LCS 长度，扁平存储
    const dp: Int32Array = new Int32Array((n + 1) * (m + 1));
    for (let i = n - 1; i >= 0; i--) {
      for (let j = m - 1; j >= 0; j--) {
        if (am[i] === bm[j]) {
          dp[i * (m + 1) + j] = dp[(i + 1) * (m + 1) + j + 1] + 1;
        } else {
          const down: number = dp[(i + 1) * (m + 1) + j];
          const right: number = dp[i * (m + 1) + j + 1];
          dp[i * (m + 1) + j] = down >= right ? down : right;
        }
      }
    }
    let i: number = 0;
    let j: number = 0;
    while (i < n || j < m) {
      if (i < n && j < m && am[i] === bm[j]) {
        ops.push(line(DIFF_CONTEXT, pre + i + 1, pre + j + 1, am[i]));
        i++;
        j++;
      } else if (i < n && (j >= m || dp[(i + 1) * (m + 1) + j] >= dp[i * (m + 1) + j + 1])) {
        // 删除排在新增前面（统一 diff 的习惯写法）
        ops.push(line(DIFF_DEL, pre + i + 1, 0, am[i]));
        removed++;
        i++;
      } else {
        ops.push(line(DIFF_ADD, 0, pre + j + 1, bm[j]));
        added++;
        j++;
      }
    }
  }
  for (let k = 0; k < suf; k++) {
    const ai: number = a.length - suf + k;
    const bi: number = b.length - suf + k;
    ops.push(line(DIFF_CONTEXT, ai + 1, bi + 1, a[ai]));
  }
  const r: DiffResult = { lines: ops, added: added, removed: removed, coarse: coarse };
  return r;
}

/**
 * 统一视图：只保留改动行及其前后 context 行，中间折叠成一行 hunk 头（@@ -a,b +c,d @@）。
 * oldText 为 null/空表示新建文件，newText 为 null/空表示删除文件。
 */
export function computeDiff(oldText: string, newText: string, context: number): DiffResult {
  const full: DiffResult = rawDiff(splitLines(oldText), splitLines(newText));
  const ops: DiffLine[] = full.lines;
  const keep: boolean[] = [];
  for (let i = 0; i < ops.length; i++) {
    keep.push(false);
  }
  for (let i = 0; i < ops.length; i++) {
    if (ops[i].kind !== DIFF_CONTEXT) {
      const from: number = Math.max(0, i - context);
      const to: number = Math.min(ops.length - 1, i + context);
      for (let k = from; k <= to; k++) {
        keep[k] = true;
      }
    }
  }
  const out: DiffLine[] = [];
  let i: number = 0;
  while (i < ops.length) {
    if (!keep[i]) {
      i++;
      continue;
    }
    // 一个 hunk：连续 keep 段
    let end: number = i;
    while (end < ops.length && keep[end]) {
      end++;
    }
    let oldStart: number = 0;
    let newStart: number = 0;
    let oldCount: number = 0;
    let newCount: number = 0;
    for (let k = i; k < end; k++) {
      const op: DiffLine = ops[k];
      if (op.oldNo > 0) {
        if (oldStart === 0) {
          oldStart = op.oldNo;
        }
        oldCount++;
      }
      if (op.newNo > 0) {
        if (newStart === 0) {
          newStart = op.newNo;
        }
        newCount++;
      }
    }
    out.push(line(DIFF_HUNK, 0, 0, `@@ -${oldStart},${oldCount} +${newStart},${newCount} @@`));
    for (let k = i; k < end; k++) {
      out.push(ops[k]);
    }
    i = end;
  }
  for (let k = 0; k < out.length; k++) {
    out[k].key = `${k}:${out[k].kind}:${out[k].oldNo}:${out[k].newNo}`;
  }
  const r: DiffResult = { lines: out, added: full.added, removed: full.removed, coarse: full.coarse };
  return r;
}

/** 把一段统一 diff 文本（git diff / apply_patch 的补丁）按行切成 DiffLine，供同一视图渲染。 */
export function parseUnifiedDiff(text: string): DiffLine[] {
  const out: DiffLine[] = [];
  const lines: string[] = text.split('\n');
  let oldNo: number = 0;
  let newNo: number = 0;
  for (let k = 0; k < lines.length; k++) {
    const l: string = lines[k];
    if (l.startsWith('@@')) {
      // @@ -a,b +c,d @@
      const minus: number = l.indexOf('-');
      const plus: number = l.indexOf('+', minus + 1);
      if (minus > 0 && plus > minus) {
        oldNo = parseInt(l.substring(minus + 1, plus).split(',')[0].trim(), 10);
        const rest: string = l.substring(plus + 1);
        newNo = parseInt(rest.split(',')[0].split(' ')[0].trim(), 10);
        if (isNaN(oldNo)) {
          oldNo = 0;
        }
        if (isNaN(newNo)) {
          newNo = 0;
        }
      }
      out.push(line(DIFF_HUNK, 0, 0, l));
    } else if (l.startsWith('+++') || l.startsWith('---') || l.startsWith('diff ') || l.startsWith('index ') ||
      l.startsWith('*** ')) {
      out.push(line(DIFF_HUNK, 0, 0, l));
    } else if (l.startsWith('+')) {
      out.push(line(DIFF_ADD, 0, newNo, l.substring(1)));
      newNo++;
    } else if (l.startsWith('-')) {
      out.push(line(DIFF_DEL, oldNo, 0, l.substring(1)));
      oldNo++;
    } else {
      out.push(line(DIFF_CONTEXT, oldNo, newNo, l.startsWith(' ') ? l.substring(1) : l));
      oldNo++;
      newNo++;
    }
  }
  for (let k = 0; k < out.length; k++) {
    out[k].key = `${k}:${out[k].kind}`;
  }
  return out;
}
