// Drives a CodeMirror editor that writes its text into the hidden textarea next to it.
import {
  defaultKeymap,
  history,
  historyKeymap,
  insertNewlineKeepIndent,
} from '@codemirror/commands';
import {
  HighlightStyle,
  StreamLanguage,
  syntaxHighlighting,
} from '@codemirror/language';
import { erlang } from '@codemirror/legacy-modes/mode/erlang';
import { Compartment } from '@codemirror/state';
import { EditorView, keymap, placeholder } from '@codemirror/view';
import { tags } from '@lezer/highlight';
import { elixir } from 'codemirror-lang-elixir';

const languages = {
  elixir: elixir(),
  erlang: StreamLanguage.define(erlang),
};

const highlight = HighlightStyle.define([
  {
    tag: [tags.atom, tags.bool, tags.null, tags.namespace],
    color: 'var(--color-code-atom)',
  },
  { tag: tags.number, color: 'var(--color-code-number)' },
  { tag: [tags.string, tags.character], color: 'var(--color-code-string)' },
  {
    tag: [tags.keyword, tags.operatorKeyword],
    color: 'var(--color-code-special)',
  },
  { tag: [tags.comment, tags.punctuation], color: 'var(--color-code-punct)' },
]);

const theme = EditorView.theme({
  '&': { backgroundColor: 'transparent' },
  '&.cm-focused': { outline: 'none' },
  '.cm-scroller': { fontFamily: 'inherit', maxHeight: '14rem' },
  '.cm-content': {
    minHeight: '4.5rem',
    padding: '0.5rem 0.75rem',
    caretColor: 'currentColor',
  },
  '.cm-line': { padding: '0' },
  '.cm-placeholder': {
    color: 'color-mix(in oklab, currentColor 45%, transparent)',
  },
});

const CodeEditor = {
  mounted() {
    this.input = this.el.querySelector('textarea');
    this.language = new Compartment();
    this.placeholder = new Compartment();

    this.view = new EditorView({
      parent: this.el.querySelector('[data-editor]'),
      doc: this.input.value,
      extensions: [
        history(),
        // The Erlang mode's own indent pushes a clause's `end` far to the right.
        keymap.of([
          { key: 'Enter', run: insertNewlineKeepIndent },
          ...defaultKeymap,
          ...historyKeymap,
        ]),
        syntaxHighlighting(highlight),
        theme,
        EditorView.lineWrapping,
        EditorView.contentAttributes.of({
          'aria-label': this.el.dataset.label,
        }),
        this.language.of(this.currentLanguage()),
        this.placeholder.of(placeholder(this.el.dataset.placeholder)),
        EditorView.updateListener.of((update) => {
          if (!update.docChanged) return;
          this.input.value = update.state.doc.toString();
          this.input.dispatchEvent(new Event('input', { bubbles: true }));
        }),
      ],
    });
  },

  updated() {
    this.view.dispatch({
      effects: [
        this.language.reconfigure(this.currentLanguage()),
        this.placeholder.reconfigure(placeholder(this.el.dataset.placeholder)),
      ],
    });
  },

  destroyed() {
    this.view.destroy();
  },

  currentLanguage() {
    return languages[this.el.dataset.syntax] ?? [];
  },
};

export default CodeEditor;
