// The list of places in the code that opens between the lines: a function's
// callers, a name's uses. Monaco says where each file is by its whole path;
// here it is by its folder in the project.

import * as monaco from 'monaco-editor'
import { StandaloneServices } from 'monaco-editor/editor/standalone/browser/standaloneServices'
import { ReferencesModel } from 'monaco-editor/editor/contrib/gotoSymbol/browser/referencesModel'
import { ILabelService } from 'monaco-editor/platform/label/common/label'
import { inFolder } from './paths'

/** Has files named by where they are in the folder that is open. */
export function nameFilesBy(folder: string) {
  StandaloneServices.get(ILabelService).getUriLabel = (uri) => (uri.scheme === 'file' ? inFolder(uri.path, folder) : uri.path)
}

/** Lists places under the cursor's line, with what they are as their title. */
export function list(editor: monaco.editor.ICodeEditor, title: string, places: monaco.languages.Location[]) {
  const position = editor.getPosition()
  const lists = editor.getContribution('editor.contrib.referencesController') as unknown as {
    closeWidget(): void
    toggleWidget(range: monaco.Range, model: Promise<unknown> & { cancel(): void }, peekMode: boolean): void
  } | null
  if (!position || !lists) return
  // Asked for again, it is made again: toggleWidget would only close it.
  lists.closeWidget()
  const model = Object.assign(Promise.resolve(new ReferencesModel(places, title)), { cancel() {} })
  lists.toggleWidget(monaco.Range.fromPositions(position), model, false)
}
