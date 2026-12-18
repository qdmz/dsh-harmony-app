/**
 * 桌面卡片的提供方：卡片被添加时读 App 最近一次写入的会话摘要立即显示；
 * 之后由 App 在刷新会话列表时主动推送（CardData.pushCards）。卡片不自己联网。
 */
import FormExtensionAbility from '@ohos.app.form.FormExtensionAbility';
import formBindingData from '@ohos.app.form.formBindingData';
import formInfo from '@ohos.app.form.formInfo';
import formProvider from '@ohos.app.form.formProvider';
import Want from '@ohos.app.ability.Want';
import { applyLanguage, LANG_SYSTEM } from '../common/I18n';
import { addFormId, bindingOf, CardSnapshot, emptySnapshot, loadSnapshot, removeFormId } from '../common/CardData';

export default class EntryFormAbility extends FormExtensionAbility {
  /** 卡片进程里没有 App 的语言设置：空态文字按系统语言取（有内容时显示 App 推送的摘要）。 */
  private langReady: boolean = false;

  private ensureLang(): void {
    if (!this.langReady) {
      this.langReady = true;
      try {
        applyLanguage(this.context, LANG_SYSTEM);
      } catch (e) {
        // 取不到资源管理器时 T() 原样返回键名，不影响卡片其它内容
      }
    }
  }

  onAddForm(want: Want): formBindingData.FormBindingData {
    this.ensureLang();
    let formId: string = '';
    if (want.parameters !== undefined) {
      const v: Object | undefined = want.parameters[formInfo.FormParam.IDENTITY_KEY];
      formId = typeof v === 'string' ? v as string : '';
    }
    if (formId) {
      void addFormId(this.context, formId);
      // 先回空态，读到缓存摘要后立刻补一次
      void loadSnapshot(this.context).then((snap: CardSnapshot) => {
        void formProvider.updateForm(formId, bindingOf(snap)).catch(() => {
        });
      });
    }
    return bindingOf(emptySnapshot());
  }

  onCastToNormalForm(formId: string): void {
  }

  onUpdateForm(formId: string): void {
    void loadSnapshot(this.context).then((snap: CardSnapshot) => {
      void formProvider.updateForm(formId, bindingOf(snap)).catch(() => {
      });
    });
  }

  onFormEvent(formId: string, message: string): void {
  }

  onRemoveForm(formId: string): void {
    void removeFormId(this.context, formId);
  }

  onAcquireFormState(want: Want): formInfo.FormState {
    return formInfo.FormState.READY;
  }
}
