// Headless Docmost editor behind the native app: holds the Yjs document, syncs via Hocuspocus and runs the block
// operations the app calls on `window.DocmostEngine`. Events go to `webkit.messageHandlers.engine` as JSON strings.
import { Editor, getSchema, type JSONContent } from "@tiptap/core";
import Collaboration from "@tiptap/extension-collaboration";
import { type HocuspocusProvider, type HocuspocusProviderWebsocket, WebSocketStatus } from "@hocuspocus/provider";
import { Node as PMNode } from "@tiptap/pm/model";
import { Selection, type Transaction } from "@tiptap/pm/state";
import { ySyncPluginKey } from "@tiptap/y-tiptap";
import * as Y from "yjs";
import { ChangeHold, connection } from "./connection";
import { fits, type Place } from "./fits";
import { bindingChanges } from "./guards";
import { columnCountEdit, conversions, convertEdit, referenceEdit, toggleDetailsEdit, unsyncEdit, type Kind } from "./conversions";
import { backspaceEdit, backspacePlan, enterEdit, enterLinesEdit, type BackspacePlan, type Cursor, type KeyEdit } from "./keys";
import { ListJoiner } from "./extensions";
import { holdsChildOrder, installChildOrder } from "./order";
import { editRange, rangeState, selectionEnds, type RangeEdit, type RangeEnd, type RangeState } from "./ranges";
import { DocumentSchedule, documentDelay } from "./schedule";
import { editorOptions, pageExtensions, schemaExtensions } from "./schema";
import { applyPlacement, applySteps, itemLevelSteps, locate, pathOf, setCommentResolved, unsetComment, type Placement, type Step, type Target } from "./steps";
import { runTableCommand, tableAround, type TableCommand } from "./tables";

declare global {
  interface Window {
    DocmostEngine: DocmostEngine;
    webkit?: {
      messageHandlers?: {
        engine?: { postMessage(message: string): void };
        collabToken?: { postMessage(message: string): Promise<string | undefined> };
      };
    };
  }
}

type OpenOptions = {
  wsUrl: string;
  pageId: string;
  token: string;
  user?: { id: string; name: string; avatarUrl?: string | null; color?: string };
  /** Changes the server hadn't confirmed when the page last closed (see `unsentChanges`). */
  unsent?: string;
  /**
   * The page's own changes wait from each connect until `release` names it (`ChangeHold`): on a server whose edits take
   * a page's verification back, the app asks for the page's status first.
   */
  holds?: boolean;
  /**
   * The server runs Docmost 0.98.1 or newer: the engine makes that version's automatic changes (`pageExtensions`), no
   * empty paragraph after the last block and ids for diagrams too. Default false, 0.98.0's.
   */
  docmost0981?: boolean;
  /**
   * It runs 0.99 or newer (`docmost0981` is set then too): cells wider than their table are cut back, and spans and
   * orders of columns that make no sense are read as that version reads them (`installChildOrder`). Default false.
   */
  docmost099?: boolean;
};

function emit(type: string, payload: Record<string, unknown> = {}) {
  const message = JSON.stringify({ type, ...payload });
  window.webkit?.messageHandlers?.engine?.postMessage(message);
}

/**
 * The bytes as base64, turned into text a slice at a time: a call and a string per byte took about eight times as long,
 * on the engine's only thread. `apply` takes the slice as it is; spread into the call, it was hardly faster in
 * JavaScriptCore. A slice stays well below the most arguments a call takes.
 */
function base64(bytes: Uint8Array): string {
  let text = "";
  for (let start = 0; start < bytes.length; start += 0x8000) text += Reflect.apply(String.fromCharCode, null, bytes.subarray(start, start + 0x8000));
  return btoa(text);
}

class DocmostEngine {
  private socket?: HocuspocusProviderWebsocket;
  private provider?: HocuspocusProvider;
  private editor?: Editor;
  private readonly documents = new DocumentSchedule(
    { now: () => Date.now(), setTimeout: (run, ms) => window.setTimeout(run, ms), clearTimeout: (id) => window.clearTimeout(id) },
    () => {
      const document = this.pageAsShown();
      if (document) emit("document", { document });
    },
  );
  private host?: HTMLElement;
  /** Set by `fail`: edits are refused from then on. */
  private failed = false;
  /** With `OpenOptions.holds`: what of the page's changes may go out. */
  private hold?: ChangeHold;
  /** `OpenOptions.docmost0981`. */
  private docmost0981 = false;
  /** `OpenOptions.docmost099`. */
  private docmost099 = false;

  open(options: OpenOptions) {
    this.close();
    this.host = document.createElement("div");
    this.host.style.display = "none";
    document.body.appendChild(this.host);

    // The provider resends the token on every reconnect and collab tokens expire after 24 h, so from the second
    // connect on the app fetches a fresh one (keeping the last if it can't, e.g. offline).
    let token = options.token;
    let connects = 0;
    this.hold = options.holds ? new ChangeHold(() => this.emitUnconfirmed()) : undefined;
    this.docmost0981 = options.docmost0981 ?? false;
    this.docmost099 = options.docmost099 ?? false;
    const { socket, provider } = connection(options.wsUrl, {
      name: `page.${options.pageId}`,
      token: async () => {
        if (connects++ > 0) token = (await window.webkit?.messageHandlers?.collabToken?.postMessage("")) || token;
        return token;
      },
      onStatus: ({ status }) => emit("status", { status }),
      // The app asks for the page's verification and then releases this connect (`release`).
      onOpen: () => {
        if (this.hold) emit("held", { connect: this.hold.connects });
      },
      onSynced: ({ state }) => {
        if (state && !this.editor && !this.attachEditor()) return;
        emit("synced", { synced: state });
        if (state) this.documents.change(0);
      },
      onAuthenticationFailed: ({ reason }) => emit("authenticationFailed", { error: reason }),
      // "readonly" when the server lets the connection only read (a reader, a page in the trash).
      onAuthenticated: ({ scope }) => emit("authenticated", { scope }),
      // Docmost 0.97 tells a connection that lost write access, then ignores its updates.
      onStateless: ({ payload }) => {
        try {
          const message = JSON.parse(payload);
          if (message?.type === "page.permissions") emit("permissions", { access: message.access });
        } catch {}
      },
      onClose: ({ event }) => emit("closed", { code: event?.code, reason: event?.reason }),
      // Each change counts until the server confirms it, and so does the sync after each connect. "synced" comes once
      // per connect: on a connection that died without notice it stays until the provider notices, after 30 s.
      onUnsyncedChanges: ({ number }) => this.emitUnconfirmed(number),
    }, {}, this.hold);
    this.socket = socket;
    this.provider = provider;
    // With the provider listening, so it counts them as unsent until the server confirms them; the sync sends them.
    if (options.unsent) Y.applyUpdate(this.provider.document, Uint8Array.from(atob(options.unsent), (char) => char.charCodeAt(0)));
    if (options.user) {
      this.provider.setAwarenessField("user", options.user);
    }
    this.provider.awareness?.on("change", () => this.emitAwareness());

    // With an explicit `websocketProvider` the provider doesn't attach itself (the web client's React component does).
    this.provider.attach();
    this.socket.connect();
    emit("opened");
  }

  close() {
    this.documents.cancel();
    this.editor?.destroy();
    this.provider?.destroy();
    this.socket?.destroy();
    this.host?.remove();
    this.editor = undefined;
    this.provider = undefined;
    this.socket = undefined;
    this.host = undefined;
    this.failed = false;
    this.hold = undefined;
  }

  /**
   * The page's changes may go out on connect `connect` (`held` named it): the app found the page editable after it. A
   * later connect holds again; an earlier one's release changes nothing.
   */
  release(connect: number) {
    if (this.hold && this.provider) this.hold.release(connect, this.provider);
  }

  /** Changes held back (`ChangeHold.withheld`) count as one more the server hasn't confirmed: none of them has it. */
  private emitUnconfirmed(count = this.provider?.unsyncedChanges ?? 0) {
    emit("unconfirmed", { count: count + (this.hold?.withheld ? 1 : 0) });
  }

  /**
   * An error once the editor is bound may leave it out of step with the shared document (the binding threw halfway), and
   * the next edit would write the editor's state over what others wrote. So does a change from elsewhere that the schema
   * can't hold (a block of a newer Docmost, a merge that doesn't fit). Refuses edits from then on; the app closes the
   * engine, keeping what the server hasn't confirmed, and opens it again: read-only if the page still doesn't fit.
   */
  fail(reason: string, misfit = false) {
    if (!this.editor || this.failed) return;
    this.failed = true;
    emit("failed", { error: reason, misfit });
  }

  /**
   * After up to 2 s for the server to confirm changes on their way: `changes` "" if it has them all, else the whole
   * document as a base64 Yjs update for the next `open` (a full state, which merges idempotently), with `document`, the
   * page they make as JSON for the app to keep as it is (null before the first sync and once the engine failed);
   * undefined once the page is closed.
   */
  async unsentChanges(): Promise<{ changes: string; document: string | null } | undefined> {
    // A deadline, not a count of timeouts: timers may run late in a page no view shows, as when the app goes to the
    // background.
    const deadline = Date.now() + 2000;
    // Changes held back aren't on their way.
    while (Date.now() < deadline && this.provider?.hasUnsyncedChanges && !this.hold?.withheld && this.socket?.status === WebSocketStatus.Connected) {
      await new Promise((resolve) => setTimeout(resolve, 100));
    }
    if (!this.provider) return undefined;
    if (!this.provider.hasUnsyncedChanges && !this.hold?.withheld) return { changes: "", document: null };
    const shown = this.pageAsShown();
    // In the same answer, so the app needn't ask for the document and decode it only to store it again; this runs every
    // 2 s while someone types offline.
    return { changes: base64(Y.encodeStateAsUpdate(this.provider.document)), document: shown && JSON.stringify(shown) };
  }

  /**
   * The document now, for the app to read; null before the first sync (the editor is bound then) and once the engine
   * failed. The pending document event still goes out: the app takes the document from events, and reading leaves them as
   * they are.
   */
  currentDocument(): JSONContent | null {
    return this.pageAsShown();
  }

  /**
   * The editor's document, as long as it is the page: null once the engine failed. With content that doesn't fit, it
   * lacks that, already before the binding says so (`onInvalidContent`), and the app took the block being typed in for
   * deleted.
   */
  private pageAsShown(): JSONContent | null {
    if (!this.editor || this.failed || ySyncPluginKey.getState(this.editor.state)?.binding?.invalidContentError) return null;
    return this.editor.getJSON();
  }

  // MARK: Block operations
  //
  // Each returns true when applied, false when refused (the block is gone, the change doesn't fit) and null when the
  // engine takes no edits (not open, or stopped after an error: `fail`); the app keeps input for null and sends it again
  // once the engine is back. The steps behind them are in src/steps.ts.

  /** Applies the steps in one transaction, all or none (src/steps.ts), for the block operations below. The app sends no
   * steps itself: compound edits (Return, Backspace, conversions) build theirs here (src/keys.ts, src/conversions.ts). */
  private batch(steps: Step[]): boolean | null {
    return this.transact((editor) => {
      const tr = editor.state.tr;
      if (!applySteps(tr, steps)) return false;
      this.dispatch(editor, tr);
      return true;
    });
  }

  /**
   * Dispatches `tr` and returns where a position of its document lies afterwards. The editor's plugins change the
   * document once more behind `tr`: lists that come to lie next to each other join (src/extensions.ts), so a path
   * counted in `tr.doc` can be another block's by then, and the cursor went there.
   */
  private dispatch(editor: Editor, tr: Transaction): (pos: number) => number {
    let appended: readonly Transaction[] = [];
    const listen = (event: { transaction: Transaction; appendedTransactions: Transaction[] }) => {
      if (event.transaction === tr) appended = event.appendedTransactions;
    };
    editor.on("transaction", listen);
    try {
      editor.view.dispatch(tr);
    } finally {
      editor.off("transaction", listen);
    }
    return (pos) => appended.reduce((mapped, next) => next.mapping.map(mapped, 1), pos);
  }

  /**
   * The path, in the document now, of the text block that was at `path` in `before`, the document a transaction left:
   * `after` maps its positions (`dispatch`). The path itself where there is no such block.
   */
  private textBlockNow(editor: Editor, before: PMNode, path: number[], after: (pos: number) => number): number[] {
    const found = locate(before, { path });
    if (!found?.node.isTextblock) return path;
    const $inside = editor.state.doc.resolve(after(found.pos + 1));
    return Array.from({ length: $inside.depth }, (_, depth) => $inside.index(depth));
  }

  /**
   * Replaces one block with one or more (e.g. unsyncing a synced block: its content replaces the wrapper). With `base`,
   * the text block the app's edit started from: a collaborator's edit since then stays (`rebase`). With `expected`, the
   * block a structural edit was built from (a list converted, columns changed): refused when the block changed since,
   * so the replacement doesn't overwrite what a collaborator typed meanwhile.
   */
  replaceBlockWith(target: Target, json: JSONContent[], base?: JSONContent | null, expected?: JSONContent | null): boolean | null {
    return this.batch([{ op: "replace", target, json, base, expected }]);
  }

  /** Inserts one or more blocks in one step (e.g. a divider plus a paragraph to keep typing in). */
  insertBlocks(target: Target | null, json: JSONContent[], position: "before" | "after" = "after"): boolean | null {
    return this.batch([{ op: "insert", target, json, position }]);
  }

  /**
   * Inserts blocks before or after a block, or at the end of the page without one (as `insertBlocks`), or puts them in
   * place of one ("replace", with `expected` as in `replaceBlockWith`), and returns the path of the first of them, for
   * the cursor (`applyPlacement`). With `inside`, the path of the text block at that path within the first of them, as
   * it is afterwards: a list put next to one of its kind joins it, and its first line is then a line of that list.
   * False when refused.
   */
  placeBlocks(target: Target | null, json: JSONContent[], position: "before" | "after" | "replace",
    expected?: JSONContent | null, inside?: number[] | null): number[] | false | null {
    if (position === "replace" && !target) return false;
    const step: Placement = position === "replace" ? { op: "replace", target: target!, json, expected } : { op: "insert", target, json, position };
    let path: number[] | undefined;
    const applied = this.transact((editor) => {
      const tr = editor.state.tr;
      path = applyPlacement(tr, step);
      if (!path) return false;
      const first = locate(tr.doc, { path });
      const after = this.dispatch(editor, tr);
      if (inside) path = this.textBlockNow(editor, tr.doc, [...path, ...inside], after);
      else if (first) path = pathOf(editor.state.doc, after(first.pos));
      return true;
    });
    return applied ? path! : applied;
  }

  /** The user's "Delete" on a block: it goes, with the item, list or quote that holds only it; with `around`, the nearest
   * block of that type around it goes instead (`remove` in src/steps.ts). */
  deleteBlock(target: Target, around?: string | null): boolean | null {
    return this.batch([{ op: "remove", target, around }]);
  }

  /** Moves a block before or after another block; a list's item on its own, also into another list or out of lists
   * (`move` in src/steps.ts). */
  moveBlock(target: Target, destination: Target, position: "before" | "after"): boolean | null {
    return this.batch([{ op: "move", target, destination, position }]);
  }

  /** Moves the list item around the block at `target` one level in (`inward`) or out, as Tab and Shift-Tab do on the web
   * (`itemLevelSteps` in src/steps.ts). */
  moveItemLevel(target: Target, inward: boolean): boolean | null {
    return this.batch([{ op: inward ? "indent" : "outdent", target }]);
  }

  /** Whether the list item around the block at `target` can go a level in and out; null when the block is gone. */
  itemLevels(target: Target): { indent: boolean; outdent: boolean } | null {
    if (!this.editor || this.failed) return null;
    const doc = this.editor.state.doc;
    if (!locate(doc, target)) return null;
    return { indent: !!itemLevelSteps(doc, target, true), outdent: !!itemLevelSteps(doc, target, false) };
  }

  setAttributes(target: Target, attrs: Record<string, unknown>): boolean | null {
    return this.batch([{ op: "setAttributes", target, attrs }]);
  }

  /**
   * Runs a table command on a cell, as the web's table menus do (src/tables.ts): `cell` (row, index in the row) of the
   * table at `target`, or the cell of the block at `target` (`tableAround`). Returns the path of the cell for the cursor
   * afterwards, [] when the table is gone; false when the command doesn't apply, null when the engine takes no edits.
   */
  tableCommand(target: Target, cell: [number, number], command: TableCommand): number[] | false | null {
    let focus: number[] = [];
    const applied = this.transact((editor) => {
      const found = tableAround(editor.state.doc, target, cell);
      if (!found) return false;
      const result = runTableCommand(editor.state, found.pos, found.cell, command);
      if (!result) return false;
      const after = result.tr?.docChanged ? this.dispatch(editor, result.tr) : (pos: number) => pos;
      // The table stays where it was; only its content changes.
      focus = result.focus ? [...pathOf(editor.state.doc, after(found.pos)), ...result.focus] : [];
      return true;
    });
    return applied ? focus : applied;
  }

  // MARK: Keys
  //
  // Return and Backspace in a text block (src/keys.ts), decided from the document now and applied in one transaction. They
  // return where the cursor goes, false when refused (the block is gone or another type, or a step doesn't fit) and null
  // when the engine takes no edits.

  /** Return in a text block: it keeps `json`, its text before the cursor (saved on `base`), and `after` continues in a new
   * line (`enterEdit`). */
  enter(target: Target, json: JSONContent, after: JSONContent[], base?: JSONContent | null): Cursor | false | null {
    return this.applyEdit((editor) => enterEdit(editor.schema, editor.state.doc, target, json, after, base));
  }

  /** Return after each of several lines at once, a paste's or dictation's (`enterLinesEdit`); the cursor in the last. */
  enterLines(target: Target, json: JSONContent, lines: JSONContent[][], base?: JSONContent | null): Cursor | false | null {
    return this.applyEdit((editor) => enterLinesEdit(editor.schema, editor.state.doc, target, json, lines, base));
  }

  /**
   * Backspace at the start of a text block that holds `json` by now, made from `base`: joins it with the text block
   * before, removes it, leaves the list, turns from an empty code block into a paragraph or removes the block without
   * content before it, also from an empty line once the app marked that block (`marked`, its path; `backspaceEdit`).
   * Says which, with the cursor (none after a removal); "none" when it does nothing there.
   */
  backspace(target: Target, json: JSONContent, base?: JSONContent | null, marked?: number[] | null): { kind: BackspacePlan["kind"]; cursor: Cursor | null } | false | null {
    let outcome: { kind: BackspacePlan["kind"]; cursor: Cursor | null } | undefined;
    const applied = this.transact((editor) => {
      const found = backspaceEdit(editor.schema, editor.state.doc, target, json, base, marked);
      if (found === null) outcome = { kind: "none", cursor: null };
      if (!found) return false;
      const tr = editor.state.tr;
      if (!applySteps(tr, found.edit.steps)) return false;
      const after = this.dispatch(editor, tr);
      const cursor = found.edit.cursor && { ...found.edit.cursor, path: this.textBlockNow(editor, tr.doc, found.edit.cursor.path, after) };
      outcome = { kind: found.plan.kind, cursor };
      return true;
    });
    return applied === null ? null : outcome ?? false;
  }

  // MARK: Conversions
  //
  // A line turned into another block, a columns block's count and unsyncing (src/conversions.ts), decided from the
  // document now and applied in one transaction; false when refused (the block is gone or another type, or the result
  // doesn't fit there) and null when the engine takes no edits.

  /** Turns the line at `target` into `kind` (`convertEdit`) and returns where the cursor goes, as the keys do. */
  convert(target: Target, kind: Kind): Cursor | false | null {
    return this.applyEdit((editor) => convertEdit(editor.schema, editor.state.doc, target, kind));
  }

  /** ⌘⌥D on the line at `target`: into a new toggle, or out of the one around it (`toggleDetailsEdit`); as `convert`. */
  toggleDetails(target: Target): Cursor | false | null {
    return this.applyEdit((editor) => toggleDetailsEdit(editor.schema, editor.state.doc, target));
  }

  /**
   * Edits the selection from `start` to `end`, over one block or several (`editRange` in src/ranges.ts), in one
   * transaction. Returns the selection afterwards, collapsed where a deletion joined its ends; null for `selection`
   * where no text is left there.
   */
  editRange(start: RangeEnd, end: RangeEnd, edit: RangeEdit): { selection: { from: Cursor; to: Cursor } | null } | false | null {
    let outcome: { selection: { from: Cursor; to: Cursor } | null } | undefined;
    const applied = this.transact((editor) => {
      const tr = editor.state.tr;
      if (!editRange(editor, tr, start, end, edit)) return false;
      const { selection } = tr;
      // The engine keeps no selection of its own (`historyStep`).
      tr.setSelection(Selection.atStart(tr.doc));
      const after = this.dispatch(editor, tr);
      outcome = { selection: selectionEnds(editor.state.doc, selection, after) };
      return true;
    });
    return applied ? outcome! : applied;
  }

  /** Sets the count of the columns block at `target` (`columnCountEdit`). */
  setColumnCount(target: Target, count: number): boolean | null {
    return this.applyBuilt((editor) => columnCountEdit(editor.schema, editor.state.doc, target, count));
  }

  /** Unsyncs the synced block's source at `target`: its content stays as normal blocks (`unsyncEdit`). */
  unsync(target: Target): boolean | null {
    return this.applyBuilt((editor) => unsyncEdit(editor.state.doc, target));
  }

  /** Replaces an embedded synced block with its content as the server returned it, where it is now (`referenceEdit`). */
  replaceReference(path: number[], source: { sourcePageId: string; transclusionId: string }, json: JSONContent[]): boolean | null {
    return this.applyBuilt((editor) => referenceEdit(editor.state.doc, path, source, json));
  }

  /**
   * Removes the marks of the deleted comment `commentId` from the whole page (`unsetComment`); none there is no change.
   * Kept from the history: Undo would bring back a mark whose comment is gone.
   */
  unsetComment(commentId: string): boolean | null {
    return this.transact((editor) => {
      const tr = editor.state.tr;
      if (unsetComment(tr, commentId)) editor.view.dispatch(tr.setMeta("addToHistory", false));
      return true;
    });
  }

  /**
   * Marks the passages of the comment `commentId` resolved or open (`setCommentResolved`) once the server took it; none
   * there, or already so, is no change. Kept from the history, as a deleted comment's marks: Undo would show the
   * passage open while its comment stays resolved.
   */
  setCommentResolved(commentId: string, resolved: boolean): boolean | null {
    return this.transact((editor) => {
      const tr = editor.state.tr;
      if (setCommentResolved(tr, commentId, resolved)) editor.view.dispatch(tr.setMeta("addToHistory", false));
      return true;
    });
  }

  /** Applies an edit's steps and returns its cursor, where its line is afterwards (`textBlockNow`); an edit without
   * steps changes nothing. */
  private applyEdit(build: (editor: Editor) => KeyEdit | undefined): Cursor | false | null {
    let cursor: Cursor | undefined;
    const applied = this.transact((editor) => {
      const edit = build(editor);
      if (!edit) return false;
      cursor = edit.cursor;
      if (edit.steps.length === 0) return true;
      const tr = editor.state.tr;
      if (!applySteps(tr, edit.steps)) return false;
      const after = this.dispatch(editor, tr);
      cursor = { ...edit.cursor, path: this.textBlockNow(editor, tr.doc, edit.cursor.path, after) };
      return true;
    });
    return applied && cursor ? cursor : applied === null ? null : false;
  }

  /** Applies the steps built from the document now in one transaction; none change nothing. */
  private applyBuilt(build: (editor: Editor) => Step[] | undefined): boolean | null {
    return this.transact((editor) => {
      const steps = build(editor);
      if (!steps) return false;
      if (steps.length === 0) return true;
      const tr = editor.state.tr;
      if (!applySteps(tr, steps)) return false;
      this.dispatch(editor, tr);
      return true;
    });
  }

  // MARK: Questions
  //
  // What the app's menus may offer, answered from the document now and the schema, so the app keeps no copy of the
  // rules. Null when the engine takes no edits, as the block operations return.

  /** For each candidate, whether its blocks can go at `place` as the schema allows (src/fits.ts). */
  fits(place: Place, candidates: JSONContent[][]): boolean[] | null {
    if (!this.editor || this.failed) return null;
    const doc = this.editor.state.doc;
    return candidates.map((json) => {
      try {
        return fits(doc, place, json.map((item) => PMNode.fromJSON(doc.type.schema, item)));
      } catch {
        return false; // A type the schema doesn't know.
      }
    });
  }

  /** What the line at `target` can turn into where it is (src/conversions.ts); null when it's gone. */
  conversions(target: Target): Kind[] | null {
    if (!this.editor || this.failed) return null;
    return conversions(this.editor.schema, this.editor.state.doc, target) ?? null;
  }

  /** What the toolbar shows for the selection from `start` to `end` (`rangeState` in src/ranges.ts); null when it's gone. */
  rangeState(start: RangeEnd, end: RangeEnd): RangeState | null {
    if (!this.editor || this.failed) return null;
    return rangeState(this.editor, start, end) ?? null;
  }

  /** What Backspace at the start of the block at `target` does, empty and with text (src/keys.ts); null when it's gone. */
  backspacePlans(target: Target): { empty: BackspacePlan; text: BackspacePlan } | null {
    if (!this.editor || this.failed) return null;
    const doc = this.editor.state.doc;
    const empty = backspacePlan(doc, target, true), text = backspacePlan(doc, target, false);
    return empty && text ? { empty, text } : null;
  }

  /**
   * For each command, whether `tableCommand` would apply it to the cell, found as it finds it (`tableAround`), run
   * without changing anything; null when the table is gone too.
   */
  tableCommandsThatApply(target: Target, cell: [number, number], commands: TableCommand[]): boolean[] | null {
    if (!this.editor || this.failed) return null;
    const state = this.editor.state;
    const found = tableAround(state.doc, target, cell);
    if (!found) return null;
    return commands.map((command) => {
      try {
        return runTableCommand(state, found.pos, found.cell, command) !== null;
      } catch {
        return false;
      }
    });
  }

  /** False with nothing to undo (TipTap's Collaboration refuses an empty history). */
  undo(): boolean | null {
    return this.transact((editor) => this.historyStep(editor, () => editor.commands.undo()));
  }

  redo(): boolean | null {
    return this.transact((editor) => this.historyStep(editor, () => editor.commands.redo()));
  }

  /**
   * An undo or a redo, after which the binding forgets the selection of the history step it went through. y-tiptap keeps
   * that selection to restore it with the shared document's next change (its `stack-item-popped`), with the positions
   * it had in the document where the step began. That change compares them with the editor's document of then, another
   * one, and a position past its end throws ("Position 43 out of range", from `isMisresolvedAfterStructuralChange`):
   * the change has reached the shared document by then, but not the editor. So a redo right after the undo of a table's
   * new row was refused, the row gone for good. As the binding's code reads, a collaborator's change arriving next
   * would meet the same selection; that wasn't tried. The engine has no selection to restore: it edits by position.
   */
  private historyStep(editor: Editor, step: () => boolean): boolean {
    try {
      return step();
    } finally {
      const binding = ySyncPluginKey.getState(editor.state)?.binding;
      if (binding) binding.beforeTransactionSelection = null;
    }
  }

  // MARK: Internal

  /** Binds the editor after the first sync; a page that binding would change (`bindingChanges`) closes instead. */
  private attachEditor(): boolean {
    const ydoc = this.provider!.document;
    const childOrder = this.docmost0981 || holdsChildOrder(ydoc.getXmlFragment("default"));
    if (bindingChanges(ydoc, getSchema(schemaExtensions), childOrder)) {
      this.close();
      emit("unsupported", { error: "unsupported content" });
      return false;
    }
    // Docmost 0.98.1 may keep the order of a table's columns and of the footnotes apart from their content: the binding
    // shows and edits them in that order, as Docmost's own client does.
    if (childOrder) installChildOrder(ydoc, this.docmost099);
    // UniqueID adds missing block ids on the provider's "synced"; sync is done, so this stand-in fires it at once.
    const synced = { on: (_event: string, run: () => void) => run(), off() {} };
    // Without `onInvalidContent` the binding deletes what the schema can't hold from the shared document, for everyone.
    // With it, it keeps that and writes nothing more.
    const ySyncOptions = {
      onInvalidContent: (error: Error) => {
        // On its own: the app keeps it out of its public log, as it can quote the page's text.
        emit("error", { error: String(error) });
        this.fail("content the schema can't hold", true);
      },
    };
    try {
      this.editor = new Editor({
        ...editorOptions,
        element: this.host,
        editable: true,
        // After the server's list, as the web client has its own: lists that come to lie next to each other join.
        extensions: [...pageExtensions(this.docmost0981, this.docmost099), ListJoiner, Collaboration.configure({ document: ydoc, provider: synced, ySyncOptions })],
        onUpdate: () => this.documents.change(documentDelay),
      });
    } catch (error) {
      // Bound halfway at most: closed, and the app takes it for a start that failed.
      emit("error", { error: String(error) });
      this.close();
      emit("failed", { error: "editor didn't start" });
      return false;
    }
    return true;
  }

  /** Applied (true), refused (false) or no engine to take it (null), as the block operations above return. */
  private transact(operation: (editor: Editor) => boolean): boolean | null {
    if (!this.editor || this.failed) {
      emit("error", { error: this.editor ? "engine failed" : "engine not open" });
      return null;
    }
    const before = this.editor.state;
    try {
      const applied = operation(this.editor);
      if (applied) this.documents.change(0);
      return applied;
    } catch (error) {
      emit("error", { error: String(error) });
      // Thrown once the editor had taken the change: by the binding, while writing it into the shared document. The
      // engine takes no more edits then, and the app sends this one again once it is back.
      if (this.editor?.state !== before) {
        this.fail("change failed halfway");
        return null;
      }
      return false;
    }
  }

  private emitAwareness() {
    const states = this.provider?.awareness?.getStates();
    if (!states) return;
    const participants: unknown[] = [];
    const ownClient = this.provider?.document.clientID;
    states.forEach((state, clientId) => {
      if (clientId !== ownClient && state?.user) participants.push(state.user);
    });
    emit("awareness", { participants });
  }
}

// The binding applies the server's changes to the editor synchronously, so an exception from it arrives here; a rejected
// promise comes from the connection's own work (reconnecting, tokens) and leaves the editor as it was.
window.addEventListener("error", (event) => {
  emit("error", { error: `uncaught: ${event.message}` });
  window.DocmostEngine?.fail("uncaught error");
});
window.addEventListener("unhandledrejection", (event) => emit("error", { error: `unhandled rejection: ${String(event.reason)}` }));
window.DocmostEngine = new DocmostEngine();
emit("ready");
