/**
 * Git 页：某个工作区仓库的状态、diff、暂存、提交、分支、历史与推送。
 *
 * 契约（宿主 lib/mobile/git.js，封闭动词、不暴露 shell）：
 *  - 读：GET /git/repo、/git/status、/git/diff（path 走 X-Dsh-Params；staged=1 / commit=）、/git/log、/git/show、/git/branches
 *  - 写：POST /git/stage、/git/unstage（paths 或 all）、/git/commit（只提交已暂存）、/git/checkout（branch, create?）、
 *        /git/push（当前分支推到已有上游，永不强制；没上游 / 落后远端都拒）
 *  - 仓库定位：workspaceId + 可选 repo（仓库根绝对路径，必须是宿主为该项目识别出的仓库之一）。
 * 契约明确不提供 pull / fetch / merge / rebase / 丢弃改动 / 强推 / 删分支，页面不做这些按钮。
 * 提交、推送、切换 / 新建分支、全部暂存都先二次确认。
 */
import router from '@ohos.router';
import common from '@ohos.app.ability.common';
import promptAction from '@ohos.promptAction';
import { ApiClient } from '../common/ApiClient';
import { openClient } from '../common/ClientFactory';
import {
  ApiError, GitBranch, GitBranches, GitCommit, GitDiff, GitDiffHunk, GitDiffLine, GitFileChange, GitLogPage,
  GitPushResult, GitRepoInfo, GitRepoRef, GitStatus
} from '../common/Models';
import { FontSize, MONO_FONT, Radius, Size, Space } from '../common/Design';
import { DiffView } from '../components/DiffView';
import { GitOverviewView, OverviewLang, parseGitOverview } from '../common/Extras';
import { T, TF } from '../common/I18n';

interface GitRouteParams {
  workspaceId: string;
  title?: string;
}

const TAB_CHANGES: number = 0;
const TAB_BRANCHES: number = 1;
const TAB_HISTORY: number = 2;
const TAB_OVERVIEW: number = 3;
const LOG_PAGE: number = 30;

const VIEW_MAIN: string = '';
const VIEW_DIFF: string = 'diff';
const VIEW_COMMIT: string = 'commit';

function hunksToUnified(hunks: GitDiffHunk[]): string {
  const out: string[] = [];
  for (const h of hunks) {
    out.push(h.header);
    for (const l of h.lines) {
      const line: GitDiffLine = l;
      out.push((line.kind === 'add' ? '+' : (line.kind === 'del' ? '-' : ' ')) + line.text);
    }
  }
  return out.join('\n');
}

function statusLabel(s: string): string {
  if (s === 'M') {
    return T('m');
  }
  if (s === 'A') {
    return T('a');
  }
  if (s === 'D') {
    return T('d_2');
  }
  if (s === 'R') {
    return T('r');
  }
  if (s === '?') {
    return T('n');
  }
  if (s === 'U') {
    return T('c');
  }
  return s;
}

function shortTime(iso: string): string {
  const t: number = Date.parse(iso);
  if (isNaN(t)) {
    return '';
  }
  const d: Date = new Date(t);
  const pad = (n: number): string => (n < 10 ? '0' + n : String(n));
  return `${d.getMonth() + 1}-${d.getDate()} ${pad(d.getHours())}:${pad(d.getMinutes())}`;
}

@Entry
@Component
struct GitPage {
  @State title: string = 'Git';
  @State tab: number = TAB_CHANGES;
  @State view: string = VIEW_MAIN;
  @State repo: string = '';
  @State repos: GitRepoRef[] = [];
  @State branch: string = '';
  @State detached: boolean = false;
  @State upstream: string = '';
  @State ahead: number = 0;
  @State behind: number = 0;
  @State staged: GitFileChange[] = [];
  @State unstaged: GitFileChange[] = [];
  @State untracked: GitFileChange[] = [];
  @State conflicted: GitFileChange[] = [];
  @State commitMsg: string = '';
  @State branches: GitBranch[] = [];
  @State newBranch: string = '';
  @State commits: GitCommit[] = [];
  @State logMore: boolean = false;
  @State loading: boolean = true;
  @State busy: boolean = false;
  @State errorText: string = '';
  // diff / 提交详情
  @State diffTitle: string = '';
  @State diffUnified: string = '';
  @State diffNote: string = '';
  @State diffLoading: boolean = false;
  @State detail: GitCommit = { hash: '', shortHash: '', author: '', time: '', subject: '' };
  @State detailFiles: GitFileChange[] = [];
  // 1.0.6：仓库概览（GET /git/overview）
  @State overview: GitOverviewView | null = null;
  @State overviewLoading: boolean = false;
  @State overviewError: string = '';
  private client: ApiClient | null = null;
  private workspaceId: string = '';

  private ctx(): common.UIAbilityContext {
    return getContext(this) as common.UIAbilityContext;
  }

  async aboutToAppear(): Promise<void> {
    const params = router.getParams() as GitRouteParams;
    this.workspaceId = params.workspaceId;
    this.title = params.title ? params.title : 'Git';
    this.client = await openClient(this.ctx());
    if (!this.client) {
      router.replaceUrl({ url: 'pages/PairPage' });
      return;
    }
    await this.refresh();
  }

  private errText(e: Object): string {
    if (e instanceof ApiError) {
      return e.userText();
    }
    return (e as Error).message ? (e as Error).message : T('operation_failed');
  }

  async refresh(): Promise<void> {
    if (!this.client) {
      return;
    }
    this.loading = true;
    try {
      const info: GitRepoInfo = await this.client.gitRepo(this.workspaceId, this.repo);
      this.applyInfo(info);
      const st: GitStatus = await this.client.gitStatus(this.workspaceId, this.repo);
      this.applyStatus(st);
      if (this.tab === TAB_BRANCHES) {
        await this.loadBranches();
      } else if (this.tab === TAB_HISTORY) {
        await this.loadLog(true);
      } else if (this.tab === TAB_OVERVIEW) {
        await this.loadOverview(false);
      }
      this.errorText = '';
    } catch (e) {
      this.errorText = this.errText(e as Object);
    } finally {
      this.loading = false;
    }
  }

  private applyInfo(info: GitRepoInfo): void {
    this.branch = info.branch ? info.branch : '';
    this.detached = info.detached === true;
    this.upstream = info.upstream ? info.upstream : '';
    this.ahead = typeof info.ahead === 'number' ? info.ahead : 0;
    this.behind = typeof info.behind === 'number' ? info.behind : 0;
    if (info.repos && info.repos.length > 0) {
      this.repos = info.repos;
    }
  }

  private applyStatus(st: GitStatus): void {
    this.staged = st.staged;
    this.unstaged = st.unstaged;
    this.untracked = st.untracked;
    this.conflicted = st.conflicted;
  }

  async loadBranches(): Promise<void> {
    if (!this.client) {
      return;
    }
    const b: GitBranches = await this.client.gitBranches(this.workspaceId, this.repo);
    this.branches = b.branches;
  }

  async loadLog(reset: boolean): Promise<void> {
    if (!this.client) {
      return;
    }
    const page: GitLogPage = await this.client.gitLog(this.workspaceId, this.repo, reset ? 0 : this.commits.length,
      LOG_PAGE);
    this.commits = reset ? page.commits : this.commits.concat(page.commits);
    this.logMore = page.hasMore;
  }

  async switchTab(t: number): Promise<void> {
    this.tab = t;
    try {
      if (t === TAB_BRANCHES) {
        await this.loadBranches();
      } else if (t === TAB_HISTORY && this.commits.length === 0) {
        await this.loadLog(true);
      } else if (t === TAB_OVERVIEW && this.overview === null) {
        await this.loadOverview(false);
      }
    } catch (e) {
      this.errorText = this.errText(e as Object);
    }
  }

  private async confirm(title: string, message: string, ok: string, danger: boolean): Promise<boolean> {
    try {
      const res: promptAction.ShowDialogSuccessResponse = await promptAction.showDialog({
        title: title,
        message: message,
        buttons: [
          { text: T('cancel'), color: '#7A7D83' },
          { text: ok, color: danger ? '#B3261E' : '#2F6FEB' }
        ]
      });
      return res.index === 1;
    } catch (e) {
      return false;
    }
  }

  async openDiff(f: GitFileChange, commit: string): Promise<void> {
    if (!this.client) {
      return;
    }
    this.view = VIEW_DIFF;
    this.diffTitle = f.path;
    this.diffUnified = '';
    this.diffNote = '';
    this.diffLoading = true;
    try {
      const d: GitDiff = await this.client.gitDiff(this.workspaceId, this.repo, f.path,
        commit === '' && f.stage === 'staged', commit);
      if (d.binary) {
        this.diffNote = T('binary_file_diff_not_shown');
      } else if (d.hunks.length === 0) {
        this.diffNote = T('no_text_differences_maybe_only');
      } else {
        this.diffUnified = hunksToUnified(d.hunks);
        if (d.truncated) {
          this.diffNote = T('diff_too_large_only_the_first_part');
        }
      }
    } catch (e) {
      this.diffNote = this.errText(e as Object);
    } finally {
      this.diffLoading = false;
    }
  }

  async openCommit(c: GitCommit): Promise<void> {
    if (!this.client) {
      return;
    }
    this.view = VIEW_COMMIT;
    this.detail = c;
    this.detailFiles = [];
    try {
      const full: GitCommit = await this.client.gitShow(this.workspaceId, this.repo, c.hash);
      this.detail = full;
      this.detailFiles = full.files ? full.files : [];
    } catch (e) {
      promptAction.showToast({ message: this.errText(e as Object) });
    }
  }

  async stage(paths: string[], unstage: boolean): Promise<void> {
    if (!this.client || this.busy) {
      return;
    }
    if (paths.length === 0) {
      const n: number = unstage ? this.staged.length :
        this.unstaged.length + this.untracked.length + this.conflicted.length;
      const ok: boolean = await this.confirm(unstage ? T('unstage_all') : T('stage_all'),
        unstage ? TF('unstage_all_staged_files_the_changes', n) :
          TF('stage_all_changes_including', n), unstage ? T('unstage') : T('stage_all'), false);
      if (!ok) {
        return;
      }
    }
    this.busy = true;
    try {
      const st: GitStatus = await this.client.gitStage(this.workspaceId, this.repo, paths, unstage);
      this.applyStatus(st);
    } catch (e) {
      promptAction.showToast({ message: this.errText(e as Object) });
    } finally {
      this.busy = false;
    }
  }

  async commit(): Promise<void> {
    const msg: string = this.commitMsg.trim();
    if (!this.client || this.busy) {
      return;
    }
    if (!msg) {
      promptAction.showToast({ message: T('write_a_commit_message_first') });
      return;
    }
    if (this.staged.length === 0) {
      promptAction.showToast({ message: T('no_staged_files_yet') });
      return;
    }
    const ok: boolean = await this.confirm(T('commit'),
      TF('commit_staged_files_to', this.staged.length, this.branch ? T('branch') + this.branch : T('current_head'), msg),
      T('commit'), false);
    if (!ok) {
      return;
    }
    this.busy = true;
    try {
      const hash: string = await this.client.gitCommit(this.workspaceId, this.repo, msg);
      this.commitMsg = '';
      promptAction.showToast({ message: TF('committed', hash) });
      this.commits = [];
      await this.refresh();
    } catch (e) {
      promptAction.showToast({ message: this.errText(e as Object) });
    } finally {
      this.busy = false;
    }
  }

  async push(): Promise<void> {
    if (!this.client || this.busy) {
      return;
    }
    if (!this.upstream) {
      promptAction.showToast({ message: T('this_branch_has_no_upstream_yet_push') });
      return;
    }
    const ok: boolean = await this.confirm(T('push'),
      TF('push_branch_to', this.branch, this.upstream, this.ahead > 0 ? T('local_ahead_by') + this.ahead + T('commits') : '') +
        T('pushing_changes_the_remote_repo_and'), T('push'), true);
    if (!ok) {
      return;
    }
    this.busy = true;
    try {
      const r: GitPushResult = await this.client.gitPush(this.workspaceId, this.repo);
      promptAction.showToast({ message: TF('pushed', r.branch ? ' ' + r.branch : '') });
      await this.refresh();
    } catch (e) {
      promptAction.showToast({ message: this.errText(e as Object) });
    } finally {
      this.busy = false;
    }
  }

  async checkout(name: string, create: boolean): Promise<void> {
    if (!this.client || this.busy) {
      return;
    }
    const b: string = name.trim();
    if (!b) {
      promptAction.showToast({ message: T('enter_a_branch_name_first') });
      return;
    }
    const ok: boolean = await this.confirm(create ? T('new_branch') : T('switch_branch'),
      create ? TF('create_branch_from_the_current', b) :
        TF('switch_the_workspace_on_the_computer', b),
      create ? T('create_and_switch') : T('switch'), !create);
    if (!ok) {
      return;
    }
    this.busy = true;
    try {
      const now: string = await this.client.gitCheckout(this.workspaceId, this.repo, b, create);
      promptAction.showToast({ message: TF('switched_to_2', now ? now : b) });
      this.newBranch = '';
      this.commits = [];
      await this.refresh();
      await this.loadBranches();
    } catch (e) {
      promptAction.showToast({ message: this.errText(e as Object) });
    } finally {
      this.busy = false;
    }
  }

  async loadOverview(fresh: boolean): Promise<void> {
    if (!this.client || this.overviewLoading) {
      return;
    }
    const forRepo: string = this.repo;
    this.overviewLoading = true;
    this.overviewError = '';
    try {
      const v: GitOverviewView = parseGitOverview(await this.client.gitOverview(this.workspaceId, forRepo, fresh));
      if (forRepo === this.repo) {
        this.overview = v;
      }
    } catch (e) {
      if (forRepo === this.repo) {
        this.overviewError = this.errText(e as Object);
      }
    } finally {
      if (forRepo === this.repo) {
        this.overviewLoading = false;
      }
    }
  }


  private ghErrorText(code: string): string {
    if (code === 'not-github') {
      return T('the_remote_isn_t_github_so_stars_and');
    }
    if (code === 'unreadable') {
      return T('github_data_unavailable_for_now');
    }
    return code;
  }

  private weeklyMax(): number {
    let m: number = 1;
    if (this.overview !== null) {
      for (const w of this.overview.weekly) {
        m = Math.max(m, w);
      }
    }
    return m;
  }

  private weeklyKeyed(): string[] {
    const out: string[] = [];
    if (this.overview !== null) {
      for (let i = 0; i < this.overview.weekly.length; i++) {
        out.push(`${i}:${this.overview.weekly[i]}`);
      }
    }
    return out;
  }

  @Builder
  statCell(label: string, value: string) {
    Column() {
      Text(value)
        .fontSize(FontSize.TITLE)
        .fontWeight(FontWeight.Medium)
        .fontColor($r('app.color.text_primary'))
      Text(label)
        .fontSize(FontSize.CAPTION)
        .fontColor($r('app.color.text_tertiary'))
    }
    .width('33%')
    .alignItems(HorizontalAlign.Start)
    .padding({ top: Space.S, bottom: Space.S })
  }

  @Builder
  overviewTab() {
    Scroll() {
      Column() {
        if (this.overviewLoading && this.overview === null) {
          LoadingProgress().width(28).height(28).color($r('app.color.text_tertiary')).margin({ top: 48 })
        }
        if (this.overviewError) {
          Text(this.overviewError)
            .fontSize(FontSize.COMPACT)
            .fontColor($r('app.color.danger'))
            .width('100%')
        }
        if (this.overview !== null) {
          if (this.overview.remote) {
            Text(this.overview.remote)
              .fontSize(FontSize.SECTION)
              .fontFamily(MONO_FONT)
              .fontColor($r('app.color.text_secondary'))
              .copyOption(CopyOptions.LocalDevice)
              .width('100%')
          }
          if (this.overview.githubRepo && !this.overview.githubError) {
            Text(TF('github_fork_watchers', this.overview.githubRepo, this.overview.stars, this.overview.forks, this.overview.watchers))
              .fontSize(FontSize.SECTION)
              .fontColor($r('app.color.text_primary'))
              .width('100%')
              .margin({ top: Space.XS })
          } else if (this.overview.githubError) {
            Text(this.ghErrorText(this.overview.githubError))
              .fontSize(FontSize.CAPTION)
              .fontColor($r('app.color.text_tertiary'))
              .width('100%')
              .margin({ top: Space.XS })
          }
          Flex({ wrap: FlexWrap.Wrap }) {
            this.statCell(T('commit'), String(this.overview.commits))
            this.statCell(T('contributors'), String(this.overview.contributors))
            this.statCell(T('tags'), String(this.overview.tags))
            this.statCell(T('files_2'), String(this.overview.files))
            this.statCell(T('lines'), String(this.overview.lines))
            this.statCell(T('last_30_days'), `+${this.overview.additions30d} / -${this.overview.deletions30d}`)
          }
          .width('100%')
          .margin({ top: Space.M })
          if (this.overview.firstCommit || this.overview.lastCommit) {
            Text(TF('first_commit_last_commit', this.overview.firstCommit.substring(0, 10), this.overview.lastCommit.substring(0, 10)))
              .fontSize(FontSize.CAPTION)
              .fontColor($r('app.color.text_tertiary'))
              .width('100%')
          }
          if (this.overview.weekly.length > 0) {
            Text(T('commits_in_the_last_12_weeks'))
              .fontSize(FontSize.SECTION)
              .fontWeight(FontWeight.Medium)
              .fontColor($r('app.color.text_primary'))
              .width('100%')
              .margin({ top: Space.M })
            Row() {
              ForEach(this.weeklyKeyed(), (k: string) => {
                Column() {
                  Column()
                    .width('70%')
                    .height(Math.max(2, Math.round(56 * Number(k.split(':')[1]) / this.weeklyMax())))
                    .backgroundColor($r('app.color.accent'))
                    .borderRadius(2)
                }
                .layoutWeight(1)
                .height(60)
                .justifyContent(FlexAlign.End)
              }, (k: string) => k)
            }
            .width('100%')
            .margin({ top: Space.XS })
          }
          if (this.overview.languages.length > 0) {
            Text(T('language'))
              .fontSize(FontSize.SECTION)
              .fontWeight(FontWeight.Medium)
              .fontColor($r('app.color.text_primary'))
              .width('100%')
              .margin({ top: Space.M })
            ForEach(this.overview.languages, (l: OverviewLang) => {
              Row() {
                Text(l.name)
                  .fontSize(FontSize.SECTION)
                  .fontColor($r('app.color.text_primary'))
                  .width(96)
                  .maxLines(1)
                  .textOverflow({ overflow: TextOverflow.Ellipsis })
                Progress({ value: Math.round(l.share * 100), total: 100, type: ProgressType.Linear })
                  .layoutWeight(1)
                  .color($r('app.color.accent'))
                Text(`${Math.round(l.share * 1000) / 10}%`)
                  .fontSize(FontSize.CAPTION)
                  .fontColor($r('app.color.text_tertiary'))
                  .width(52)
                  .textAlign(TextAlign.End)
              }
              .width('100%')
              .margin({ top: Space.XS })
            }, (l: OverviewLang) => l.name)
          }
          if (this.overview.truncated) {
            Text(T('too_many_files_in_the_repo_stats'))
              .fontSize(FontSize.CAPTION)
              .fontColor($r('app.color.text_tertiary'))
              .width('100%')
              .margin({ top: Space.S })
          }
          Text(this.overviewLoading ? T('refreshing_2') : T('recount'))
            .fontSize(FontSize.COMPACT)
            .fontColor($r('app.color.accent'))
            .padding({ top: Space.M })
            .onClick(() => {
              void this.loadOverview(true);
            })
        }
      }
      .width('100%')
      .padding({ left: Space.PAGE, right: Space.PAGE, bottom: Space.XXL })
    }
    .layoutWeight(1)
    .align(Alignment.Top)
  }

  @Builder
  tabButton(label: string, index: number) {
    Text(label)
      .fontSize(FontSize.COMPACT)
      .fontColor(this.tab === index ? $r('app.color.text_on_accent') : $r('app.color.text_primary'))
      .backgroundColor(this.tab === index ? $r('app.color.accent') : $r('app.color.field'))
      .borderRadius(Radius.CHIP)
      .padding({ left: Space.M, right: Space.M, top: 6, bottom: 6 })
      .margin({ right: Space.S })
      .onClick(() => {
        void this.switchTab(index);
      })
  }

  @Builder
  smallChip(label: string, danger: boolean, action: () => void) {
    Text(label)
      .fontSize(FontSize.SECTION)
      .fontColor(danger ? $r('app.color.danger') : $r('app.color.accent'))
      .padding({ left: Space.S, right: Space.S, top: 4, bottom: 4 })
      .backgroundColor($r('app.color.field'))
      .borderRadius(Radius.CHIP)
      .margin({ left: Space.XS })
      .opacity(this.busy ? 0.4 : 1)
      .onClick(() => {
        if (!this.busy) {
          action();
        }
      })
  }

  @Builder
  fileRow(f: GitFileChange, actionLabel: string, unstage: boolean, commit: string) {
    Row() {
      Text(statusLabel(f.status))
        .fontSize(FontSize.MICRO)
        .fontColor($r('app.color.text_secondary'))
        .backgroundColor($r('app.color.field'))
        .borderRadius(Radius.BADGE)
        .width(22)
        .textAlign(TextAlign.Center)
        .padding({ top: 2, bottom: 2 })
      Column() {
        Text(f.path)
          .fontSize(FontSize.COMPACT)
          .fontFamily(MONO_FONT)
          .fontColor($r('app.color.text_primary'))
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
        if (f.additions > 0 || f.deletions > 0) {
          Text(`+${f.additions} −${f.deletions}`)
            .fontSize(FontSize.CAPTION)
            .fontColor($r('app.color.text_tertiary'))
        }
      }
      .layoutWeight(1)
      .alignItems(HorizontalAlign.Start)
      .margin({ left: Space.S })
      if (actionLabel) {
        this.smallChip(actionLabel, false, () => {
          void this.stage([f.path], unstage);
        })
      }
    }
    .width('100%')
    .height(Size.ROW_STD)
    .padding({ left: Space.PAGE, right: Space.PAGE })
    .onClick(() => {
      void this.openDiff(f, commit);
    })
  }

  @Builder
  groupHeader(label: string, count: number, actionLabel: string, unstage: boolean) {
    Row() {
      Text(`${label}（${count}）`)
        .fontSize(FontSize.SECTION)
        .fontColor($r('app.color.text_tertiary'))
        .layoutWeight(1)
      if (actionLabel && count > 0) {
        this.smallChip(actionLabel, false, () => {
          void this.stage([], unstage);
        })
      }
    }
    .width('100%')
    .padding({ left: Space.PAGE, right: Space.PAGE, top: Space.M, bottom: Space.XS })
  }

  @Builder
  changesTab() {
    Column() {
      Scroll() {
        Column() {
          if (this.conflicted.length > 0) {
            this.groupHeader(T('conflicts_resolve_on_the_computer'), this.conflicted.length, '', false)
            ForEach(this.conflicted, (f: GitFileChange) => {
              this.fileRow(f, '', false, '')
            }, (f: GitFileChange) => 'c:' + f.path)
          }
          this.groupHeader(T('staged'), this.staged.length, T('cancel_all'), true)
          ForEach(this.staged, (f: GitFileChange) => {
            this.fileRow(f, T('unstage'), true, '')
          }, (f: GitFileChange) => 's:' + f.path)
          this.groupHeader(T('unstaged'), this.unstaged.length + this.untracked.length, T('stage_all'), false)
          ForEach(this.unstaged, (f: GitFileChange) => {
            this.fileRow(f, T('stage'), false, '')
          }, (f: GitFileChange) => 'u:' + f.path)
          ForEach(this.untracked, (f: GitFileChange) => {
            this.fileRow(f, T('stage'), false, '')
          }, (f: GitFileChange) => 'n:' + f.path)
          if (this.staged.length + this.unstaged.length + this.untracked.length + this.conflicted.length === 0 &&
            !this.loading) {
            Text(T('working_tree_clean_no_uncommitted'))
              .fontSize(FontSize.ROW)
              .fontColor($r('app.color.text_secondary'))
              .margin({ top: 32 })
          }
        }
        .width('100%')
      }
      .layoutWeight(1)
      .align(Alignment.Top)
      .scrollBar(BarState.Off)

      Column() {
        TextArea({ placeholder: T('commit_message_only_staged_files_are'), text: this.commitMsg })
          .height(72)
          .backgroundColor($r('app.color.field'))
          .borderRadius(Radius.CONTROL)
          .onChange((v: string) => {
            this.commitMsg = v;
          })
        Button(this.busy ? T('working') : TF('commit_files', this.staged.length), { type: ButtonType.Normal })
          .width('100%')
          .height(Size.INLINE)
          .fontSize(FontSize.ROW)
          .backgroundColor($r('app.color.accent'))
          .fontColor($r('app.color.text_on_accent'))
          .borderRadius(Radius.CONTROL)
          .margin({ top: Space.S })
          .enabled(!this.busy && this.staged.length > 0 && this.commitMsg.trim().length > 0)
          .onClick(() => {
            void this.commit();
          })
      }
      .width('100%')
      .padding({ left: Space.PAGE, right: Space.PAGE, top: Space.S, bottom: Space.M })
    }
    .layoutWeight(1)
    .width('100%')
  }

  @Builder
  branchesTab() {
    Column() {
      Row() {
        TextInput({ placeholder: T('new_branch_name'), text: this.newBranch })
          .layoutWeight(1)
          .height(Size.INLINE)
          .backgroundColor($r('app.color.field'))
          .borderRadius(Radius.CONTROL)
          .onChange((v: string) => {
            this.newBranch = v;
          })
        Text(T('create_and_switch'))
          .fontSize(FontSize.COMPACT)
          .fontColor($r('app.color.accent'))
          .padding(Space.S)
          .onClick(() => {
            void this.checkout(this.newBranch, true);
          })
      }
      .width('100%')
      .padding({ left: Space.PAGE, right: Space.PAGE, bottom: Space.S })
      List() {
        ForEach(this.branches, (b: GitBranch) => {
          ListItem() {
            Row() {
              Column() {
                Text(`${b.current ? '● ' : ''}${b.name}`)
                  .fontSize(FontSize.ROW)
                  .fontFamily(MONO_FONT)
                  .fontColor(b.current ? $r('app.color.accent') : $r('app.color.text_primary'))
                  .maxLines(1)
                  .textOverflow({ overflow: TextOverflow.Ellipsis })
                Text(`${b.remote ? T('remote_read_only') : (b.upstream ? T('tracking') + b.upstream : T('no_upstream'))}` +
                  `${typeof b.ahead === 'number' && b.ahead > 0 ? ' · ↑' + b.ahead : ''}` +
                  `${typeof b.behind === 'number' && b.behind > 0 ? ' · ↓' + b.behind : ''}` +
                  `${b.lastCommitTime ? ' · ' + shortTime(b.lastCommitTime) : ''}`)
                  .fontSize(FontSize.CAPTION)
                  .fontColor($r('app.color.text_tertiary'))
              }
              .layoutWeight(1)
              .alignItems(HorizontalAlign.Start)
              if (!b.remote && !b.current) {
                this.smallChip(T('switch'), false, () => {
                  void this.checkout(b.name, false);
                })
              }
            }
            .width('100%')
            .height(Size.ROW_DOUBLE)
            .padding({ left: Space.PAGE, right: Space.PAGE })
          }
        }, (b: GitBranch) => `${b.remote ? 'r' : 'l'}:${b.name}:${b.current}`)
      }
      .layoutWeight(1)
      .width('100%')
      .divider({ strokeWidth: 0.5, color: $r('app.color.divider'), startMargin: Space.PAGE, endMargin: Space.PAGE })
    }
    .layoutWeight(1)
    .width('100%')
  }

  @Builder
  historyTab() {
    List() {
      ForEach(this.commits, (c: GitCommit) => {
        ListItem() {
          Column() {
            Text(c.subject)
              .fontSize(FontSize.ROW)
              .fontColor($r('app.color.text_primary'))
              .maxLines(2)
              .textOverflow({ overflow: TextOverflow.Ellipsis })
            Text(`${c.shortHash} · ${c.author} · ${shortTime(c.time)}` +
              `${c.filesChanged !== undefined ? ' · ' + c.filesChanged + T('files') : ''}`)
              .fontSize(FontSize.CAPTION)
              .fontColor($r('app.color.text_tertiary'))
              .margin({ top: 2 })
          }
          .width('100%')
          .alignItems(HorizontalAlign.Start)
          .padding({ left: Space.PAGE, right: Space.PAGE, top: Space.S, bottom: Space.S })
          .onClick(() => {
            void this.openCommit(c);
          })
        }
      }, (c: GitCommit) => c.hash)
      if (this.logMore) {
        ListItem() {
          Text(T('load_more'))
            .fontSize(FontSize.COMPACT)
            .fontColor($r('app.color.accent'))
            .width('100%')
            .textAlign(TextAlign.Center)
            .padding(Space.M)
            .onClick(() => {
              void this.loadLog(false);
            })
        }
      }
    }
    .layoutWeight(1)
    .width('100%')
    .divider({ strokeWidth: 0.5, color: $r('app.color.divider'), startMargin: Space.PAGE, endMargin: Space.PAGE })
  }

  @Builder
  diffPanel() {
    Scroll() {
      Column() {
        if (this.diffLoading) {
          LoadingProgress().width(28).height(28).color($r('app.color.text_tertiary')).margin({ top: 48 })
        }
        if (this.diffNote) {
          Text(this.diffNote)
            .fontSize(FontSize.COMPACT)
            .fontColor($r('app.color.text_secondary'))
            .width('100%')
            .padding(Space.PAGE)
        }
        if (this.diffUnified) {
          DiffView({ path: this.diffTitle, unified: this.diffUnified })
            .margin({ left: Space.S, right: Space.S })
        }
      }
      .width('100%')
    }
    .layoutWeight(1)
    .align(Alignment.Top)
  }

  @Builder
  commitPanel() {
    Column() {
      Column() {
        Text(this.detail.message ? this.detail.message : this.detail.subject)
          .fontSize(FontSize.ROW)
          .fontColor($r('app.color.text_primary'))
          .width('100%')
        Text(`${this.detail.shortHash} · ${this.detail.author} · ${shortTime(this.detail.time)}` +
          `${this.detail.additions !== undefined ? ' · +' + this.detail.additions + ' −' + this.detail.deletions : ''}`)
          .fontSize(FontSize.CAPTION)
          .fontColor($r('app.color.text_tertiary'))
          .width('100%')
          .margin({ top: Space.XS })
      }
      .padding({ left: Space.PAGE, right: Space.PAGE, bottom: Space.S })
      List() {
        ForEach(this.detailFiles, (f: GitFileChange) => {
          ListItem() {
            this.fileRow(f, '', false, this.detail.hash)
          }
        }, (f: GitFileChange) => f.path)
      }
      .layoutWeight(1)
      .width('100%')
    }
    .layoutWeight(1)
    .width('100%')
  }

  build() {
    Column() {
      Row() {
        Text('‹')
          .fontSize(28)
          .fontColor($r('app.color.text_primary'))
          .width(Size.ICON_HIT)
          .height(Size.ICON_HIT)
          .textAlign(TextAlign.Center)
          .onClick(() => {
            if (this.view === VIEW_DIFF && this.detail.hash && this.tab === TAB_HISTORY) {
              this.view = VIEW_COMMIT;
            } else if (this.view !== VIEW_MAIN) {
              this.view = VIEW_MAIN;
            } else {
              router.back();
            }
          })
        Column() {
          Text(this.view === VIEW_DIFF ? this.diffTitle : (this.view === VIEW_COMMIT ? T('commit_details') : this.title))
            .fontSize(FontSize.TITLE)
            .fontWeight(FontWeight.Medium)
            .fontColor($r('app.color.text_primary'))
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
          if (this.view === VIEW_MAIN) {
            Text(this.detached ? T('detached_head') : `⎇ ${this.branch}${this.upstream ? ' → ' + this.upstream : ''}` +
              `${this.ahead > 0 ? ' ↑' + this.ahead : ''}${this.behind > 0 ? ' ↓' + this.behind : ''}`)
              .fontSize(FontSize.CAPTION)
              .fontColor($r('app.color.text_tertiary'))
              .maxLines(1)
          }
        }
        .layoutWeight(1)
        .alignItems(HorizontalAlign.Start)
        if (this.view === VIEW_MAIN) {
          Text(T('push'))
            .fontSize(FontSize.COMPACT)
            .fontColor(this.upstream && !this.detached ? $r('app.color.accent') : $r('app.color.text_tertiary'))
            .padding(Space.S)
            .onClick(() => {
              void this.push();
            })
          Text(T('refresh'))
            .fontSize(FontSize.COMPACT)
            .fontColor($r('app.color.accent'))
            .padding(Space.S)
            .onClick(() => {
              void this.refresh();
            })
        }
      }
      .width('100%')
      .height(Size.HEADER)
      .padding({ left: Space.XS, right: Space.S })

      if (this.view === VIEW_DIFF) {
        this.diffPanel()
      } else if (this.view === VIEW_COMMIT) {
        this.commitPanel()
      } else {
        if (this.repos.length > 1) {
          Scroll() {
            Row() {
              ForEach(this.repos, (r: GitRepoRef) => {
                Text(r.relative ? r.relative : (r.name ? r.name : r.root))
                  .fontSize(FontSize.SECTION)
                  .fontColor((this.repo === '' && r.main === true) || this.repo === r.root ?
                    $r('app.color.accent') : $r('app.color.text_secondary'))
                  .padding({ left: Space.S, right: Space.S, top: 4, bottom: 4 })
                  .backgroundColor($r('app.color.field'))
                  .borderRadius(Radius.CHIP)
                  .margin({ right: Space.S })
                  .onClick(() => {
                    const next: string = r.main === true ? '' : r.root;
                    if (next === this.repo) {
                      return;
                    }
                    this.repo = next;
                    this.commits = [];
                    this.branches = [];
                    this.overview = null;
                    this.overviewError = '';
                    this.overviewLoading = false;
                    void this.refresh();
                  })
              }, (r: GitRepoRef) => r.root)
            }
          }
          .scrollable(ScrollDirection.Horizontal)
          .scrollBar(BarState.Off)
          .width('100%')
          .padding({ left: Space.PAGE, right: Space.PAGE, bottom: Space.S })
        }
        Row() {
          this.tabButton(T('changes'), TAB_CHANGES)
          this.tabButton(T('branches'), TAB_BRANCHES)
          this.tabButton(T('history'), TAB_HISTORY)
          this.tabButton(T('overview'), TAB_OVERVIEW)
        }
        .width('100%')
        .padding({ left: Space.PAGE, right: Space.PAGE, bottom: Space.S })
        if (this.errorText) {
          Text(this.errorText)
            .fontSize(FontSize.COMPACT)
            .fontColor($r('app.color.danger'))
            .width('100%')
            .padding({ left: Space.PAGE, right: Space.PAGE, bottom: Space.S })
        }
        if (this.loading && this.staged.length + this.unstaged.length + this.untracked.length === 0 &&
          this.tab === TAB_CHANGES) {
          LoadingProgress().width(28).height(28).color($r('app.color.text_tertiary')).margin({ top: 48 })
        } else if (this.tab === TAB_CHANGES) {
          this.changesTab()
        } else if (this.tab === TAB_BRANCHES) {
          this.branchesTab()
        } else if (this.tab === TAB_OVERVIEW) {
          this.overviewTab()
        } else {
          this.historyTab()
        }
      }
    }
    .width('100%')
    .height('100%')
    .linearGradient({
      direction: GradientDirection.Bottom,
      colors: [[$r('app.color.bg'), 0.0], [$r('app.color.bg_end'), 1.0]]
    })
  }
}
