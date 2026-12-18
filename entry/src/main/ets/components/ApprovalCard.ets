/**
 * 审批卡（approval/requested）：工具越权执行前问「允许一次 / 拒绝」。
 * 宿主只认两种结论（approvals.js ANSWER_OUTCOMES）：allowed-once、rejected（可带理由）。
 * 危险命令（factHighlight）用警示色；命令原文可展开查看。
 */
import { ApprovalRequest } from '../common/Models';
import { FontSize, MONO_FONT, Radius, Size, Space } from '../common/Design';
import { T, TF } from '../common/I18n';

@Component
export struct ApprovalCard {
  @Prop request: ApprovalRequest = { sessionId: '', rpcId: '', approvalId: '' };
  @Prop busy: boolean = false;
  @Prop errorText: string = '';
  @State rejecting: boolean = false;
  @State reason: string = '';
  onDecide: (outcome: string, reason: string) => void = (outcome: string, reason: string) => {
  };

  private title(): string {
    if (this.request.reason) {
      return this.request.reason;
    }
    return TF('tool_requests_elevated_execution', this.request.toolName ? this.request.toolName : T('unknown'));
  }

  build() {
    Column() {
      Row() {
        Text(T('needs_your_approval'))
          .fontSize(FontSize.SECTION)
          .fontWeight(FontWeight.Medium)
          .fontColor($r('app.color.warning'))
          .layoutWeight(1)
        if (this.request.toolName) {
          Text(this.request.toolName)
            .fontSize(FontSize.CAPTION)
            .fontFamily(MONO_FONT)
            .fontColor($r('app.color.text_secondary'))
        }
      }
      .width('100%')

      Text(this.title())
        .fontSize(FontSize.ROW)
        .fontColor($r('app.color.text_primary'))
        .margin({ top: Space.XS })
        .width('100%')

      if (this.request.fact) {
        Text(this.request.fact)
          .fontSize(FontSize.COMPACT)
          .fontColor(this.request.factHighlight ? $r('app.color.danger') : $r('app.color.text_secondary'))
          .fontWeight(this.request.factHighlight ? FontWeight.Medium : FontWeight.Normal)
          .margin({ top: Space.XS })
          .width('100%')
      }
      if (this.request.command) {
        Text(this.request.command)
          .fontSize(FontSize.SECTION)
          .fontFamily(MONO_FONT)
          .fontColor($r('app.color.text_primary'))
          .maxLines(6)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
          .copyOption(CopyOptions.LocalDevice)
          .width('100%')
          .padding(Space.S)
          .backgroundColor($r('app.color.code_bg'))
          .borderRadius(Radius.COMPACT)
          .margin({ top: Space.S })
      }
      if (this.rejecting) {
        TextInput({ placeholder: T('reason_for_rejecting_optional'), text: this.reason })
          .height(Size.INLINE)
          .fontSize(FontSize.ROW)
          .backgroundColor($r('app.color.field'))
          .borderRadius(Radius.CONTROL)
          .margin({ top: Space.S })
          .onChange((v: string) => {
            this.reason = v;
          })
      }
      if (this.errorText) {
        Text(this.errorText)
          .fontSize(FontSize.SECTION)
          .fontColor($r('app.color.danger'))
          .margin({ top: Space.S })
          .width('100%')
      }
      Row() {
        Button(this.rejecting ? T('confirm_rejection') : T('reject'), { type: ButtonType.Normal })
          .height(Size.INLINE)
          .layoutWeight(1)
          .fontSize(FontSize.ROW)
          .fontColor($r('app.color.danger'))
          .backgroundColor($r('app.color.field'))
          .borderRadius(Radius.CONTROL)
          .enabled(!this.busy)
          .onClick(() => {
            if (!this.rejecting) {
              this.rejecting = true;
              return;
            }
            this.onDecide('rejected', this.reason.trim());
          })
        Button(this.busy ? T('committing') : T('allow_once'), { type: ButtonType.Normal })
          .height(Size.INLINE)
          .layoutWeight(1)
          .fontSize(FontSize.ROW)
          .fontColor($r('app.color.text_on_accent'))
          .backgroundColor($r('app.color.accent'))
          .borderRadius(Radius.CONTROL)
          .margin({ left: Space.S })
          .enabled(!this.busy)
          .onClick(() => {
            this.onDecide('allowed-once', '');
          })
      }
      .width('100%')
      .margin({ top: Space.M })
    }
    .width('100%')
    .padding(Space.M)
    .backgroundColor($r('app.color.surface_raised'))
    .border({ width: 1, color: $r('app.color.warning'), radius: Radius.GROUP })
  }
}
