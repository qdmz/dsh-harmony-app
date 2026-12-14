/**
 * 桌面卡片的提供方：卡片被添加时读 App 最近一次写入的会话摘要立即显示；
 * 之后由 App 在刷新会话列表时主动推送（CardData.pushCards）。卡片不自己联网。
 */
import FormExtensionAbility from '@ohos.app.form.FormExtensionAbility';
import formBindingData from '@ohos.app.form.formBindingData';
import formInfo from '@ohos.app.form.formInfo';
import formProvider from '@ohos.app.form.formProvider';
import Want from '@ohos.app.ability.Want';
import { addFormId, bindingOf, CardSnapshot, emptySnapshot, loadSnapshot, removeFormId } from '../common/CardData';

export default class EntryFormAbility extends FormExtensionAbility {
  onAddForm(want: Want): formBindingData.FormBindingData {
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
