import type { EditorState, Plugin, Transaction } from "@tiptap/pm/state";

/**
 * Stands in for ProseMirror's view, which needs a DOM: it applies transactions and runs the views of the sync and undo
 * plugins, which is all the binding asks of a view.
 */
export class Headless {
  state: EditorState;
  private readonly views: { update?: (view: never, previous: EditorState) => void }[] = [];

  constructor(state: EditorState) {
    this.state = state;
    for (const plugin of state.plugins as Plugin[]) {
      const key = (plugin as unknown as { key: string }).key;
      if (plugin.spec.view && /^y-(sync|undo)\$/.test(key)) this.views.push(plugin.spec.view(this as never));
    }
  }

  dispatch(tr: Transaction) {
    const previous = this.state;
    this.state = this.state.apply(tr);
    for (const view of this.views) view.update?.(this as never, previous);
  }

  hasFocus() {
    return false;
  }
}
